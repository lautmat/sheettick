import 'dart:ui' show PointerDeviceKind;

import 'package:drift/drift.dart' as drift show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/gestures.dart' show kLongPressTimeout;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sheettick/app.dart';
import 'package:sheettick/core/auth/auth_controller.dart';
import 'package:sheettick/core/db/database.dart';
import 'package:sheettick/core/providers.dart';
import 'package:sheettick/core/sync/local_store.dart';
import 'package:sheettick/core/sync/local_writer.dart';
import 'package:sheettick/core/tasks/task_dates.dart';

import '../support/fake_auth_service.dart';

/// Dragging onto a day, and dragging several tasks at once.
void main() {
  drift.driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  const zone = 'Europe/Paris';
  const mouse = TargetPlatformVariant(<TargetPlatform>{TargetPlatform.windows});
  const phone = TargetPlatformVariant(<TargetPlatform>{TargetPlatform.android});

  late AppDatabase db;
  late DriftLocalStore store;
  late String inbox;
  LocalWriter writer() => LocalWriter(store, deviceId: 'win-test');

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    store = DriftLocalStore(db);
  });

  tearDown(() => db.close());

  Widget app() => ProviderScope(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      deviceIdProvider.overrideWith((ref) => 'win-test'),
      deviceZoneProvider.overrideWith((ref) async => zone),
      authServiceProvider.overrideWithValue(FakeAuthService()),
    ],
    child: const SheetTickApp(),
  );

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

  /// Wide enough for the sidebar beside the list.
  Future<void> wide(WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
  }

  String day(int offset) {
    final d = dayOf(const TaskDates(zone: zone).wallOf(DateTime.now())).add(Duration(days: offset));
    return '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  }

  Future<String> insert(WidgetTester tester, String tab, Map<String, Object?> fields) async {
    late String id;
    await tester.runAsync(() async => id = await writer().insert(tab, fields));
    return id;
  }

  Future<void> seedInbox(WidgetTester tester, [Map<String, Object?> fields = const {}]) async {
    inbox = await insert(tester, 'lists', {'name': 'Inbox', 'is_inbox': true, ...fields});
  }

  Future<String> seedTask(WidgetTester tester, String title, [Map<String, Object?> fields = const {}]) =>
      insert(tester, 'tasks', {'list_id': inbox, 'title': title, ...fields});

  Future<String> seedDated(WidgetTester tester, String title, int offset, [Map<String, Object?> fields = const {}]) =>
      seedTask(tester, title, {'due_at': day(offset), 'all_day': true, ...fields});

  Future<Task> row(WidgetTester tester, String id) async =>
      (await tester.runAsync(() => (db.select(db.tasks)..where((t) => t.id.equals(id))).getSingle()))!;

  Future<void> boot(WidgetTester tester) async {
    await tester.pumpWidget(app());
    await settle(tester);
  }

  /// Drags from the middle of [from] to the middle of [to]. [to] is looked for only once the drag has started, since some
  /// drop spots appear only then. A finger holds first, as a long press.
  Future<void> drag(WidgetTester tester, Finder from, Finder to, {bool touch = false}) async {
    final gesture = await tester.startGesture(
      tester.getCenter(from),
      kind: touch ? PointerDeviceKind.touch : PointerDeviceKind.mouse,
    );
    if (touch) await tester.pump(kLongPressTimeout + const Duration(milliseconds: 100));
    await gesture.moveBy(const Offset(0, 30));
    await tester.pump();
    await gesture.moveTo(tester.getCenter(to));
    await tester.pump();
    await gesture.up();
    await settle(tester);
  }

  /// Picks the tasks [ids] through the first one's menu, then by clicking the others.
  Future<void> select(WidgetTester tester, List<String> ids) async {
    await tester.tap(find.byKey(Key('taskMenu-${ids.first}')));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.widgetWithText(PopupMenuItem<String>, 'Select'));
    await settle(tester);
    for (final id in ids.skip(1)) {
      await tester.tap(find.byKey(Key('taskPick-$id')));
      await settle(tester);
    }
    expect(find.text('${ids.length} selected'), findsOneWidget);
  }

  Finder groupRow(String label, String id) => find.byKey(ValueKey('$label/$id'));

  testWidgets('grouped by date: a task dropped on the Tomorrow heading gets that day, and Undo puts it back', (tester) async {
    await wide(tester);
    await seedInbox(tester, {'group_by': 'due'});
    final late = await seedDated(tester, 'Late', -5);
    await seedDated(tester, 'Next', 1);
    await boot(tester);

    await drag(tester, groupRow('Overdue', late), find.byKey(const Key('group-Tomorrow')));

    expect((await row(tester, late)).dueAt, day(1));
    expect(find.text('Task rescheduled'), findsOneWidget);
    await tester.tap(find.text('Undo'));
    await settle(tester);
    expect((await row(tester, late)).dueAt, day(-5));
    await unmount(tester);
  }, variant: mouse);

  testWidgets('a row of a day takes a drop too, keeping the time of day', (tester) async {
    await wide(tester);
    await seedInbox(tester, {'group_by': 'due'});
    final late = await seedTask(tester, 'Late', {'due_at': '${day(-5)}T14:30:00', 'all_day': false});
    final today = await seedDated(tester, 'Now', 0);
    await boot(tester);

    await drag(tester, groupRow('Overdue', late), groupRow('Today', today));

    final due = (await row(tester, late)).dueAt!;
    expect(due, startsWith(day(0)));
    expect(due, contains('T14:30'));
    await unmount(tester);
  }, variant: mouse);

  testWidgets('a day with no tasks gets a drop spot while dragging, and No date clears the date', (tester) async {
    await wide(tester);
    await seedInbox(tester, {'group_by': 'due'});
    final a = await seedDated(tester, 'A', -2);
    await boot(tester);
    expect(tester.getSize(find.byKey(const Key('dropDay-tomorrow'))).height, 0);

    await drag(tester, groupRow('Overdue', a), find.byKey(const Key('dropDay-tomorrow')));
    expect((await row(tester, a)).dueAt, day(1));

    await drag(tester, groupRow('Tomorrow', a), find.byKey(const Key('dropDay-noDate')));
    expect((await row(tester, a)).dueAt, isNull);
    await unmount(tester);
  }, variant: mouse);

  testWidgets('holding the mouse still before moving drags the task; it does not select it', (tester) async {
    await wide(tester);
    await seedInbox(tester, {'group_by': 'due'});
    final late = await seedDated(tester, 'Late', -5);
    await seedDated(tester, 'Next', 1);
    await boot(tester);

    final gesture = await tester.startGesture(tester.getCenter(groupRow('Overdue', late)), kind: PointerDeviceKind.mouse);
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 300));
    expect(find.textContaining('selected'), findsNothing);
    await gesture.moveBy(const Offset(0, 30));
    await tester.pump();
    await gesture.moveTo(tester.getCenter(find.byKey(const Key('group-Tomorrow'))));
    await tester.pump();
    await gesture.up();
    await settle(tester);

    expect((await row(tester, late)).dueAt, day(1));
    await unmount(tester);
  }, variant: mouse);

  testWidgets('holding the mouse on a task and letting go still selects it', (tester) async {
    await wide(tester);
    await seedInbox(tester, {'group_by': 'due'});
    final late = await seedDated(tester, 'Late', -5);
    await boot(tester);

    final gesture = await tester.startGesture(tester.getCenter(groupRow('Overdue', late)), kind: PointerDeviceKind.mouse);
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 300));
    await gesture.up();
    await settle(tester);

    expect(find.text('1 selected'), findsOneWidget);
    expect(find.byKey(const Key('taskPane')), findsNothing, reason: 'it was selected, not opened');
    await unmount(tester);
  }, variant: mouse);

  testWidgets('dragging a picked task moves the whole selection to the day, with one Undo', (tester) async {
    await wide(tester);
    await seedInbox(tester, {'group_by': 'due'});
    final a = await seedDated(tester, 'A', -5);
    final b = await seedDated(tester, 'B', -3);
    final c = await seedDated(tester, 'C', -1);
    await seedDated(tester, 'Next', 1);
    await boot(tester);

    await select(tester, [a, b]);
    await drag(tester, groupRow('Overdue', b), find.byKey(const Key('group-Tomorrow')));

    expect((await row(tester, a)).dueAt, day(1));
    expect((await row(tester, b)).dueAt, day(1));
    expect((await row(tester, c)).dueAt, day(-1));
    expect(find.textContaining('selected'), findsNothing);
    expect(find.text('2 tasks rescheduled'), findsOneWidget);
    await tester.tap(find.text('Undo'));
    await settle(tester);
    expect((await row(tester, a)).dueAt, day(-5));
    expect((await row(tester, b)).dueAt, day(-3));
    await unmount(tester);
  }, variant: mouse);

  testWidgets('Today and Tomorrow in the sidebar take a drop from a smart list', (tester) async {
    await wide(tester);
    await seedInbox(tester);
    final a = await seedDated(tester, 'A', -5);
    final b = await seedDated(tester, 'B', -3);
    await boot(tester);
    await tester.tap(find.byKey(const Key('smart-all')));
    await settle(tester);

    await drag(tester, find.byKey(ValueKey(a)), find.byKey(const Key('smart-tomorrow')));
    expect((await row(tester, a)).dueAt, day(1));

    await select(tester, [a, b]);
    await drag(tester, find.byKey(ValueKey(a)), find.byKey(const Key('smart-today')));
    expect((await row(tester, a)).dueAt, day(0));
    expect((await row(tester, b)).dueAt, day(0));
    await unmount(tester);
  }, variant: mouse);

  testWidgets('a selection dropped on a list in the sidebar all moves there, and Undo brings it back', (tester) async {
    await wide(tester);
    await seedInbox(tester, {'group_by': 'priority'});
    final work = await insert(tester, 'lists', {'name': 'Work', 'sort_order': 1.0});
    final a = await seedTask(tester, 'A');
    final b = await seedTask(tester, 'B');
    final c = await seedTask(tester, 'C');
    await boot(tester);

    await select(tester, [a, b]);
    await drag(tester, groupRow('None', a), find.byKey(Key('list-$work')));

    expect((await row(tester, a)).listId, work);
    expect((await row(tester, b)).listId, work);
    expect((await row(tester, c)).listId, inbox);
    expect(find.text('2 tasks moved to Work'), findsOneWidget);
    await tester.tap(find.text('Undo'));
    await settle(tester);
    expect((await row(tester, a)).listId, inbox);
    expect((await row(tester, b)).listId, inbox);
    await unmount(tester);
  }, variant: mouse);

  testWidgets('in the manual order a selection is dropped together before a task, keeping its order', (tester) async {
    await wide(tester);
    await seedInbox(tester);
    final a = await seedTask(tester, 'A', {'sort_order': 1.0});
    final b = await seedTask(tester, 'B', {'sort_order': 2.0});
    final c = await seedTask(tester, 'C', {'sort_order': 3.0});
    final d = await seedTask(tester, 'D', {'sort_order': 4.0});
    await boot(tester);
    double top(String id) => tester.getTopLeft(find.byKey(ValueKey(id))).dy;

    await select(tester, [b, d]);
    await drag(tester, find.byKey(ValueKey(d)), find.byKey(ValueKey(a)));

    expect([top(b), top(d), top(a), top(c)], orderedEquals([top(b), top(d), top(a), top(c)]..sort()));
    expect(find.text('2 tasks reordered'), findsOneWidget);
    await tester.tap(find.text('Undo'));
    await settle(tester);
    expect([top(a), top(b), top(c), top(d)], orderedEquals([top(a), top(b), top(c), top(d)]..sort()));
    await unmount(tester);
  }, variant: mouse);

  testWidgets('on a phone, holding a picked task and moving it takes the selection to a day', (tester) async {
    await seedInbox(tester, {'group_by': 'due'});
    final a = await seedDated(tester, 'A', -5);
    final b = await seedDated(tester, 'B', -3);
    await seedDated(tester, 'Next', 1);
    await boot(tester);

    await select(tester, [a, b]);
    await drag(tester, groupRow('Overdue', a), find.byKey(const Key('group-Tomorrow')), touch: true);

    expect((await row(tester, a)).dueAt, day(1));
    expect((await row(tester, b)).dueAt, day(1));
    await unmount(tester);
  }, variant: phone);

  testWidgets('on a phone, holding a task in a grouped list and lifting still selects it', (tester) async {
    await seedInbox(tester, {'group_by': 'due'});
    final a = await seedDated(tester, 'A', -5);
    await boot(tester);

    await tester.longPress(groupRow('Overdue', a));
    await settle(tester);

    expect(find.text('1 selected'), findsOneWidget);
    expect((await row(tester, a)).dueAt, day(-5));
    await unmount(tester);
  }, variant: phone);
}
