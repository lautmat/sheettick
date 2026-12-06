import 'dart:async';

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
import 'package:sheettick/core/tasks/task_dates.dart';
import 'package:sheettick/features/share/share_providers.dart';

import '../support/fake_auth_service.dart';

class FakeShareBridge implements ShareBridge {
  FakeShareBridge({this.initial});

  RawSharePayload? initial;
  final _updates = StreamController<RawSharePayload>.broadcast();

  void emit(RawSharePayload payload) => _updates.add(payload);

  @override
  Future<RawSharePayload?> takeInitialShare() async {
    final next = initial;
    initial = null;
    return next;
  }

  @override
  Stream<RawSharePayload> get updates => _updates.stream;

  @override
  void dispose() => _updates.close();
}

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

  Widget app(FakeShareBridge bridge) {
    return ProviderScope(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        deviceIdProvider.overrideWith((ref) => 'win-test'),
        deviceZoneProvider.overrideWith((ref) async => zone),
        authServiceProvider.overrideWithValue(FakeAuthService()),
        shareBridgeProvider.overrideWithValue(bridge),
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

  testWidgets('cold-start shared URL prefills quick add, parses tokens, and stores link in notes', (tester) async {
    await tester.runAsync(() => writer().insert('lists', {'name': 'Inbox', 'is_inbox': true}));
    final bridge = FakeShareBridge(
      initial: (text: 'Read https://example.com/guide tomorrow #reading', subject: ''),
    );

    await tester.pumpWidget(app(bridge));
    await settle(tester);

    final field = tester.widget<TextField>(find.byKey(const Key('addTaskField')));
    expect(field.controller!.text, 'Read tomorrow #reading');
    expect(field.focusNode!.hasFocus, isTrue);
    expect(find.byKey(const Key('sharedNotesChip')), findsOneWidget);
    expect(find.textContaining('tomorrow'), findsWidgets);

    await tester.testTextInput.receiveAction(TextInputAction.done);
    await settle(tester);

    final task = (await tester.runAsync(() => db.select(db.tasks).getSingle()))!;
    final tomorrow = isoDay(dayOf(const TaskDates(zone: zone).wallOf(DateTime.now())).add(const Duration(days: 1)));
    expect(task.title, 'Read');
    expect(task.content, 'https://example.com/guide');
    expect(task.tags, 'reading');
    expect(task.dueAt, tomorrow);
    expect(find.byKey(const Key('sharedNotesChip')), findsNothing);

    await unmount(tester);
  });

  testWidgets('warm select-text share from Trash returns to list and prefills quick add', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.runAsync(() => writer().insert('lists', {'name': 'Inbox', 'is_inbox': true}));
    final bridge = FakeShareBridge();

    await tester.pumpWidget(app(bridge));
    await settle(tester);

    await tester.tap(find.byKey(const Key('smart-trash')));
    await settle(tester);
    expect(find.byKey(const Key('addTaskField')), findsNothing);

    bridge.emit((text: 'Book dentist !high', subject: ''));
    await settle(tester);

    final field = tester.widget<TextField>(find.byKey(const Key('addTaskField')));
    expect(field.controller!.text, 'Book dentist !high');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await settle(tester);

    final task = (await tester.runAsync(() => db.select(db.tasks).getSingle()))!;
    expect(task.title, 'Book dentist');
    expect(task.priority, 5);

    await unmount(tester);
  });
}
