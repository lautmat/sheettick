import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/db/database.dart';
import '../../core/providers.dart';
import '../../core/sync/sync_controller.dart';
import '../../core/sync/sync_log.dart';
import 'crash_log_screen.dart';

/// Recent foreground and background sync outcomes on this device, refreshed whenever foreground sync state changes.
final syncLogProvider = FutureProvider.autoDispose<List<SyncLogEntry>>((ref) {
  ref.watch(syncControllerProvider);
  return loadSyncLog(ref.watch(appDatabaseProvider));
});

String _outcomeLabel(String outcome) => switch (outcome) {
  'synced' => 'Synced',
  'offline' => 'Offline',
  'needsSignIn' || 'signedOut' => 'Sign-in required',
  'notSetUp' => 'Not set up yet',
  'blocked' => 'Blocked (spreadsheet needs attention)',
  'retry' => 'Failed (will retry)',
  'error' => 'Failed',
  _ => outcome,
};

/// Shows recent foreground and background sync runs on this device and any errors recorded.
class SyncLogScreen extends ConsumerWidget {
  const SyncLogScreen({super.key});

  String _formatTime(BuildContext context, DateTime utc) {
    final local = utc.toLocal();
    final l10n = MaterialLocalizations.of(context);
    final date = l10n.formatShortDate(local);
    final time = l10n.formatTimeOfDay(
      TimeOfDay.fromDateTime(local),
      alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
    );
    return '$date, $time';
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final entries = ref.watch(syncLogProvider);
    final syncing = ref.watch(syncControllerProvider).isSyncing;
    final hasItems = (entries.value ?? const []).isNotEmpty;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Last sync'),
        actions: [
          IconButton(
            key: const Key('syncNowFromLog'),
            tooltip: 'Sync now',
            icon: syncing
                ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.sync),
            onPressed: syncing ? null : () => ref.read(syncControllerProvider.notifier).sync(),
          ),
          IconButton(
            key: const Key('openCrashLog'),
            tooltip: 'Crash log',
            icon: const Icon(Icons.bug_report_outlined),
            onPressed: () {
              Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => const CrashLogScreen()),
              );
            },
          ),
          if (hasItems)
            IconButton(
              key: const Key('clearSyncLog'),
              tooltip: 'Clear log',
              icon: const Icon(Icons.delete_outline),
              onPressed: () async {
                await ref.read(appDatabaseProvider).deleteDeviceState([DeviceStateKeys.syncLog]);
                ref.invalidate(syncLogProvider);
              },
            ),
        ],
      ),
      body: entries.when(
        data: (items) {
          if (items.isEmpty) {
            return const Center(
              child: Padding(
                padding: EdgeInsets.all(32),
                child: Text('No sync runs recorded on this device yet.', key: Key('syncLogEmpty')),
              ),
            );
          }
          final scheme = Theme.of(context).colorScheme;
          return ListView.separated(
            itemCount: items.length,
            separatorBuilder: (_, _) => const Divider(height: 1),
            itemBuilder: (_, index) {
              final e = items[index];
              final (icon, color) = switch (e.outcome) {
                'synced' => (Icons.check_circle_outline, scheme.primary),
                'offline' || 'notSetUp' => (Icons.cloud_off_outlined, scheme.onSurfaceVariant),
                _ => (Icons.error_outline, scheme.error),
              };
              return ListTile(
                key: Key('syncLogEntry-$index'),
                leading: Icon(icon, color: color),
                title: Text('${e.source.label} · ${_outcomeLabel(e.outcome)}'),
                subtitle: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(_formatTime(context, e.at)),
                    if (e.error != null)
                      Text(e.error!, style: TextStyle(color: scheme.error)),
                  ],
                ),
              );
            },
          );
        },
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(child: Text('Could not read sync log: $e')),
      ),
    );
  }
}
