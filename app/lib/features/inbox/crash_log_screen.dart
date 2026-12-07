import 'dart:async' show unawaited;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/db/database.dart';
import '../../core/providers.dart';
import '../../core/telemetry/crash_reporter.dart';

/// Recent sanitized release crash entries on this device.
final crashLogProvider = FutureProvider.autoDispose<List<CrashLogEntry>>((ref) {
  return loadCrashLog(ref.watch(appDatabaseProvider));
});

/// Displays scrubbed release crash entries recorded on this device and lets the user copy or clear them.
class CrashLogScreen extends ConsumerWidget {
  const CrashLogScreen({super.key});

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
    final entries = ref.watch(crashLogProvider);
    final items = entries.value ?? const [];
    final hasItems = items.isNotEmpty;
    final scheme = Theme.of(context).colorScheme;
    final dsnConfigured = kSentryDsn.trim().isNotEmpty;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Crash log'),
        actions: [
          if (hasItems)
            IconButton(
              key: const Key('copyCrashLog'),
              tooltip: 'Copy sanitized log',
              icon: const Icon(Icons.copy_outlined),
              onPressed: () {
                unawaited(Clipboard.setData(ClipboardData(text: formatCrashLogForClipboard(items))));
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Sanitized crash log copied')),
                );
              },
            ),
          if (hasItems)
            IconButton(
              key: const Key('clearCrashLog'),
              tooltip: 'Clear crash log',
              icon: const Icon(Icons.delete_outline),
              onPressed: () async {
                await ref.read(appDatabaseProvider).deleteDeviceState([DeviceStateKeys.crashLog]);
                ref.invalidate(crashLogProvider);
              },
            ),
        ],
      ),
      body: entries.when(
        data: (list) {
          return ListView.separated(
            itemCount: list.isEmpty ? 2 : list.length + 1,
            separatorBuilder: (_, _) => const Divider(height: 1),
            itemBuilder: (_, index) {
              if (index == 0) {
                return ListTile(
                  key: const Key('crashReportingStatus'),
                  leading: Icon(
                    dsnConfigured ? Icons.verified_user_outlined : Icons.shield_outlined,
                    color: scheme.primary,
                  ),
                  title: Text(
                    dsnConfigured
                        ? 'Release crash upload active'
                        : 'On-device crash log only',
                  ),
                  subtitle: const Text(
                    'Release crashes are scrubbed of task titles, notes, URLs, emails, and home paths.',
                  ),
                );
              }
              if (list.isEmpty) {
                return const Padding(
                  padding: EdgeInsets.all(32),
                  child: Center(
                    child: Text('No crashes recorded on this device.', key: Key('crashLogEmpty')),
                  ),
                );
              }
              final e = list[index - 1];
              return ListTile(
                key: Key('crashLogEntry-${index - 1}'),
                leading: Icon(Icons.bug_report_outlined, color: scheme.error),
                title: Text('${e.type} · ${e.kind}'),
                subtitle: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(_formatTime(context, e.at)),
                    Text(e.message, style: TextStyle(color: scheme.error)),
                    if (e.stack != null)
                      Text(
                        e.stack!,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                  ],
                ),
              );
            },
          );
        },
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(child: Text('Could not read crash log: $e')),
      ),
    );
  }
}
