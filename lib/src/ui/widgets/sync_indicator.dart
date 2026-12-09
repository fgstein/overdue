import 'package:flutter/material.dart';

import '../../app/app_services.dart';
import '../../core/local_date.dart';
import '../../sync/sync_service.dart';
import '../formatting.dart';
import '../settings/gitlab_settings_page.dart';

/// App bar button showing the GitLab synchronisation state at all times
/// (hidden while synchronisation is disabled). Click: details panel.
class SyncIndicator extends StatelessWidget {
  const SyncIndicator({super.key});

  @override
  Widget build(BuildContext context) {
    final s = AppScope.of(context);
    final sync = s.sync;
    if (sync == null) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: sync,
      builder: (context, _) {
        final st = sync.status;
        if (st.phase == SyncPhase.disabled) return const SizedBox.shrink();
        final scheme = Theme.of(context).colorScheme;
        final (icon, color) = syncIcon(st.phase, scheme);
        Widget glyph = Icon(icon, color: color);
        if (st.phase == SyncPhase.pending && st.pending > 0) {
          glyph = Badge(label: Text('${st.pending}'), child: glyph);
        } else if (st.warnings.isNotEmpty) {
          glyph = Badge(backgroundColor: Colors.amber.shade700, smallSize: 8, child: glyph);
        }
        return IconButton(
          key: const ValueKey('sync-indicator'),
          tooltip: syncSummary(st, s.today.value),
          icon: glyph,
          onPressed: () => SyncPanel.show(context),
        );
      },
    );
  }
}

(IconData, Color?) syncIcon(SyncPhase phase, ColorScheme scheme) => switch (phase) {
  SyncPhase.disabled => (Icons.cloud_outlined, null),
  SyncPhase.synced => (Icons.cloud_done_outlined, null),
  SyncPhase.syncing => (Icons.cloud_sync_outlined, scheme.primary),
  SyncPhase.pending => (Icons.cloud_upload_outlined, scheme.primary),
  SyncPhase.offline => (Icons.cloud_off_outlined, scheme.onSurfaceVariant),
  SyncPhase.error => (Icons.sync_problem, scheme.error),
};

/// One line, e.g. "Synchronised with GitLab — Today 14:32".
String syncSummary(SyncStatus st, LocalDate today) {
  final last = st.lastSyncAt == null ? null : Fmt.timestamp(st.lastSyncAt!, today);
  return switch (st.phase) {
    SyncPhase.disabled => 'GitLab synchronisation is off',
    SyncPhase.synced => 'Synchronised with GitLab — $last',
    SyncPhase.syncing => 'Synchronising with GitLab…',
    SyncPhase.pending => '${Fmt.plural(st.pending, 'change')} waiting to be sent',
    SyncPhase.offline => 'GitLab unreachable${last == null ? '' : ' — last synchronised $last'}',
    SyncPhase.error => 'GitLab synchronisation error',
  };
}

/// Details: state of each project, errors, warnings, "Synchronise now".
class SyncPanel extends StatelessWidget {
  const SyncPanel({super.key});

  static Future<void> show(BuildContext context) =>
      showDialog<void>(context: context, builder: (_) => const SyncPanel());

  @override
  Widget build(BuildContext context) {
    final s = AppScope.of(context);
    final sync = s.sync!;
    return ListenableBuilder(
      listenable: sync,
      builder: (context, _) {
        final st = sync.status;
        final scheme = Theme.of(context).colorScheme;
        final today = s.today.value;
        return AlertDialog(
          title: Row(
            children: [
              Icon(syncIcon(st.phase, scheme).$1, color: syncIcon(st.phase, scheme).$2),
              const SizedBox(width: 12),
              const Expanded(child: Text('GitLab synchronisation')),
            ],
          ),
          content: SizedBox(
            width: 460,
            child: ListView(
              shrinkWrap: true,
              children: [
                Text(syncSummary(st, today), style: Theme.of(context).textTheme.titleSmall),
                if (st.message != null) ...[
                  const SizedBox(height: 8),
                  SelectableText(
                    st.message!,
                    style: TextStyle(color: st.phase == SyncPhase.offline ? scheme.onSurfaceVariant : scheme.error),
                  ),
                ],
                for (final w in st.warnings)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(Icons.warning_amber_rounded, size: 18, color: Colors.amber.shade800),
                        const SizedBox(width: 8),
                        Expanded(child: Text(w)),
                      ],
                    ),
                  ),
                const SizedBox(height: 12),
                for (final p in sync.projects)
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(
                      p.lastError == null ? Icons.check_circle_outline : Icons.error_outline,
                      color: p.lastError == null ? null : scheme.error,
                    ),
                    title: Text(p.path),
                    subtitle: Text(
                      p.lastError ??
                          (p.lastSyncAt == null
                              ? 'Not synchronised yet'
                              : 'Synchronised ${Fmt.timestamp(DateTime.fromMillisecondsSinceEpoch(p.lastSyncAt!), today)}'),
                    ),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () {
                Navigator.pop(context);
                GitLabSettingsPage.open(context);
              },
              child: const Text('Settings'),
            ),
            FilledButton.icon(
              onPressed: sync.running ? null : () => sync.syncNow(),
              icon: const Icon(Icons.sync),
              label: const Text('Synchronise now'),
            ),
          ],
        );
      },
    );
  }
}
