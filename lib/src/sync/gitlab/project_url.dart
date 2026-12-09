/// A GitLab project reference parsed from what the user pastes: the web URL
/// of the project (or of any page inside it), or its clone URL.
class GitLabProjectUrl {
  const GitLabProjectUrl({required this.instance, required this.path});

  /// Base URL of the instance, always `https://host[:port]`.
  final Uri instance;

  /// Full path of the project, e.g. `group/subgroup/project`.
  final String path;

  /// `host[:port]`: the key of the instance (token, certificate).
  String get hostKey => instance.hasPort ? '${instance.host}:${instance.port}' : instance.host;

  /// Accepted forms:
  /// * `https://gitlab.example.com/group/project`
  /// * `https://gitlab.example.com/group/project/-/issues/42` (any page)
  /// * `https://gitlab.example.com/group/project.git`
  /// * `git@gitlab.example.com:group/project.git`
  /// * `gitlab.example.com/group/project` (https assumed)
  ///
  /// Instances served under a sub-path (`https://host/gitlab/...`) are not
  /// supported: the path is read as the project path.
  /// Throws a [FormatException] with a user-facing message.
  static GitLabProjectUrl parse(String input) {
    var s = input.trim();
    if (s.isEmpty) throw const FormatException('Enter the address of a GitLab project.');

    // scp-like clone URL: git@host:group/project.git
    final scp = RegExp(r'^[\w.-]+@([\w.-]+):(?!//)(.+)$').firstMatch(s);
    if (scp != null) s = 'https://${scp.group(1)}/${scp.group(2)}';
    if (!s.contains('://')) s = 'https://$s';

    final Uri uri;
    try {
      uri = Uri.parse(s);
    } on FormatException {
      throw const FormatException('This is not a valid address.');
    }
    if (uri.scheme == 'http') {
      throw const FormatException('Only https:// addresses are supported: the token must never be sent unencrypted.');
    }
    if (uri.scheme != 'https' && uri.scheme != 'ssh') {
      throw const FormatException('This is not a valid address.');
    }
    if (uri.host.isEmpty) throw const FormatException('The address has no server name.');

    var segments = uri.pathSegments.where((p) => p.isNotEmpty).toList();
    final dash = segments.indexOf('-');
    if (dash >= 0) segments = segments.sublist(0, dash);
    if (segments.isNotEmpty && segments.last.endsWith('.git')) {
      final last = segments.removeLast();
      segments.add(last.substring(0, last.length - 4));
    }
    if (segments.length < 2) {
      throw const FormatException('The address must point to a project, e.g. https://gitlab.example.com/group/project');
    }
    // An ssh:// URL may carry the ssh port, which is not the web port.
    final port = uri.scheme == 'https' && uri.hasPort && uri.port != 443 ? uri.port : null;
    return GitLabProjectUrl(
      instance: Uri(scheme: 'https', host: uri.host.toLowerCase(), port: port),
      path: segments.map(Uri.decodeComponent).join('/'),
    );
  }

  @override
  String toString() => '$instance/$path';
}
