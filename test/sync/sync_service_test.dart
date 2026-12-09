import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:overdue/src/data/gitlab_repository.dart';
import 'package:overdue/src/data/settings_repository.dart';
import 'package:overdue/src/sync/certificates.dart';
import 'package:overdue/src/sync/gitlab/gitlab_client.dart';
import 'package:overdue/src/sync/gitlab/gitlab_models.dart';
import 'package:overdue/src/sync/sync_service.dart';
import 'package:overdue/src/sync/token_store.dart';

import '../helpers.dart';
import 'fake_gitlab.dart';

void main() {
  late TestEnv env;
  late FakeGitLab gitlab;
  late MemoryTokenStore tokens;
  late AppSettings settings;
  late Directory certDir;
  late SyncService sync;

  setUp(() async {
    env = TestEnv(now: DateTime(2026, 12, 9, 10));
    gitlab = FakeGitLab();
    tokens = MemoryTokenStore();
    settings = await loadSettings(env);
    certDir = await Directory.systemTemp.createTemp('overdue-sync');
    sync = SyncService(
      repo: GitLabRepository(env.db, clock: env.clock),
      settings: settings,
      tokens: tokens,
      certificates: CertificateStore(certDir),
      createClient: gitlab.create,
      clock: env.clock,
    );
    await sync.start(firstDelay: Duration.zero);
    await pump();
  });

  tearDown(() async {
    await sync.close();
    await env.dispose();
    await certDir.delete(recursive: true);
  });

  test('without a project: disabled and no network client is ever created', () async {
    expect(sync.status.phase, SyncPhase.disabled);
    expect(await sync.syncNow(), isFalse);
    sync.resumed();
    await pump();
    expect(gitlab.created, isEmpty);
  });

  test('adding the first project checks everything, stores the token and enables sync', () async {
    await expectLater(
      sync.addProject('https://gitlab.test/team/app'),
      throwsA(isA<SetupException>().having((e) => e.needsToken, 'needsToken', isTrue)),
    );
    expect(gitlab.created, isEmpty, reason: 'nothing is sent without a token');

    await sync.addProject('https://gitlab.test/team/app/-/issues', token: ' glpat-good ');
    await pump();
    expect(tokens.values, {'gitlab.test': 'glpat-good'});
    expect(sync.enabled, isTrue);
    expect(sync.projects.single.path, 'team/app');
    expect(settings.gitlabUsername, 'jdoe');
    expect(settings.gitlabNoteUser, 'jdoe');
    expect(settings.gitlabDefaultProject, sync.projects.single.id);
    expect(gitlab.created.first.$1.toString(), 'https://gitlab.test');
    expect(sync.status.phase, SyncPhase.synced);

    // Second project: the stored token is reused; the default stays.
    final firstId = sync.projects.single.id;
    await sync.addProject('gitlab.test/team/docs');
    await pump();
    expect(sync.projects.map((p) => p.path), ['team/app', 'team/docs']);
    expect(settings.gitlabDefaultProject, firstId);
  });

  test('setup errors: wrong token, missing scope, unknown project, duplicate, other instance', () async {
    Future<SetupException> setupError(Future<void> f) async {
      try {
        await f;
      } on SetupException catch (e) {
        return e;
      }
      fail('no SetupException');
    }

    final bad = await setupError(sync.addProject('https://gitlab.test/team/app', token: 'glpat-bad'));
    expect(bad.needsToken, isTrue);

    gitlab.tokens['glpat-read'] = const GitLabUser(id: 7, username: 'jdoe', name: '');
    gitlab.tokenInfo['glpat-read'] = const GitLabTokenInfo(name: 'r', scopes: ['read_api']);
    final scope = await setupError(sync.addProject('https://gitlab.test/team/app', token: 'glpat-read'));
    expect(scope.message, contains('“api” scope'));

    final missing = await setupError(sync.addProject('https://gitlab.test/team/nope', token: 'glpat-good'));
    expect(missing.message, contains('team/nope not found'));
    expect(tokens.values, isEmpty, reason: 'a token is stored only once a project was added');

    await sync.addProject('https://gitlab.test/team/app', token: 'glpat-good');
    final dup = await setupError(sync.addProject('https://gitlab.test/team/app'));
    expect(dup.message, contains('already'));
    final other = await setupError(sync.addProject('https://other.test/team/app', token: 'glpat-good'));
    expect(other.message, contains('one GitLab instance'));
  });

  test('certificate errors are flagged so the UI offers the import', () async {
    gitlab.failure = const GitLabException(GitLabErrorKind.certificate, 'not trusted');
    final f = sync.addProject('https://gitlab.test/team/app', token: 'glpat-good');
    await expectLater(f, throwsA(isA<SetupException>().having((e) => e.certificate, 'certificate', isTrue)));
  });

  test('imported authority is passed to the client', () async {
    final ca = CertificateInfo.parseFile(File('test/fixtures/tls/ca.pem').readAsBytesSync());
    await sync.importCertificates('gitlab.test', ca);
    await sync.addProject('https://gitlab.test/team/app', token: 'glpat-good');
    expect(gitlab.created.last.$3, isNotNull);
    expect(CertificateInfo.parseFile(gitlab.created.last.$3!).single.subject, contains('Overdue Test Root CA'));
  });

  test('cycle: refreshes renamed projects and records per-project errors', () async {
    await sync.addProject('https://gitlab.test/team/app', token: 'glpat-good');
    await sync.addProject('https://gitlab.test/team/docs');
    gitlab.projects[0] = const GitLabProject(id: 42, path: 'team/app2', name: 'Team / App 2', webUrl: 'u');
    gitlab.projects.removeAt(1);
    await sync.syncNow();
    await pump();
    expect(sync.projects.map((p) => (p.path, p.lastError != null)), [('team/app2', false), ('team/docs', true)]);
    expect(sync.status.phase, SyncPhase.error);
    expect(sync.status.message, contains('team/docs'));
  });

  test('offline keeps the last sync time; back online clears it', () async {
    await sync.addProject('https://gitlab.test/team/app', token: 'glpat-good');
    gitlab.failure = const GitLabException(GitLabErrorKind.offline, 'gitlab.test is unreachable.');
    await sync.syncNow();
    await pump();
    expect(sync.status.phase, SyncPhase.offline);
    expect(sync.status.lastSyncAt, isNotNull);
    gitlab.failure = null;
    await sync.syncNow();
    await pump();
    expect(sync.status.phase, SyncPhase.synced);
  });

  test('401 suspends automatic sync until the token is replaced', () async {
    await sync.addProject('https://gitlab.test/team/app', token: 'glpat-good');
    gitlab.tokens.remove('glpat-good');
    await sync.syncNow();
    await pump();
    expect(sync.status.phase, SyncPhase.error);
    expect(settings.gitlabSuspended, isTrue);

    gitlab.tokens['glpat-new'] = const GitLabUser(id: 7, username: 'jdoe', name: '');
    gitlab.tokenInfo['glpat-new'] = const GitLabTokenInfo(name: 'n', scopes: ['api']);
    await sync.replaceToken('glpat-new');
    await pump();
    expect(settings.gitlabSuspended, isFalse);
    expect(tokens.values['gitlab.test'], 'glpat-new');
    expect(sync.status.phase, SyncPhase.synced);
  });

  test('missing token (e.g. no keychain after a restart) is reported, nothing is sent', () async {
    await sync.addProject('https://gitlab.test/team/app', token: 'glpat-good');
    await sync.deleteToken();
    final before = gitlab.calls.length;
    await sync.syncNow();
    await pump();
    expect(gitlab.calls.length, before);
    expect(sync.status.phase, SyncPhase.error);
    expect(sync.status.message, contains('No access token'));
  });

  test('warnings: token expiring within 7 days', () async {
    gitlab.tokenInfo['glpat-good'] = GitLabTokenInfo(
      name: 'Overdue',
      scopes: const ['api'],
      expiresAt: env.today.addDays(3),
    );
    await sync.addProject('https://gitlab.test/team/app', token: 'glpat-good');
    await pump();
    expect(sync.status.warnings.single, contains('expires on 2026-12-12'));
  });

  test('removing the last project switches synchronisation off', () async {
    await sync.addProject('https://gitlab.test/team/app', token: 'glpat-good');
    await pump();
    await sync.removeProject(sync.projects.single.id);
    await pump();
    expect(sync.status.phase, SyncPhase.disabled);
    expect(settings.gitlabLastSyncAt, isNull);
    expect(settings.gitlabDefaultProject, isNull);
  });

  test('another process holding the lock: the cycle is skipped', () async {
    final locked = SyncService(
      repo: GitLabRepository(env.db, clock: env.clock),
      settings: settings,
      tokens: tokens,
      certificates: CertificateStore(certDir),
      createClient: gitlab.create,
      lock: (_) async => false,
      clock: env.clock,
    );
    addTearDown(locked.close);
    await sync.addProject('https://gitlab.test/team/app', token: 'glpat-good');
    await locked.start(firstDelay: const Duration(hours: 1));
    await pump();
    final before = gitlab.calls.length;
    expect(await locked.syncNow(), isFalse);
    expect(gitlab.calls.length, before);
  });
}

/// Lets drift streams and listeners deliver.
Future<void> pump() => Future<void>.delayed(const Duration(milliseconds: 20));
