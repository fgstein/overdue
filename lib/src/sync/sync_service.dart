import 'dart:async';

import 'package:flutter/foundation.dart';

import '../core/local_date.dart';
import '../data/database.dart';
import '../data/gitlab_repository.dart';
import '../data/settings_repository.dart';
import 'certificates.dart';
import 'gitlab/gitlab_client.dart';
import 'gitlab/gitlab_models.dart';
import 'gitlab/project_url.dart';
import 'token_store.dart';

/// Builds the client for one instance. Tests inject a fake one; the real one
/// is the only network access of the application.
typedef GitLabClientFactory = GitLabClient Function(Uri instance, String token, List<int>? trustedCertificates);

GitLabClient defaultGitLabClient(Uri instance, String token, List<int>? trustedCertificates) =>
    GitLabClient(instance: instance, token: token, trustedCertificates: trustedCertificates);

/// Runs [body] unless another process is synchronising (desktop: file lock);
/// returns false when it was skipped.
typedef SyncLock = Future<bool> Function(Future<void> Function() body);

Future<bool> noSyncLock(Future<void> Function() body) async {
  await body();
  return true;
}

enum SyncPhase {
  /// No GitLab project configured: Overdue is fully offline.
  disabled,
  synced,
  syncing,

  /// Local changes not sent yet (used once topics can be edited).
  pending,
  offline,
  error,
}

class SyncStatus {
  const SyncStatus(this.phase, {this.lastSyncAt, this.message, this.pending = 0, this.warnings = const []});
  final SyncPhase phase;

  /// Last successful synchronisation.
  final DateTime? lastSyncAt;

  /// Error / offline explanation.
  final String? message;
  final int pending;

  /// Non-blocking problems: token or certificate expiring, missing scope.
  final List<String> warnings;

  static const disabled = SyncStatus(SyncPhase.disabled);
}

/// The token or the certificate needs the user's attention while adding a
/// project (the UI then asks for it and calls [SyncService.addProject] again).
class SetupException implements Exception {
  const SetupException(this.message, {this.needsToken = false, this.certificate = false});
  final String message;
  final bool needsToken;
  final bool certificate;

  @override
  String toString() => message;
}

/// GitLab synchronisation of one process (docs/specs/gitlab-sync.md).
///
/// Step 1: configuration and connection check. Each cycle verifies the token
/// and refreshes the configured projects; topics come in the next steps.
///
/// Both desktop processes (main window, overlay) run a service; a cycle runs
/// under a file lock so only one synchronises at a time, and its outcome is
/// stored in the database, so both show the same status.
class SyncService extends ChangeNotifier {
  SyncService({
    required this.repo,
    required this.settings,
    required this.tokens,
    required this.certificates,
    this.createClient = defaultGitLabClient,
    this.lock = noSyncLock,
    Clock clock = const SystemClock(),
  }) : _clock = clock;

  final GitLabRepository repo;
  final AppSettings settings;
  final TokenStore tokens;
  final CertificateStore certificates;
  final GitLabClientFactory createClient;
  final SyncLock lock;
  final Clock _clock;

  List<GitLabProjectRow> _projects = const [];
  bool _hasToken = true;
  bool _running = false;
  bool _started = false;
  StreamSubscription<List<GitLabProjectRow>>? _projectsSub;
  Timer? _ticker;
  Timer? _first;
  List<CertificateInfo> _certs = const [];

  /// Configured projects (kept up to date).
  List<GitLabProjectRow> get projects => _projects;
  bool get enabled => _projects.isNotEmpty;
  bool get running => _running;
  bool _disposed = false;

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  /// `host[:port]` of the configured instance (one for now).
  String? get host => _projects.isEmpty ? null : _projects.first.host;

  static Uri instanceOf(String hostKey) => Uri.parse('https://$hostKey');

  /// Starts watching the configuration and synchronising periodically.
  Future<void> start({Duration firstDelay = const Duration(seconds: 3)}) async {
    if (_started) return;
    _started = true;
    settings.addListener(_changed);
    _projectsSub = repo.watchProjects().listen((p) async {
      final wasEnabled = enabled;
      _projects = p;
      await _refreshLocalState();
      notifyListeners();
      if (!wasEnabled && enabled) unawaited(syncNow());
    });
    _ticker = Timer.periodic(const Duration(minutes: 1), (_) => _tick());
    _first = Timer(firstDelay, () => unawaited(syncNow()));
  }

  void _changed() => notifyListeners();

  Future<void> _refreshLocalState() async {
    final h = host;
    _hasToken = h == null || await tokens.read(h) != null;
    _certs = h == null ? const [] : await certificates.info(h);
  }

  /// On app resume: synchronise if the last attempt is older than a minute.
  void resumed() {
    final last = settings.gitlabLastAttemptAt;
    if (last == null || _nowMs - last > 60 * 1000) unawaited(syncNow());
  }

  void _tick() {
    if (settings.gitlabSuspended) return;
    final last = settings.gitlabLastAttemptAt;
    if (last == null || _nowMs - last >= settings.gitlabSyncMinutes * 60 * 1000 - 5000) unawaited(syncNow());
  }

  int get _nowMs => _clock.now().toUtc().millisecondsSinceEpoch;

  SyncStatus get status {
    if (!enabled) return SyncStatus.disabled;
    final last = switch (settings.gitlabLastSyncAt) {
      final ms? => DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true).toLocal(),
      null => null,
    };
    final warnings = _warnings();
    if (_running) return SyncStatus(SyncPhase.syncing, lastSyncAt: last, warnings: warnings);
    if (!_hasToken) {
      return SyncStatus(
        SyncPhase.error,
        lastSyncAt: last,
        message: 'No access token for $host. Add it in Settings → GitLab.',
        warnings: warnings,
      );
    }
    final error = settings.gitlabError;
    if (error != null) {
      final bar = error.indexOf('|');
      final kind = bar < 0 ? '' : error.substring(0, bar);
      final message = error.substring(bar + 1);
      return SyncStatus(
        kind == GitLabErrorKind.offline.name ? SyncPhase.offline : SyncPhase.error,
        lastSyncAt: last,
        message: message,
        warnings: warnings,
      );
    }
    final failing = _projects.where((p) => p.lastError != null).toList();
    if (failing.isNotEmpty) {
      return SyncStatus(
        SyncPhase.error,
        lastSyncAt: last,
        message: failing.map((p) => '${p.path}: ${p.lastError}').join('\n'),
        warnings: warnings,
      );
    }
    if (last == null) return SyncStatus(SyncPhase.syncing, warnings: warnings);
    return SyncStatus(SyncPhase.synced, lastSyncAt: last, warnings: warnings);
  }

  List<String> _warnings() {
    final out = <String>[];
    final today = LocalDate.fromDateTime(_clock.now());
    if (settings.gitlabTokenCanWrite == false) {
      out.add('The access token lacks the “api” scope: topics will not be writable.');
    }
    final exp = settings.gitlabTokenExpires;
    if (exp != null) {
      final days = LocalDate.parse(exp).epochDay - today.epochDay;
      if (days < 0) {
        out.add('The access token expired on $exp.');
      } else if (days <= 7) {
        out.add('The access token expires on $exp: create a new one in GitLab.');
      }
    }
    for (final c in _certs) {
      final days = c.notAfter.difference(_clock.now().toUtc()).inDays;
      if (days < 0) {
        out.add('The imported certificate “${c.subject}” has expired.');
      } else if (days <= 30) {
        out.add('The imported certificate “${c.subject}” expires in $days days.');
      }
    }
    return out;
  }

  /// One synchronisation cycle. Returns false if another process is running
  /// one (desktop) or synchronisation is disabled.
  Future<bool>? _current;
  Future<bool>? _queued;

  /// One synchronisation cycle. If one is already running, another runs
  /// right after it (changes made meanwhile are not missed). Returns false
  /// if another process ran it (desktop) or synchronisation is disabled.
  Future<bool> syncNow() {
    if (_disposed || !enabled) return Future.value(false);
    if (_current != null) {
      return _queued ??= _current!.then((_) {
        _queued = null;
        return syncNow();
      });
    }
    final run = _run();
    _current = run;
    return run.whenComplete(() => _current = null);
  }

  Future<bool> _run() async {
    _running = true;
    notifyListeners();
    try {
      return await lock(_cycle);
    } finally {
      _running = false;
      notifyListeners();
    }
  }

  Future<void> _cycle() async {
    final projects = await repo.projects();
    if (projects.isEmpty) return;
    final h = projects.first.host;
    await _refreshLocalState();
    final token = await tokens.read(h);
    if (token == null) return; // Shown by [status]; nothing to try.
    final client = createClient(instanceOf(h), token, await certificates.read(h));
    try {
      final user = await client.currentUser();
      settings.gitlabUsername = user.username;
      await _storeTokenInfo(await client.tokenInfo());
      for (final p in projects) {
        try {
          final remote = await client.project(p.remoteId);
          await repo.markSynced(p.id, path: remote.path, name: remote.name, webUrl: remote.webUrl, at: _nowMs);
        } on GitLabException catch (e) {
          if (e.kind != GitLabErrorKind.notFound && e.kind != GitLabErrorKind.forbidden) rethrow;
          await repo.markError(p.id, e.message);
        }
      }
      await settings.recordGitlabAttempt(_nowMs, success: true, suspended: false);
    } on GitLabException catch (e) {
      await settings.recordGitlabAttempt(
        _nowMs,
        error: '${e.kind.name}|${e.message}',
        suspended: e.kind == GitLabErrorKind.unauthorized ? true : null,
      );
    } finally {
      client.close();
    }
  }

  Future<void> _storeTokenInfo(GitLabTokenInfo? info) =>
      settings.setGitlabTokenInfo(expires: info?.expiresAt?.toString(), canWrite: info?.canWrite);

  // --- Configuration (Settings → GitLab) ------------------------------------

  /// Adds the project at [url]. [token] is required the first time for an
  /// instance (otherwise the stored one is used). Throws [SetupException] or
  /// [FormatException] with a user-facing message.
  /// Returns whether the token could be stored in the OS keychain.
  Future<bool> addProject(String url, {String? token}) async {
    final parsed = GitLabProjectUrl.parse(url);
    final existing = await repo.projects();
    if (existing.isNotEmpty && existing.first.host != parsed.hostKey) {
      throw SetupException(
        'Only one GitLab instance is supported for now (${existing.first.host}). '
        'Remove its projects first to use ${parsed.hostKey}.',
      );
    }
    final t = (token?.trim().isEmpty ?? true) ? await tokens.read(parsed.hostKey) : token!.trim();
    if (t == null) throw SetupException('Enter an access token for ${parsed.hostKey}.', needsToken: true);

    final client = createClient(parsed.instance, t, await certificates.read(parsed.hostKey));
    final GitLabUser user;
    final GitLabTokenInfo? info;
    final GitLabProject project;
    try {
      user = await client.currentUser();
      info = await client.tokenInfo();
      if (info != null && !info.canWrite) {
        throw SetupException(
          'This token does not have the “api” scope (it has: ${info.scopes.join(', ')}). '
          'Create a token with the “api” scope.',
          needsToken: true,
        );
      }
      project = await client.project(parsed.path);
    } on GitLabException catch (e) {
      throw SetupException(
        switch (e.kind) {
          GitLabErrorKind.notFound =>
            'Project ${parsed.path} not found on ${parsed.hostKey}, or not visible with this token.',
          _ => e.message,
        },
        needsToken: e.kind == GitLabErrorKind.unauthorized,
        certificate: e.kind == GitLabErrorKind.certificate,
      );
    } finally {
      client.close();
    }

    if (await repo.find(parsed.hostKey, project.id) != null) {
      throw SetupException('${project.path} is already synchronised.');
    }
    var persistent = true;
    if (token != null && token.trim().isNotEmpty) persistent = await tokens.write(parsed.hostKey, token.trim());
    settings.gitlabUsername = user.username;
    await _storeTokenInfo(info);
    final id = await repo.add(
      host: parsed.hostKey,
      remoteId: project.id,
      path: project.path,
      name: project.name,
      webUrl: project.webUrl,
    );
    if (settings.gitlabDefaultProject == null || !existing.any((p) => p.id == settings.gitlabDefaultProject)) {
      settings.gitlabDefaultProject = id;
    }
    await settings.recordGitlabAttempt(_nowMs, success: true, suspended: false);
    return persistent;
  }

  Future<void> removeProject(int id) async {
    await repo.remove(id);
    final left = await repo.projects();
    if (left.isEmpty) {
      // Back to fully offline. The token and certificate are kept for a
      // later re-activation unless the user removes them.
      await settings.clearGitlabState();
    } else if (settings.gitlabDefaultProject == id) {
      settings.gitlabDefaultProject = left.first.id;
    }
  }

  /// Checks [token] against the configured instance, then stores it and
  /// resumes synchronisation. Returns whether it is stored persistently.
  Future<bool> replaceToken(String token) async {
    final h = host;
    if (h == null) throw const SetupException('Add a project first.');
    final t = token.trim();
    final client = createClient(instanceOf(h), t, await certificates.read(h));
    try {
      final user = await client.currentUser();
      final info = await client.tokenInfo();
      if (info != null && !info.canWrite) {
        throw SetupException('This token does not have the “api” scope (it has: ${info.scopes.join(', ')}).');
      }
      settings.gitlabUsername = user.username;
      await _storeTokenInfo(info);
    } on GitLabException catch (e) {
      throw SetupException(e.message, certificate: e.kind == GitLabErrorKind.certificate);
    } finally {
      client.close();
    }
    final persistent = await tokens.write(h, t);
    await settings.recordGitlabAttempt(_nowMs, suspended: false);
    await _refreshLocalState();
    notifyListeners();
    unawaited(syncNow());
    return persistent;
  }

  Future<void> deleteToken() async {
    final h = host;
    if (h == null) return;
    await tokens.delete(h);
    await settings.setGitlabTokenInfo();
    await _refreshLocalState();
    notifyListeners();
  }

  Future<String?> maskedToken() async {
    final h = host;
    final t = h == null ? null : await tokens.read(h);
    return t == null ? null : maskToken(t);
  }

  bool get tokenPersistent => tokens.persistent;

  /// Certificates of the authority imported for [hostKey] (or the instance).
  Future<List<CertificateInfo>> importedCertificates([String? hostKey]) async {
    final h = hostKey ?? host;
    return h == null ? const [] : certificates.info(h);
  }

  /// Trusts [certs] for [hostKey] (after the user confirmed their details).
  Future<void> importCertificates(String hostKey, List<CertificateInfo> certs) async {
    checkUsableAsTrustAnchors(certs);
    await certificates.save(hostKey, certs);
    await _refreshLocalState();
    notifyListeners();
    unawaited(syncNow());
  }

  Future<void> removeCertificates(String hostKey) async {
    await certificates.delete(hostKey);
    await _refreshLocalState();
    notifyListeners();
  }

  /// Stops timers and waits for a running cycle (before closing the database).
  Future<void> close() async {
    _disposed = true;
    _ticker?.cancel();
    _first?.cancel();
    try {
      await (_queued ?? _current);
    } catch (_) {}
    dispose();
  }

  @override
  void dispose() {
    _disposed = true;
    _ticker?.cancel();
    _first?.cancel();
    unawaited(_projectsSub?.cancel());
    settings.removeListener(_changed);
    super.dispose();
  }
}
