import 'dart:io';

import 'package:drift/drift.dart' hide Column;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../core/attachments/attachment_cache.dart';
import '../../core/attachments/attachment_opener.dart';
import '../../core/attachments/attachment_sync.dart';
import '../../core/attachments/attachment_utils.dart';
import '../../core/db/database.dart';
import '../../core/providers.dart';
import '../common/undo.dart';

/// A file chosen from the platform file picker before it is saved into [AttachmentCache].
typedef PickedAttachment = ({
  String name,
  String? path,
  Uint8List? bytes,
  Stream<List<int>> Function()? openStream,
  int size,
});

/// Opens the platform file picker to choose one or more attachments. Overridable in widget tests.
final pickAttachmentFilesProvider = Provider<Future<List<PickedAttachment>> Function()>((ref) {
  return () async {
    final files = await FilePicker.pickFiles();
    return [
      for (final f in files)
        (
          name: f.name,
          path: f.path,
          bytes: null,
          openStream: f.readAsByteStream,
          size: f.lengthSync() ?? 0,
        ),
    ];
  };
});

/// Opens a cached local attachment with the platform viewer. Overridable in tests.
final openAttachmentFileProvider = Provider<Future<void> Function(String path, {required String mimeType})>(
  (ref) => openAttachmentFile,
);

/// Live (non-deleted) attachments belonging to [taskId], ordered by creation time.
final taskAttachmentsProvider = StreamProvider.family<List<Attachment>, String>((ref, taskId) {
  final db = ref.watch(appDatabaseProvider);
  final query = db.select(db.attachments)
    ..where((a) => a.taskId.equals(taskId) & a.deleted.equals(false))
    ..orderBy([(a) => OrderingTerm.asc(a.createdAt)]);
  return query.watch();
});

/// Attachments section on [TaskDetailScreen]: lets users attach images, PDFs, or arbitrary files stored in Google
/// Drive (`SheetTick Attachments`), preview images inline, open files natively, and remove attachments with Undo.
class AttachmentsSection extends ConsumerStatefulWidget {
  const AttachmentsSection({super.key, required this.task});

  final Task task;

  @override
  ConsumerState<AttachmentsSection> createState() => _AttachmentsSectionState();
}

class _AttachmentsSectionState extends ConsumerState<AttachmentsSection> {
  final Map<String, File> _cachedFiles = {};
  final Set<String> _loadingIds = {};
  final Set<String> _autoFetchAttempted = {};
  bool _picking = false;
  String? _checkedSignature;

  Future<void> _refreshCache(List<Attachment> items) async {
    if (items.isEmpty) {
      if (_cachedFiles.isNotEmpty && mounted) setState(_cachedFiles.clear);
      return;
    }
    final cache = await ref.read(attachmentCacheProvider.future);
    final drive = ref.read(attachmentDriveProvider);
    final next = <String, File>{};
    final toPrefetch = <Attachment>[];

    for (final item in items) {
      final cached = await cache.findCached(item.id, preferredName: item.name);
      if (cached != null) {
        next[item.id] = cached;
      } else if (isImageAttachment(item.mime, item.name) &&
          item.driveFileId.isNotEmpty &&
          drive != null &&
          _autoFetchAttempted.add(item.id)) {
        toPrefetch.add(item);
      }
    }

    if (!mounted) return;
    setState(() => _cachedFiles
      ..clear()
      ..addAll(next));

    for (final item in toPrefetch) {
      try {
        final file = await ensureAttachmentDownloaded(
          attachmentId: item.id,
          driveFileId: item.driveFileId,
          name: item.name,
          drive: drive!,
          cache: cache,
        );
        if (!mounted) return;
        setState(() => _cachedFiles[item.id] = file);
      } catch (_) {
        // Leave remote-only; the user can tap again to download and see any error.
      }
    }
  }

  Future<void> _pickAndAttach() async {
    if (_picking) return;
    setState(() => _picking = true);
    try {
      final picked = await ref.read(pickAttachmentFilesProvider)();
      if (picked.isEmpty) return;

      final cache = await ref.read(attachmentCacheProvider.future);
      for (final file in picked) {
        final name = sanitizeAttachmentName(file.name);
        final id = const Uuid().v4();
        File? stored;
        if (file.path != null && file.path!.isNotEmpty) {
          stored = await cache.saveFromPath(id, name, file.path!);
        } else if (file.openStream != null) {
          stored = await cache.writeFromStream(id, name, file.openStream!());
        } else if (file.bytes != null) {
          stored = await cache.saveBytes(id, name, file.bytes!);
        }
        if (stored == null) continue;

        final size = await stored.length();
        final mime = inferMimeType(name);
        await changeWithUndo<String>(
          ref,
          'Attachment added',
          const [],
          (writer) => writer.insert('attachments', {
            'id': id,
            'task_id': widget.task.id,
            'drive_file_id': '',
            'name': name,
            'mime': mime,
            'size': size > 0 ? size : file.size,
          }),
          created: (insertedId) => [(tab: 'attachments', id: insertedId)],
        );
        if (mounted) {
          setState(() => _cachedFiles[id] = stored!);
        }
      }
    } catch (e) {
      if (mounted) _showError('Could not attach file: $e');
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  Future<File?> _ensureLocalFile(Attachment item) async {
    final existing = _cachedFiles[item.id];
    if (existing != null && await existing.exists()) return existing;

    final cache = await ref.read(attachmentCacheProvider.future);
    final cached = await cache.findCached(item.id, preferredName: item.name);
    if (cached != null) {
      if (mounted) setState(() => _cachedFiles[item.id] = cached);
      return cached;
    }

    if (item.driveFileId.isEmpty) {
      _showError('File is no longer cached on this device and has not finished uploading yet.');
      return null;
    }
    final drive = ref.read(attachmentDriveProvider);
    if (drive == null) {
      _showError('Sign in to download attachments from Google Drive.');
      return null;
    }

    setState(() => _loadingIds.add(item.id));
    try {
      final downloaded = await ensureAttachmentDownloaded(
        attachmentId: item.id,
        driveFileId: item.driveFileId,
        name: item.name,
        drive: drive,
        cache: cache,
      );
      if (mounted) setState(() => _cachedFiles[item.id] = downloaded);
      return downloaded;
    } catch (e) {
      if (mounted) _showError('Could not download ${item.name}: $e');
      return null;
    } finally {
      if (mounted) setState(() => _loadingIds.remove(item.id));
    }
  }

  Future<void> _open(Attachment item, {bool externalOnly = false}) async {
    if (_loadingIds.contains(item.id)) return;
    final file = await _ensureLocalFile(item);
    if (file == null || !mounted) return;

    if (!externalOnly && isImageAttachment(item.mime, item.name)) {
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => _ImagePreviewDialog(
          file: file,
          name: item.name,
          onOpenExternal: () => _openExternal(file.path, item.mime),
        ),
      );
      return;
    }
    await _openExternal(file.path, item.mime);
  }

  Future<void> _openExternal(String path, String mimeType) async {
    try {
      await ref.read(openAttachmentFileProvider)(path, mimeType: mimeType);
    } catch (e) {
      if (mounted) _showError('$e');
    }
  }

  Future<void> _remove(Attachment item) async {
    await changeWithUndo<void>(
      ref,
      'Attachment removed',
      [(tab: 'attachments', id: item.id)],
      (writer) => writer.delete('attachments', item.id),
    );
  }

  void _showError(String message) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final items = ref.watch(taskAttachmentsProvider(widget.task.id)).value ?? const <Attachment>[];
    final signature = [for (final a in items) '${a.id}:${a.driveFileId}:${a.name}'].join('|');
    if (signature != _checkedSignature) {
      _checkedSignature = signature;
      Future.microtask(() {
        if (mounted) _refreshCache(items);
      });
    }

    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;

    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(left: 12),
                  child: Text(
                    items.isEmpty ? 'Attachments' : 'Attachments (${items.length})',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelMedium?.copyWith(color: muted),
                  ),
                ),
              ),
              TextButton.icon(
                key: const Key('addAttachmentButton'),
                onPressed: _picking ? null : _pickAndAttach,
                icon: _picking
                    ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.attach_file, size: 18),
                label: const Text('Attach file'),
              ),
            ],
          ),
          for (final item in items)
            _AttachmentRow(
              item: item,
              cachedFile: _cachedFiles[item.id],
              loading: _loadingIds.contains(item.id),
              onTap: () => _open(item),
              onOpenExternal: () => _open(item, externalOnly: true),
              onDelete: () => _remove(item),
            ),
        ],
      ),
    );
  }
}

class _AttachmentRow extends StatelessWidget {
  const _AttachmentRow({
    required this.item,
    required this.cachedFile,
    required this.loading,
    required this.onTap,
    required this.onOpenExternal,
    required this.onDelete,
  });

  final Attachment item;
  final File? cachedFile;
  final bool loading;
  final VoidCallback onTap;
  final VoidCallback onOpenExternal;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    final isImage = isImageAttachment(item.mime, item.name);
    final isPdf = isPdfAttachment(item.mime, item.name);
    final statusLabel = item.driveFileId.isEmpty
        ? 'Pending Drive upload'
        : (cachedFile != null ? 'Saved locally' : 'On Google Drive');

    Widget leading;
    if (loading) {
      leading = const SizedBox(
        width: 40,
        height: 40,
        child: Center(child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))),
      );
    } else if (isImage && cachedFile != null) {
      leading = ClipRRect(
        borderRadius: BorderRadius.circular(6),
        child: Image.file(
          cachedFile!,
          width: 40,
          height: 40,
          fit: BoxFit.cover,
          errorBuilder: (_, _, _) => Icon(Icons.image_outlined, color: muted),
        ),
      );
    } else {
      leading = SizedBox(
        width: 40,
        height: 40,
        child: Icon(
          isPdf
              ? Icons.picture_as_pdf_outlined
              : (isImage ? Icons.image_outlined : Icons.insert_drive_file_outlined),
          color: isPdf ? theme.colorScheme.error : muted,
        ),
      );
    }

    return ListTile(
      key: Key('attachmentRow-${item.id}'),
      contentPadding: const EdgeInsets.only(left: 12, right: 4),
      leading: leading,
      title: Text(item.name, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        '${formatAttachmentSize(item.size)} · $statusLabel',
        style: theme.textTheme.bodySmall?.copyWith(color: muted),
      ),
      onTap: onTap,
      trailing: PopupMenuButton<String>(
        key: Key('attachmentMenu-${item.id}'),
        tooltip: 'Attachment options',
        onSelected: (value) {
          if (value == 'open') {
            onTap();
          } else if (value == 'external') {
            onOpenExternal();
          } else if (value == 'delete') {
            onDelete();
          }
        },
        itemBuilder: (_) => [
          const PopupMenuItem(value: 'open', child: Text('Open')),
          if (isImage) const PopupMenuItem(value: 'external', child: Text('Open externally')),
          const PopupMenuItem(value: 'delete', child: Text('Delete')),
        ],
      ),
    );
  }
}

class _ImagePreviewDialog extends StatelessWidget {
  const _ImagePreviewDialog({
    required this.file,
    required this.name,
    required this.onOpenExternal,
  });

  final File file;
  final String name;
  final VoidCallback onOpenExternal;

  @override
  Widget build(BuildContext context) {
    return Dialog.fullscreen(
      child: Scaffold(
        appBar: AppBar(
          title: Text(name, overflow: TextOverflow.ellipsis),
          actions: [
            IconButton(
              key: const Key('imagePreviewOpenExternal'),
              tooltip: 'Open externally',
              icon: const Icon(Icons.open_in_new),
              onPressed: onOpenExternal,
            ),
          ],
        ),
        body: Center(
          child: InteractiveViewer(
            minScale: 0.5,
            maxScale: 5,
            child: Image.file(
              file,
              fit: BoxFit.contain,
              errorBuilder: (_, error, _) => Padding(
                padding: const EdgeInsets.all(24),
                child: Text('Could not preview image: $error'),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
