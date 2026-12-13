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

import '../support/fake_auth_service.dart';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late AppDatabase db;
  late DriftLocalStore store;
  LocalWriter writer() => LocalWriter(store, deviceId: 'mob-test');

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    store = DriftLocalStore(db);
  });

  tearDown(() => db.close());

  Widget app() {
    return ProviderScope(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        deviceIdProvider.overrideWith((ref) => 'mob-test'),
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

  testWidgets('narrow screen shows mobileNavBar and quickAddFab; quickAddFab sheet creates task', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final w = writer();
    await w.insert('lists', {'id': 'inbox', 'name': 'Inbox', 'is_inbox': true});

    await tester.pumpWidget(app());
    await settle(tester);

    expect(find.byKey(const Key('mobileNavBar')), findsOneWidget);
    expect(find.byKey(const Key('quickAddFab')), findsOneWidget);
    expect(find.byKey(const Key('navToday')), findsOneWidget);
    expect(find.byKey(const Key('navInbox')), findsOneWidget);
    expect(find.byKey(const Key('navLists')), findsOneWidget);
    expect(find.byKey(const Key('navSearch')), findsOneWidget);

    // Tapping quickAddFab opens bottom sheet and creates a task on submit.
    await tester.tap(find.byKey(const Key('quickAddFab')));
    await settle(tester);
    expect(find.byKey(const Key('quickAddSheetField')), findsOneWidget);

    await tester.enterText(find.byKey(const Key('quickAddSheetField')), 'Buy coffee');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await settle(tester);

    expect(find.byKey(const Key('quickAddSheetField')), findsNothing);
    expect(find.text('Buy coffee'), findsOneWidget);

    // navLists opens the drawer.
    await tester.tap(find.byKey(const Key('navLists')));
    await settle(tester);
    expect(find.byKey(const Key('smart-today')), findsOneWidget);

    await unmount(tester);
  });

  testWidgets('wide screen hides mobileNavBar and quickAddFab; detail title wraps and auto-saves', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final w = writer();
    await w.insert('lists', {'id': 'inbox', 'name': 'Inbox', 'is_inbox': true});
    await w.insert('tasks', {'id': 't1', 'list_id': 'inbox', 'title': 'Original title', 'sort_order': 1000});

    await tester.pumpWidget(app());
    await settle(tester);

    expect(find.byKey(const Key('mobileNavBar')), findsNothing);
    expect(find.byKey(const Key('quickAddFab')), findsNothing);

    await tester.tap(find.text('Original title'));
    await settle(tester);

    final titleField = tester.widget<TextField>(find.byKey(const Key('taskTitleField')));
    expect(titleField.maxLines, isNull);

    await tester.enterText(find.byKey(const Key('taskTitleField')), 'Auto-saved title');
    // Wait past the 1.5s debounce timer without closing the pane.
    await tester.pump(const Duration(milliseconds: 1600));
    await settle(tester);

    final row = await tester.runAsync(() => (db.select(db.tasks)..where((t) => t.id.equals('t1'))).getSingle());
    expect(row?.title, 'Auto-saved title');

    await unmount(tester);
  });
}
