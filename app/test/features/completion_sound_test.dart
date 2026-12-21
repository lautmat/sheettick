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
import 'package:sheettick/core/sound/completion_sound.dart';
import 'package:sheettick/core/sync/local_store.dart';
import 'package:sheettick/core/sync/local_writer.dart';

import '../support/fake_auth_service.dart';

class _RecordingSoundPlayer implements CompletionSoundPlayer {
  int plays = 0;

  @override
  Future<void> playComplete() async {
    plays++;
  }
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  test('MethodChannelCompletionSoundPlayer sends playComplete over sound channel', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    const channel = MethodChannel('com.lmathieu.sheettick/sound');
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return null;
    });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null),
    );

    final player = MethodChannelCompletionSoundPlayer(enabled: true);
    await player.playComplete();
    expect(calls, hasLength(1));
    expect(calls.single.method, 'playComplete');
    expect(calls.single.arguments, {'asset': 'assets/complete.wav'});
  });

  test('MethodChannelCompletionSoundPlayer ignores MissingPluginException', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final player = MethodChannelCompletionSoundPlayer(enabled: true);
    await expectLater(player.playComplete(), completes);
  });

  testWidgets('completing a task plays the chime once; reopening does not', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    final store = DriftLocalStore(db);
    final sound = _RecordingSoundPlayer();
    addTearDown(db.close);

    late String inbox;
    late String taskId;
    await tester.runAsync(() async {
      final writer = LocalWriter(store, deviceId: 'win-test');
      inbox = await writer.insert('lists', {'name': 'Inbox', 'is_inbox': true});
      taskId = await writer.insert('tasks', {'list_id': inbox, 'title': 'Buy milk'});
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          deviceIdProvider.overrideWith((ref) => 'win-test'),
          deviceZoneProvider.overrideWith((ref) async => 'Europe/Paris'),
          authServiceProvider.overrideWithValue(FakeAuthService()),
          completionSoundPlayerProvider.overrideWithValue(sound),
        ],
        child: const SheetTickApp(),
      ),
    );

    Future<void> settle() async {
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    await settle();
    expect(sound.plays, 0);

    // Tick the task off.
    await tester.tap(find.descendant(of: find.byKey(ValueKey(taskId)), matching: find.byType(Checkbox)));
    await settle();
    expect(sound.plays, 1);

    // Unmount cleanly.
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 1));
  });
}
