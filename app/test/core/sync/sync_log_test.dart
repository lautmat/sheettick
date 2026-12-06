import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sheettick/core/db/database.dart';
import 'package:sheettick/core/sync/sync_log.dart';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  test('parseSyncLog tolerates empty, invalid, and mixed JSON entries', () {
    expect(parseSyncLog(null), isEmpty);
    expect(parseSyncLog('not json'), isEmpty);
    expect(parseSyncLog('{}'), isEmpty);
    final entries = parseSyncLog(
      '[{"at":"2026-12-04T10:00:00Z","source":"background","outcome":"retry","error":"Timeout"},'
      '{"at":"bad"},{"outcome":"synced"}]',
    );
    expect(entries, hasLength(1));
    expect(entries.single.source, SyncSource.background);
    expect(entries.single.outcome, 'retry');
    expect(entries.single.error, 'Timeout');
  });

  group('database ring buffer', () {
    late AppDatabase db;

    setUp(() => db = AppDatabase(NativeDatabase.memory()));
    tearDown(() => db.close());

    test('recordSyncLog prepends newest first, caps length, and truncates long errors', () async {
      await recordSyncLog(
        db,
        SyncLogEntry(
          at: DateTime.utc(2026, 12, 4, 8),
          source: SyncSource.background,
          outcome: 'retry',
          error: 'x' * 300,
        ),
        limit: 3,
      );
      for (var i = 1; i <= 3; i++) {
        await recordSyncLog(
          db,
          SyncLogEntry(at: DateTime.utc(2026, 12, 4, 8 + i), source: SyncSource.foreground, outcome: 'synced'),
          limit: 3,
        );
      }
      final log = await loadSyncLog(db);
      expect(log, hasLength(3));
      expect(log.first.at, DateTime.utc(2026, 12, 4, 11));
      expect(log.last.at, DateTime.utc(2026, 12, 4, 9));

      // Verify truncation when a long error stays within the cap.
      await recordSyncLog(
        db,
        SyncLogEntry(
          at: DateTime.utc(2026, 12, 4, 12),
          source: SyncSource.foreground,
          outcome: 'error',
          error: 'e' * 300,
        ),
        limit: 3,
      );
      final latest = (await loadSyncLog(db)).first;
      expect(latest.error!.length, 250);
      expect(latest.error, endsWith('...'));
    });
  });
}
