import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sheettick/app.dart';
import 'package:sheettick/core/attachments/attachment_cache.dart';
import 'package:sheettick/core/attachments/attachment_input.dart';
import 'package:sheettick/core/attachments/attachment_drive_backend.dart';
import 'package:sheettick/core/auth/auth_controller.dart';
import 'package:sheettick/core/db/database.dart';
import 'package:sheettick/core/providers.dart';
import 'package:sheettick/core/sync/local_store.dart';
import 'package:sheettick/core/sync/local_writer.dart';
import 'package:sheettick/features/tasks/attachments_section.dart';

import '../support/fake_auth_service.dart';

// Valid 1x1 transparent PNG so Image.file decodes cleanly in widget tests.
final _samplePng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
);

class _FakeDrive implements AttachmentDriveBackend {
  final Map<String, List<int>> files = {};
  int downloads = 0;

  @override
  Future<Stream<List<int>>> downloadAttachment(String driveFileId) async {
    downloads++;
    return Stream.value(files[driveFileId]!);
  }

  @override
  Future<String> uploadAttachment({
    required String attachmentId,
    required String name,
    required String mimeType,
    required int length,
    required Stream<List<int>> Function() openStream,
  }) async => 'drv-$attachmentId';
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late AppDatabase db;
  late DriftLocalStore store;
  late Directory cacheDir;
  late AttachmentCache cache;
  late _FakeDrive drive;

  LocalWriter writer() => LocalWriter(store, deviceId: 'win-test');

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    store = DriftLocalStore(db);
    cacheDir = Directory.systemTemp.createTempSync('sheettick_widget_att_');
    cache = AttachmentCache(cacheDir);
    drive = _FakeDrive();
  });

  tearDown(() async {
    await db.close();
    if (cacheDir.existsSync()) cacheDir.deleteSync(recursive: true);
  });

  Future<String> seedInbox(WidgetTester tester) async {
    late String id;
    await tester.runAsync(() async {
      id = await writer().insert('lists', {'name': 'Inbox', 'is_inbox': true});
    });
    return id;
  }

  Future<String> addTask(WidgetTester tester, String listId, String title) async {
    late String id;
    await tester.runAsync(() async {
      id = await writer().insert('tasks', {'list_id': listId, 'title': title, 'sort_order': 1.0});
    });
    return id;
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  /// Waits up to ~5s of real async I/O + frame pumps for [finder] to match, preventing flakiness under heavy parallel test load.
  Future<void> settleUntil(WidgetTester tester, Finder finder) async {
    for (var i = 0; i < 100; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
      await tester.pump(const Duration(milliseconds: 50));
      if (finder.evaluate().isNotEmpty) break;
    }
    await settle(tester);
  }

  Future<void> unmount(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 1));
  }

  testWidgets('attaching, opening, and deleting with Undo on TaskDetailScreen', (tester) async {
    final inbox = await seedInbox(tester);
    await addTask(tester, inbox, 'Review contract');

    final opened = <({String path, String mimeType})>[];
    final sourcePdf = File('${cacheDir.path}${Platform.pathSeparator}source.pdf');
    await tester.runAsync(() => sourcePdf.writeAsBytes('PDF-DATA'.codeUnits));

    final pickedFiles = <PickedAttachment>[
      (name: 'contract.pdf', path: sourcePdf.path, bytes: null, openStream: null, size: 8),
      (name: 'photo.png', path: null, bytes: Uint8List.fromList(_samplePng), openStream: null, size: _samplePng.length),
    ];

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          deviceIdProvider.overrideWith((ref) => 'win-test'),
          authServiceProvider.overrideWithValue(FakeAuthService()),
          attachmentCacheProvider.overrideWith((_) async => cache),
          openAttachmentFileProvider.overrideWithValue((path, {required mimeType}) async {
            opened.add((path: path, mimeType: mimeType));
          }),
          pickAttachmentFilesProvider.overrideWithValue(() async => pickedFiles),
        ],
        child: const SheetTickApp(),
      ),
    );
    await settle(tester);

    // Initially no attachment indicator on task row.
    expect(find.byIcon(Icons.attach_file), findsNothing);

    await tester.tap(find.text('Review contract'));
    await settle(tester);

    await tester.ensureVisible(find.byKey(const Key('addAttachmentButton')));
    await tester.tap(find.byKey(const Key('addAttachmentButton')));
    await settleUntil(tester, find.text('photo.png'));

    expect(find.text('contract.pdf'), findsOneWidget);
    expect(find.text('photo.png'), findsOneWidget);
    expect(find.textContaining('Pending Drive upload'), findsNWidgets(2));

    // Tapping a PDF invokes the native file opener with the cached file and application/pdf.
    await tester.ensureVisible(find.text('contract.pdf'));
    await tester.tap(find.text('contract.pdf'));
    await settle(tester);
    expect(opened, hasLength(1));
    expect(opened.first.mimeType, 'application/pdf');
    expect(File(opened.first.path).existsSync(), isTrue);

    // Tapping an image opens the in-app full-screen preview with an Open externally button.
    await tester.ensureVisible(find.text('photo.png'));
    await tester.tap(find.text('photo.png'));
    await settle(tester);
    expect(find.byKey(const Key('imagePreviewOpenExternal')), findsOneWidget);
    await tester.tap(find.byKey(const Key('imagePreviewOpenExternal')));
    await settle(tester);
    expect(opened, hasLength(2));
    expect(opened.last.mimeType, 'image/png');
    await tester.tap(find.byTooltip('Back').last);
    await settle(tester);

    // Delete contract.pdf via menu and verify Undo restores it.
    final rows = (await tester.runAsync(() => db.select(db.attachments).get()))!;
    final pdfRow = rows.firstWhere((r) => r.name == 'contract.pdf');
    await tester.tap(find.byKey(Key('attachmentMenu-${pdfRow.id}')));
    await settle(tester);
    await tester.tap(find.text('Delete').last);
    await settle(tester);

    expect(find.text('contract.pdf'), findsNothing);
    await tester.tap(find.text('Undo'));
    await settle(tester);
    expect(find.text('contract.pdf'), findsOneWidget);

    // Return to Inbox and verify the task row shows the paperclip attachment badge.
    await tester.pageBack();
    await settle(tester);
    expect(find.byIcon(Icons.attach_file), findsOneWidget);

    await unmount(tester);
  });

  testWidgets('tapping a remote-only Drive attachment downloads and opens it', (tester) async {
    final inbox = await seedInbox(tester);
    final taskId = await addTask(tester, inbox, 'Remote report');
    drive.files['drv-remote-1'] = 'REMOTE-PDF'.codeUnits;
    const now = '2026-12-06T03:00:00Z';
    await tester.runAsync(
      () => db.into(db.attachments).insert(
        AttachmentsCompanion.insert(
          id: 'att-remote-1',
          createdAt: now,
          updatedAt: now,
          taskId: Value(taskId),
          driveFileId: const Value('drv-remote-1'),
          name: const Value('report.pdf'),
          mime: const Value('application/pdf'),
          size: const Value(10),
        ),
      ),
    );

    final opened = <String>[];
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          deviceIdProvider.overrideWith((ref) => 'win-test'),
          authServiceProvider.overrideWithValue(FakeAuthService()),
          attachmentCacheProvider.overrideWith((_) async => cache),
          attachmentDriveProvider.overrideWithValue(drive),
          openAttachmentFileProvider.overrideWithValue((path, {required mimeType}) async {
            opened.add(path);
          }),
        ],
        child: const SheetTickApp(),
      ),
    );
    await settle(tester);

    await tester.tap(find.text('Remote report'));
    await settle(tester);

    await tester.ensureVisible(find.text('report.pdf'));
    expect(find.text('report.pdf'), findsOneWidget);
    expect(find.textContaining('On Google Drive'), findsOneWidget);

    await tester.tap(find.text('report.pdf'));
    await settleUntil(tester, find.textContaining('Saved locally'));

    expect(drive.downloads, 1);
    expect(opened, hasLength(1));
    final bytes = (await tester.runAsync(() => File(opened.first).readAsBytes()))!;
    expect(bytes, 'REMOTE-PDF'.codeUnits);
    expect(find.textContaining('Saved locally'), findsOneWidget);

    await unmount(tester);
  });
}
