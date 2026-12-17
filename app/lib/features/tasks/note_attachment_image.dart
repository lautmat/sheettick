import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/attachments/attachment_sync.dart';
import '../../core/attachments/attachment_utils.dart';
import '../../core/db/database.dart';
import '../../core/providers.dart';
import 'attachments_section.dart';

/// An image referenced from a task's notes as `![alt](attachment:<id>)`, shown from the local attachment cache.
///
/// The attachment is an ordinary row (cached on the device, uploaded to Drive by sync). When this device only has the
/// Drive id, the image is downloaded on first display. Anything that is not a live image attachment (deleted, not
/// synced, not an image) falls back to the same `[image: alt]` text used for remote note images.
class NoteAttachmentImage extends ConsumerStatefulWidget {
  const NoteAttachmentImage({super.key, required this.attachmentId, this.alt});

  final String attachmentId;
  final String? alt;

  @override
  ConsumerState<NoteAttachmentImage> createState() => _NoteAttachmentImageState();
}

class _NoteAttachmentImageState extends ConsumerState<NoteAttachmentImage> {
  File? _file;
  String? _loadingId;
  String? _failedId;

  Future<void> _load(Attachment item) async {
    final key = '${item.id}:${item.driveFileId}';
    if (_loadingId == key || _failedId == key || _file != null) return;
    _loadingId = key;
    try {
      final cache = await ref.read(attachmentCacheProvider.future);
      var file = await cache.findCached(item.id, preferredName: item.name);
      if (file == null && item.driveFileId.isNotEmpty) {
        final drive = ref.read(attachmentDriveProvider);
        if (drive != null) {
          file = await ensureAttachmentDownloaded(
            attachmentId: item.id,
            driveFileId: item.driveFileId,
            name: item.name,
            drive: drive,
            cache: cache,
          );
        }
      }
      if (!mounted) return;
      if (file != null) {
        setState(() => _file = file);
      } else {
        setState(() => _failedId = key);
      }
    } catch (_) {
      if (mounted) setState(() => _failedId = key);
    }
  }

  Widget _placeholder(BuildContext context) {
    final theme = Theme.of(context);
    final alt = widget.alt ?? '';
    return Text(
      alt.isEmpty ? '[image]' : '[image: $alt]',
      style: TextStyle(color: theme.colorScheme.onSurfaceVariant, fontStyle: FontStyle.italic),
    );
  }

  @override
  Widget build(BuildContext context) {
    final attachment = ref.watch(attachmentByIdProvider(widget.attachmentId)).value;
    if (attachment == null || !isImageAttachment(attachment.mime, attachment.name)) {
      return _placeholder(context);
    }
    final file = _file;
    if (file == null || !file.existsSync()) {
      final key = '${attachment.id}:${attachment.driveFileId}';
      if (_loadingId != key && _failedId != key) {
        Future.microtask(() {
          if (mounted) _load(attachment);
        });
      }
      if (_failedId == key) return _placeholder(context);
      return SizedBox(
        height: 24,
        width: 24,
        child: Center(child: SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360, maxHeight: 360),
          child: Image.file(
            file,
            fit: BoxFit.contain,
            errorBuilder: (_, _, _) => _placeholder(context),
          ),
        ),
      ),
    );
  }
}
