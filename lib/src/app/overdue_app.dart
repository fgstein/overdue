import 'dart:async';

import 'package:flutter/material.dart';

import '../core/local_date.dart';
import '../ui/editor/task_editor_page.dart';
import '../ui/home_shell.dart';
import '../ui/theme.dart';
import 'app_services.dart';

/// Root widget of the main window / phone app.
class OverdueApp extends StatefulWidget {
  const OverdueApp({super.key, required this.services, required this.dataPath});
  final AppServices services;
  final String dataPath;

  @override
  State<OverdueApp> createState() => _OverdueAppState();
}

class _OverdueAppState extends State<OverdueApp> with WidgetsBindingObserver {
  StreamSubscription<int>? _openSub;
  final _messenger = GlobalKey<ScaffoldMessengerState>();
  StreamSubscription<LocalDate?>? _addSub;

  AppServices get s => widget.services;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _openSub = s.openTaskRequests.listen(_openTask);
    final message = s.startupMessage;
    if (message != null) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _messenger.currentState?.showSnackBar(
          SnackBar(content: Text(message), duration: const Duration(seconds: 8)),
        ),
      );
    }
    _addSub = s.platform.quickAddRequests.listen((due) => HomeShell.globalKey.currentState?.quickAdd(due: due));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _openSub?.cancel();
    _addSub?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // Timezone, date or alarms may have changed while in background.
      s.refreshDay();
      s.sync?.resumed();
      s.reminders.scheduleReconcile();
    }
  }

  void _openTask(int id) {
    final shell = HomeShell.globalKey.currentState;
    if (shell == null) {
      // The shell is not built yet (cold start): retry after the first frame.
      WidgetsBinding.instance.addPostFrameCallback((_) => _openTask(id));
      return;
    }
    shell.openTask(TaskEditorPage(taskId: id));
  }

  @override
  Widget build(BuildContext context) {
    return AppScope(
      services: s,
      child: ListenableBuilder(
        listenable: s.settings,
        builder: (context, _) => MaterialApp(
          title: 'Overdue',
          scaffoldMessengerKey: _messenger,
          debugShowCheckedModeBanner: false,
          theme: AppTheme.light(density: UiDensity.fromCode(s.settings.uiDensity)),
          darkTheme: AppTheme.dark(density: UiDensity.fromCode(s.settings.uiDensity)),
          themeMode: switch (s.settings.themeMode) {
            1 => ThemeMode.light,
            2 => ThemeMode.dark,
            _ => ThemeMode.system,
          },
          home: HomeShell(key: HomeShell.globalKey, dataPath: widget.dataPath),
        ),
      ),
    );
  }
}
