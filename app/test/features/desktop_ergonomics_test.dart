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
import 'package:sheettick/features/tasks/task_pane_providers.dart';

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
        deviceZoneProvider.overrideWith((ref) async => 'UTC'),
        authServiceProvider.overrideWithValue(FakeAuthService()),
      ],
      child: const SheetTickApp(),
    );
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> unmount(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 1));
  }

  testWidgets('dragging sidebar and task pane splitters resizes panes and persists to device_state', (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final w = writer();
    await w.insert('lists', {'id': 'inbox', 'name': 'Inbox', 'is_inbox': true});
    await w.insert('tasks', {'id': 't1', 'list_id': 'inbox', 'title': 'Resizable task', 'sort_order': 1000});

    await tester.pumpWidget(app());
    await settle(tester);

    await tester.tap(find.text('Resizable task'));
    await settle(tester);

    final splitter = find.byKey(const Key('sidebarSplitter'));
    expect(splitter, findsOneWidget);
    await tester.drag(splitter, const Offset(40, 0));
    await settle(tester);

    final savedSidebar = await tester.runAsync(() => db.getDeviceState(DeviceStateKeys.sidebarWidth));
    expect(savedSidebar, '320');

    final taskSplitter = find.byKey(const Key('taskPaneSplitter'));
    expect(taskSplitter, findsOneWidget);
    await tester.drag(taskSplitter, const Offset(-50, 0));
    await settle(tester);

    final savedPane = await tester.runAsync(() => db.getDeviceState(DeviceStateKeys.taskPaneWidth));
    expect(savedPane, '470');

    // Fresh container restores persisted widths.
    final container = ProviderContainer(overrides: [appDatabaseProvider.overrideWithValue(db)]);
    addTearDown(container.dispose);
    container.read(sidebarWidthProvider);
    container.read(taskPaneWidthProvider);
    await settle(tester);
    expect(container.read(sidebarWidthProvider), 320);
    expect(container.read(taskPaneWidthProvider), 470);

    await unmount(tester);
  });

  testWidgets('sidebar shows open/overdue counts and collapses folders', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final w = writer();
    await w.insert('folders', {'id': 'f1', 'name': 'Areas', 'sort_order': 1000});
    await w.insert('lists', {'id': 'inbox', 'name': 'Inbox', 'is_inbox': true});
    await w.insert('lists', {'id': 'work', 'name': 'Work', 'folder_id': 'f1', 'sort_order': 1000});
    await w.insert('tasks', {
      'id': 't-overdue',
      'list_id': 'work',
      'title': 'Overdue task',
      'due_at': '2020-01-01',
      'all_day': true,
      'sort_order': 1000,
    });

    await tester.pumpWidget(app());
    await settle(tester);

    expect(find.byKey(const Key('list-work')), findsOneWidget);
    final todayTile = find.byKey(const Key('smart-today'));
    expect(find.descendant(of: todayTile, matching: find.text('1')), findsNWidgets(2));

    await tester.tap(find.byKey(const Key('folderToggle-f1')));
    await settle(tester);
    expect(find.byKey(const Key('list-work')), findsNothing);

    await tester.tap(find.byKey(const Key('folderToggle-f1')));
    await settle(tester);
    expect(find.byKey(const Key('list-work')), findsOneWidget);

    await unmount(tester);
  });

  testWidgets('Ctrl+K opens command palette and jumps to matching list or task', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final w = writer();
    await w.insert('lists', {'id': 'inbox', 'name': 'Inbox', 'is_inbox': true});
    await w.insert('lists', {'id': 'work', 'name': 'Work', 'sort_order': 1000});
    await w.insert('tasks', {'id': 't1', 'list_id': 'work', 'title': 'Quarterly deck', 'sort_order': 1000});

    await tester.pumpWidget(app());
    await settle(tester);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyK);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyK);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await settle(tester);

    expect(find.byKey(const Key('commandPaletteField')), findsOneWidget);

    await tester.enterText(find.byKey(const Key('commandPaletteField')), 'Quarterly');
    await settle(tester);

    final taskResult = find.byKey(const Key('palette-task-t1'));
    expect(taskResult, findsOneWidget);
    await tester.tap(taskResult);
    await settle(tester);

    expect(find.byKey(const Key('commandPaletteField')), findsNothing);
    expect(find.byKey(const Key('taskPane')), findsOneWidget);

    await unmount(tester);
  });
}
