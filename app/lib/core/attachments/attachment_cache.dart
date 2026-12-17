import 'dart:io';

import 'package:path/path.dart' as p;

import 'attachment_utils.dart';

/// Local disk cache for task attachments, stored at `<rootDir>/<attachmentId>/<safeName>`.
///
/// Keeping the attachment's filename and extension lets Windows and Android viewers open cached files with the
/// right application without colliding when two tasks attach files with the same name.
class AttachmentCache {
  AttachmentCache(this.rootDir);

  final Directory rootDir;

  /// The directory name an attachment id maps to.
  static String safeIdFor(String attachmentId) {
    final safeId = attachmentId.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
    if (safeId.isEmpty) throw ArgumentError.value(attachmentId, 'attachmentId', 'cannot be empty');
    return safeId;
  }

  Directory _dirFor(String attachmentId) => Directory(p.join(rootDir.path, safeIdFor(attachmentId)));

  /// Target file path for [attachmentId] and [name].
  File fileFor(String attachmentId, String name) => File(p.join(_dirFor(attachmentId).path, sanitizeAttachmentName(name)));

  /// Returns the cached file for [attachmentId] if present on disk, or null.
  Future<File?> findCached(String attachmentId, {String? preferredName}) async {
    if (preferredName != null && preferredName.isNotEmpty) {
      final preferred = fileFor(attachmentId, preferredName);
      if (await preferred.exists()) return preferred;
    }
    final dir = _dirFor(attachmentId);
    if (!await dir.exists()) return null;
    await for (final entity in dir.list()) {
      if (entity is File && !p.basename(entity.path).startsWith('.')) return entity;
    }
    return null;
  }

  /// Copies a picked file from [sourcePath] into the cache.
  Future<File> saveFromPath(String attachmentId, String name, String sourcePath) async {
    final target = fileFor(attachmentId, name);
    await target.parent.create(recursive: true);
    final part = File('${target.path}.part');
    await File(sourcePath).copy(part.path);
    return part.rename(target.path);
  }

  /// Writes [bytes] atomically into the cache via a `.part` temp file.
  Future<File> saveBytes(String attachmentId, String name, List<int> bytes) async {
    final target = fileFor(attachmentId, name);
    await target.parent.create(recursive: true);
    final part = File('${target.path}.part');
    await part.writeAsBytes(bytes, flush: true);
    if (await target.exists()) await target.delete();
    return part.rename(target.path);
  }

  /// Streams bytes atomically into the cache via a `.part` temp file.
  Future<File> writeFromStream(String attachmentId, String name, Stream<List<int>> stream) async {
    final target = fileFor(attachmentId, name);
    await target.parent.create(recursive: true);
    final part = File('${target.path}.part');
    final sink = part.openWrite();
    try {
      await for (final chunk in stream) {
        sink.add(chunk);
      }
      await sink.flush();
      await sink.close();
      if (await target.exists()) await target.delete();
      return await part.rename(target.path);
    } catch (_) {
      await sink.close();
      if (await part.exists()) await part.delete();
      rethrow;
    }
  }

  /// Copies a cached file when duplicating a task whose attachment is not yet uploaded to Drive.
  Future<void> copyCached(String fromAttachmentId, String toAttachmentId, String name) async {
    final existing = await findCached(fromAttachmentId, preferredName: name);
    if (existing == null) return;
    await saveFromPath(toAttachmentId, name, existing.path);
  }

  /// Deletes cached files for [attachmentId], if any.
  Future<void> remove(String attachmentId) async {
    final dir = _dirFor(attachmentId);
    if (await dir.exists()) await dir.delete(recursive: true);
  }
}
