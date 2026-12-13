import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sheettick/app.dart';
import 'package:sheettick/core/auth/auth_controller.dart';
import 'package:sheettick/core/db/database.dart';
import 'package:sheettick/core/providers.dart';
import 'package:sheettick/core/sync/local_store.dart';
import 'package:sheettick/core/sync/local_writer.dart';
import 'package:sheettick/core/theme/theme_choice.dart';
import 'package:sheettick/features/common/theme.dart';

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
    for (var i = 0; i < 12; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> unmount(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 1));
  }

  test('appTheme uses crisp neutral surfaces and respects AccentChoice', () {
    final light = appTheme(Brightness.light, accent: AccentChoice.emerald);
    expect(light.scaffoldBackgroundColor, const Color(0xFFFFFFFF));
    expect(light.colorScheme.surfaceContainerLow, const Color(0xFFF6F7F9));

    final dark = appTheme(Brightness.dark, accent: AccentChoice.rose);
    expect(dark.scaffoldBackgroundColor, const Color(0xFF16181D));
    expect(dark.colorScheme.surfaceContainerLow, const Color(0xFF1D2026));
  });

  testWidgets('hovering a task row reveals Today and Pin quick actions and right-click opens context menu', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1100, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.runAsync(() async {
      final w = writer();
      await w.insert('lists', {'id': 'l-inbox', 'name': 'Inbox', 'is_inbox': true});
      await w.insert('tasks', {
        'id': 't-hover',
        'list_id': 'l-inbox',
        'title': 'Review design',
        'tags': 'ui',
      });
    });

    await tester.pumpWidget(app());
    await settle(tester);

    expect(find.byKey(const Key('hoverToday-t-hover')), findsNothing);
    expect(find.byKey(const Key('hoverPin-t-hover')), findsNothing);

    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: Offset.zero);
    addTearDown(gesture.removePointer);
    await gesture.moveTo(tester.getCenter(find.text('Review design')));
    await settle(tester);

    expect(find.byKey(const Key('hoverToday-t-hover')), findsOneWidget);
    expect(find.byKey(const Key('hoverPin-t-hover')), findsOneWidget);

    await tester.tap(find.byKey(const Key('hoverPin-t-hover')));
    await settle(tester);

    final pinned = (await tester.runAsync(() => (db.select(db.tasks)..where((t) => t.id.equals('t-hover'))).getSingle()))!;
    expect(pinned.pinnedAt, isNotNull);

    // Right-click opens context menu with Duplicate / Unpin
    await tester.tapAt(tester.getCenter(find.text('Review design')), buttons: kSecondaryMouseButton);
    await settle(tester);
    expect(find.text('Unpin'), findsOneWidget);
    expect(find.text('Duplicate'), findsOneWidget);

    await tester.tap(find.text('Unpin'));
    await settle(tester);
    final unpinned = (await tester.runAsync(() => (db.select(db.tasks)..where((t) => t.id.equals('t-hover'))).getSingle()))!;
    expect(unpinned.pinnedAt, isNull);

    await unmount(tester);
  });
}
