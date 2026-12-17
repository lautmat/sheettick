import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../core/attachments/attachment_input.dart';
import '../../core/attachments/attachment_utils.dart';
import '../../core/providers.dart';
import '../common/undo.dart';

/// An attachment row made by [addAttachments].
typedef AddedAttachment = ({String id, String name, String mime});

/// Saves [picked] files into the attachment cache and adds them to [taskId] as one undoable change.
///
/// Shared by the Attach button, pasted clipboard files/images and keyboard-inserted images. Files that cannot be
/// written to the cache are skipped; the rest are added.
Future<List<AddedAttachment>> addAttachments(
  WidgetRef ref, {
  required String taskId,
  required List<PickedAttachment> picked,
  String? label,
}) async {
  if (picked.isEmpty) return const [];
  final cache = await ref.read(attachmentCacheProvider.future);
  final rows = <({String id, String name, String mime, int size})>[];
  for (final file in picked) {
    final name = sanitizeAttachmentName(withMimeExtension(file.name, inferMimeType(file.name)));
    final id = const Uuid().v4();
    File? stored;
    try {
      if (file.path != null && file.path!.isNotEmpty) {
        stored = await cache.saveFromPath(id, name, file.path!);
      } else if (file.openStream != null) {
        stored = await cache.writeFromStream(id, name, file.openStream!());
      } else if (file.bytes != null) {
        stored = await cache.saveBytes(id, name, file.bytes!);
      }
    } catch (_) {
      stored = null;
    }
    if (stored == null) continue;
    final size = await stored.length();
    final mime = inferMimeType(name);
    rows.add((id: id, name: name, mime: mime, size: size > 0 ? size : file.size));
  }
  if (rows.isEmpty) return const [];

  await changeWithUndo<List<AddedAttachment>>(
    ref,
    label ?? (rows.length == 1 ? 'Attachment added' : 'Attachments added'),
    const [],
    (writer) async {
      for (final r in rows) {
        await writer.insert('attachments', {
          'id': r.id,
          'task_id': taskId,
          'drive_file_id': '',
          'name': r.name,
          'mime': r.mime,
          'size': r.size,
        });
      }
      return [for (final r in rows) (id: r.id, name: r.name, mime: r.mime)];
    },
    created: (_) => [for (final r in rows) (tab: 'attachments', id: r.id)],
  );
  return [for (final r in rows) (id: r.id, name: r.name, mime: r.mime)];
}
