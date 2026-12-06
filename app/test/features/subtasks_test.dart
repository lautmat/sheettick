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

  /// Signed out: the lists and tasks are on the device, and the screen works without Google.
  Widget app() {
    return ProviderScope(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        deviceIdProvider.overrideWith((ref) => 'win-test'),
        authServiceProvider.overrideWithValue(FakeAuthService()),
      ],
      child: const SheetTickApp(),
    );
  }

  /// Lets queued database work and stream emissions finish. Each slice also moves the fake clock on, so a menu or
  /// route that closes after a write finishes its transition.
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

  Future<String> seedInbox(WidgetTester tester) async {
    late String id;
    await tester.runAsync(() async {
      id = await writer().insert('lists', {'name': 'Inbox', 'is_inbox': true});
    });
    return id;
  }

  /// A task in the Inbox. [order] keeps the rows in a known order, since tasks created in the same second tie.
  Future<String> addTask(WidgetTester tester, String list, String title, double order, {String? section}) async {
    late String id;
    await tester.runAsync(() async {
      id = await writer().insert('tasks', {
        'list_id': list,
        'title': title,
        'sort_order': order,
        'section_id': ?section,
      });
    });
    return id;
  }

  Future<Task> taskTitled(WidgetTester tester, String title) async =>
      (await tester.runAsync(() => (db.select(db.tasks)..where((t) => t.title.equals(title))).getSingle()))!;

  /// Opens the options menu of the task [id] and picks [item].
  Future<void> pickMenu(WidgetTester tester, String id, String item) async {
    await tester.tap(find.byKey(Key('taskMenu-$id')));
    await animate(tester);
    await tester.tap(find.text(item));
    await animate(tester);
    await settle(tester);
  }

  testWidgets('indent puts a task under the task above: it is nested, below its parent, and its parent_id is set', (
    tester,
  ) async {
    final inbox = await seedInbox(tester);
    final plan = await addTask(tester, inbox, 'Plan', 1);
    final pack = await addTask(tester, inbox, 'Pack', 2);
    await tester.pumpWidget(app());
    await settle(tester);

    await pickMenu(tester, pack, 'Indent');

    final child = await taskTitled(tester, 'Pack');
    expect(child.parentId, plan);
    expect(child.version, 2);
    final planAt = tester.getTopLeft(find.text('Plan'));
    final packAt = tester.getTopLeft(find.text('Pack'));
    expect(packAt.dx, greaterThan(planAt.dx));
    expect(packAt.dy, greaterThan(planAt.dy));
    await unmount(tester);
  });

  testWidgets('the first task has no Indent, and a subtask has no Indent for the task it is already under', (
    tester,
  ) async {
    final inbox = await seedInbox(tester);
    final plan = await addTask(tester, inbox, 'Plan', 1);
    final pack = await addTask(tester, inbox, 'Pack', 2);
    await tester.pumpWidget(app());
    await settle(tester);

    await tester.tap(find.byKey(Key('taskMenu-$plan')));
    await animate(tester);
    expect(find.text('Move to section'), findsOneWidget);
    expect(find.text('Indent'), findsNothing);
    expect(find.text('Outdent'), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await animate(tester);

    await pickMenu(tester, pack, 'Indent');
    await tester.tap(find.byKey(Key('taskMenu-$pack')));
    await animate(tester);
    expect(find.text('Indent'), findsNothing);
    expect(find.text('Outdent'), findsOneWidget);
    expect(find.text('Move to section'), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await animate(tester);
    await unmount(tester);
  });

  testWidgets('outdent returns a subtask to the top level, in its place in the list', (tester) async {
    final inbox = await seedInbox(tester);
    final plan = await addTask(tester, inbox, 'Plan', 1);
    final pack = await addTask(tester, inbox, 'Pack', 2);
    await tester.runAsync(() => writer().update('tasks', pack, {'parent_id': plan}));
    await tester.pumpWidget(app());
    await settle(tester);

    await pickMenu(tester, pack, 'Outdent');

    expect((await taskTitled(tester, 'Pack')).parentId, isNull);
    expect(tester.getTopLeft(find.text('Pack')).dx, tester.getTopLeft(find.text('Plan')).dx);
    expect(tester.getTopLeft(find.text('Pack')).dy, greaterThan(tester.getTopLeft(find.text('Plan')).dy));
    await unmount(tester);
  });

  testWidgets('completing the parent keeps its open subtasks shown under it', (tester) async {
    final inbox = await seedInbox(tester);
    final plan = await addTask(tester, inbox, 'Plan', 1);
    final pack = await addTask(tester, inbox, 'Pack', 2);
    await tester.runAsync(() => writer().update('tasks', pack, {'parent_id': plan}));
    await tester.pumpWidget(app());
    await settle(tester);

    await tester.tap(find.byType(Checkbox).first); // the parent
    await animate(tester);
    await tester.tap(find.text('Keep open'));
    await animate(tester);
    await settle(tester);

    expect((await taskTitled(tester, 'Plan')).status, 2);
    expect(find.text('Pack'), findsOneWidget);
    expect(tester.getTopLeft(find.text('Pack')).dx, greaterThan(tester.getTopLeft(find.text('Plan')).dx));
    await unmount(tester);
  });

  testWidgets('completing a parent with open subtasks can complete all of them and be undone', (tester) async {
    final inbox = await seedInbox(tester);
    final plan = await addTask(tester, inbox, 'Plan', 1);
    final pack = await addTask(tester, inbox, 'Pack', 2);
    await tester.runAsync(() => writer().update('tasks', pack, {'parent_id': plan}));
    await tester.pumpWidget(app());
    await settle(tester);

    // Cancel leaves everything open.
    await tester.tap(find.byType(Checkbox).first);
    await animate(tester);
    await tester.tap(find.text('Cancel'));
    await animate(tester);
    expect((await taskTitled(tester, 'Plan')).status, 0);
    expect((await taskTitled(tester, 'Pack')).status, 0);

    // Complete all completes both, and Undo reopens both.
    await tester.tap(find.byType(Checkbox).first);
    await animate(tester);
    await tester.tap(find.text('Complete all'));
    await animate(tester);
    await settle(tester);
    expect((await taskTitled(tester, 'Plan')).status, 2);
    expect((await taskTitled(tester, 'Pack')).status, 2);

    await tester.tap(find.text('Undo'));
    await settle(tester);
    expect((await taskTitled(tester, 'Plan')).status, 0);
    expect((await taskTitled(tester, 'Pack')).status, 0);
    await unmount(tester);
  });

  testWidgets('a parent can be collapsed and expanded, and the state stays on this device', (tester) async {
    final inbox = await seedInbox(tester);
    final plan = await addTask(tester, inbox, 'Plan', 1);
    final pack = await addTask(tester, inbox, 'Pack', 2);
    await tester.runAsync(() => writer().update('tasks', pack, {'parent_id': plan}));
    await tester.pumpWidget(app());
    await settle(tester);
    expect(find.text('Pack'), findsOneWidget);

    await tester.tap(find.byKey(Key('fold-$plan')));
    await settle(tester);
    expect(find.text('Pack'), findsNothing);

    // A restart reads the folded parent state back from device_state.
    await unmount(tester);
    await tester.pumpWidget(app());
    await settle(tester);
    expect(find.text('Pack'), findsNothing);

    await tester.tap(find.byKey(Key('fold-$plan')));
    await settle(tester);
    expect(find.text('Pack'), findsOneWidget);
    await unmount(tester);
  });

  testWidgets('a subtask counts in its section heading, and stays in that section', (tester) async {
    final inbox = await seedInbox(tester);
    late String section;
    await tester.runAsync(() async {
      section = await writer().insert('sections', {'list_id': inbox, 'name': 'Later', 'sort_order': 1.0});
    });
    final plan = await addTask(tester, inbox, 'Plan', 1, section: section);
    final pack = await addTask(tester, inbox, 'Pack', 2, section: section);
    await tester.pumpWidget(app());
    await settle(tester);
    final heading = find.byKey(Key('section-$section'));
    expect(find.descendant(of: heading, matching: find.text('2')), findsOneWidget);

    await pickMenu(tester, pack, 'Indent');

    expect((await taskTitled(tester, 'Pack')).parentId, plan);
    expect(find.descendant(of: heading, matching: find.text('2')), findsOneWidget);
    expect(find.text('Pack'), findsOneWidget);
    await unmount(tester);
  });

  testWidgets("outdenting a subtask keeps it in its parent's section, even when its own section_id was empty", (
    tester,
  ) async {
    final inbox = await seedInbox(tester);
    late String section;
    await tester.runAsync(() async {
      section = await writer().insert('sections', {'list_id': inbox, 'name': 'Later', 'sort_order': 1.0});
    });
    await addTask(tester, inbox, 'Loose', 0);
    final plan = await addTask(tester, inbox, 'Plan', 1, section: section);
    // Added before its parent moved to the section: it is shown under Plan, but its own section_id is empty.
    final pack = await addTask(tester, inbox, 'Pack', 2);
    await tester.runAsync(() => writer().update('tasks', pack, {'parent_id': plan}));
    await tester.pumpWidget(app());
    await settle(tester);

    await pickMenu(tester, pack, 'Outdent');

    final outdented = await taskTitled(tester, 'Pack');
    expect(outdented.parentId, isNull);
    expect(outdented.sectionId, section);
    final heading = find.byKey(Key('section-$section'));
    expect(find.descendant(of: heading, matching: find.text('2')), findsOneWidget);
    expect(tester.getTopLeft(find.text('Pack')).dy, greaterThan(tester.getTopLeft(heading).dy));
    await unmount(tester);
  });

  testWidgets('adding, completing, and opening subtasks directly from the parent task detail page', (tester) async {
    final inbox = await seedInbox(tester);
    late String section;
    await tester.runAsync(() async {
      section = await writer().insert('sections', {'list_id': inbox, 'name': 'Trip', 'sort_order': 1.0});
    });
    final plan = await addTask(tester, inbox, 'Plan trip', 1, section: section);
    await tester.pumpWidget(app());
    await settle(tester);

    await tester.tap(find.text('Plan trip'));
    await settle(tester);

    await tester.enterText(find.byKey(const Key('addSubtaskField')), 'Book train');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await settle(tester);

    await tester.enterText(find.byKey(const Key('addSubtaskField')), 'Reserve hotel');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await settle(tester);

    final train = await taskTitled(tester, 'Book train');
    final hotel = await taskTitled(tester, 'Reserve hotel');
    expect(train.parentId, plan);
    expect(train.listId, inbox);
    expect(train.sectionId, section);
    expect(hotel.parentId, plan);
    expect(hotel.sortOrder, greaterThan(train.sortOrder));
    expect(find.byKey(Key('detailSubtask-${train.id}')), findsOneWidget);
    expect(find.byKey(Key('detailSubtask-${hotel.id}')), findsOneWidget);

    // Tick the first subtask directly inside the parent detail screen.
    await tester.tap(find.byKey(Key('detailSubtaskCheck-${train.id}')));
    await settle(tester);
    expect((await taskTitled(tester, 'Book train')).status, 2);

    // Tap the second subtask to open its own detail page.
    await tester.tap(find.byKey(Key('detailSubtask-${hotel.id}')));
    await settle(tester);
    expect(find.widgetWithText(TextField, 'Reserve hotel'), findsOneWidget);

    // Back to parent, then back to list: both subtasks show indented under Plan trip.
    await tester.pageBack();
    await settle(tester);
    await tester.pageBack();
    await settle(tester);
    expect(find.text('Book train'), findsOneWidget);
    expect(find.text('Reserve hotel'), findsOneWidget);

    await unmount(tester);
  });
}
