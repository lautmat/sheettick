import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sheettick/app.dart';
import 'package:sheettick/core/attachments/attachment_cache.dart';
import 'package:sheettick/core/attachments/attachment_input.dart';
import 'package:sheettick/core/attachments/drop_files_bridge.dart';
import 'package:sheettick/core/auth/auth_controller.dart';
import 'package:sheettick/core/db/database.dart';
import 'package:sheettick/core/providers.dart';
import 'package:sheettick/core/sync/local_store.dart';
import 'package:sheettick/core/sync/local_writer.dart';

import '../support/fake_auth_service.dart';

class _FakeDropBridge implements DropFilesBridge {
  final _updates = StreamController<List<PickedAttachment>>.broadcast();
  List<PickedAttachment>? pending;

  void drop(List<PickedAttachment> files) => _updates.add(files);

  @override
  Future<List<PickedAttachment>> takePending() async {
    final next = pending ?? const [];
    pending = null;
    return next;
  }

  @override
  Stream<List<PickedAttachment>> get updates => _updates.stream;
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late AppDatabase db;
  late DriftLocalStore store;
  late Directory cacheDir;
  late AttachmentCache cache;
  LocalWriter writer() => LocalWriter(store, deviceId: 'win-test');

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    store = DriftLocalStore(db);
    cacheDir = Directory.systemTemp.createTempSync('sheettick_drop_');
    cache = AttachmentCache(cacheDir);
  });

  tearDown(() async {
    await db.close();
    if (cacheDir.existsSync()) cacheDir.deleteSync(recursive: true);
  });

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

  Future<String> seedInbox(WidgetTester tester) async {
    late String id;
    await tester.runAsync(() async {
      id = await writer().insert('lists', {'name': 'Inbox', 'is_inbox': true});
    });
    return id;
  }

  Widget app(_FakeDropBridge bridge) => ProviderScope(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      deviceIdProvider.overrideWith((ref) => 'win-test'),
      authServiceProvider.overrideWithValue(FakeAuthService()),
      attachmentCacheProvider.overrideWith((_) async => cache),
      dropFilesBridgeProvider.overrideWithValue(bridge),
    ],
    child: const SheetTickApp(),
  );

  Future<void> boot(WidgetTester tester, _FakeDropBridge bridge) async {
    final inbox = await seedInbox(tester);
    await tester.runAsync(() async {
      await writer().insert('tasks', {'list_id': inbox, 'title': 'Drop target'});
    });
    await tester.pumpWidget(app(bridge));
    await settle(tester);
    await tester.tap(find.text('Drop target'));
    await settle(tester);
  }

  testWidgets('files dropped on the window attach to the open task and are referenced in its notes', (tester) async {
    final bridge = _FakeDropBridge();
    await boot(tester, bridge);
    final source = File('${cacheDir.path}${Platform.pathSeparator}photo.png');
    await tester.runAsync(() => source.writeAsBytes([1, 2, 3, 4]));

    bridge.drop([(name: 'photo.png', path: source.path, bytes: null, openStream: null, size: 4)]);
    await settle(tester);
    await tester.pump(const Duration(milliseconds: 1600));
    await settle(tester);

    final rows = (await tester.runAsync(() => db.select(db.attachments).get()))!;
    expect(rows, hasLength(1));
    final att = rows.single;
    expect(att.name, 'photo.png');
    expect(att.mime, 'image/png');
    expect(await tester.runAsync(() => cache.findCached(att.id, preferredName: att.name)), isNotNull);

    final task = (await tester.runAsync(() => db.select(db.tasks).getSingle()))!;
    expect(task.content, '![photo.png](attachment:${att.id})');
    // The editor is open with the dropped image drawn inline.
    expect(find.byKey(const Key('taskNotesField')), findsOneWidget);
    await unmount(tester);
  });

  testWidgets('a drop with no task open says how to use it and attaches nothing', (tester) async {
    final bridge = _FakeDropBridge();
    final inbox = await seedInbox(tester);
    await tester.runAsync(() async {
      await writer().insert('tasks', {'list_id': inbox, 'title': 'Drop target'});
    });
    await tester.pumpWidget(app(bridge));
    await settle(tester);
    final source = File('${cacheDir.path}${Platform.pathSeparator}doc.pdf');
    await tester.runAsync(() => source.writeAsBytes('PDF'.codeUnits));
    bridge.drop([(name: 'doc.pdf', path: source.path, bytes: null, openStream: null, size: 3)]);
    await settle(tester);
    expect(find.text('Open a task to attach the dropped files to it.'), findsOneWidget);
    expect((await tester.runAsync(() => db.select(db.attachments).get()))!, isEmpty);
    await unmount(tester);
  });
}
