import 'package:overdue/src/sync/gitlab/gitlab_client.dart';
import 'package:overdue/src/sync/gitlab/gitlab_models.dart';

/// In-memory GitLab used by the synchronisation tests: no network at all.
class FakeGitLab {
  final tokens = <String, GitLabUser>{'glpat-good': const GitLabUser(id: 7, username: 'jdoe', name: 'Jane Doe')};
  final tokenInfo = <String, GitLabTokenInfo?>{
    'glpat-good': const GitLabTokenInfo(name: 'Overdue', scopes: ['api']),
  };
  final projects = <GitLabProject>[
    const GitLabProject(id: 42, path: 'team/app', name: 'Team / App', webUrl: 'https://gitlab.test/team/app'),
    const GitLabProject(id: 43, path: 'team/docs', name: 'Team / Docs', webUrl: 'https://gitlab.test/team/docs'),
  ];

  /// When set, every request fails with it (e.g. offline, certificate).
  GitLabException? failure;

  /// Every client created, with the instance and trust it was given.
  final created = <(Uri, String, List<int>?)>[];
  final calls = <String>[];

  GitLabClient create(Uri instance, String token, List<int>? ca) {
    created.add((instance, token, ca));
    return _FakeClient(this, instance, token);
  }
}

class _FakeClient implements GitLabClient {
  _FakeClient(this.server, this.instance, this.token);
  final FakeGitLab server;
  @override
  final Uri instance;
  final String token;
  @override
  Duration get timeout => const Duration(seconds: 1);

  void _check(String call) {
    server.calls.add(call);
    if (server.failure != null) throw server.failure!;
    if (!server.tokens.containsKey(token)) {
      throw const GitLabException(GitLabErrorKind.unauthorized, 'The access token is invalid, revoked or expired.');
    }
  }

  @override
  Future<GitLabUser> currentUser() async {
    _check('user');
    return server.tokens[token]!;
  }

  @override
  Future<GitLabTokenInfo?> tokenInfo() async {
    _check('token');
    return server.tokenInfo[token];
  }

  @override
  Future<GitLabProject> project(Object idOrPath) async {
    _check('project $idOrPath');
    for (final p in server.projects) {
      if ('${p.id}' == '$idOrPath' || p.path == '$idOrPath') return p;
    }
    throw const GitLabException(GitLabErrorKind.notFound, 'Not found, or not visible with this token.');
  }

  @override
  void close() {}
}
