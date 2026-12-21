import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sheettick/core/db/database.dart';
import 'package:sheettick/core/providers.dart';
import 'package:sheettick/core/sheets/bootstrap.dart';
import 'package:sheettick/core/sync/local_store.dart';
import 'package:sheettick/core/sync/record.dart';
import 'package:sheettick/core/sync/sync_controller.dart';
import 'package:sheettick/core/sync/sync_errors.dart';
import 'package:sheettick/core/sync/sync_log.dart';

import '../../support/fake_sheets_backend.dart';

/// Delegates to [DriftLocalStore] while throwing `SQLITE_BUSY` on `setState` for [failCount] calls to reproduce a
/// cross-engine lock collision while writing `last_drive_modified_time`.
class _BusySetStateStore implements LocalStore {
  _BusySetStateStore(this._inner, {required this.failCount});

  final LocalStore _inner;
  int failCount;
  int setStateAttempts = 0;

  @override
  Future<void> setState(String key, String value) {
    if (key == DeviceStateKeys.lastDriveModifiedTime) {
      setStateAttempts++;
      if (failCount > 0) {
        failCount--;
        throw SqliteException(extendedResultCode: 5, message: 'database is locked');
      }
    }
    return _inner.setState(key, value);
  }

  @override
  Future<T> transaction<T>(Future<T> Function() body) => _inner.transaction(body);

  @override
  Future<LocalRow?> getRow(String tab, String id) => _inner.getRow(tab, id);

  @override
  Future<Map<String, LocalRow>> rowsById(String tab) => _inner.rowsById(tab);

  @override
  Future<int> dirtyCount(Iterable<String> tabs) => _inner.dirtyCount(tabs);

  @override
  Future<void> putRow(String tab, LocalRow row) => _inner.putRow(tab, row);

  @override
  Future<void> setSheetRow(String tab, String id, int? sheetRow) => _inner.setSheetRow(tab, id, sheetRow);

  @override
  Future<void> clearSheetRows(String tab) => _inner.clearSheetRows(tab);

  @override
  Future<void> markPushed(
    String tab,
    String id, {
    required int pushedVersion,
    required int sheetRow,
    required String hash,
    required Fields fields,
  }) => _inner.markPushed(
    tab,
    id,
    pushedVersion: pushedVersion,
    sheetRow: sheetRow,
    hash: hash,
    fields: fields,
  );

  @override
  Future<Fields> normalize(String tab, Fields fields) => _inner.normalize(tab, fields);

  @override
  Future<String?> getState(String key) => _inner.getState(key);
}

void main() {
  group('isDatabaseBusyError', () {
    test('matches SQLITE_BUSY and extended busy codes only', () {
      expect(isDatabaseBusyError(SqliteException(extendedResultCode: 5, message: 'database is locked')), isTrue);
      expect(isDatabaseBusyError(SqliteException(extendedResultCode: 261, message: 'SQLITE_BUSY_RECOVERY')), isTrue);
      expect(isDatabaseBusyError(SqliteException(extendedResultCode: 517, message: 'SQLITE_BUSY_SNAPSHOT')), isTrue);
      expect(isDatabaseBusyError(SqliteException(extendedResultCode: 19, message: 'UNIQUE constraint failed')), isFalse);
      expect(isDatabaseBusyError(StateError('database is locked')), isFalse);
    });
  });

  group('SyncController busy handling', () {
    late AppDatabase db;
    late FakeSheetsBackend backend;

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      backend = FakeSheetsBackend();
      await SheetBootstrap(backend: backend, db: db, deviceId: 'and-0001', appVersion: '0.1.0').run();
    });

    tearDown(() => db.close());

    ProviderContainer makeContainer(_BusySetStateStore store) => ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        localStoreProvider.overrideWithValue(store),
        sheetsBackendProvider.overrideWithValue(backend),
        attachmentDriveProvider.overrideWithValue(null),
        deviceIdProvider.overrideWith((_) async => 'and-0001'),
        deviceZoneProvider.overrideWith((_) async => 'UTC'),
      ],
    );

    test('retries once on transient SQLITE_BUSY and finishes idle', () async {
      final store = _BusySetStateStore(DriftLocalStore(db), failCount: 1);
      final container = makeContainer(store);
      addTearDown(container.dispose);

      await container.read(syncControllerProvider.notifier).sync();

      expect(store.setStateAttempts, 2);
      expect(container.read(syncControllerProvider).phase, SyncPhase.idle);
      final log = await loadSyncLog(db);
      expect(log.first.outcome, 'synced');
    });

    test('shows a friendly message instead of raw SQL when SQLITE_BUSY persists', () async {
      final store = _BusySetStateStore(DriftLocalStore(db), failCount: 5);
      final container = makeContainer(store);
      addTearDown(container.dispose);

      await container.read(syncControllerProvider.notifier).sync();

      expect(store.setStateAttempts, 2);
      final status = container.read(syncControllerProvider);
      expect(status.phase, SyncPhase.error);
      expect(status.message, 'The local database is busy with another sync. It will try again shortly.');
      expect(status.message, isNot(contains('INSERT INTO')));
      expect(status.message, isNot(contains('SqliteException')));

      final log = await loadSyncLog(db);
      expect(log.first.outcome, 'error');
      expect(log.first.error, status.message);
    });
  });
}
