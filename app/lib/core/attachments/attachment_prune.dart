import 'dart:io';

import 'package:path/path.dart' as p;

import '../sync/local_store.dart';
import '../sync/record.dart';
import 'attachment_cache.dart';

/// Deletes cached attachment files that no live attachment row uses, returning how many were removed.
///
/// - A tombstoned attachment row is dead: Undo only lasts seconds, so the cached files go once the tombstone is older
///   than [grace].
/// - A cache directory with no row at all is left over from an attach that was interrupted before its row was saved,
///   or from a row removed another way; it goes once it is older than [grace].
/// - An attachment whose task is in the Trash is kept: restoring the task brings its attachments back with it.
Future<int> pruneAttachmentCache({
  required LocalStore store,
  required AttachmentCache cache,
  DateTime? now,
  Duration grace = const Duration(hours: 24),
}) async {
  final root = cache.rootDir;
  if (!await root.exists()) return 0;
  final rows = await store.rowsById('attachments');
  final byDir = <String, LocalRow>{for (final row in rows.values) AttachmentCache.safeIdFor(row.id): row};
  final cutoff = (now ?? DateTime.now()).toUtc().subtract(grace);
  var removed = 0;
  await for (final entity in root.list()) {
    if (entity is! Directory) continue;
    final row = byDir[p.basename(entity.path)];
    final bool dead;
    if (row == null) {
      dead = (await entity.stat()).modified.toUtc().isBefore(cutoff);
    } else if (row.fields['deleted'] == true) {
      final deletedAt = DateTime.tryParse('${row.fields['updated_at']}');
      dead = deletedAt != null && deletedAt.toUtc().isBefore(cutoff);
    } else {
      dead = false;
    }
    if (!dead) continue;
    try {
      await entity.delete(recursive: true);
      removed++;
    } catch (_) {
      // A viewer may still have a file open; try again next time.
    }
  }
  return removed;
}
