import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'gitlab_models.dart';

/// Why a GitLab request failed, in terms the sync status can act on.
enum GitLabErrorKind {
  /// Server unreachable: no network, DNS failure, timeout, connection reset.
  offline,

  /// TLS: the server's certificate is not trusted (unknown authority,
  /// expired, wrong host name...). Never bypassed.
  certificate,

  /// 401: token invalid, revoked or expired. Suspends synchronisation.
  unauthorized,

  /// 403: the token lacks a scope or the user lacks a permission.
  forbidden,

  /// 404: project (or issue) not found, or not visible to the token.
  notFound,

  /// 429: rate limited; see [GitLabException.retryAfter].
  rateLimited,

  /// 5xx.
  server,

  /// Redirect to another host, or an unexpected answer (not GitLab?).
  invalidResponse,
}

class GitLabException implements Exception {
  const GitLabException(this.kind, this.message, {this.statusCode, this.retryAfter});
  final GitLabErrorKind kind;

  /// User-facing explanation.
  final String message;
  final int? statusCode;
  final Duration? retryAfter;

  @override
  String toString() => message;
}

/// Minimal client for the GitLab REST API v4.
///
/// This is the **only** file of the application allowed to open network
/// connections (enforced by `test/privacy_test.dart`). It is only
/// instantiated once a GitLab project has been configured.
///
/// Security:
/// * https only; certificate verification is never disabled. Trust = the
///   system's authorities plus, optionally, the authority imported by the
///   user for this instance ([trustedCertificates], PEM).
/// * The token is sent in the `PRIVATE-TOKEN` header, to [instance] only:
///   redirects are followed by hand and refused when they leave the instance.
class GitLabClient {
  GitLabClient({
    required this.instance,
    required String token,
    List<int>? trustedCertificates,
    this.timeout = const Duration(seconds: 20),
    bool useEnvironmentProxy = true,
  }) : _token = token {
    if (instance.scheme != 'https') throw ArgumentError.value(instance, 'instance', 'must be https');
    final context = SecurityContext(withTrustedRoots: true);
    if (trustedCertificates != null) context.setTrustedCertificatesBytes(trustedCertificates);
    _http = HttpClient(context: context)
      ..userAgent = 'Overdue'
      ..connectionTimeout = timeout
      ..badCertificateCallback = (cert, host, port) {
        // Called only when verification failed: remember what the server
        // presented to explain the error, and refuse the connection.
        _rejected = cert;
        return false;
      };
    if (useEnvironmentProxy) _http.findProxy = HttpClient.findProxyFromEnvironment;
  }

  /// `https://host[:port]`.
  final Uri instance;
  final String _token;
  final Duration timeout;
  late final HttpClient _http;
  X509Certificate? _rejected;

  static const _maxRedirects = 3;

  Future<GitLabUser> currentUser() async => GitLabUser.fromJson(await _getObject('user'));

  /// [idOrPath]: numeric id or full path (`group/project`).
  Future<GitLabProject> project(Object idOrPath) async =>
      GitLabProject.fromJson(await _getObject('projects/${Uri.encodeComponent('$idOrPath')}'));

  /// Details of the token; null on instances older than GitLab 15.5.
  Future<GitLabTokenInfo?> tokenInfo() async {
    try {
      return GitLabTokenInfo.fromJson(await _getObject('personal_access_tokens/self'));
    } on GitLabException catch (e) {
      if (e.kind == GitLabErrorKind.notFound) return null;
      rethrow;
    }
  }

  void close() => _http.close(force: true);

  Future<Map<String, Object?>> _getObject(String path) async {
    final json = await _get(path);
    if (json is! Map<String, Object?>) {
      throw const GitLabException(GitLabErrorKind.invalidResponse, 'Unexpected answer: is this a GitLab server?');
    }
    return json;
  }

  Future<Object?> _get(String path) async {
    var uri = Uri.parse('$instance/api/v4/$path');
    for (var hop = 0; ; hop++) {
      final (status, headers, body) = await _send(uri);
      if (status >= 300 && status < 400 && headers.value(HttpHeaders.locationHeader) != null) {
        final target = uri.resolve(headers.value(HttpHeaders.locationHeader)!);
        if (target.scheme != 'https' || target.host != uri.host || target.port != uri.port) {
          throw GitLabException(
            GitLabErrorKind.invalidResponse,
            'The server redirects to ${target.scheme}://${target.authority}; the token is only sent to '
            '${instance.authority}. Check the instance address.',
            statusCode: status,
          );
        }
        if (hop >= _maxRedirects) {
          throw GitLabException(GitLabErrorKind.invalidResponse, 'Too many redirects.', statusCode: status);
        }
        uri = target;
        continue;
      }
      if (status >= 200 && status < 300) {
        try {
          return jsonDecode(body);
        } on FormatException {
          throw const GitLabException(GitLabErrorKind.invalidResponse, 'Unexpected answer: is this a GitLab server?');
        }
      }
      throw _httpError(status, headers, body);
    }
  }

  Future<(int, HttpHeaders, String)> _send(Uri uri) async {
    _rejected = null;
    try {
      final req = await _http.getUrl(uri).timeout(timeout);
      req.followRedirects = false;
      req.headers
        ..set('PRIVATE-TOKEN', _token)
        ..set(HttpHeaders.acceptHeader, 'application/json');
      final res = await req.close().timeout(timeout);
      final body = await utf8.decodeStream(res).timeout(timeout);
      return (res.statusCode, res.headers, body);
    } on HandshakeException catch (e) {
      throw _certificateError(e);
    } on TlsException catch (e) {
      throw _certificateError(e);
    } on TimeoutException {
      throw GitLabException(GitLabErrorKind.offline, '${instance.authority} did not answer in time.');
    } on SocketException catch (e) {
      throw GitLabException(GitLabErrorKind.offline, '${instance.authority} is unreachable (${e.message}).');
    } on HttpException catch (e) {
      throw GitLabException(GitLabErrorKind.offline, 'Connection to ${instance.authority} lost (${e.message}).');
    }
  }

  GitLabException _certificateError(TlsException e) {
    final cert = _rejected;
    final detail = cert == null
        ? e.osError?.message ?? e.message
        : 'certificate "${cert.subject}" issued by "${cert.issuer}"';
    return GitLabException(
      GitLabErrorKind.certificate,
      'The certificate of ${instance.authority} is not trusted ($detail). '
      'Import the certificate of its authority in Settings → GitLab.',
    );
  }

  static GitLabException _httpError(int status, HttpHeaders headers, String body) {
    String? apiMessage;
    try {
      final j = jsonDecode(body);
      if (j is Map) apiMessage = '${j['message'] ?? j['error_description'] ?? j['error'] ?? ''}';
    } catch (_) {}
    final suffix = apiMessage == null || apiMessage.isEmpty ? '' : ' ($apiMessage)';
    return switch (status) {
      401 => GitLabException(
        GitLabErrorKind.unauthorized,
        'The access token is invalid, revoked or expired$suffix.',
        statusCode: status,
      ),
      403 => GitLabException(
        GitLabErrorKind.forbidden,
        'Access denied: the token needs the “api” scope and access to the project$suffix.',
        statusCode: status,
      ),
      404 => GitLabException(
        GitLabErrorKind.notFound,
        'Not found, or not visible with this token$suffix.',
        statusCode: status,
      ),
      429 => GitLabException(
        GitLabErrorKind.rateLimited,
        'Too many requests: GitLab asks to slow down.',
        statusCode: status,
        retryAfter: switch (int.tryParse(headers.value('retry-after') ?? '')) {
          final s? => Duration(seconds: s),
          null => null,
        },
      ),
      >= 500 => GitLabException(GitLabErrorKind.server, 'GitLab server error ($status).', statusCode: status),
      _ => GitLabException(GitLabErrorKind.invalidResponse, 'Unexpected answer ($status)$suffix.', statusCode: status),
    };
  }
}
