import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

/// What the user sees before trusting an imported certificate.
class CertificateInfo {
  const CertificateInfo({
    required this.der,
    required this.subject,
    required this.issuer,
    required this.notBefore,
    required this.notAfter,
    required this.isAuthority,
  });

  final Uint8List der;
  final String subject;
  final String issuer;
  final DateTime notBefore;
  final DateTime notAfter;

  /// basicConstraints cA=true (an authority rather than a server certificate).
  final bool isAuthority;

  bool get selfSigned => subject == issuer;

  /// SHA-256 of the DER encoding, as `AB:CD:...` (what browsers and
  /// `openssl x509 -fingerprint -sha256` show).
  String get sha256Fingerprint =>
      sha256.convert(der).bytes.map((b) => b.toRadixString(16).padLeft(2, '0').toUpperCase()).join(':');

  String toPem() {
    final b64 = base64.encode(der);
    final lines = [
      for (var i = 0; i < b64.length; i += 64) b64.substring(i, i + 64 > b64.length ? b64.length : i + 64),
    ];
    return '-----BEGIN CERTIFICATE-----\n${lines.join('\n')}\n-----END CERTIFICATE-----\n';
  }

  /// Parses a PEM file (one or several certificates, e.g. a chain) or a
  /// single DER certificate. Throws a [FormatException] with a user-facing
  /// message.
  static List<CertificateInfo> parseFile(List<int> bytes) {
    final ders = <Uint8List>[];
    final text = latin1.decode(bytes, allowInvalid: true);
    if (text.contains('-----BEGIN')) {
      final block = RegExp(
        r'-----BEGIN (?:X509 |TRUSTED )?CERTIFICATE-----([\s\S]*?)-----END (?:X509 |TRUSTED )?CERTIFICATE-----',
      );
      for (final m in block.allMatches(text)) {
        try {
          ders.add(base64.decode(m.group(1)!.replaceAll(RegExp(r'\s'), '')));
        } on FormatException {
          throw const FormatException('The file contains a damaged certificate.');
        }
      }
      if (ders.isEmpty) throw const FormatException('The file contains no certificate (a key or a request?).');
    } else {
      ders.add(Uint8List.fromList(bytes));
    }
    return [for (final d in ders) parseDer(d)];
  }

  static CertificateInfo parseDer(Uint8List der) {
    try {
      return _parse(der);
    } on FormatException {
      rethrow;
    } catch (_) {
      throw const FormatException('This file is not an X.509 certificate (PEM or DER).');
    }
  }

  static CertificateInfo _parse(Uint8List der) {
    final cert = _Der(der).read();
    if (cert.tag != 0x30) throw const FormatException('This file is not an X.509 certificate (PEM or DER).');
    final tbs = cert.children()[0].children();
    var i = 0;
    if (tbs[i].tag == 0xA0) i++; // [0] version
    i++; // serialNumber
    i++; // signature algorithm
    final issuer = _name(tbs[i++]);
    final validity = tbs[i++].children();
    final subject = _name(tbs[i++]);
    var isAuthority = false;
    for (final field in tbs.skip(i)) {
      if (field.tag != 0xA3) continue; // [3] extensions
      for (final ext in field.children()[0].children()) {
        final parts = ext.children();
        if (_oid(parts[0].value) != '2.5.29.19') continue; // basicConstraints
        final constraints = _Der(parts.last.value).read().children();
        isAuthority = constraints.isNotEmpty && constraints[0].tag == 0x01 && constraints[0].value.first != 0;
      }
    }
    return CertificateInfo(
      der: der,
      subject: subject,
      issuer: issuer,
      notBefore: _time(validity[0]),
      notAfter: _time(validity[1]),
      isAuthority: isAuthority,
    );
  }

  static const _attributes = {
    '2.5.4.3': 'CN',
    '2.5.4.6': 'C',
    '2.5.4.7': 'L',
    '2.5.4.8': 'ST',
    '2.5.4.10': 'O',
    '2.5.4.11': 'OU',
    '1.2.840.113549.1.9.1': 'E',
    '0.9.2342.19200300.100.1.25': 'DC',
  };

  static String _name(_Node name) {
    final parts = <String>[];
    for (final rdn in name.children()) {
      for (final attr in rdn.children()) {
        final kv = attr.children();
        final oid = _oid(kv[0].value);
        final value =
            kv[1].tag ==
                0x1E // BMPString
            ? String.fromCharCodes([
                for (var j = 0; j + 1 < kv[1].value.length; j += 2) kv[1].value[j] << 8 | kv[1].value[j + 1],
              ])
            : utf8.decode(kv[1].value, allowMalformed: true);
        parts.add('${_attributes[oid] ?? oid}=$value');
      }
    }
    // Most specific first, as usually displayed (CN=..., O=..., C=...).
    return parts.reversed.join(', ');
  }

  static String _oid(Uint8List b) {
    final out = <int>[b[0] ~/ 40, b[0] % 40];
    var v = 0;
    for (final x in b.skip(1)) {
      v = (v << 7) | (x & 0x7F);
      if (x & 0x80 == 0) {
        out.add(v);
        v = 0;
      }
    }
    return out.join('.');
  }

  static DateTime _time(_Node n) {
    final s = ascii.decode(n.value);
    final full =
        n.tag ==
            0x17 // UTCTime: YYMMDDHHMMSSZ
        ? '${int.parse(s.substring(0, 2)) >= 50 ? '19' : '20'}$s'
        : s; // GeneralizedTime: YYYYMMDDHHMMSSZ
    return DateTime.utc(
      int.parse(full.substring(0, 4)),
      int.parse(full.substring(4, 6)),
      int.parse(full.substring(6, 8)),
      int.parse(full.substring(8, 10)),
      int.parse(full.substring(10, 12)),
      full.length >= 14 && full[12] != 'Z' ? int.parse(full.substring(12, 14)) : 0,
    );
  }
}

class _Node {
  _Node(this.tag, this.value);
  final int tag;
  final Uint8List value;

  List<_Node> children() {
    final r = _Der(value);
    return [for (; !r.done;) r.read()];
  }
}

/// Minimal DER reader (definite lengths only, as DER requires).
class _Der {
  _Der(this._b);
  final Uint8List _b;
  int _i = 0;

  bool get done => _i >= _b.length;

  _Node read() {
    final tag = _b[_i++];
    var len = _b[_i++];
    if (len & 0x80 != 0) {
      final n = len & 0x7F;
      if (n == 0 || n > 4) throw const FormatException('Unsupported certificate encoding.');
      len = 0;
      for (var k = 0; k < n; k++) {
        len = (len << 8) | _b[_i++];
      }
    }
    if (_i + len > _b.length) throw const FormatException('Truncated certificate.');
    final node = _Node(tag, Uint8List.sublistView(_b, _i, _i + len));
    _i += len;
    return node;
  }
}

/// Certificates of authorities imported by the user, one PEM file per
/// instance in `<data dir>/certs/`. These are public certificates, not
/// secrets: they may be backed up like the rest of the data folder.
class CertificateStore {
  CertificateStore(this.dir);
  final Directory dir;

  File _file(String hostKey) => File(p.join(dir.path, '${hostKey.replaceAll(RegExp(r'[^A-Za-z0-9.-]'), '_')}.pem'));

  Future<List<int>?> read(String hostKey) async {
    final f = _file(hostKey);
    return await f.exists() ? await f.readAsBytes() : null;
  }

  Future<List<CertificateInfo>> info(String hostKey) async {
    final bytes = await read(hostKey);
    if (bytes == null) return const [];
    try {
      return CertificateInfo.parseFile(bytes);
    } on FormatException {
      return const [];
    }
  }

  Future<void> save(String hostKey, List<CertificateInfo> certs) async {
    await dir.create(recursive: true);
    final tmp = File('${_file(hostKey).path}.tmp');
    await tmp.writeAsString(certs.map((c) => c.toPem()).join(), flush: true);
    await tmp.rename(_file(hostKey).path);
  }

  Future<void> delete(String hostKey) async {
    final f = _file(hostKey);
    if (await f.exists()) await f.delete();
  }
}

/// Throws a [FormatException] if TLS would not accept [certs] as trust
/// anchors (validation by the same library that makes the connections).
void checkUsableAsTrustAnchors(List<CertificateInfo> certs) {
  try {
    SecurityContext(withTrustedRoots: false)
        .setTrustedCertificatesBytes(utf8.encode(certs.map((c) => c.toPem()).join()));
  } on TlsException catch (e) {
    throw FormatException('This certificate cannot be used: ${e.message}');
  }
}
