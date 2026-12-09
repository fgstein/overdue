import '../../core/local_date.dart';

/// The owner of the access token (`GET /user`).
class GitLabUser {
  const GitLabUser({required this.id, required this.username, required this.name});
  final int id;
  final String username;
  final String name;

  factory GitLabUser.fromJson(Map<String, Object?> j) =>
      GitLabUser(id: (j['id'] as num).toInt(), username: j['username'] as String, name: j['name'] as String? ?? '');
}

/// A project (`GET /projects/:id`).
class GitLabProject {
  const GitLabProject({required this.id, required this.path, required this.name, required this.webUrl});

  /// Numeric id: stable across renames and moves.
  final int id;

  /// `path_with_namespace`, e.g. `group/project`.
  final String path;

  /// `name_with_namespace`, e.g. `Group / Project`.
  final String name;
  final String webUrl;

  factory GitLabProject.fromJson(Map<String, Object?> j) => GitLabProject(
    id: (j['id'] as num).toInt(),
    path: j['path_with_namespace'] as String,
    name: j['name_with_namespace'] as String? ?? j['name'] as String? ?? '',
    webUrl: j['web_url'] as String? ?? '',
  );
}

/// The access token itself (`GET /personal_access_tokens/self`, GitLab 15.5+).
class GitLabTokenInfo {
  const GitLabTokenInfo({required this.name, required this.scopes, this.expiresAt});
  final String name;
  final List<String> scopes;

  /// Last day the token is valid; null = never expires.
  final LocalDate? expiresAt;

  /// Creating issues and writing notes needs the `api` scope.
  bool get canWrite => scopes.contains('api');

  factory GitLabTokenInfo.fromJson(Map<String, Object?> j) {
    final exp = j['expires_at'] as String?;
    return GitLabTokenInfo(
      name: j['name'] as String? ?? '',
      scopes: [for (final s in j['scopes'] as List<Object?>? ?? const []) '$s'],
      expiresAt: exp == null || exp.length < 10 ? null : LocalDate.parse(exp.substring(0, 10)),
    );
  }
}
