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
import 'package:sheettick/features/common/colour_dialog.dart';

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
        authServiceProvider.overrideWithValue(FakeAuthService()),
      ],
      child: const SheetTickApp(),
    );
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump();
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

  Future<void> saveName(WidgetTester tester, String text) async {
    await tester.enterText(find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextField)), text);
    await tester.tap(find.text('Save'));
    await animate(tester);
    await settle(tester);
  }

  Future<void> openTagMenu(WidgetTester tester, String id, String item) async {
    final menu = find.byKey(Key('tagMenu-$id'));
    await tester.ensureVisible(menu);
    await tester.pump();
    await tester.tap(menu);
    await animate(tester);
    await tester.tap(find.text(item));
    await animate(tester);
  }

  testWidgets('choosing a tag shows its open tasks from every live list, and quick add attaches the tag', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1000, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    late String workTagId;
    await tester.runAsync(() async {
      final inbox = await writer().insert('lists', {'name': 'Inbox', 'is_inbox': true});
      final errands = await writer().insert('lists', {'name': 'Errands', 'sort_order': 10});
      final archived = await writer().insert('lists', {'name': 'Old', 'sort_order': 20, 'archived': true});
      workTagId = await writer().insert('tags', {'name': 'Work', 'sort_order': 1});
      await writer().insert('tasks', {'list_id': inbox, 'title': 'Inbox tagged', 'tags': 'work'});
      await writer().insert('tasks', {'list_id': errands, 'title': 'Errands tagged', 'tags': 'Work,urgent'});
      await writer().insert('tasks', {'list_id': archived, 'title': 'Archived tagged', 'tags': 'Work'});
      await writer().insert('tasks', {'list_id': inbox, 'title': 'Done tagged', 'tags': 'Work', 'status': TaskStatus.completed.value});
      await writer().insert('tasks', {'list_id': inbox, 'title': 'Untagged task'});
    });

    await tester.pumpWidget(app());
    await settle(tester);

    final tagTile = find.byKey(Key('tag-$workTagId'));
    await tester.ensureVisible(tagTile);
    await tester.pump();
    await tester.tap(tagTile);
    await settle(tester);

    expect(find.descendant(of: find.byType(AppBar), matching: find.text('#Work')), findsOneWidget);
    expect(find.text('Inbox tagged'), findsOneWidget);
    expect(find.text('Errands tagged'), findsOneWidget);
    expect(find.text('Archived tagged'), findsNothing);
    expect(find.text('Done tagged'), findsNothing);
    expect(find.text('Untagged task'), findsNothing);

    await tester.enterText(find.byKey(const Key('addTaskField')), 'Added inside tag');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await settle(tester);
    expect(find.text('Added inside tag'), findsOneWidget);

    await unmount(tester);
  });

  testWidgets('new, rename, colour, nest, and delete tag work from the sidebar menu', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    late String childId;
    late String taskId;
    await tester.runAsync(() async {
      final inbox = await writer().insert('lists', {'name': 'Inbox', 'is_inbox': true});
      childId = await writer().insert('tags', {'name': 'Errand', 'sort_order': 1});
      taskId = await writer().insert('tasks', {'list_id': inbox, 'title': 'Buy tea', 'tags': 'Errand'});
    });

    await tester.pumpWidget(app());
    await settle(tester);

    // Create a parent tag from the Tags header.
    await tester.ensureVisible(find.byKey(const Key('newTag')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('newTag')));
    await animate(tester);
    await saveName(tester, 'Life');
    final parent = (await tester.runAsync(
      () => (db.select(db.tags)..where((t) => t.name.equals('Life'))).getSingle(),
    ))!;

    // Colour the child tag.
    await openTagMenu(tester, childId, 'Colour');
    await tester.tap(find.byKey(Key('colour-${kItemColours.first}')));
    await animate(tester);
    await settle(tester);
    expect((await tester.runAsync(() => (db.select(db.tags)..where((t) => t.id.equals(childId))).getSingle()))!.color, kItemColours.first);

    // Nest Errand under Life (only Life + None are offered, not self).
    await openTagMenu(tester, childId, 'Nest under');
    expect(find.byKey(Key('pick-$childId')), findsNothing);
    await tester.tap(find.byKey(Key('pick-${parent.id}')));
    await animate(tester);
    await settle(tester);
    expect((await tester.runAsync(() => (db.select(db.tags)..where((t) => t.id.equals(childId))).getSingle()))!.parent, 'Life');

    // Child tile sits further right than its parent.
    final parentLeft = tester.getTopLeft(find.descendant(of: find.byKey(Key('tag-${parent.id}')), matching: find.text('Life'))).dx;
    final childLeft = tester.getTopLeft(find.descendant(of: find.byKey(Key('tag-$childId')), matching: find.text('Errand'))).dx;
    expect(childLeft, greaterThan(parentLeft));

    // Rename Errand -> Chores updates the task carrying it.
    await openTagMenu(tester, childId, 'Rename');
    await saveName(tester, 'Chores');
    expect((await tester.runAsync(() => (db.select(db.tags)..where((t) => t.id.equals(childId))).getSingle()))!.name, 'Chores');
    expect((await tester.runAsync(() => (db.select(db.tasks)..where((t) => t.id.equals(taskId))).getSingle()))!.tags, 'Chores');

    // Delete Chores asks confirmation, tombstones it, and removes it from the task.
    await openTagMenu(tester, childId, 'Delete');
    await tester.tap(find.descendant(of: find.byType(AlertDialog), matching: find.text('Delete')));
    await animate(tester);
    await settle(tester);
    expect((await tester.runAsync(() => (db.select(db.tags)..where((t) => t.id.equals(childId))).getSingle()))!.deleted, isTrue);
    expect((await tester.runAsync(() => (db.select(db.tasks)..where((t) => t.id.equals(taskId))).getSingle()))!.tags, '');

    await unmount(tester);
  });
}
