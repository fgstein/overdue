import 'package:flutter_test/flutter_test.dart';
import 'package:overdue/src/sync/gitlab/project_url.dart';

void main() {
  void ok(String input, String instance, String path) {
    final u = GitLabProjectUrl.parse(input);
    expect(u.instance.toString(), instance, reason: input);
    expect(u.path, path, reason: input);
  }

  test('accepts web, page, clone and bare addresses', () {
    ok('https://gitlab.example.com/group/project', 'https://gitlab.example.com', 'group/project');
    ok('  https://GitLab.Example.com/group/sub/project/  ', 'https://gitlab.example.com', 'group/sub/project');
    ok('https://gitlab.example.com/group/project/-/issues/42', 'https://gitlab.example.com', 'group/project');
    ok('https://gitlab.example.com/group/project.git', 'https://gitlab.example.com', 'group/project');
    ok('git@gitlab.example.com:group/project.git', 'https://gitlab.example.com', 'group/project');
    ok('ssh://git@gitlab.example.com:2222/group/project.git', 'https://gitlab.example.com', 'group/project');
    ok('gitlab.example.com/group/project', 'https://gitlab.example.com', 'group/project');
    ok('https://gitlab.example.com:8443/group/project', 'https://gitlab.example.com:8443', 'group/project');
    ok('https://gitlab.example.com:443/group/project', 'https://gitlab.example.com', 'group/project');
  });

  test('host key includes a non-default port', () {
    expect(GitLabProjectUrl.parse('https://h.example:8443/a/b').hostKey, 'h.example:8443');
    expect(GitLabProjectUrl.parse('https://h.example/a/b').hostKey, 'h.example');
  });

  test('refuses plain http, missing project and garbage', () {
    for (final bad in [
      '',
      'http://gitlab.example.com/group/project',
      'https://gitlab.example.com/group',
      'https://gitlab.example.com',
      'ftp://x/y/z',
      'https:///a/b',
    ]) {
      expect(() => GitLabProjectUrl.parse(bad), throwsFormatException, reason: bad);
    }
  });
}
