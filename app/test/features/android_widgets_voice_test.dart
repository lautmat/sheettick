import 'dart:async';
import 'dart:convert';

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
import 'package:sheettick/features/android/android_bridge.dart';
import 'package:sheettick/features/android/android_widget_snapshot.dart';

import '../support/fake_auth_service.dart';

class _FakeAndroidBridge implements AndroidBridge {
  _FakeAndroidBridge({this.initial});

  AndroidLaunchAction? initial;
  final List<TodayWidgetSnapshot> snapshots = [];
  final _actions = StreamController<AndroidLaunchAction>.broadcast();

  void emit(AndroidLaunchAction action) => _actions.add(action);

  @override
  Future<void> updateTodayWidget(TodayWidgetSnapshot snapshot) async {
    snapshots.add(snapshot);
  }

  @override
  Future<AndroidLaunchAction?> takeInitialAction() async {
    final next = initial;
    initial = null;
    return next;
  }

  @override
  Stream<AndroidLaunchAction> get actions => _actions.stream;

  @override
  void dispose() => _actions.close();
}

class _FakeVoiceInput implements VoiceInputService {
  _FakeVoiceInput({required this.result});

  @override
  bool get isSupported => true;

  String? result;
  int calls = 0;

  @override
  Future<String?> captureSpeech() async {
    calls++;
    return result;
  }
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  const zone = 'Europe/Paris';

  late AppDatabase db;
  late DriftLocalStore store;
  LocalWriter writer() => LocalWriter(store, deviceId: 'and-test');

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    store = DriftLocalStore(db);
  });

  tearDown(() => db.close());

  Widget app({required _FakeAndroidBridge bridge, VoiceInputService? voice}) {
    return ProviderScope(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        deviceIdProvider.overrideWith((ref) => 'and-test'),
        deviceZoneProvider.overrideWith((ref) async => zone),
        authServiceProvider.overrideWithValue(FakeAuthService()),
        androidBridgeProvider.overrideWithValue(bridge),
        if (voice != null) voiceInputProvider.overrideWithValue(voice),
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

  test('buildTodayWidgetSnapshot includes overdue + today in Today order with compact subtitles', () async {
    final w = writer();
    await w.insert('lists', {'id': 'l-inbox', 'name': 'Inbox', 'is_inbox': true});
    await w.insert('lists', {'id': 'l-work', 'name': 'Work', 'is_inbox': false});

    final now = DateTime.utc(2026, 12, 7, 10, 0);
    await w.insert('tasks', {
      'id': 't-overdue',
      'list_id': 'l-work',
      'title': 'Renew passport',
      'priority': 5,
      ...TaskDates(due: DateTime.utc(2026, 12, 6), allDay: true, zone: zone).toFields(),
    });
    await w.insert('tasks', {
      'id': 't-today',
      'list_id': 'l-inbox',
      'title': 'Team standup',
      'priority': 3,
      ...TaskDates(due: DateTime.utc(2026, 12, 7, 15, 30), allDay: false, zone: zone).toFields(),
    });
    await w.insert('tasks', {
      'id': 't-tomorrow',
      'list_id': 'l-inbox',
      'title': 'Future task',
      'priority': 0,
      ...TaskDates(due: DateTime.utc(2026, 12, 8), allDay: true, zone: zone).toFields(),
    });

    final tasks = await db.select(db.tasks).get();
    final snap = buildTodayWidgetSnapshot(
      tasks,
      listNamesById: const {'l-inbox': 'Inbox', 'l-work': 'Work'},
      now: now,
      zone: zone,
    );

    expect(snap.totalCount, 2);
    expect(snap.items.map((e) => e.id).toList(), ['t-overdue', 't-today']);
    expect(snap.items[0].subtitle, 'Overdue · Work');
    expect(snap.items[0].priority, 5);
    expect(snap.items[1].subtitle, '15:30 · Inbox');

    final decoded = jsonDecode(snap.toJsonString()) as List<dynamic>;
    expect(decoded, hasLength(2));
  });

  testWidgets('Today widget snapshot updates dynamically and deep links open quick add, Today, and task detail', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final w = writer();
      await w.insert('lists', {'id': 'l-inbox', 'name': 'Inbox', 'is_inbox': true});
      final nowWall = const TaskDates(zone: zone).wallOf(DateTime.now());
      final dueToday = TaskDates(due: dayOf(nowWall), allDay: true, zone: zone).toFields();
      await w.insert('tasks', {
        'id': 't-1',
        'list_id': 'l-inbox',
        'title': 'Pay electricity bill',
        'priority': 3,
        ...dueToday,
      });
    });

    final bridge = _FakeAndroidBridge(
      initial: const AndroidLaunchAction(type: AndroidLaunchActionType.quickAdd),
    );
    await tester.pumpWidget(app(bridge: bridge));
    await settle(tester);

    expect(bridge.snapshots, isNotEmpty);
    expect(bridge.snapshots.last.items.map((e) => e.id), contains('t-1'));

    final field = tester.widget<TextField>(find.byKey(const Key('addTaskField')));
    expect(field.focusNode!.hasFocus, isTrue);

    bridge.emit(const AndroidLaunchAction(type: AndroidLaunchActionType.openToday));
    await settle(tester);
    expect(find.text('Pay electricity bill'), findsOneWidget);

    bridge.emit(const AndroidLaunchAction(type: AndroidLaunchActionType.openTask, taskId: 't-1'));
    await settle(tester);
    expect(find.byKey(const Key('taskTitleField')), findsOneWidget);

    await unmount(tester);
  });

  testWidgets('Voice quick add button fills transcript and voiceQuickAdd widget action triggers capture', (
    tester,
  ) async {
    await tester.runAsync(() => writer().insert('lists', {'name': 'Inbox', 'is_inbox': true}));
    final bridge = _FakeAndroidBridge();
    final voice = _FakeVoiceInput(result: 'Buy oat milk tomorrow #errands !high');

    await tester.pumpWidget(app(bridge: bridge, voice: voice));
    await settle(tester);

    await tester.tap(find.byKey(const Key('voiceAddButton')));
    await settle(tester);

    expect(voice.calls, 1);
    final field = tester.widget<TextField>(find.byKey(const Key('addTaskField')));
    expect(field.controller!.text, 'Buy oat milk tomorrow #errands !high');
    expect(find.byKey(const Key('quickAddPreview')), findsOneWidget);
    expect(find.textContaining('#errands'), findsWidgets);

    await tester.testTextInput.receiveAction(TextInputAction.done);
    await settle(tester);

    final saved = (await tester.runAsync(() => db.select(db.tasks).getSingle()))!;
    expect(saved.title, 'Buy oat milk');
    expect(saved.priority, 5);

    voice.result = 'Call Sam';
    bridge.emit(const AndroidLaunchAction(type: AndroidLaunchActionType.voiceQuickAdd));
    await settle(tester);

    expect(voice.calls, 2);
    expect(tester.widget<TextField>(find.byKey(const Key('addTaskField'))).controller!.text, 'Call Sam');

    await unmount(tester);
  });
}
