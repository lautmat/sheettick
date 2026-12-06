import 'dart:convert';

import '../db/database.dart';
import '../time.dart';

/// Maximum number of sync log entries kept per device in `device_state`.
const kMaxSyncLogEntries = 30;

enum SyncSource {
  foreground('foreground', 'App'),
  background('background', 'Background');

  const SyncSource(this.value, this.label);

  final String value;
  final String label;

  static SyncSource of(String? raw) => values.firstWhere((s) => s.value == raw, orElse: () => foreground);
}

/// One recorded sync cycle (foreground or background), kept in `device_state` and never synced.
class SyncLogEntry {
  const SyncLogEntry({
    required this.at,
    required this.source,
    required this.outcome,
    this.error,
  });

  final DateTime at;
  final SyncSource source;
  final String outcome;
  final String? error;

  Map<String, Object?> toJson() => {
    'at': formatUtc(at),
    'source': source.value,
    'outcome': outcome,
    if (error != null && error!.isNotEmpty) 'error': error,
  };

  static SyncLogEntry? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final at = DateTime.tryParse('${raw['at'] ?? ''}')?.toUtc();
    if (at == null) return null;
    final outcome = '${raw['outcome'] ?? ''}'.trim();
    if (outcome.isEmpty) return null;
    final errRaw = raw['error'];
    final error = errRaw is String && errRaw.trim().isNotEmpty ? errRaw.trim() : null;
    return SyncLogEntry(
      at: at,
      source: SyncSource.of(raw['source'] as String?),
      outcome: outcome,
      error: error,
    );
  }
}

List<SyncLogEntry> parseSyncLog(String? raw) {
  if (raw == null || raw.trim().isEmpty) return const [];
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! List) return const [];
    return [for (final item in decoded) ?SyncLogEntry.fromJson(item)];
  } catch (_) {
    return const [];
  }
}

String encodeSyncLog(List<SyncLogEntry> entries) => jsonEncode([for (final e in entries) e.toJson()]);

Future<List<SyncLogEntry>> loadSyncLog(AppDatabase db) async =>
    parseSyncLog(await db.getDeviceState(DeviceStateKeys.syncLog));

/// Prepends [entry] to the device's sync log, trimming to [limit] entries. Swallows storage errors so sync never fails
/// just because logging failed.
Future<void> recordSyncLog(AppDatabase db, SyncLogEntry entry, {int limit = kMaxSyncLogEntries}) async {
  try {
    final current = await loadSyncLog(db);
    final sanitizedError = entry.error == null
        ? null
        : (entry.error!.length > 250 ? '${entry.error!.substring(0, 247)}...' : entry.error);
    final normalized = SyncLogEntry(
      at: entry.at.toUtc(),
      source: entry.source,
      outcome: entry.outcome,
      error: sanitizedError,
    );
    final next = [normalized, ...current].take(limit).toList();
    await db.setDeviceState(DeviceStateKeys.syncLog, encodeSyncLog(next));
  } catch (_) {
    // Recording diagnostics must not break a sync cycle.
  }
}
