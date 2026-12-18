import 'dart:ui' show PointerDeviceKind;

import 'package:drift/drift.dart' as drift show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/gestures.dart' show kLongPressTimeout;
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
import 'package:sheettick/features/tasks/selection_bar.dart' show BulkAction;

import '../support/fake_auth_service.dart';

void main() {
  drift.driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  const zone = 'Europe/Paris';

  late AppDatabase db;
  late DriftLocalStore store;
  late String inbox;
  LocalWriter writer() => LocalWriter(store, deviceId: 'win-test');

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    store = DriftLocalStore(db);
    inbox = '';
  });

  tearDown(() => db.close());

  Widget app() {
    return ProviderScope(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        deviceIdProvider.overrideWith((ref) => 'win-test'),
        deviceZoneProvider.overrideWith((ref) async => zone),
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

  Future<void> animate(WidgetTester tester) async {
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
  }

  Future<void> unmount(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 1));
  }

  /// A phone: 400 by 800 logical pixels, so the sidebar is a drawer. (`setSurfaceSize` would not do: it leaves the
  /// `MediaQuery` at the default 800 pixels wide, and the sidebar stays.)
  void phone(WidgetTester tester) {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  String day(int offset) {
    final d = dayOf(const TaskDates(zone: zone).wallOf(DateTime.now())).add(Duration(days: offset));
    return '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  }

  Future<String> seedList(WidgetTester tester, String name, {bool isInbox = false}) async {
    late String id;
    await tester.runAsync(() async => id = await writer().insert('lists', {'name': name, 'is_inbox': isInbox}));
    return id;
  }

  Future<String> seedTask(WidgetTester tester, String title, [Map<String, Object?> fields = const {}]) async {
    late String id;
    await tester.runAsync(() async {
      id = await writer().insert('tasks', {'list_id': inbox, 'title': title, ...fields});
    });
    return id;
  }

  Future<Task> row(WidgetTester tester, String id) async =>
      (await tester.runAsync(() => (db.select(db.tasks)..where((t) => t.id.equals(id))).getSingle()))!;

  Future<void> boot(WidgetTester tester) async {
    inbox = await seedList(tester, 'Inbox', isInbox: true);
  }

  Future<void> start(WidgetTester tester) async {
    await tester.pumpWidget(app());
    await settle(tester);
  }

  /// Holds a finger on the task and lifts it without moving: picks the task.
  Future<void> holdAndLift(WidgetTester tester, String id, {PointerDeviceKind kind = PointerDeviceKind.touch}) async {
    final g = await tester.startGesture(tester.getCenter(find.byKey(ValueKey(id))), kind: kind);
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 100));
    await g.up();
    await settle(tester);
  }

  Future<void> tapTask(WidgetTester tester, String id) async {
    await tester.tap(find.byKey(ValueKey(id)));
    await settle(tester);
  }

  Future<void> tapBar(WidgetTester tester, String key) async {
    await tester.tap(find.byKey(Key(key)));
    await settle(tester);
  }

  /// A choice in the bar's "More" menu.
  Future<void> more(WidgetTester tester, String label) async {
    await tester.tap(find.byKey(const Key('bulkMore')));
    await animate(tester);
    await tester.tap(find.widgetWithText(PopupMenuItem<BulkAction>, label));
    await animate(tester);
    await settle(tester);
  }

  /// The ids among [ids] whose row shows a tick, in the order given.
  Future<List<String>> pickedIds(WidgetTester tester, List<String> ids) async => [
    for (final id in ids)
      if ((tester.widget<Icon>(find.byKey(Key('taskPick-$id'))).icon) == Icons.check_circle) id,
  ];

  /// The title of the selection bar, when it says [text].
  Finder count(String text) =>
      find.byWidgetPredicate((w) => w is Text && w.key == const Key('selectionCount') && w.data == text);

  group('picking tasks, on a phone', () {
    testWidgets('holding a finger on a task and lifting it starts a selection; taps add and drop tasks', (tester) async {
      phone(tester);
      await boot(tester);
      final a = await seedTask(tester, 'A');
      final b = await seedTask(tester, 'B');
      final c = await seedTask(tester, 'C');
      await start(tester);
      expect(find.byKey(const Key('selectionCount')), findsNothing);
      expect(find.byKey(const Key('addTaskField')), findsOneWidget);

      await holdAndLift(tester, b);
      expect(count('1 selected'), findsOneWidget);
      expect(find.byKey(Key('taskPick-$b')), findsOneWidget);
      expect(find.byKey(const Key('bulkToday')), findsOneWidget, reason: 'the bar with the actions');
      expect(find.byKey(const Key('addTaskField')), findsNothing, reason: 'the add bar gives way to it');
      expect(find.byKey(Key('taskCheck-$a')), findsNothing, reason: 'the check boxes give way to the ticks');
      expect(find.text('No section'), findsNothing, reason: 'a hold that did not move is not a drag');
      expect((await row(tester, b)).version, 1, reason: 'picking writes nothing');

      await tapTask(tester, c);
      expect(count('2 selected'), findsOneWidget);
      expect(find.text('Task options'), findsNothing);

      await tapTask(tester, b);
      expect(count('1 selected'), findsOneWidget);

      await tapTask(tester, c);
      expect(find.byKey(const Key('selectionCount')), findsNothing, reason: 'dropping the last task ends it');
      expect(find.byKey(const Key('addTaskField')), findsOneWidget);
      expect(find.byKey(Key('taskCheck-$a')), findsOneWidget);

      await unmount(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));

    testWidgets('a tap in a selection does not open the task, and without one it still does', (tester) async {
      phone(tester);
      await boot(tester);
      final a = await seedTask(tester, 'A');
      final b = await seedTask(tester, 'B');
      await start(tester);

      await holdAndLift(tester, a);
      await tapTask(tester, b);
      expect(find.byKey(const Key('taskTitleField')), findsNothing, reason: 'still on the list');

      await tapBar(tester, 'selectionClose');
      await tapTask(tester, b);
      expect(find.byKey(const Key('taskTitleField')), findsOneWidget, reason: 'with no selection a tap opens the task');

      await unmount(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));

    testWidgets('Select all, the close button and the back button', (tester) async {
      phone(tester);
      await boot(tester);
      final a = await seedTask(tester, 'A');
      await seedTask(tester, 'B');
      await seedTask(tester, 'C');
      await start(tester);

      await holdAndLift(tester, a);
      await tapBar(tester, 'selectAll');
      expect(count('3 selected'), findsOneWidget);
      expect(tester.widget<IconButton>(find.byKey(const Key('selectAll'))).onPressed, isNull, reason: 'all are picked');

      await tapBar(tester, 'selectionClose');
      expect(find.byKey(const Key('selectionCount')), findsNothing);

      await holdAndLift(tester, a);
      expect(count('1 selected'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(find.byKey(const Key('selectionCount')), findsNothing, reason: 'back ends the selection first');
      expect(find.byKey(Key('taskCheck-$a')), findsOneWidget, reason: 'and the app is still there');

      await unmount(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));

    testWidgets('Select all leaves out the tasks of a folded section', (tester) async {
      phone(tester);
      await boot(tester);
      late String home;
      await tester.runAsync(
        () async => home = await writer().insert('sections', {'list_id': inbox, 'name': 'Home', 'collapsed': true}),
      );
      final a = await seedTask(tester, 'A');
      await seedTask(tester, 'Hidden', {'section_id': home});
      await start(tester);

      await holdAndLift(tester, a);
      await tapBar(tester, 'selectAll');

      expect(count('1 selected'), findsOneWidget, reason: 'the folded task cannot be seen, so it is not picked');

      await unmount(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));

    testWidgets('a subtask can be picked, and so can a task in the Today smart list', (tester) async {
      phone(tester);
      await boot(tester);
      final parent = await seedTask(tester, 'Parent', {'due_at': day(0), 'all_day': true});
      final child = await seedTask(tester, 'Child', {'parent_id': parent});
      await start(tester);

      await holdAndLift(tester, child);
      expect(count('1 selected'), findsOneWidget);
      await tapBar(tester, 'selectionClose');

      await tester.tap(find.byTooltip('Open navigation menu'));
      await animate(tester);
      await tester.tap(find.byKey(const Key('smart-today')));
      await settle(tester);
      await holdAndLift(tester, parent);
      expect(count('1 selected'), findsOneWidget);

      // The selection bar has no menu button; an edge swipe opens the drawer, as on the phone.
      expect(find.byTooltip('Open navigation menu'), findsNothing);
      tester.firstState<ScaffoldState>(find.byType(Scaffold)).openDrawer();
      await animate(tester);
      await tester.tap(find.byKey(const Key('smart-all')));
      await settle(tester);
      expect(find.byKey(const Key('selectionCount')), findsNothing, reason: 'another list drops the selection');

      await unmount(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));

    testWidgets('a task\'s menu has Select, and with a mouse a long press picks', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1000, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await boot(tester);
      final a = await seedTask(tester, 'A', {'due_at': day(-1), 'all_day': true});
      final b = await seedTask(tester, 'B');
      await start(tester);

      await tester.tap(find.byKey(Key('taskMenu-$a')));
      await animate(tester);
      await tester.tap(find.widgetWithText(PopupMenuItem<String>, 'Select'));
      await animate(tester);
      await settle(tester);
      expect(count('1 selected'), findsOneWidget);
      await tapBar(tester, 'selectionClose');

      await holdAndLift(tester, b, kind: PointerDeviceKind.mouse);
      expect(count('1 selected'), findsOneWidget);

      await unmount(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

    testWidgets('Ctrl+click picks tasks one by one, Shift+click picks a range from the last pick', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1000, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await boot(tester);
      final a = await seedTask(tester, 'A');
      final b = await seedTask(tester, 'B');
      final c = await seedTask(tester, 'C');
      final d = await seedTask(tester, 'D');
      await start(tester);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tapTask(tester, b);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      expect(count('1 selected'), findsOneWidget, reason: 'Ctrl+click starts a selection without opening the task');
      expect(find.byKey(const Key('taskTitleField')), findsNothing);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tapTask(tester, d);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      expect(count('2 selected'), findsOneWidget);
      expect(await pickedIds(tester, [a, b, c, d]), [b, d]);

      // The task a range starts from is the one picked last, not a plain-click toggle.
      // Shift+click on A picks everything from the last Ctrl+clicked task (D) back to A, both included.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tapTask(tester, a);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      expect(count('4 selected'), findsOneWidget);
      expect(await pickedIds(tester, [a, b, c, d]), [a, b, c, d]);

      // Another Shift+click on C moves the end of the range, which still starts at D: D and C.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tapTask(tester, c);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      expect(count('2 selected'), findsOneWidget);
      expect(await pickedIds(tester, [a, b, c, d]), [c, d]);

      // A plain click toggles a picked task off, and the next Shift+click ranges from the task clicked last.
      await tapTask(tester, d);
      expect(count('1 selected'), findsOneWidget);
      expect(await pickedIds(tester, [a, b, c, d]), [c]);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tapTask(tester, b);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      expect(count('3 selected'), findsOneWidget);
      expect(await pickedIds(tester, [a, b, c, d]), [b, c, d]);

      await tapBar(tester, 'selectionClose');
      expect(find.byKey(const Key('selectionCount')), findsNothing);

      await unmount(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
  });

  group('Shift+click picks what is shown from top to bottom', () {
    /// The row of [id]: its key plain, or with the prefix a group gives it.
    Finder rowOf(String id) => find.byWidgetPredicate((w) {
      final k = w.key;
      if (k is! ValueKey<String>) return false;
      return k.value == id || k.value.endsWith('/$id');
    });

    Future<void> clickWith(WidgetTester tester, LogicalKeyboardKey key, String id) async {
      await tester.sendKeyDownEvent(key);
      await tester.tap(rowOf(id));
      await settle(tester);
      await tester.sendKeyUpEvent(key);
    }

    Future<void> shiftClick(WidgetTester tester, String id) => clickWith(tester, LogicalKeyboardKey.shiftLeft, id);

    Future<void> ctrlClick(WidgetTester tester, String id) => clickWith(tester, LogicalKeyboardKey.controlLeft, id);

    testWidgets('a list grouped by due date: the range follows the groups shown, not sort order', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1000, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await boot(tester);
      await tester.runAsync(() => writer().update('lists', inbox, {'group_by': 'due'}));
      // Seeded in reverse of the order shown, and one task belongs to both Today and Tomorrow.
      final undated = await seedTask(tester, 'Undated', {'sort_order': 0.0});
      final both = await seedTask(tester, 'Both', {'sort_order': 1.0, 'due_at': day(1), 'all_day': true});
      final tod2 = await seedTask(tester, 'Today 2', {'sort_order': 2.0, 'due_at': day(0), 'all_day': true});
      final tod1 = await seedTask(tester, 'Today 1', {'sort_order': 3.0, 'due_at': day(0), 'all_day': true});
      await start(tester);
      expect(find.byKey(const Key('group-Today')), findsOneWidget);
      expect(find.byKey(const Key('group-Tomorrow')), findsOneWidget);

      await ctrlClick(tester, tod1);
      await shiftClick(tester, tod2);
      expect(await pickedIds(tester, [undated, both, tod2, tod1]), [tod2, tod1],
          reason: 'the two tasks of the Today group only');

      await unmount(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

    testWidgets('a list with sections: the range follows the rows shown, with each parent before its subtasks',
        (tester) async {
      await tester.binding.setSurfaceSize(const Size(1000, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await boot(tester);
      late String home;
      await tester.runAsync(
        () async => home = await writer().insert('sections', {'list_id': inbox, 'name': 'Home', 'sort_order': 0.0}),
      );
      final first = await seedTask(tester, 'First', {'sort_order': 0.0});
      final sub = await seedTask(tester, 'Sub of First', {'sort_order': 1.0, 'parent_id': first});
      final inHome = await seedTask(tester, 'Home task', {'sort_order': 2.0, 'section_id': home});
      final second = await seedTask(tester, 'Second', {'sort_order': 3.0});
      await start(tester);

      // Top to bottom: First, Sub of First, Second, then the Home section with its task. A range from First to Second
      // leaves the Home task out, and one from First to the Home task covers all four.
      await ctrlClick(tester, first);
      await shiftClick(tester, second);
      expect(await pickedIds(tester, [first, sub, inHome, second]), [first, sub, second]);
      await shiftClick(tester, inHome);
      expect(await pickedIds(tester, [first, sub, inHome, second]), [first, sub, inHome, second],
          reason: 'still from First, now down to the last row');

      await unmount(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

    testWidgets('a pinned task is at the head: the range follows the shown order', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1000, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await boot(tester);
      final a = await seedTask(tester, 'A', {'sort_order': 0.0});
      final b = await seedTask(tester, 'B', {'sort_order': 1.0});
      final c = await seedTask(tester, 'C', {'sort_order': 2.0});
      final pin = await seedTask(tester, 'Pinned', {'sort_order': 3.0, 'pinned_at': '2026-01-01T00:00:00Z'});
      await start(tester);

      // Top to bottom: Pinned, A, B, C.
      await ctrlClick(tester, a);
      await shiftClick(tester, b);
      expect(await pickedIds(tester, [a, b, c, pin]), [a, b]);

      await unmount(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
  });

  group('acting on the picked tasks', () {
    testWidgets('Today puts every picked task on today, in one write, and Undo puts the dates back', (tester) async {
      phone(tester);
      await boot(tester);
      final late = await seedTask(tester, 'Late', {'due_at': day(-3), 'all_day': true});
      final later = await seedTask(tester, 'Later', {'due_at': day(5), 'all_day': true});
      final undated = await seedTask(tester, 'Undated');
      final left = await seedTask(tester, 'Left alone', {'due_at': day(2), 'all_day': true});
      await start(tester);

      await holdAndLift(tester, late);
      await tapTask(tester, later);
      await tapTask(tester, undated);
      expect(count('3 selected'), findsOneWidget);
      await tapBar(tester, 'bulkToday');

      expect((await row(tester, late)).dueAt, day(0));
      expect((await row(tester, later)).dueAt, day(0));
      expect((await row(tester, undated)).dueAt, day(0));
      expect((await row(tester, undated)).allDay, isTrue);
      expect((await row(tester, left)).dueAt, day(2));
      expect((await row(tester, left)).version, 1);
      expect(find.text('3 tasks postponed'), findsOneWidget);
      expect(find.byKey(const Key('selectionCount')), findsNothing, reason: 'the selection is over');

      await tester.tap(find.text('Undo'));
      await settle(tester);
      expect((await row(tester, late)).dueAt, day(-3));
      expect((await row(tester, later)).dueAt, day(5));
      expect((await row(tester, undated)).dueAt, isNull);

      await unmount(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));

    testWidgets('Tomorrow moves them to tomorrow, and counts only the tasks that changed', (tester) async {
      phone(tester);
      await boot(tester);
      final a = await seedTask(tester, 'A', {'due_at': day(0), 'all_day': true});
      final already = await seedTask(tester, 'Already', {'due_at': day(1), 'all_day': true});
      await start(tester);

      await holdAndLift(tester, a);
      await tapTask(tester, already);
      await tapBar(tester, 'bulkTomorrow');

      expect((await row(tester, a)).dueAt, day(1));
      expect((await row(tester, already)).version, 1, reason: 'it was due tomorrow: not rewritten');
      expect(find.text('Task postponed'), findsOneWidget, reason: 'one task changed, so one is counted');

      await unmount(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));

    testWidgets('a move that changes nothing says so and keeps the selection', (tester) async {
      phone(tester);
      await boot(tester);
      final a = await seedTask(tester, 'A', {'due_at': day(0), 'all_day': true});
      await start(tester);

      await holdAndLift(tester, a);
      await tapBar(tester, 'bulkToday');

      expect(find.textContaining('Nothing to change'), findsOneWidget);
      expect(count('1 selected'), findsOneWidget, reason: 'the user can pick another action');
      expect((await row(tester, a)).version, 1);

      await unmount(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));

    testWidgets('More offers Next week and No date', (tester) async {
      phone(tester);
      await boot(tester);
      final a = await seedTask(tester, 'A', {'due_at': day(0), 'all_day': true});
      final b = await seedTask(tester, 'B', {'due_at': day(1), 'all_day': true});
      await start(tester);

      await holdAndLift(tester, a);
      await more(tester, 'Next week');
      expect((await row(tester, a)).dueAt, isNot(day(0)));
      expect(DateTime.parse((await row(tester, a)).dueAt!).weekday, DateTime.monday);

      await holdAndLift(tester, b);
      await more(tester, 'No date');
      expect((await row(tester, b)).dueAt, isNull);
      expect(find.text('Date removed'), findsOneWidget);

      await unmount(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));

    testWidgets('Complete finishes the open ones, carries a repeating one on, and Undo reopens them', (tester) async {
      phone(tester);
      await boot(tester);
      final a = await seedTask(tester, 'A');
      final weekly = await seedTask(tester, 'Weekly', {
        'due_at': day(0),
        'all_day': true,
        'rrule': 'RRULE:FREQ=WEEKLY',
      });
      await start(tester);

      await holdAndLift(tester, a);
      await tapTask(tester, weekly);
      await tapBar(tester, 'bulkComplete');

      expect((await row(tester, a)).status, 2);
      expect((await row(tester, weekly)).status, 2);
      final all = await tester.runAsync(() => db.select(db.tasks).get());
      expect(all!.where((t) => t.title == 'Weekly' && t.status == 0), hasLength(1), reason: 'the next round was made');
      expect(find.text('2 tasks completed'), findsOneWidget);

      await tester.tap(find.text('Undo'));
      await settle(tester);
      expect((await row(tester, a)).status, 0);
      expect((await row(tester, weekly)).status, 0);
      final after = await tester.runAsync(() => db.select(db.tasks).get());
      expect(after!.where((t) => t.title == 'Weekly' && !t.deleted), hasLength(1), reason: 'the next round is gone again');

      await unmount(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));

    testWidgets('Move asks for a list and sends every picked task and its subtasks there', (tester) async {
      phone(tester);
      await boot(tester);
      final work = await seedList(tester, 'Work');
      final a = await seedTask(tester, 'A');
      final sub = await seedTask(tester, 'Sub of A', {'parent_id': a});
      final b = await seedTask(tester, 'B');
      final keep = await seedTask(tester, 'Keep');
      await start(tester);

      await holdAndLift(tester, a);
      await tapTask(tester, b);
      await tapBar(tester, 'bulkMove');
      await animate(tester);
      expect(find.byKey(Key('moveTo-$inbox')), findsNothing, reason: 'they are all in the Inbox already');
      await tester.tap(find.byKey(Key('moveTo-$work')));
      await settle(tester);

      expect((await row(tester, a)).listId, work);
      expect((await row(tester, sub)).listId, work);
      expect((await row(tester, b)).listId, work);
      expect((await row(tester, keep)).listId, inbox);
      expect(find.text('2 tasks moved to Work'), findsOneWidget);
      expect(find.byKey(const Key('selectionCount')), findsNothing);

      await tester.tap(find.text('Undo'));
      await settle(tester);
      expect((await row(tester, a)).listId, inbox);
      expect((await row(tester, sub)).listId, inbox);
      expect((await row(tester, b)).listId, inbox);

      await unmount(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));

    testWidgets('cancelling the list question keeps the selection', (tester) async {
      phone(tester);
      await boot(tester);
      await seedList(tester, 'Work');
      final a = await seedTask(tester, 'A');
      await start(tester);

      await holdAndLift(tester, a);
      await tapBar(tester, 'bulkMove');
      await animate(tester);
      await tester.tapAt(const Offset(5, 5));
      await animate(tester);

      expect(count('1 selected'), findsOneWidget);
      expect((await row(tester, a)).listId, inbox);

      await unmount(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));

    testWidgets('More sets a priority on every picked task, and Undo puts it back', (tester) async {
      phone(tester);
      await boot(tester);
      final a = await seedTask(tester, 'A', {'priority': 1});
      final b = await seedTask(tester, 'B');
      final high = await seedTask(tester, 'Already high', {'priority': 5});
      await start(tester);

      await holdAndLift(tester, a);
      await tapTask(tester, b);
      await tapTask(tester, high);
      await more(tester, 'High');

      expect((await row(tester, a)).priority, 5);
      expect((await row(tester, b)).priority, 5);
      expect((await row(tester, high)).version, 1, reason: 'already high: not rewritten');
      expect(find.text('Priority changed on 2 tasks'), findsOneWidget);

      await tester.tap(find.text('Undo'));
      await settle(tester);
      expect((await row(tester, a)).priority, 1);
      expect((await row(tester, b)).priority, 0);

      await unmount(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));

    testWidgets('More > Pick a date sets the due day of every picked task, keeping times, and Undo puts the dates back', (tester) async {
      phone(tester);
      await boot(tester);
      // The offset is a guess in summer, so the test compares wall-clock times in the device zone, as the app reads them.
      final seeded = '${day(-2)}T09:30:00+01:00';
      final timed = await seedTask(tester, 'Timed', {'due_at': seeded, 'tz': zone});
      String ymd(DateTime d) => '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
      DateTime wall(String? at) => TaskDates.fromRow(dueAt: at, tz: zone, deviceZone: zone).due!;
      final undated = await seedTask(tester, 'Undated');
      await start(tester);
      // A day of this month that is neither today nor the day the timed task is already due (today - 2), so both tasks
      // move. The date picker shows the 15th of the month; when that is today or the seeded day, the 16th is used.
      final today = const TaskDates(zone: zone).wallOf(DateTime.now());
      final seededDay = day(-2);
      String ymdOf(int d) => '${today.year.toString().padLeft(4, '0')}-${today.month.toString().padLeft(2, '0')}-${d.toString().padLeft(2, '0')}';
      final pick = ymdOf(15) != seededDay && 15 != today.day ? 15 : 16;

      await holdAndLift(tester, timed);
      await tapTask(tester, undated);
      await more(tester, 'Pick a date…');
      expect(find.text('Due date for 2 tasks'), findsOneWidget);
      await tester.tap(find.text('$pick'));
      await tester.pump();
      await tester.tap(find.text('OK'));
      await settle(tester);

      final picked = day(pick - today.day);
      final moved = wall((await row(tester, timed)).dueAt);
      expect(ymd(moved), picked);
      expect((moved.hour, moved.minute), (wall(seeded).hour, wall(seeded).minute), reason: 'the time of day is kept');
      expect((await row(tester, undated)).dueAt, picked);
      expect((await row(tester, undated)).allDay, isTrue);
      expect(find.text('2 tasks rescheduled'), findsOneWidget);
      expect(find.byKey(const Key('selectionCount')), findsNothing, reason: 'the selection is over');

      await tester.tap(find.text('Undo'));
      await settle(tester);
      expect((await row(tester, timed)).dueAt, seeded);
      expect((await row(tester, undated)).dueAt, isNull);

      await unmount(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));

    testWidgets('closing the date picker keeps the selection and writes nothing', (tester) async {
      phone(tester);
      await boot(tester);
      final a = await seedTask(tester, 'A');
      await start(tester);

      await holdAndLift(tester, a);
      await more(tester, 'Pick a date…');
      await tester.tap(find.text('Cancel'));
      await settle(tester);

      expect(count('1 selected'), findsOneWidget);
      expect((await row(tester, a)).dueAt, isNull);
      expect((await row(tester, a)).version, 1);

      await unmount(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));

    testWidgets('More > Add tag adds a new tag to every picked task, makes the tag, and Undo takes both back', (tester) async {
      phone(tester);
      await boot(tester);
      final a = await seedTask(tester, 'A', {'tags': 'home'});
      final b = await seedTask(tester, 'B');
      final has = await seedTask(tester, 'Has it', {'tags': 'Errands'});
      await start(tester);

      await holdAndLift(tester, a);
      await tapTask(tester, b);
      await tapTask(tester, has);
      await more(tester, 'Add tag…');
      expect(find.text('Add a tag to 3 tasks'), findsOneWidget);
      await tester.enterText(find.byKey(const Key('bulkTagField')), '#errands');
      await tester.pump();
      await tester.tap(find.byKey(const Key('confirmBulkTag')));
      await settle(tester);

      expect((await row(tester, a)).tags, 'home,errands');
      expect((await row(tester, b)).tags, 'errands');
      expect((await row(tester, has)).tags, 'Errands');
      expect((await row(tester, has)).version, 1, reason: 'it had the tag already: not rewritten');
      expect(find.text('Tag added to 2 tasks'), findsOneWidget);
      expect(find.byKey(const Key('selectionCount')), findsNothing, reason: 'the selection is over');
      Future<List<String>> liveTags() async => (await tester.runAsync(() => db.select(db.tags).get()))!
          .where((t) => !t.deleted)
          .map((t) => t.name)
          .toList();
      expect(await liveTags(), ['errands']);

      await tester.tap(find.text('Undo'));
      await settle(tester);
      expect((await row(tester, a)).tags, 'home');
      expect((await row(tester, b)).tags, anyOf(isNull, ''));
      expect(await liveTags(), isEmpty, reason: 'the tag was made by the change, so undoing it removes the tag');

      await unmount(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));

    testWidgets('Add tag offers the tags that exist as chips, and a tag every picked task has says so', (tester) async {
      phone(tester);
      await boot(tester);
      await tester.runAsync(() => writer().insert('tags', {'name': 'Finance', 'sort_order': 1.0}));
      final a = await seedTask(tester, 'A');
      final b = await seedTask(tester, 'B', {'tags': 'Finance'});
      await start(tester);

      await holdAndLift(tester, a);
      await more(tester, 'Add tag…');
      await tester.tap(find.byKey(const Key('bulkTagOption-Finance')));
      await settle(tester);
      expect((await row(tester, a)).tags, 'Finance');
      expect(find.text('Tag added'), findsOneWidget);
      await tester.tap(find.text('Undo'));
      await settle(tester);
      expect((await row(tester, a)).tags, anyOf(isNull, ''));
      expect(
        (await tester.runAsync(() => db.select(db.tags).get()))!.where((t) => !t.deleted).single.name,
        'Finance',
        reason: 'the tag existed before, so undoing keeps it',
      );

      await holdAndLift(tester, b);
      await more(tester, 'Add tag…');
      await tester.enterText(find.byKey(const Key('bulkTagField')), 'finance');
      await tester.pump();
      await tester.tap(find.byKey(const Key('confirmBulkTag')));
      await settle(tester);
      expect(find.text('It already has #finance.'), findsOneWidget);
      expect(count('1 selected'), findsOneWidget, reason: 'nothing changed, so the selection stays');
      expect((await row(tester, b)).version, 1);

      await unmount(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));

    testWidgets('Move to Trash asks first, takes the subtasks along, and Undo brings them back', (tester) async {
      phone(tester);
      await boot(tester);
      final a = await seedTask(tester, 'A');
      final sub = await seedTask(tester, 'Sub of A', {'parent_id': a});
      final b = await seedTask(tester, 'B');
      final keep = await seedTask(tester, 'Keep');
      await start(tester);

      await holdAndLift(tester, a);
      await tapTask(tester, b);
      await more(tester, 'Move to Trash');
      expect(find.text('Move 2 tasks to Trash?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await settle(tester);
      expect((await row(tester, a)).deleted, isFalse);
      expect(count('2 selected'), findsOneWidget, reason: 'cancelling keeps the selection');

      await tester.tap(find.byKey(const Key('bulkMore')));
      await animate(tester);
      await tester.tap(find.widgetWithText(PopupMenuItem<BulkAction>, 'Move to Trash'));
      await animate(tester);
      await tester.tap(find.byKey(const Key('confirmTrash')));
      await settle(tester);

      expect((await row(tester, a)).deleted, isTrue);
      expect((await row(tester, sub)).deleted, isTrue);
      expect((await row(tester, b)).deleted, isTrue);
      expect((await row(tester, keep)).deleted, isFalse);
      expect(find.text('2 tasks moved to Trash'), findsOneWidget);
      expect(find.byKey(const Key('selectionCount')), findsNothing);

      await tester.tap(find.text('Undo'));
      await settle(tester);
      expect((await row(tester, a)).deleted, isFalse);
      expect((await row(tester, sub)).deleted, isFalse);
      expect((await row(tester, b)).deleted, isFalse);

      await unmount(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));
  });
}
