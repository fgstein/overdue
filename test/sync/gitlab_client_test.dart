import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:overdue/src/sync/gitlab/gitlab_client.dart';

/// Real HTTPS round trips against a local server whose certificate is
/// issued by a test authority (test/fixtures/tls).
void main() {
  const fixtures = 'test/fixtures/tls';
  late HttpServer server;
  late Uri base;
  final requests = <HttpRequest>[];
  late void Function(HttpRequest) handler;

  setUp(() async {
    final ctx = SecurityContext()
      ..useCertificateChain('$fixtures/server.pem')
      ..usePrivateKey('$fixtures/server.key');
    server = await HttpServer.bindSecure(InternetAddress.loopbackIPv4, 0, ctx);
    base = Uri.parse('https://127.0.0.1:${server.port}');
    requests.clear();
    handler = (r) => r.response.statusCode = 404;
    server.listen((r) async {
      requests.add(r);
      handler(r);
      await r.response.close();
    });
  });
  tearDown(() => server.close(force: true));

  GitLabClient client({List<int>? ca, String token = 'glpat-secret'}) => GitLabClient(
    instance: base,
    token: token,
    trustedCertificates: ca ?? File('$fixtures/ca.pem').readAsBytesSync(),
    useEnvironmentProxy: false,
    timeout: const Duration(seconds: 5),
  );

  void json(HttpRequest r, Object body, {int status = 200}) {
    r.response
      ..statusCode = status
      ..headers.contentType = ContentType.json
      ..write(jsonEncode(body));
  }

  test('with the imported authority: authenticated GETs succeed', () async {
    handler = (r) => switch (r.uri.path) {
      '/api/v4/user' => json(r, {'id': 7, 'username': 'jdoe', 'name': 'Jane'}),
      '/api/v4/personal_access_tokens/self' => json(r, {
        'name': 'Overdue',
        'scopes': ['api'],
        'expires_at': '2027-01-31',
      }),
      '/api/v4/projects/team%2Fapp' => json(r, {
        'id': 42,
        'path_with_namespace': 'team/app',
        'name_with_namespace': 'Team / App',
        'web_url': 'https://x/team/app',
      }),
      _ => r.response.statusCode = 404,
    };
    final c = client();
    addTearDown(c.close);
    expect((await c.currentUser()).username, 'jdoe');
    final info = await c.tokenInfo();
    expect(info!.canWrite, isTrue);
    expect(info.expiresAt.toString(), '2027-01-31');
    final p = await c.project('team/app');
    expect((p.id, p.path), (42, 'team/app'));
    expect(requests.map((r) => r.headers.value('private-token')).toSet(), {'glpat-secret'});
    expect(requests.last.uri.path, '/api/v4/projects/team%2Fapp', reason: 'path encoded as one segment');
  });

  test('without the authority: a certificate error naming the issuer, nothing sent', () async {
    final c = client(ca: File('$fixtures/other_ca.pem').readAsBytesSync());
    addTearDown(c.close);
    await expectLater(
      c.currentUser(),
      throwsA(
        isA<GitLabException>()
            .having((e) => e.kind, 'kind', GitLabErrorKind.certificate)
            .having((e) => e.message, 'message', contains('Overdue Test Root CA')),
      ),
    );
    expect(requests, isEmpty, reason: 'the token never leaves before TLS is verified');
  });

  test('HTTP errors are typed', () async {
    final c = client();
    addTearDown(c.close);
    Future<GitLabErrorKind> kindFor(int status, {Map<String, String> headers = const {}}) async {
      handler = (r) {
        headers.forEach(r.response.headers.set);
        json(r, {'message': '$status'}, status: status);
      };
      try {
        await c.currentUser();
        fail('no error for $status');
      } on GitLabException catch (e) {
        if (status == 429) expect(e.retryAfter, const Duration(seconds: 30));
        return e.kind;
      }
    }

    expect(await kindFor(401), GitLabErrorKind.unauthorized);
    expect(await kindFor(403), GitLabErrorKind.forbidden);
    expect(await kindFor(404), GitLabErrorKind.notFound);
    expect(await kindFor(429, headers: {'retry-after': '30'}), GitLabErrorKind.rateLimited);
    expect(await kindFor(502), GitLabErrorKind.server);
  });

  test('old GitLab without the token endpoint: token info is null', () async {
    final c = client();
    addTearDown(c.close);
    expect(await c.tokenInfo(), isNull);
  });

  test('redirects stay on the instance; the token is never sent elsewhere', () async {
    handler = (r) {
      if (r.uri.path == '/api/v4/user') {
        r.response
          ..statusCode = 301
          ..headers.set('location', '/api/v4/user2');
      } else if (r.uri.path == '/api/v4/user2') {
        json(r, {'id': 1, 'username': 'moved', 'name': ''});
      } else {
        r.response
          ..statusCode = 302
          ..headers.set('location', 'https://evil.example/api/v4/steal');
      }
    };
    final c = client();
    addTearDown(c.close);
    expect((await c.currentUser()).username, 'moved');
    await expectLater(
      c.project(1),
      throwsA(isA<GitLabException>().having((e) => e.kind, 'kind', GitLabErrorKind.invalidResponse)),
    );
  });

  test('unreachable server: offline', () async {
    await server.close(force: true);
    final c = client();
    addTearDown(c.close);
    await expectLater(
      c.currentUser(),
      throwsA(isA<GitLabException>().having((e) => e.kind, 'kind', GitLabErrorKind.offline)),
    );
  });

  test('refuses a non-https instance', () {
    expect(() => GitLabClient(instance: Uri.parse('http://x'), token: 't'), throwsArgumentError);
  });
}
