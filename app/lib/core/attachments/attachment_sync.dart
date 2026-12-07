import 'dart:io';

import '../sync/local_writer.dart';
import 'attachment_cache.dart';
import 'attachment_drive_backend.dart';
import 'attachment_utils.dart';

/// Uploads every live local attachment whose `drive_file_id` is still empty and updates the row with its Drive id
/// before the Sheet sync pushes metadata.
///
/// Returns how many files were uploaded in this pass. If a file is still missing from the local cache (e.g. cache was
/// wiped before upload completed), it is skipped without blocking the rest of sync.
Future<int> uploadPendingAttachments({
  required LocalWriter writer,
  required AttachmentDriveBackend drive,
  required AttachmentCache cache,
}) async {
  final rows = await writer.store.rowsById('attachments');
  var uploaded = 0;
  for (final row in rows.values) {
    if (row.fields['deleted'] == true) continue;
    final existingDriveId = (row.fields['drive_file_id'] as String?) ?? '';
    if (existingDriveId.isNotEmpty) continue;

    final name = (row.fields['name'] as String?) ?? 'attachment';
    final file = await cache.findCached(row.id, preferredName: name);
    if (file == null || !await file.exists()) continue;

    final mime = (row.fields['mime'] as String?) ?? inferMimeType(name);
    final length = await file.length();
    final driveId = await drive.uploadAttachment(
      attachmentId: row.id,
      name: name,
      mimeType: mime,
      length: length,
      openStream: file.openRead,
    );
    await writer.update('attachments', row.id, {
      'drive_file_id': driveId,
      'size': length,
    });
    uploaded++;
  }
  return uploaded;
}

/// Ensures [attachmentId] exists in [cache], downloading it from [drive] when missing.
Future<File> ensureAttachmentDownloaded({
  required String attachmentId,
  required String driveFileId,
  required String name,
  required AttachmentDriveBackend drive,
  required AttachmentCache cache,
}) async {
  final cached = await cache.findCached(attachmentId, preferredName: name);
  if (cached != null) return cached;
  if (driveFileId.isEmpty) {
    throw StateError('Attachment $attachmentId is not cached locally and has not been uploaded to Drive yet.');
  }
  final stream = await drive.downloadAttachment(driveFileId);
  return cache.writeFromStream(attachmentId, name, stream);
}
