import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/attachments/attachment_sync.dart';
import '../../core/attachments/attachment_utils.dart';
import '../../core/db/database.dart';
import '../../core/providers.dart';
import '../../core/tasks/note_attachments.dart';
import 'attachments_section.dart';

/// The inline preview of an attachment reference while the notes are being edited: the image itself for an image
/// attachment (or a file chip with its name), shown from the local attachment cache and downloaded from Drive once if
/// this device only has the metadata.
class NoteAttachmentInline extends ConsumerStatefulWidget {
  const NoteAttachmentInline({super.key, required this.ref});

  static Key keyFor(String attachmentId) => ValueKey('noteInlineAttachment-$attachmentId');

  final NoteAttachmentRef ref;

  @override
  ConsumerState<NoteAttachmentInline> createState() => _NoteAttachmentInlineState();
}

class _NoteAttachmentInlineState extends ConsumerState<NoteAttachmentInline> {
  File? _file;
  String? _loadingKey;
  String? _failedKey;

  Future<void> _load(Attachment item) async {
    final key = _keyOf(item);
    if (_loadingKey == key || _failedKey == key) return;
    _loadingKey = key;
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
        setState(() => _failedKey = key);
      }
    } catch (_) {
      if (mounted) setState(() => _failedKey = key);
    }
  }

  static String _keyOf(Attachment item) => '${item.id}:${item.driveFileId}:${item.name}';

  Widget _chip(BuildContext context, {required IconData icon, required String label, String? subtitle}) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: scheme.outlineVariant),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 16, color: scheme.onSurfaceVariant),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurface),
              ),
            ),
            if (subtitle != null) ...[
              const SizedBox(width: 6),
              Text(subtitle, style: theme.textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant)),
            ],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final attachment = ref.watch(attachmentByIdProvider(widget.ref.id)).value;
    final isImage = attachment != null && isImageAttachment(attachment.mime, attachment.name);
    if (attachment == null || !isImage) {
      if (widget.ref.image) {
        return _chip(context, icon: Icons.image_outlined, label: widget.ref.label.isEmpty ? 'image' : widget.ref.label);
      }
      return _chip(context, icon: Icons.attach_file, label: widget.ref.label);
    }
    final file = _file;
    if (file == null || !file.existsSync()) {
      final key = _keyOf(attachment);
      if (_loadingKey != key && _failedKey != key) {
        Future.microtask(() {
          if (mounted) _load(attachment);
        });
      }
      if (_failedKey == key) {
        return _chip(context, icon: Icons.image_outlined, label: attachment.name, subtitle: 'not downloaded');
      }
      return _chip(context, icon: Icons.image_outlined, label: attachment.name, subtitle: 'loading…');
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(6),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 240, maxHeight: 160),
          child: Image.file(
            file,
            fit: BoxFit.contain,
            errorBuilder: (_, _, _) => _chip(context, icon: Icons.image_outlined, label: attachment.name),
          ),
        ),
      ),
    );
  }
}
