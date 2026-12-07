import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:sheettick/core/attachments/attachment_cache.dart';
import 'package:sheettick/core/attachments/attachment_drive_backend.dart';
import 'package:sheettick/core/attachments/attachment_sync.dart';
import 'package:sheettick/core/attachments/attachment_utils.dart';
import 'package:sheettick/core/sync/background_sync.dart';

import '../../support/fake_sheets_backend.dart';
import '../../support/test_device.dart';

class FakeAttachmentDriveBackend implements AttachmentDriveBackend {
  final Map<String, ({String name, String mimeType, List<int> bytes})> filesByDriveId = {};
  final Map<String, String> driveIdByAttachmentId = {};
  int uploadCalls = 0;
  int downloadCalls = 0;
  int _nextId = 1;

  @override
  Future<String> uploadAttachment({
    required String attachmentId,
    required String name,
    required String mimeType,
    required int length,
    required Stream<List<int>> Function() openStream,
  }) async {
    uploadCalls++;
    final existing = driveIdByAttachmentId[attachmentId];
    if (existing != null) return existing;
    final chunks = await openStream().expand((c) => c).toList();
    final driveId = 'drv-${_nextId++}';
    driveIdByAttachmentId[attachmentId] = driveId;
    filesByDriveId[driveId] = (name: name, mimeType: mimeType, bytes: chunks);
    return driveId;
  }

  @override
  Future<Stream<List<int>>> downloadAttachment(String driveFileId) async {
    downloadCalls++;
    final f = filesByDriveId[driveFileId] ?? (throw StateError('missing Drive file $driveFileId'));
    return Stream.value(f.bytes);
  }
}

class _DummyClient extends http.BaseClient {
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) => throw UnimplementedError();
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  group('attachment_utils', () {
    test('infers mime types and detects images/pdfs', () {
      expect(inferMimeType('receipt.PDF'), 'application/pdf');
      expect(inferMimeType('photo.jpeg'), 'image/jpeg');
      expect(inferMimeType('archive.unknown'), kDefaultAttachmentMime);
      expect(isImageAttachment('image/png', 'x.png'), isTrue);
      expect(isImageAttachment('application/octet-stream', 'photo.webp'), isTrue);
      expect(isImageAttachment('application/pdf', 'doc.pdf'), isFalse);
      expect(isPdfAttachment('application/pdf', 'doc.bin'), isTrue);
      expect(isPdfAttachment('application/octet-stream', 'DOC.PDF'), isTrue);
    });

    test('sanitizes filenames and formats sizes', () {
      expect(sanitizeAttachmentName('../dir/my:file?.pdf'), 'my_file_.pdf');
      expect(sanitizeAttachmentName('...'), 'attachment');
      expect(formatAttachmentSize(512), '512 B');
      expect(formatAttachmentSize(2048), '2 KB');
      expect(formatAttachmentSize(1572864), '1.5 MB');
    });
  });

  group('AttachmentCache', () {
    late Directory tempDir;
    late AttachmentCache cache;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('sheettick_cache_test_');
      cache = AttachmentCache(tempDir);
    });

    tearDown(() {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    test('stores, separates identical names by id, copies, and removes files', () async {
      final f1 = await cache.saveBytes('att-1', 'invoice.pdf', [1, 2, 3]);
      final f2 = await cache.saveBytes('att-2', 'invoice.pdf', [4, 5, 6, 7]);
      expect(f1.path, isNot(f2.path));
      expect(await f1.readAsBytes(), [1, 2, 3]);
      expect(await f2.readAsBytes(), [4, 5, 6, 7]);
      expect((await cache.findCached('att-1'))?.path, f1.path);

      await cache.copyCached('att-1', 'att-3', 'invoice.pdf');
      expect(await (await cache.findCached('att-3'))!.readAsBytes(), [1, 2, 3]);

      await cache.remove('att-1');
      expect(await cache.findCached('att-1'), isNull);
    });
  });

  group('Drive attachment upload, download & two-device sync', () {
    late Directory tempA;
    late Directory tempB;
    late AttachmentCache cacheA;
    late AttachmentCache cacheB;
    late FakeSheetsBackend sheets;
    late FakeAttachmentDriveBackend drive;
    late TestDevice pc;
    late TestDevice phone;

    setUp(() async {
      tempA = Directory.systemTemp.createTempSync('sheettick_a_');
      tempB = Directory.systemTemp.createTempSync('sheettick_b_');
      cacheA = AttachmentCache(tempA);
      cacheB = AttachmentCache(tempB);
      sheets = FakeSheetsBackend();
      drive = FakeAttachmentDriveBackend();
      pc = await TestDevice.create(sheets, id: 'win-0001');
      phone = await TestDevice.create(sheets, id: 'and-0002');
    });

    tearDown(() async {
      await pc.close();
      await phone.close();
      if (tempA.existsSync()) tempA.deleteSync(recursive: true);
      if (tempB.existsSync()) tempB.deleteSync(recursive: true);
    });

    test('pending attachments upload to Drive, sync metadata via Sheet, and download on second device', () async {
      final taskId = await pc.addTask('File taxes');
      final payload = 'PDF-BYTES-123'.codeUnits;
      await cacheA.saveBytes('att-1', 'tax-2026.pdf', payload);
      await pc.writer.insert('attachments', {
        'id': 'att-1',
        'task_id': taskId,
        'drive_file_id': '',
        'name': 'tax-2026.pdf',
        'mime': 'application/pdf',
        'size': 0,
      });

      // Deleted attachment without Drive id is never uploaded.
      await pc.writer.insert('attachments', {
        'id': 'att-del',
        'task_id': taskId,
        'drive_file_id': '',
        'name': 'ignored.txt',
        'mime': 'text/plain',
        'size': 1,
        'deleted': true,
      });

      final uploaded = await uploadPendingAttachments(writer: pc.writer, drive: drive, cache: cacheA);
      expect(uploaded, 1);
      expect(drive.uploadCalls, 1);
      final driveId = drive.driveIdByAttachmentId['att-1']!;
      expect((await pc.store.getRow('attachments', 'att-1'))!.fields['drive_file_id'], driveId);
      expect((await pc.store.getRow('attachments', 'att-1'))!.fields['size'], payload.length);

      // Re-running uploadPendingAttachments is a no-op once drive_file_id is saved.
      expect(await uploadPendingAttachments(writer: pc.writer, drive: drive, cache: cacheA), 0);

      await pc.sync();
      await phone.sync();

      final phoneRow = await phone.store.getRow('attachments', 'att-1');
      expect(phoneRow, isNotNull);
      expect(phoneRow!.fields['task_id'], taskId);
      expect(phoneRow.fields['drive_file_id'], driveId);
      expect(phoneRow.fields['name'], 'tax-2026.pdf');

      // Downloading on the second device pulls from Drive once, then hits cache.
      final downloaded = await ensureAttachmentDownloaded(
        attachmentId: 'att-1',
        driveFileId: driveId,
        name: 'tax-2026.pdf',
        drive: drive,
        cache: cacheB,
      );
      expect(await downloaded.readAsBytes(), payload);
      expect(drive.downloadCalls, 1);

      final cachedAgain = await ensureAttachmentDownloaded(
        attachmentId: 'att-1',
        driveFileId: driveId,
        name: 'tax-2026.pdf',
        drive: drive,
        cache: cacheB,
      );
      expect(cachedAgain.path, downloaded.path);
      expect(drive.downloadCalls, 1);
    });

    test('background sync uploads queued attachments before pushing to the Sheet', () async {
      final taskId = await phone.addTask('Receipt');
      await cacheB.saveBytes('att-bg', 'receipt.jpg', [9, 8, 7, 6]);
      await phone.writer.insert('attachments', {
        'id': 'att-bg',
        'task_id': taskId,
        'drive_file_id': '',
        'name': 'receipt.jpg',
        'mime': 'image/jpeg',
        'size': 4,
      });

      final outcome = await runBackgroundSync(
        db: phone.db,
        openClient: () async => _DummyClient(),
        backendFactory: (_) => sheets,
        driveFactory: (_) => drive,
        openCache: () async => cacheB,
        deviceIdPrefix: 'and',
        replanReminders: () async {},
      );
      expect(outcome, BackgroundSyncOutcome.synced);

      await pc.sync();
      final pcRow = await pc.store.getRow('attachments', 'att-bg');
      expect(pcRow, isNotNull);
      expect(pcRow!.fields['drive_file_id'], drive.driveIdByAttachmentId['att-bg']);
    });
  });
}
