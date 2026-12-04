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
import 'package:sheettick/core/tasks/task_status.dart';

import '../support/fake_auth_service.dart';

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

  Widget app() {
    return ProviderScope(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        deviceIdProvider.overrideWith((ref) => 'win-test'),
        deviceZoneProvider.overrideWith((ref) async => 'Europe/Paris'),
        authServiceProvider.overrideWithValue(FakeAuthService()),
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

  testWidgets('repeating task detail shows history and streak; non-repeating hides it', (tester) async {
    await tester.runAsync(() async {
      final w = writer();
      final inbox = await w.insert('lists', {'name': 'Inbox', 'is_inbox': true});
      await w.insert('tasks', {
        'list_id': inbox,
        'title': 'Daily water',
        'due_at': '2026-11-11',
        'all_day': true,
        'rrule': 'RRULE:FREQ=DAILY',
        'ex_dates': '["2026-11-08"]',
      });
      await w.insert('tasks', {
        'list_id': inbox,
        'title': 'Daily water',
        'due_at': '2026-11-10',
        'all_day': true,
        'status': TaskStatus.completed.value,
        'completed_at': '2026-11-10T10:00:00Z',
      });
      await w.insert('tasks', {
        'list_id': inbox,
        'title': 'Daily water',
        'due_at': '2026-11-09',
        'all_day': true,
        'status': TaskStatus.completed.value,
        'completed_at': '2026-11-09T10:00:00Z',
      });
      await w.insert('tasks', {'list_id': inbox, 'title': 'One-off task', 'sort_order': 10});
    });

    await tester.pumpWidget(app());
    await settle(tester);

    await tester.tap(find.text('One-off task'));
    await settle(tester);
    expect(find.byKey(const Key('repeatHistorySection')), findsNothing);
    await tester.pageBack();
    await settle(tester);

    await tester.tap(find.text('Daily water').first);
    await settle(tester);
    expect(find.byKey(const Key('repeatHistorySection')), findsOneWidget);
    expect(find.descendant(of: find.byKey(const Key('repeatStreak')), matching: find.text('2 streak')), findsOneWidget);
    expect(find.text('Done'), findsNWidgets(2));
    expect(find.text('Skipped'), findsOneWidget);

    await unmount(tester);
  });
}
