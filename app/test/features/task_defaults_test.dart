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
import 'package:sheettick/core/tasks/priority.dart';
import 'package:sheettick/core/tasks/task_dates.dart';
import 'package:sheettick/core/tasks/task_defaults.dart';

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

  Widget app() {
    return ProviderScope(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        deviceIdProvider.overrideWith((ref) => 'win-test'),
        deviceZoneProvider.overrideWith((ref) async => 'Europe/Paris'),
        authServiceProvider.overrideWithValue(FakeAuthService(restored: FakeAuthService.session())),
        backendFactoryProvider.overrideWithValue((_) => FakeSheetsBackend()),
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

  Future<({String inbox, String work})> seed(WidgetTester tester) async {
    late String inbox;
    late String work;
    await tester.runAsync(() async {
      inbox = await writer().insert('lists', {'name': 'Inbox', 'is_inbox': true});
      work = await writer().insert('lists', {'name': 'Work', 'sort_order': 100});
    });
    return (inbox: inbox, work: work);
  }

  Future<void> openDefaults(WidgetTester tester) async {
    await tester.tap(find.byKey(const Key('accountMenu')));
    await settle(tester);
    await tester.tap(find.byKey(const Key('taskDefaults')));
    await settle(tester);
  }

  Future<void> pickDropdown(WidgetTester tester, String key, String optionLabel) async {
    await tester.tap(find.byKey(Key(key)));
    await settle(tester);
    await tester.tap(find.text(optionLabel).last);
    await settle(tester);
  }

  Future<void> quickAdd(WidgetTester tester, String text) async {
    await tester.enterText(find.byKey(const Key('addTaskField')), text);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await settle(tester);
  }

  testWidgets('Task defaults dialog saves to device_state and applies to quick add unless overridden', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final lists = await seed(tester);

    await tester.pumpWidget(app());
    await settle(tester);

    await openDefaults(tester);
    await pickDropdown(tester, 'defaultDateField', 'Tomorrow');
    await pickDropdown(tester, 'defaultPriorityField', 'Medium');
    await pickDropdown(tester, 'defaultListField', 'Work');
    await tester.tap(find.text('Close'));
    await settle(tester);

    final stored = await tester.runAsync(() => loadTaskDefaults(db));
    expect(stored, TaskDefaults(date: DefaultDate.tomorrow, priority: Priority.medium, listId: lists.work));

    await quickAdd(tester, 'Draft spec');
    await quickAdd(tester, 'Inbox urgent today ^Inbox !high');

    final tasks = await tester.runAsync(() => db.select(db.tasks).get());
    final draft = tasks!.firstWhere((t) => t.title == 'Draft spec');
    final today = dayOf(TaskDates(zone: 'Europe/Paris').wallOf(DateTime.now()));
    final todayIso = isoDay(today);
    final tomorrowIso = isoDay(today.add(const Duration(days: 1)));
    expect(draft.listId, lists.work);
    expect(draft.priority, Priority.medium.value);
    expect(draft.dueAt, tomorrowIso);

    final urgent = tasks.firstWhere((t) => t.title == 'Inbox urgent');
    expect(urgent.listId, lists.inbox);
    expect(urgent.priority, Priority.high.value);
    expect(urgent.dueAt, todayIso);

    // Persists after closing and reopening the app.
    await unmount(tester);
    await tester.pumpWidget(app());
    await settle(tester);
    await quickAdd(tester, 'Still defaulted');
    final persisted = await tester.runAsync(
      () => (db.select(db.tasks)..where((t) => t.title.equals('Still defaulted'))).getSingle(),
    );
    expect(persisted!.listId, lists.work);
    expect(persisted.priority, Priority.medium.value);
    expect(persisted.dueAt, tomorrowIso);

    await unmount(tester);
  });

  testWidgets('adding from Today, Tomorrow, and No Date uses the smart list date even when default date differs', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1000, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await seed(tester);
    await tester.runAsync(
      () => saveTaskDefaults(db, const TaskDefaults(date: DefaultDate.none, priority: Priority.low)),
    );

    await tester.pumpWidget(app());
    await settle(tester);

    final today = dayOf(TaskDates(zone: 'Europe/Paris').wallOf(DateTime.now()));
    final todayIso = isoDay(today);
    final tomorrowIso = isoDay(today.add(const Duration(days: 1)));

    await tester.tap(find.byKey(const Key('smart-today')));
    await settle(tester);
    await quickAdd(tester, 'Alpha task');

    await tester.tap(find.byKey(const Key('smart-tomorrow')));
    await settle(tester);
    await quickAdd(tester, 'Beta task');

    await tester.tap(find.byKey(const Key('smart-noDate')));
    await settle(tester);
    await quickAdd(tester, 'Gamma task');

    final tasks = await tester.runAsync(() => db.select(db.tasks).get());
    final byTitle = {for (final t in tasks!) t.title: t};
    expect(byTitle['Alpha task']!.dueAt, todayIso);
    expect(byTitle['Alpha task']!.priority, Priority.low.value);
    expect(byTitle['Beta task']!.dueAt, tomorrowIso);
    expect(byTitle['Gamma task']!.dueAt, isNull);

    await unmount(tester);
  });
}
