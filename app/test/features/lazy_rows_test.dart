import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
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
import 'package:sheettick/core/tasks/task_order.dart';
import 'package:sheettick/features/inbox/list_rows.dart';
import 'package:sheettick/features/tasks/task_drag.dart' show DragAutoScroll;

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

  test('buildListRows emits descriptors for pinned, unsectioned, sections and completed without widgets', () {
    const ts = '2026-11-01T00:00:00Z';
    Task task(String id, {String? sectionId, String? pinnedAt, int status = 0}) => Task(
      id: id,
      listId: 'inbox',
      sectionId: sectionId,
      kind: 'TEXT',
      title: id,
      content: '',
      priority: 0,
      status: status,
      allDay: false,
      repeatFrom: 'DUE',
      constantAlert: false,
      tags: '',
      sortOrder: 1,
      pinnedAt: pinnedAt,
      createdAt: ts,
      updatedAt: ts,
      version: 1,
      device: 'win-test',
      deleted: false,
      dirty: false,
    );
    const sec = Section(
      id: 'sec-1',
      listId: 'inbox',
      name: 'Work',
      sortOrder: 1,
      collapsed: false,
      createdAt: ts,
      updatedAt: ts,
      version: 1,
      device: 'win-test',
      deleted: false,
      dirty: false,
    );

    final rows = buildListRows(
      [
        task('pinned', pinnedAt: ts),
        task('loose'),
        task('in-sec', sectionId: 'sec-1'),
        task('done', status: 2),
      ],
      [sec],
      listId: 'inbox',
      group: TaskGroup.none,
    );

    expect(rows.map((r) => r.runtimeType).toList(), [
      PinnedHeaderRow,
      TaskRow,
      NoSectionDropRow,
      TaskRow,
      SectionHeaderRow,
      TaskRow,
      EndDropRow,
      CompletedHeaderRow,
      TaskRow,
    ]);
  });

  testWidgets('5,000 tasks build lazily, scroll smoothly, and reorder without stalling', (tester) async {
    late String inbox;
    await tester.runAsync(() async {
      inbox = await writer().insert('lists', {'name': 'Inbox', 'is_inbox': true});
      const ts = '2026-11-01T00:00:00Z';
      await db.batch((b) {
        b.insertAll(db.tasks, [
          for (var i = 0; i < 5000; i++)
            TasksCompanion.insert(
              id: 't-$i',
              listId: Value(inbox),
              title: Value('Task $i'),
              sortOrder: Value(i.toDouble()),
              createdAt: ts,
              updatedAt: ts,
            ),
        ]);
      });
    });

    await tester.pumpWidget(app());
    await settle(tester);

    // Only the viewport and cacheExtent rows are built, not all 5,000 ListTiles.
    expect(find.descendant(of: find.byType(DragAutoScroll), matching: find.byType(ListTile)).evaluate().length, lessThan(30));
    expect(find.text('Task 0'), findsOneWidget);
    expect(find.text('Task 4999'), findsNothing);

    // Scroll deep into the list, verify later tasks materialize, then jump back to the top and reorder.
    final scrollable = tester.state<ScrollableState>(
      find.descendant(of: find.byType(DragAutoScroll), matching: find.byType(Scrollable)),
    );
    scrollable.position.jumpTo(40000);
    await tester.pump();
    expect(find.text('Task 0'), findsNothing);

    scrollable.position.jumpTo(0);
    await tester.pump();
    expect(find.text('Task 0'), findsOneWidget);
    expect(find.text('Task 2'), findsOneWidget);

    final start = tester.getCenter(find.byKey(const ValueKey('t-2')));
    final gesture = await tester.startGesture(start);
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 100));
    await gesture.moveBy(const Offset(0, 12));
    await tester.pump();
    await gesture.moveTo(tester.getCenter(find.byKey(const ValueKey('t-0'))));
    await tester.pump();
    await gesture.up();
    await settle(tester);

    expect(
      tester.getTopLeft(find.byKey(const ValueKey('t-2'))).dy,
      lessThan(tester.getTopLeft(find.byKey(const ValueKey('t-0'))).dy),
    );
    await unmount(tester);
  });
}
