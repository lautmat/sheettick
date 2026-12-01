import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sheettick/app.dart';
import 'package:sheettick/core/auth/auth_controller.dart';
import 'package:sheettick/core/db/database.dart';
import 'package:sheettick/core/providers.dart';
import 'package:sheettick/core/reminders/daily_alert.dart';
import 'package:sheettick/core/sync/local_store.dart';
import 'package:sheettick/core/sync/local_writer.dart';

import '../support/fake_auth_service.dart';
import '../support/fake_sheets_backend.dart';
import 'task_reminders_test.dart' show RecordingScheduler;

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

  Widget app(RecordingScheduler scheduler) {
    return ProviderScope(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        deviceIdProvider.overrideWith((ref) => 'win-test'),
        deviceZoneProvider.overrideWith((ref) async => 'Europe/Paris'),
        authServiceProvider.overrideWithValue(FakeAuthService(restored: FakeAuthService.session())),
        backendFactoryProvider.overrideWithValue((_) => FakeSheetsBackend()),
        reminderSchedulerProvider.overrideWithValue(scheduler),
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

  Future<void> open(WidgetTester tester, RecordingScheduler scheduler) async {
    await tester.runAsync(() async {
      final inbox = await writer().insert('lists', {'name': 'Inbox', 'is_inbox': true});
      // Overdue whatever day the test runs.
      await writer().insert('tasks', {'list_id': inbox, 'title': 'Pay rent', 'due_at': '2020-01-01', 'all_day': true});
    });
    await tester.pumpWidget(app(scheduler));
    await settle(tester);
    await tester.tap(find.byKey(const Key('accountMenu')));
    await settle(tester);
    await tester.tap(find.byKey(const Key('dailyAlert')));
    await settle(tester);
  }

  bool plansAlert(RecordingScheduler s) => s.latest.any((r) => r is PlannedDailyAlert);

  testWidgets('turning it on stores it, asks for permission and plans the alerts; off removes them', (tester) async {
    final scheduler = RecordingScheduler();
    await open(tester, scheduler);
    expect(plansAlert(scheduler), isFalse);
    expect(find.text('08:00'), findsOneWidget);

    await tester.tap(find.byKey(const Key('dailyAlertSwitch')));
    await settle(tester);
    expect(scheduler.permissionAsks, 1);
    expect(plansAlert(scheduler), isTrue);
    expect(await tester.runAsync(() => loadDailyAlert(db)), const DailyAlertSetting(enabled: true));
    expect(find.byKey(const Key('dailyAlertBlocked')), findsNothing);

    await tester.tap(find.byKey(const Key('dailyAlertSwitch')));
    await settle(tester);
    expect(scheduler.permissionAsks, 1);
    expect(plansAlert(scheduler), isFalse);
    await unmount(tester);
  });

  testWidgets('says so when the system will not show notifications', (tester) async {
    final scheduler = RecordingScheduler(allowed: false);
    await open(tester, scheduler);
    await tester.tap(find.byKey(const Key('dailyAlertSwitch')));
    await settle(tester);
    expect(find.byKey(const Key('dailyAlertBlocked')), findsOneWidget);
    await unmount(tester);
  });
}
