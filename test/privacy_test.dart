import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Guards the privacy requirements at the source level: Overdue is offline
/// except for the optional GitLab synchronisation, whose network access is
/// confined to a single file (and only used once a project is configured,
/// see test/sync/sync_service_test.dart).
const gitLabClient = 'lib/src/sync/gitlab/gitlab_client.dart';

void main() {
  test('only the GitLab client uses networking APIs', () {
    final forbidden = RegExp(
      r'HttpClient|HttpServer|WebSocket|RawSocket|SecureSocket|Socket\.connect|ServerSocket|'
      r'package:http/|package:dio/|InternetAddress\.lookup|NetworkInterface|RawDatagramSocket|'
      // `timezone` (required by the notifications plugin) only uses HTTP in its
      // web-only entry point; it must never be imported.
      r'package:timezone/browser\.dart',
    );
    final offenders = <String>[];
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>()) {
      if (!f.path.endsWith('.dart')) continue;
      if (f.path.replaceAll(r'\\', '/') == gitLabClient) continue;
      final lines = f.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        if (forbidden.hasMatch(lines[i])) offenders.add('${f.path}:${i + 1}: ${lines[i].trim()}');
      }
    }
    expect(offenders, isEmpty);
  });

  test('the GitLab client is only created by the synchronisation service', () {
    final users = <String>[];
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>()) {
      final path = f.path.replaceAll(r'\\', '/');
      if (!path.endsWith('.dart') || path == gitLabClient) continue;
      if (RegExp(r'\bGitLabClient\(').hasMatch(f.readAsStringSync())) users.add(path);
    }
    expect(users, ['lib/src/sync/sync_service.dart']);
  });

  test('the GitLab client never disables certificate verification', () {
    final src = File(gitLabClient).readAsStringSync();
    expect(src, isNot(contains('return true')), reason: 'badCertificateCallback must refuse');
    expect(src, isNot(contains("'http'")));
  });

  test('no analytics, crash-reporting, cloud or HTTP packages are direct dependencies', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final packages = RegExp(r'^  ([a-z0-9_]+):', multiLine: true).allMatches(pubspec).map((m) => m.group(1)!).toSet();
    final banned = RegExp(
      r'^(http|dio|chopper|retrofit|web_socket.*|firebase.*|cloud_.*|sentry.*|amplitude.*|mixpanel.*|'
      r'segment.*|posthog.*|datadog.*|bugsnag.*|appcenter.*|google_mobile_ads|.*analytics.*|.*crashlytics.*|'
      r'supabase.*|appwrite.*|grpc|graphql.*)$',
    );
    expect(packages.where(banned.hasMatch).toList(), isEmpty);
  });

  test('release Android manifest removes the INTERNET permission', () {
    final manifest = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
    expect(manifest, contains('android:name="android.permission.INTERNET" tools:node="remove"'));
  });
}
