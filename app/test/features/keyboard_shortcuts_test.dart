import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sheettick/app.dart';
import 'package:sheettick/core/auth/auth_controller.dart';
import 'package:sheettick/core/db/database.dart';
import 'package:sheettick/core/providers.dart';
import 'package:sheettick/core/sync/local_store.dart';
import 'package:sheettick/core/sync/local_writer.dart';
import 'package:sheettick/core/tasks/task_dates.dart';
import 'package:sheettick/core/tasks/task_status.dart';
import 'package:sheettick/features/desktop/desktop_providers.dart';
import 'package:sheettick/features/desktop/keyboard_shortcuts.dart';

import '../support/fake_auth_service.dart';
import '../support/fake_desktop_shell.dart';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  const zone = 'Europe/Paris';

  late AppDatabase db;
  late DriftLocalStore store;
  LocalWriter writer() => LocalWriter(store, deviceId: 'win-test');

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    store = DriftLocalStore(db);
  });

  tearDown(() => db.close());

  Widget app({FakeDesktopShell? shell}) {
    return ProviderScope(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        deviceIdProvider.overrideWith((ref) => 'win-test'),
        deviceZoneProvider.overrideWith((ref) async => zone),
        authServiceProvider.overrideWithValue(FakeAuthService()),
        if (shell != null) desktopShellProvider.overrideWithValue(shell),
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

  Future<void> sendCtrl(WidgetTester tester, LogicalKeyboardKey key) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(key);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await settle(tester);
  }

  test('stepTaskId moves through list cleanly and clamps at bounds', () {
    final now = '2026-11-11T10:00:00Z';
    Task make(String id) => Task(
      createdAt: now,
      updatedAt: now,
      version: 1,
      device: 'd',
      deleted: false,
      dirty: false,
      id: id,
      kind: 'TEXT',
      title: id,
      content: '',
      priority: 0,
      status: 0,
      allDay: false,
      repeatFrom: 'DUE',
      constantAlert: false,
      tags: '',
      sortOrder: 0,
    );
    final list = [make('a'), make('b'), make('c')];
    expect(stepTaskId(list, null, 1), 'a');
    expect(stepTaskId(list, null, -1), 'c');
    expect(stepTaskId(list, 'a', 1), 'b');
    expect(stepTaskId(list, 'c', 1), 'c');
    expect(stepTaskId(list, 'b', -1), 'a');
    expect(stepTaskId(list, 'a', -1), 'a');
    expect(stepTaskId(const [], null, 1), isNull);
  });

  testWidgets('Ctrl+/ opens the shortcuts help sheet and Ctrl+N focuses add bar, Ctrl+F opens Search', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.runAsync(() => writer().insert('lists', {'name': 'Inbox', 'is_inbox': true}));
    await tester.pumpWidget(app(shell: FakeDesktopShell()));
    await settle(tester);

    // Ctrl+/ shows help sheet listing the shortcuts.
    await sendCtrl(tester, LogicalKeyboardKey.slash);
    expect(find.byKey(const Key('shortcutsHelpDialog')), findsOneWidget);
    expect(find.text('Navigate through tasks'), findsOneWidget);
    expect(find.text('Ctrl+N'), findsOneWidget);
    await tester.tap(find.text('Close'));
    await settle(tester);

    // Ctrl+N focuses quick-add bar.
    await sendCtrl(tester, LogicalKeyboardKey.keyN);
    final fieldFocus = tester.widget<TextField>(find.byKey(const Key('addTaskField'))).focusNode!;
    expect(fieldFocus.hasFocus, isTrue);

    // Typing Delete while focused in add bar does not open a dialog or crash.
    await tester.sendKeyEvent(LogicalKeyboardKey.delete);
    await settle(tester);
    expect(find.byKey(const Key('confirmTrash')), findsNothing);

    // Ctrl+F pushes SearchScreen.
    await sendCtrl(tester, LogicalKeyboardKey.keyF);
    expect(find.byKey(const Key('searchField')), findsOneWidget);
    await unmount(tester);
  });

  testWidgets('arrow navigation + Today, Tomorrow, Move, Complete, Delete, and Enter work on focused tasks', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(900, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    late String workId;
    late String firstId;
    late String secondId;
    await tester.runAsync(() async {
      final w = writer();
      final inbox = await w.insert('lists', {'name': 'Inbox', 'is_inbox': true});
      workId = await w.insert('lists', {'name': 'Work', 'sort_order': 10});
      firstId = await w.insert('tasks', {'list_id': inbox, 'title': 'First task', 'sort_order': 1});
      secondId = await w.insert('tasks', {'list_id': inbox, 'title': 'Second task', 'sort_order': 2});
    });

    await tester.pumpWidget(app());
    await settle(tester);

    final today = dayOf(const TaskDates(zone: zone).wallOf(DateTime.now()));
    final todayIso = isoDay(today);
    final tomorrowIso = isoDay(today.add(const Duration(days: 1)));

    // Arrow down selects First task, Arrow down moves to Second task, Arrow up returns to First task.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await settle(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await settle(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await settle(tester);

    // Ctrl+1 sets date to Today; Ctrl+2 sets date to Tomorrow.
    await sendCtrl(tester, LogicalKeyboardKey.digit1);
    expect(
      (await tester.runAsync(() => (db.select(db.tasks)..where((t) => t.id.equals(firstId))).getSingle()))!.dueAt,
      todayIso,
    );
    await sendCtrl(tester, LogicalKeyboardKey.digit2);
    expect(
      (await tester.runAsync(() => (db.select(db.tasks)..where((t) => t.id.equals(firstId))).getSingle()))!.dueAt,
      tomorrowIso,
    );

    // Ctrl+D completes First task.
    await sendCtrl(tester, LogicalKeyboardKey.keyD);
    expect(
      (await tester.runAsync(() => (db.select(db.tasks)..where((t) => t.id.equals(firstId))).getSingle()))!.status,
      TaskStatus.completed.value,
    );

    // Clear selection, move arrow down twice to reach Second task.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await settle(tester);
    // Notice First task moved to Completed section so Second task is now first open task!
    // Enter opens Second task detail page.
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await settle(tester);
    expect(find.byKey(const Key('taskTitleField')), findsOneWidget);
    await tester.pageBack();
    await settle(tester);

    // Re-focus Second task via ArrowDown, Ctrl+M moves it to Work.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await settle(tester);
    await sendCtrl(tester, LogicalKeyboardKey.keyM);
    await tester.tap(find.byKey(Key('moveTo-$workId')));
    await settle(tester);
    expect(
      (await tester.runAsync(() => (db.select(db.tasks)..where((t) => t.id.equals(secondId))).getSingle()))!.listId,
      workId,
    );

    // Switch to Work, focus Second task, press Delete -> confirmTrash deletes it.
    await tester.tap(find.byKey(Key('list-$workId')));
    await settle(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await settle(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.delete);
    await settle(tester);
    await tester.tap(find.byKey(const Key('confirmTrash')));
    await settle(tester);
    expect(
      (await tester.runAsync(() => (db.select(db.tasks)..where((t) => t.id.equals(secondId))).getSingle()))!.deleted,
      isTrue,
    );

    await unmount(tester);
  });
}
