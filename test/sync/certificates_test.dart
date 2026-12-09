import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:overdue/src/sync/certificates.dart';

void main() {
  const fixtures = 'test/fixtures/tls';

  test('parses a PEM authority: names, validity, CA flag, fingerprint', () {
    final certs = CertificateInfo.parseFile(File('$fixtures/ca.pem').readAsBytesSync());
    expect(certs, hasLength(1));
    final ca = certs.single;
    expect(ca.subject, 'CN=Overdue Test Root CA, O=Overdue Test, C=FR');
    expect(ca.issuer, ca.subject);
    expect(ca.selfSigned, isTrue);
    expect(ca.isAuthority, isTrue);
    expect(ca.notAfter.year, 2126);
    // openssl x509 -in ca.pem -noout -fingerprint -sha256
    expect(
      ca.sha256Fingerprint,
      '77:95:A3:96:67:60:BF:15:FA:61:6E:D3:A9:70:BB:42:5D:16:4F:FC:41:06:93:B8:C2:6E:0F:6C:08:41:3E:8B',
    );
  });

  test('DER and PEM give the same certificate; PEM round-trips', () {
    final der = CertificateInfo.parseFile(File('$fixtures/ca.der').readAsBytesSync()).single;
    final pem = CertificateInfo.parseFile(File('$fixtures/ca.pem').readAsBytesSync()).single;
    expect(der.sha256Fingerprint, pem.sha256Fingerprint);
    expect(CertificateInfo.parseFile(der.toPem().codeUnits).single.sha256Fingerprint, pem.sha256Fingerprint);
    expect(() => checkUsableAsTrustAnchors([der]), returnsNormally);
  });

  test('server certificate: not an authority, issued by the CA; chains parse', () {
    final server = CertificateInfo.parseFile(File('$fixtures/server.pem').readAsBytesSync()).single;
    expect(server.isAuthority, isFalse);
    expect(server.selfSigned, isFalse);
    expect(server.subject, 'CN=localhost, O=Overdue Test');
    expect(server.issuer, 'CN=Overdue Test Root CA, O=Overdue Test, C=FR');
    final chain = File('$fixtures/server.pem').readAsStringSync() + File('$fixtures/ca.pem').readAsStringSync();
    expect(CertificateInfo.parseFile(chain.codeUnits), hasLength(2));
  });

  test('rejects keys and garbage with a readable message', () {
    expect(() => CertificateInfo.parseFile(File('$fixtures/server.key').readAsBytesSync()), throwsFormatException);
    expect(() => CertificateInfo.parseFile('hello'.codeUnits), throwsFormatException);
    expect(() => CertificateInfo.parseFile(const [0x30, 0x82, 0xFF]), throwsFormatException);
  });

  test('store: one PEM file per instance', () async {
    final dir = await Directory.systemTemp.createTemp('overdue-certs');
    addTearDown(() => dir.delete(recursive: true));
    final store = CertificateStore(dir);
    expect(await store.read('gitlab.example:8443'), isNull);
    final ca = CertificateInfo.parseFile(File('$fixtures/ca.der').readAsBytesSync());
    await store.save('gitlab.example:8443', ca);
    expect(File('${dir.path}/gitlab.example_8443.pem').existsSync(), isTrue);
    expect((await store.info('gitlab.example:8443')).single.subject, contains('Overdue Test Root CA'));
    await store.delete('gitlab.example:8443');
    expect(await store.info('gitlab.example:8443'), isEmpty);
  });
}
