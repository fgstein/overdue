import 'dart:async';

import 'package:flutter/foundation.dart';

import 'database.dart';

/// Typed, persisted application preferences backed by the `settings` table.
///
/// Values are loaded once at startup and cached; writes are asynchronous.
class AppSettings extends ChangeNotifier {
  AppSettings._(this._db, this._values);

  static Future<AppSettings> load(AppDatabase db) async {
    final rows = await db.select(db.settings).get();
    return AppSettings._(db, {for (final r in rows) r.key: r.value});
  }

  final AppDatabase _db;
  final Map<String, String> _values;

  /// Re-reads values (e.g. written by another process such as the overlay).
  Future<void> reload() async {
    final rows = await _db.select(_db.settings).get();
    _values
      ..clear()
      ..addAll({for (final r in rows) r.key: r.value});
    notifyListeners();
  }

  int _int(String k, int def) => int.tryParse(_values[k] ?? '') ?? def;
  bool _bool(String k, bool def) => _values[k] == null ? def : _values[k] == '1';

  Future<void> _set(String k, String v) async {
    if (_values[k] == v) return;
    _values[k] = v;
    notifyListeners();
    await _db.into(_db.settings).insertOnConflictUpdate(SettingsCompanion.insert(key: k, value: v));
  }

  /// Number of days after today shown in the agenda's "Upcoming" section
  /// (0 = today only, 1 = tomorrow, ...).
  int get upcomingDays => _int('agenda.upcomingDays', 1);
  set upcomingDays(int v) => unawaited(_set('agenda.upcomingDays', '$v'));

  /// Default time used for date-only due dates in relative reminders.
  int get defaultReminderMinute => _int('reminders.defaultMinute', 9 * 60);
  set defaultReminderMinute(int v) => unawaited(_set('reminders.defaultMinute', '$v'));

  int get snoozeMinutes => _int('reminders.snoozeMinutes', 10);
  set snoozeMinutes(int v) => unawaited(_set('reminders.snoozeMinutes', '$v'));

  bool get notificationsEnabled => _bool('reminders.enabled', true);
  set notificationsEnabled(bool v) => unawaited(_set('reminders.enabled', v ? '1' : '0'));

  /// 0 = system, 1 = light, 2 = dark.
  int get themeMode => _int('ui.themeMode', 0);
  set themeMode(int v) => unawaited(_set('ui.themeMode', '$v'));

  /// Task list density: 0 = comfortable, 1 = compact (default), 2 = one line.
  int get uiDensity => _int('ui.density', 1);
  set uiDensity(int v) => unawaited(_set('ui.density', '$v'));

  /// Desktop overlay: launched together with the main application (on by
  /// default; closing the overlay hides it only until the next start).
  bool get overlayEnabled => _bool('overlay.enabled', true);
  set overlayEnabled(bool v) => unawaited(_set('overlay.enabled', v ? '1' : '0'));

  bool get overlayAlwaysOnTop => _bool('overlay.alwaysOnTop', true);
  set overlayAlwaysOnTop(bool v) => unawaited(_set('overlay.alwaysOnTop', v ? '1' : '0'));

  /// Overlay content: include upcoming days or only overdue + today.
  bool get overlayShowUpcoming => _bool('overlay.showUpcoming', false);
  set overlayShowUpcoming(bool v) => unawaited(_set('overlay.showUpcoming', v ? '1' : '0'));

  int get overlayOpacityPercent => _int('overlay.opacity', 96);
  set overlayOpacityPercent(int v) => unawaited(_set('overlay.opacity', '$v'));

  /// Daily automatic backup of the database (on by default).
  bool get backupEnabled => _bool('backup.enabled', true);
  set backupEnabled(bool v) => unawaited(_set('backup.enabled', v ? '1' : '0'));

  /// Backup folder chosen by the user (null = platform default).
  String? get backupFolder => _values['backup.folder'];
  set backupFolder(String? v) => unawaited(_set('backup.folder', v ?? ''));

  /// Number of daily backups kept.
  int get backupKeep => _int('backup.keep', 30);
  set backupKeep(int v) => unawaited(_set('backup.keep', '$v'));

  /// Civil date (YYYY-MM-DD) of the last automatic backup.
  String? get lastBackupDay => _values['backup.lastDay'];
  set lastBackupDay(String? v) => unawaited(_set('backup.lastDay', v ?? ''));

  /// Desktop: system-wide Ctrl+Alt+N opens the new-task dialog.
  bool get globalHotkeyEnabled => _bool('hotkey.enabled', true);
  set globalHotkeyEnabled(bool v) => unawaited(_set('hotkey.enabled', v ? '1' : '0'));

  // --- GitLab synchronisation (docs/specs/gitlab-sync.md). The access token
  // is never stored here: see TokenStore.

  String? _str(String k) => switch (_values[k]) {
    null || '' => null,
    final v => v,
  };

  /// Username of the token's owner, refreshed at each synchronisation.
  String? get gitlabUsername => _str('gitlab.username');
  set gitlabUsername(String? v) => unawaited(_set('gitlab.username', v ?? ''));

  /// Identifier written in action notes ("Action @userid : ..."); null = [gitlabUsername].
  String? get gitlabNoteUserSetting => _str('gitlab.noteUser');
  set gitlabNoteUserSetting(String? v) =>
      unawaited(_set('gitlab.noteUser', v?.trim().replaceFirst(RegExp('^@'), '') ?? ''));
  String? get gitlabNoteUser => gitlabNoteUserSetting ?? gitlabUsername;

  /// Project (gitlab_projects.id) for topics created in Overdue.
  int? get gitlabDefaultProject => int.tryParse(_values['gitlab.defaultProject'] ?? '');
  set gitlabDefaultProject(int? v) => unawaited(_set('gitlab.defaultProject', v == null ? '' : '$v'));

  /// Minutes between two automatic synchronisations.
  int get gitlabSyncMinutes => _int('gitlab.syncMinutes', 5);
  set gitlabSyncMinutes(int v) => unawaited(_set('gitlab.syncMinutes', '$v'));

  /// Token metadata (not the token): expiry (YYYY-MM-DD, '' = never or
  /// unknown) and whether it has the `api` scope ('' = unknown).
  String? get gitlabTokenExpires => _str('gitlab.tokenExpires');
  bool? get gitlabTokenCanWrite => switch (_values['gitlab.tokenCanWrite']) {
    '1' => true,
    '0' => false,
    _ => null,
  };
  Future<void> setGitlabTokenInfo({String? expires, bool? canWrite}) async {
    await _set('gitlab.tokenExpires', expires ?? '');
    await _set('gitlab.tokenCanWrite', canWrite == null ? '' : (canWrite ? '1' : '0'));
  }

  /// Outcome of the last synchronisation, shared by the main window and the
  /// overlay (whichever ran it): last success (UTC millis), last attempt, and
  /// the error of the last attempt as "kind|message" ('' = none).
  int? get gitlabLastSyncAt => int.tryParse(_values['gitlab.lastSyncAt'] ?? '');
  int? get gitlabLastAttemptAt => int.tryParse(_values['gitlab.lastAttemptAt'] ?? '');
  String? get gitlabError => _str('gitlab.error');

  /// Set after a 401: automatic synchronisation stops until the token is
  /// replaced or the user asks to synchronise.
  bool get gitlabSuspended => _bool('gitlab.suspended', false);

  Future<void> recordGitlabAttempt(int at, {String? error, bool success = false, bool? suspended}) async {
    await _set('gitlab.lastAttemptAt', '$at');
    if (success) await _set('gitlab.lastSyncAt', '$at');
    await _set('gitlab.error', error ?? '');
    if (suspended != null) await _set('gitlab.suspended', suspended ? '1' : '0');
  }

  Future<void> clearGitlabState() async {
    for (final k in [
      'gitlab.lastSyncAt',
      'gitlab.lastAttemptAt',
      'gitlab.error',
      'gitlab.suspended',
      'gitlab.username',
      'gitlab.defaultProject',
      'gitlab.tokenExpires',
      'gitlab.tokenCanWrite',
    ]) {
      await _set(k, '');
    }
  }

  /// One-time upgrade: the overlay became "on by default" (it used to be
  /// switched off when closed), so turn it back on once for existing users.
  Future<void> upgradeOverlayDefault() async {
    if (_values['overlay.defaultOn'] != null) return;
    await _set('overlay.enabled', '1');
    await _set('overlay.defaultOn', '1');
  }

  String? raw(String key) => _values[key];
  Future<void> setRaw(String key, String value) => _set(key, value);
}
