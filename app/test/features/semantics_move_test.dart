import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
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

  Future<String> seedList(WidgetTester tester, String name, {bool isInbox = false}) async {
    late String id;
    await tester.runAsync(() async => id = await writer().insert('lists', {'name': name, 'is_inbox': isInbox}));
    return id;
  }

  Future<String> seedTask(WidgetTester tester, String title, [Map<String, Object?> fields = const {}]) async {
    late String id;
    await tester.runAsync(() async => id = await writer().insert('tasks', {'list_id': inbox, 'title': title, ...fields}));
    return id;
  }

  double top(WidgetTester tester, String id) => tester.getTopLeft(find.byKey(ValueKey(id))).dy;

  SemanticsNode semanticsOfTask(WidgetTester tester, String id) =>
      tester.getSemantics(find.descendant(of: find.byKey(ValueKey(id)), matching: find.byType(ListTile)));

  List<String> customActionLabels(SemanticsNode node) {
    final ids = node.getSemanticsData().customSemanticsActionIds;
    if (ids == null) return const [];
    return [for (final id in ids) CustomSemanticsAction.getAction(id)!.label!];
  }

  Future<void> performCustomAction(WidgetTester tester, SemanticsNode node, String label) async {
    final id = node.getSemanticsData().customSemanticsActionIds!.firstWhere(
      (id) => CustomSemanticsAction.getAction(id)?.label == label,
    );
    node.owner!.performAction(node.id, SemanticsAction.customAction, id);
    await settle(tester);
  }

  void expectOrder(WidgetTester tester, List<String> ids) {
    final tops = [for (final id in ids) top(tester, id)];
    for (var i = 1; i < tops.length; i++) {
      expect(tops[i - 1], lessThan(tops[i]));
    }
  }

  testWidgets('screen reader actions Move up, Move down and Move to list reorder, move and undo', (tester) async {
    final handle = tester.ensureSemantics();
    try {
      inbox = await seedList(tester, 'Inbox', isInbox: true);
      final work = await seedList(tester, 'Work');
      final a = await seedTask(tester, 'A', {'sort_order': 1.0});
      final b = await seedTask(tester, 'B', {'sort_order': 2.0});
      final c = await seedTask(tester, 'C', {'sort_order': 3.0});
      await tester.pumpWidget(app());
      await settle(tester);

      expect(customActionLabels(semanticsOfTask(tester, a)), unorderedEquals(['Move down', 'Move to list']));
      expect(customActionLabels(semanticsOfTask(tester, b)), unorderedEquals(['Move up', 'Move down', 'Move to list']));
      expect(customActionLabels(semanticsOfTask(tester, c)), unorderedEquals(['Move up', 'Move to list']));

      // Move B up before A, then Undo.
      await performCustomAction(tester, semanticsOfTask(tester, b), 'Move up');
      expectOrder(tester, [b, a, c]);
      await tester.tap(find.text('Undo'));
      await settle(tester);
      expectOrder(tester, [a, b, c]);

      // Move B down after C, then Undo.
      await performCustomAction(tester, semanticsOfTask(tester, b), 'Move down');
      expectOrder(tester, [a, c, b]);
      await tester.tap(find.text('Undo'));
      await settle(tester);
      expectOrder(tester, [a, b, c]);

      // Move B to Work, then Undo.
      await performCustomAction(tester, semanticsOfTask(tester, b), 'Move to list');
      await tester.tap(find.byKey(Key('moveTo-$work')));
      await settle(tester);
      expect(find.byKey(ValueKey(b)), findsNothing);
      await tester.tap(find.text('Undo'));
      await settle(tester);
      expect(find.byKey(ValueKey(b)), findsOneWidget);

      await unmount(tester);
    } finally {
      handle.dispose();
    }
  });

  testWidgets('subtasks omit move actions and non-manual lists omit reorder actions', (tester) async {
    final handle = tester.ensureSemantics();
    try {
      inbox = await seedList(tester, 'Inbox', isInbox: true);
      final parent = await seedTask(tester, 'Parent', {'sort_order': 1.0});
      final child = await seedTask(tester, 'Child', {'parent_id': parent, 'sort_order': 2.0});
      final second = await seedTask(tester, 'Second', {'sort_order': 3.0});
      await tester.pumpWidget(app());
      await settle(tester);

      expect(customActionLabels(semanticsOfTask(tester, child)), isEmpty);
      expect(customActionLabels(semanticsOfTask(tester, parent)), unorderedEquals(['Move down', 'Move to list']));
      expect(customActionLabels(semanticsOfTask(tester, second)), unorderedEquals(['Move up', 'Move to list']));

      await tester.runAsync(() => writer().update('lists', inbox, {'order_by': 'title'}));
      await settle(tester);
      expect(customActionLabels(semanticsOfTask(tester, parent)), ['Move to list']);
      expect(customActionLabels(semanticsOfTask(tester, second)), ['Move to list']);

      await unmount(tester);
    } finally {
      handle.dispose();
    }
  });
}
