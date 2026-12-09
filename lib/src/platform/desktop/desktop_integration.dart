import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:window_manager/window_manager.dart';

import '../../core/local_date.dart';
import '../../data/settings_repository.dart';
import '../../services/notifications/notification_gateway.dart';
import '../platform_integration.dart';
import 'autostart.dart';
import 'global_hotkey.dart';
import 'instance_ipc.dart';
import 'native_window.dart';
import 'tray.dart';

/// Windows and Linux desktop integration (main window process).
class DesktopIntegration extends PlatformIntegration {
  DesktopIntegration({required this.dataDir, required this.osSchedulesNotifications});

  final Directory dataDir;

  /// Windows toasts can be scheduled with the OS; Linux needs in-process delivery.
  final bool osSchedulesNotifications;

  /// The main-role channel; acquired in `main.dart` before the UI starts.
  InstanceChannel? mainChannel;
  int? launchTaskId;
  bool launchQuickAdd = false;
  LocalDate? launchQuickAddDue;

  final _open = StreamController<int>.broadcast();
  final _add = StreamController<LocalDate?>.broadcast();
  StreamSubscription<IpcCommand>? _sub;

  @override
  bool get isDesktop => true;
  @override
  bool get supportsOverlay => true;
  @override
  bool get supportsHomeWidget => false;

  @override
  NotificationGateway createNotificationGateway() => pluginGateway(osScheduled: osSchedulesNotifications);

  InstanceChannel? _notifier;

  @override
  bool get supportsGitLabSync => true;

  /// The main window and the overlay may both try; one cycle at a time.
  @override
  Future<bool> runSyncExclusive(Future<void> Function() body) => InstanceChannel.runExclusive(dataDir, 'sync', body);

  late final GlobalHotkey _hotkey = GlobalHotkey(onGlobalHotkey);

  /// What Ctrl+Alt+N does in this process (main window: show quick add).
  void onGlobalHotkey() {
    unawaited(bringToFront());
    _add.add(null);
  }

  @override
  bool get supportsGlobalHotkey => Platform.isWindows;

  @override
  Future<void> setGlobalHotkeyEnabled(bool enabled) async {
    if (supportsGlobalHotkey) await _hotkey.setEnabled(enabled);
  }

  @override
  Future<bool> tryAcquireReminderHost() async {
    if (_notifier != null) return true;
    final ch = InstanceChannel(dataDir, 'notifier');
    if (await ch.tryAcquire()) {
      _notifier = ch;
      return true;
    }
    return false;
  }

  @override
  Future<void> start() async {
    final ch = mainChannel;
    if (ch == null) return;
    _sub = ch.commands.listen((cmd) async {
      switch (cmd.name) {
        case IpcCommand.openTask:
          await bringToFront();
          final id = cmd.args['taskId'];
          if (id is int) _open.add(id);
        case IpcCommand.quickAdd:
          await bringToFront();
          final due = cmd.args['due'];
          _add.add(due is int ? LocalDate.fromEpochDay(due) : null);
        case IpcCommand.show:
          await bringToFront();
        case IpcCommand.toPrimaryScreen:
          await NativeWindowHelpers.moveToPrimaryScreen();
      }
    });
    await ch.listen();
    if (launchQuickAdd) _add.add(launchQuickAddDue);
  }

  @override
  Stream<int> get openTaskRequests => _open.stream;
  @override
  Stream<LocalDate?> get quickAddRequests => _add.stream;

  @override
  Future<int?> initialTaskToOpen() async => launchTaskId;

  @override
  Future<void> setOverlayVisible(bool visible) async {
    final running = await InstanceChannel.isRunning(dataDir, 'overlay');
    if (visible && !running) {
      await Process.start(Platform.resolvedExecutable, const ['--overlay'], mode: ProcessStartMode.detached);
    } else if (visible) {
      // Already running (maybe behind other windows): bring it to the front.
      await InstanceChannel.send(dataDir, 'overlay', const IpcCommand(IpcCommand.show));
    } else if (!visible && running) {
      await InstanceChannel.send(dataDir, 'overlay', const IpcCommand(IpcCommand.close));
    }
  }

  @override
  Future<Directory> defaultBackupFolder(Directory dataDir) async {
    try {
      // Visible to the user and independent of the app's own data folder.
      return Directory(p.join((await getApplicationDocumentsDirectory()).path, 'Overdue backups'));
    } catch (_) {
      return super.defaultBackupFolder(dataDir);
    }
  }

  @override
  Future<void> restartApp() async {
    // The overlay keeps the database open; it must close for the swap.
    if (await InstanceChannel.isRunning(dataDir, 'overlay')) {
      await InstanceChannel.send(dataDir, 'overlay', const IpcCommand(IpcCommand.close));
    }
    await mainChannel?.dispose(); // Release the single-instance lock first.
    await Process.start(Platform.resolvedExecutable, const ['--restarted'], mode: ProcessStartMode.detached);
    exit(0);
  }

  @override
  Future<bool?> overlayAutostartEnabled() => DesktopAutostart.isOverlayAutostartEnabled();

  @override
  Future<void> setOverlayAutostart(bool enabled) => DesktopAutostart.setOverlayAutostart(enabled);

  @override
  Future<void> bringToFront() async {
    try {
      if (await windowManager.isMinimized()) await windowManager.restore();
      await windowManager.show();
      await windowManager.focus();
    } catch (_) {}
  }

  /// IPC role of this process, and of the other Overdue window.
  String get role => 'main';
  String get otherRole => 'overlay';

  TrayMenu? _tray;

  @override
  Future<void> startTray(AppSettings settings) async {
    if (!Platform.isWindows) return;
    _tray = TrayMenu(
      dataDir: dataDir,
      settings: settings,
      onAction: (action) => unawaited(switch (action) {
        TrayAction.openMain => showMainWindow(),
        TrayAction.showOverlay => showOverlayWindow(),
        TrayAction.overlayOnTop => Future(() => settings.overlayAlwaysOnTop = !settings.overlayAlwaysOnTop),
        TrayAction.moveToPrimary => moveWindowsToPrimaryScreen(),
      }),
    );
    await _tray!.start();
  }

  /// Tray "Open Overdue" in this process.
  Future<void> showMainWindow() => bringToFront();

  /// Tray "Show the overlay" in this process.
  Future<void> showOverlayWindow() => setOverlayVisible(true);

  @override
  Future<void> moveWindowsToPrimaryScreen() async {
    await NativeWindowHelpers.moveToPrimaryScreen();
    if (await InstanceChannel.isRunning(dataDir, otherRole)) {
      await InstanceChannel.send(dataDir, otherRole, const IpcCommand(IpcCommand.toPrimaryScreen));
    }
  }

  @override
  Future<void> dispose() async {
    _tray?.dispose();
    await _sub?.cancel();
    await mainChannel?.dispose();
    await _notifier?.dispose();
  }
}
