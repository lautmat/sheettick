import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sheettick/core/attachments/attachment_cache.dart';
import 'package:sheettick/core/attachments/attachment_prune.dart';
import 'package:sheettick/core/db/database.dart';
import 'package:sheettick/core/sync/local_store.dart';
import 'package:sheettick/core/sync/local_writer.dart';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late AppDatabase db;
  late DriftLocalStore store;
  late LocalWriter writer;
  late Directory cacheDir;
  late AttachmentCache cache;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    store = DriftLocalStore(db);
    writer = LocalWriter(store, deviceId: 'win-test', clock: () => DateTime.utc(2026, 12, 17, 12));
    cacheDir = Directory.systemTemp.createTempSync('sheettick_prune_');
    cache = AttachmentCache(cacheDir);
  });

  tearDown(() async {
    await db.close();
    if (cacheDir.existsSync()) cacheDir.deleteSync(recursive: true);
  });

  Future<String> addAttachment(String id, {Map<String, Object?> extra = const {}}) async {
    final taskId = await writer.insert('tasks', {'list_id': 'L', 'title': 't'});
    return writer.insert('attachments', {
      'id': id,
      'task_id': taskId,
      'name': '$id.png',
      'mime': 'image/png',
      'size': 3,
      ...extra,
    });
  }

  test('keeps live attachments and deletes tombstoned rows and orphan folders past the grace period', () async {
    final live = await addAttachment('live');
    await cache.saveBytes(live, 'live.png', [1, 2, 3]);

    final gone = await addAttachment('gone');
    await cache.saveBytes(gone, 'gone.png', [1, 2, 3]);
    await writer.delete('attachments', gone);

    // An orphan folder with no row at all (an attach interrupted before its row was saved).
    await cache.saveBytes('orphan', 'orphan.png', [1, 2, 3]);

    // Everything is fresh: nothing is deleted yet.
    final later = DateTime.utc(2026, 12, 17, 12, 5);
    expect(await pruneAttachmentCache(store: store, cache: cache, now: later), 0);
    expect(await cache.findCached(gone), isNotNull);
    expect(await cache.findCached('orphan'), isNotNull);

    // Past the grace period the tombstoned and orphan folders go; the live one stays.
    final muchLater = DateTime.utc(2026, 12, 18, 13);
    final modified = DateTime.utc(2026, 12, 17, 12);
    for (final f in [await cache.findCached(gone), await cache.findCached('orphan')]) {
      await f!.setLastModified(modified);
    }
    expect(await pruneAttachmentCache(store: store, cache: cache, now: muchLater), 2);
    expect(await cache.findCached(live), isNotNull);
    expect(await cache.findCached(gone), isNull);
    expect(await cache.findCached('orphan'), isNull);
  });

  test('keeps the cache of an attachment whose task is only in the Trash', () async {
    final taskId = await writer.insert('tasks', {'list_id': 'L', 'title': 't'});
    final id = await writer.insert('attachments', {
      'id': 'att-trash',
      'task_id': taskId,
      'name': 'shot.png',
      'mime': 'image/png',
      'size': 3,
    });
    await cache.saveBytes(id, 'shot.png', [1, 2, 3]);
    await writer.delete('tasks', taskId);

    expect(await pruneAttachmentCache(store: store, cache: cache, now: DateTime.utc(2027, 1, 1)), 0);
    expect(await cache.findCached(id), isNotNull);
  });

  test('does nothing when the cache directory does not exist yet', () async {
    final missing = AttachmentCache(Directory('${cacheDir.path}${Platform.pathSeparator}nope'));
    expect(await pruneAttachmentCache(store: store, cache: missing), 0);
  });
}
