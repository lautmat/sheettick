import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sheettick/app.dart';
import 'package:sheettick/core/auth/auth_controller.dart';
import 'package:sheettick/core/db/database.dart';
import 'package:sheettick/core/providers.dart';
import 'package:sheettick/core/sync/local_store.dart';
import 'package:sheettick/core/sync/local_writer.dart';
import 'package:sheettick/core/sync/sync_log.dart';

import '../support/fake_auth_service.dart';
import '../support/fake_sheets_backend.dart';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late AppDatabase db;
  late DriftLocalStore store;
  LocalWriter writer() => LocalWriter(store, deviceId: 'win-test');

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    store = DriftLocalStore(db);
  });

  tearDown(() => db.close());

  Widget app({FakeSheetsBackend? backend}) {
    return ProviderScope(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        deviceIdProvider.overrideWith((ref) => 'win-test'),
        authServiceProvider.overrideWithValue(FakeAuthService(restored: FakeAuthService.session())),
        backendFactoryProvider.overrideWithValue((_) => backend ?? FakeSheetsBackend()),
      ],
      child: const SheetTickApp(),
    );
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> unmount(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 1));
  }

  testWidgets('account menu opens Last sync screen showing foreground/background outcomes and errors', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await writer().insert('lists', {'name': 'Inbox', 'is_inbox': true});
      await recordSyncLog(
        db,
        SyncLogEntry(
          at: DateTime.utc(2026, 12, 4, 9, 15),
          source: SyncSource.background,
          outcome: 'retry',
          error: 'SocketTimeoutException',
        ),
      );
    });

    await tester.pumpWidget(app());
    await settle(tester);

    await tester.tap(find.byKey(const Key('accountMenu')));
    await settle(tester);
    await tester.tap(find.byKey(const Key('lastSyncLog')));
    await settle(tester);

    expect(find.text('Last sync'), findsOneWidget);
    // App start triggered a foreground sync; plus the seeded background sync entry.
    expect(find.textContaining('App · Synced'), findsWidgets);
    expect(find.textContaining('Background · Failed (will retry)'), findsOneWidget);
    expect(find.text('SocketTimeoutException'), findsOneWidget);

    await tester.tap(find.byKey(const Key('clearSyncLog')));
    await settle(tester);
    expect(find.byKey(const Key('syncLogEmpty')), findsOneWidget);

    await unmount(tester);
  });
}
