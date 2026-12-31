import 'dart:async';

import 'package:drift/drift.dart' hide Column;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/attachments/attachment_input.dart';
import '../../core/attachments/attachment_sync.dart';
import '../../core/attachments/attachment_utils.dart';
import '../../core/attachments/clipboard_bridge.dart';
import '../../core/providers.dart';
import '../../core/tasks/note_attachments.dart';
import '../../core/tasks/note_formatting.dart';
import '../../core/tasks/note_links.dart';
import '../../core/tasks/note_markdown.dart';
import 'attachment_actions.dart';
import 'attachments_section.dart';
import 'note_attachment_image.dart';

import 'task_notes_controller.dart';
export '../../core/tasks/note_attachments.dart' show noteAttachmentFileMarkdown, noteAttachmentImageMarkdown;

/// Opens [uri] in the browser or the mail app.
typedef LinkOpener = Future<bool> Function(Uri uri);

Future<bool> _openExternally(Uri uri) => launchUrl(uri, mode: LaunchMode.externalApplication);

/// A task's notes: rendered Markdown (headings, lists, links, bold, code, pasted images) while they are not being
/// edited, the raw text in a field while they are. Tapping the rendered notes starts editing; leaving the field
/// (tapping elsewhere) shows the rendered notes again. Empty notes show the field straight away. [controller] always
/// holds the raw Markdown, which is what is saved to the Sheet.
///
/// Only web and mail links open (see [safeNoteLink]), and remote images are not fetched: a note comes from the
/// Sheet, so what is in it is not trusted to load anything. An image shows its description instead. Images pasted into
/// the notes are different: they are the task's own attachments (`attachment:<id>`), stored locally and in Drive, and
/// are shown from the local cache.
///
/// Pasting into the field (Ctrl+V, the long-press Paste button, or the keyboard's image insertion) also takes images
/// and copied files from the system clipboard: they are attached to the task and an `attachment:` Markdown reference is
/// inserted at the caret. Plain text pastes as text.
class TaskNotesField extends ConsumerStatefulWidget {
  const TaskNotesField({super.key, required this.controller, this.taskId = '', this.openLink = _openExternally});

  /// Attaches [files] to the task and inserts their references at the caret, as pasting them does. Used for files
  /// dropped on the task page.
  static void attachDroppedFiles(TaskNotesFieldState state, List<PickedAttachment> files) =>
      unawaited(state._attachAndInsert(files, failureLabel: 'Could not attach the dropped files'));

  final TextEditingController controller;

  /// The task the notes belong to; pasted images and files become its attachments.
  final String taskId;

  /// How a link is opened; replaced in tests.
  final LinkOpener openLink;

  @override
  ConsumerState<TaskNotesField> createState() => TaskNotesFieldState();
}

class TaskNotesFieldState extends ConsumerState<TaskNotesField> {
  final _focus = FocusNode();

  String get _notesMarkdown {
    final c = widget.controller;
    return c is TaskNotesController ? c.markdown : c.text;
  }
  late bool _editing = _notesMarkdown.trim().isEmpty;

  @override
  void initState() {
    super.initState();
    _focus.addListener(_onFocus);
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  void _onFocus() {
    // Leaving the field shows the notes rendered, unless there is nothing to render.
    if (!_focus.hasFocus && _editing && _notesMarkdown.trim().isNotEmpty) {
      setState(() => _editing = false);
    }
  }

  /// Shows the notes editor (when they were rendered) and focuses it.
  void startEditing() => _startEditing();

  void _startEditing() {
    setState(() => _editing = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  Future<void> _open(String? href) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    final raw = (href ?? '').trim();
    final attachmentUri = Uri.tryParse(raw);
    final attachmentId = attachmentUri == null ? null : noteAttachmentId(attachmentUri);
    if (attachmentId != null) {
      await _openAttachment(attachmentId);
      return;
    }
    final uri = safeNoteLink(href);
    if (uri == null) {
      messenger?.showSnackBar(const SnackBar(content: Text('This link cannot be opened.')));
      return;
    }
    var opened = false;
    try {
      opened = await widget.openLink(uri);
    } catch (_) {
      opened = false;
    }
    if (!opened) messenger?.showSnackBar(const SnackBar(content: Text('Could not open the link.')));
  }

  Future<void> _openAttachment(String attachmentId) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (widget.taskId.isEmpty) return;
    final db = ref.read(appDatabaseProvider);
    final row = await (db.select(db.attachments)
          ..where((a) => a.id.equals(attachmentId) & a.deleted.equals(false)))
        .getSingleOrNull();
    if (row == null) {
      messenger?.showSnackBar(const SnackBar(content: Text('This attachment is no longer available.')));
      return;
    }
    try {
      final cache = await ref.read(attachmentCacheProvider.future);
      var file = await cache.findCached(row.id, preferredName: row.name);
      if (file == null && row.driveFileId.isNotEmpty) {
        final drive = ref.read(attachmentDriveProvider);
        if (drive != null) {
          file = await ensureAttachmentDownloaded(
            attachmentId: row.id,
            driveFileId: row.driveFileId,
            name: row.name,
            drive: drive,
            cache: cache,
          );
        }
      }
      if (file == null) {
        messenger?.showSnackBar(SnackBar(content: Text('Could not open ${row.name}.')));
        return;
      }
      if (isImageAttachment(row.mime, row.name)) {
        // Images pasted inline are shown right in the notes; tapping one re-opens the note editor.
        _startEditing();
        return;
      }
      await ref.read(openAttachmentFileProvider)(file.path, mimeType: row.mime);
    } catch (e) {
      messenger?.showSnackBar(SnackBar(content: Text('Could not open ${row.name}: $e')));
    }
  }

  /// Handles a paste: copied files, then literal text, then an image. [pasteText] is the editor's own text paste.
  Future<void> _pasteInto({required Future<void> Function() pasteText}) async {
    ClipboardContent content;
    try {
      content = await ref.read(clipboardReaderProvider).read();
    } catch (_) {
      content = const ClipboardContent();
    }
    if (!mounted) return;
    if (content.files.isNotEmpty) {
      await _attachAndInsert(content.files);
      return;
    }
    final text = content.text;
    final looksLikeUri = text.trimLeft().startsWith('content://') || text.trimLeft().startsWith('file://');
    if (text.trim().isNotEmpty && !looksLikeUri) {
      await pasteText();
      return;
    }
    final image = content.image;
    if (image != null) {
      await _attachAndInsert([image]);
      return;
    }
    await pasteText();
  }

  Future<void> _attachAndInsert(List<PickedAttachment> picked, {String failureLabel = 'Could not paste from the clipboard'}) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (widget.taskId.isEmpty) return;
    try {
      final added = await addAttachments(ref, taskId: widget.taskId, picked: picked);
      if (!mounted || added.isEmpty) {
        if (mounted && added.isEmpty) {
          messenger?.showSnackBar(SnackBar(content: Text('$failureLabel.')));
        }
        return;
      }
      _insertReferences([
        for (final a in added)
          NoteAttachmentRef(id: a.id, label: a.name, image: isImageAttachment(a.mime, a.name)),
      ]);
    } catch (e) {
      if (mounted) messenger?.showSnackBar(SnackBar(content: Text('$failureLabel: $e')));
    }
  }

  /// Inserts attachment references at the caret (replacing any selection). With a [TaskNotesController] each reference
  /// goes into the buffer as one placeholder so the field draws it inline; any other controller gets the Markdown.
  void _insertReferences(List<NoteAttachmentRef> refs) {
    if (refs.isEmpty) return;
    final controller = widget.controller;
    if (controller is TaskNotesController) {
      controller.insertReferences(refs);
      return;
    }
    final snippet = refs.map((r) => r.markdown).join('\n');
    final value = controller.value;
    final text = value.text;
    final selection = value.selection.isValid ? value.selection : TextSelection.collapsed(offset: text.length);
    final start = selection.start.clamp(0, text.length);
    final end = selection.end.clamp(start, text.length);
    controller.value = TextEditingValue(
      text: text.replaceRange(start, end, snippet),
      selection: TextSelection.collapsed(offset: start + snippet.length),
    );
  }

  /// Copies (or cuts) the selection to the system clipboard as Markdown: attachment placeholders in the buffer are
  /// written out as their `attachment:` Markdown.
  void _copySelection(bool cut, {EditableTextState? state}) {
    final controller = widget.controller;
    final selection = controller.selection;
    if (!selection.isValid || selection.isCollapsed) return;
    final buffered = selection.textInside(controller.text);
    final text = controller is TaskNotesController ? controller.markdownOf(buffered) : buffered;
    Clipboard.setData(ClipboardData(text: text));
    if (cut) {
      controller.value = TextEditingValue(
        text: controller.text.replaceRange(selection.start, selection.end, ''),
        selection: TextSelection.collapsed(offset: selection.start),
      );
    }
    state?.hideToolbar(false);
  }

  bool _isNotesController() => widget.controller is TaskNotesController;

  Future<void> _onContentInserted(KeyboardInsertedContent content) async {
    final data = content.data;
    if (data == null || data.isEmpty) return;
    final mime = content.mimeType.toLowerCase();
    final ext = switch (mime) {
      'image/png' => '.png',
      'image/jpeg' || 'image/jpg' => '.jpg',
      'image/gif' => '.gif',
      'image/webp' => '.webp',
      'image/bmp' => '.bmp',
      'image/tiff' => '.tiff',
      _ => '',
    };
    await _attachAndInsert([
      (name: 'pasted-image$ext', path: null, bytes: data, openStream: null, size: data.length),
    ]);
  }

  Widget _buildContextMenu(BuildContext context, EditableTextState editableTextState) {
    final items = <ContextMenuButtonItem>[
      for (final item in editableTextState.contextMenuButtonItems)
        if (_isNotesController() && item.type == ContextMenuButtonType.copy)
          ContextMenuButtonItem(
            type: item.type,
            onPressed: item.onPressed == null ? null : () => _copySelection(false, state: editableTextState),
          )
        else if (_isNotesController() && item.type == ContextMenuButtonType.cut)
          ContextMenuButtonItem(
            type: item.type,
            onPressed: item.onPressed == null ? null : () => _copySelection(true, state: editableTextState),
          )
        else
          item,
    ];
    void paste() {
      unawaited(_pasteInto(pasteText: () => editableTextState.pasteText(SelectionChangedCause.toolbar)));
    }

    final pasteItem = ContextMenuButtonItem(onPressed: paste, type: ContextMenuButtonType.paste);
    final index = items.indexWhere((i) => i.type == ContextMenuButtonType.paste);
    if (index >= 0) {
      items[index] = pasteItem;
    } else {
      var insertAt = 0;
      for (var i = 0; i < items.length; i++) {
        if (items[i].type == ContextMenuButtonType.cut || items[i].type == ContextMenuButtonType.copy) insertAt = i + 1;
      }
      items.insert(insertAt, pasteItem);
    }
    if (_isNotesController()) {
      final selection = editableTextState.textEditingValue.selection;
      if (selection.isValid && !selection.isCollapsed) {
        final controller = widget.controller as TaskNotesController;
        void apply(NoteFormat format) {
          controller.toggleFormat(format);
          editableTextState.hideToolbar(false);
        }

        items.addAll([
          ContextMenuButtonItem(label: 'Bold', onPressed: () => apply(NoteFormat.bold)),
          ContextMenuButtonItem(label: 'Italic', onPressed: () => apply(NoteFormat.italic)),
          ContextMenuButtonItem(label: 'Underline', onPressed: () => apply(NoteFormat.underline)),
          ContextMenuButtonItem(label: 'Strikethrough', onPressed: () => apply(NoteFormat.strikethrough)),
          ContextMenuButtonItem(label: 'Code', onPressed: () => apply(NoteFormat.code)),
        ]);
      }
    }
    return AdaptiveTextSelectionToolbar.buttonItems(
      anchors: editableTextState.contextMenuAnchors,
      buttonItems: items,
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (_editing) {
      return Shortcuts(
        shortcuts: <ShortcutActivator, Intent>{
          if (_isNotesController()) ...kNoteFormatShortcuts,
        },
        child: Actions(
        actions: <Type, Action<Intent>>{
          PasteTextIntent: _NotesPasteAction(this),
          if (_isNotesController()) CopySelectionTextIntent: _NotesCopyAction(this),
          if (_isNotesController()) _ToggleFormatIntent: _NotesFormatAction(this),
        },
        child: TextField(
          key: const Key('taskNotesField'),
          controller: widget.controller,
          focusNode: _focus,
          minLines: 6,
          maxLines: null,
          keyboardType: TextInputType.multiline,
          // Flutter's default strut forces every line to the text's height, which also caps an inline attachment preview
          // (a WidgetSpan) to one line and lets the text overlap it. Without forceStrutHeight the field grows to fit.
          strutStyle: StrutStyle.fromTextStyle(theme.textTheme.bodyLarge ?? const TextStyle(), forceStrutHeight: false),
          onTapOutside: (_) => _focus.unfocus(),
          contextMenuBuilder: _buildContextMenu,
          contentInsertionConfiguration: ContentInsertionConfiguration(
            onContentInserted: (content) {
              unawaited(_onContentInserted(content));
            },
          ),
          decoration: const InputDecoration(
            hintText: 'Notes (Markdown)',
            border: InputBorder.none,
            alignLabelWithHint: true,
          ),
        ),
      ),
      );
    }
    return InkWell(
      key: const Key('taskNotesRendered'),
      onTap: _startEditing,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 96),
        child: Align(
          alignment: Alignment.topLeft,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: MarkdownBody(
              data: _notesMarkdown,
              styleSheet: MarkdownStyleSheet.fromTheme(theme),
              extensionSet: noteMarkdownExtensionSet,
              builders: noteMarkdownBuilders,
              onTapLink: (text, href, title) => _open(href),
              imageBuilder: (uri, title, alt) {
                final attachmentId = noteAttachmentId(uri);
                if (attachmentId != null) {
                  return NoteAttachmentImage(
                    key: ValueKey('noteAttachmentImage-$attachmentId'),
                    attachmentId: attachmentId,
                    alt: alt,
                  );
                }
                return Text(
                  (alt ?? '').isEmpty ? '[image]' : '[image: $alt]',
                  style: TextStyle(color: theme.colorScheme.onSurfaceVariant, fontStyle: FontStyle.italic),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

/// Ctrl+V (or the toolbar's Paste) in the notes: takes copied files and images as well as text.
class _NotesPasteAction extends ContextAction<PasteTextIntent> {
  _NotesPasteAction(this.state);

  final TaskNotesFieldState state;

  @override
  Object? invoke(PasteTextIntent intent, [BuildContext? context]) {
    final fallback = callingAction;
    unawaited(
      state._pasteInto(
        pasteText: () async {
          if (fallback != null) fallback.invoke(intent);
        },
      ),
    );
    return null;
  }
}

/// Ctrl+C / Ctrl+X in the notes: copies the selection as Markdown, with attachment placeholders written out.
class _NotesCopyAction extends ContextAction<CopySelectionTextIntent> {
  _NotesCopyAction(this.state);

  final TaskNotesFieldState state;

  @override
  Object? invoke(CopySelectionTextIntent intent, [BuildContext? context]) {
    state._copySelection(intent.collapseSelection);
    return null;
  }
}

/// The desktop shortcuts that toggle character formatting in the notes, shown in the editor where they are used.
const kNoteFormatShortcuts = <ShortcutActivator, Intent>{
  SingleActivator(LogicalKeyboardKey.keyB, control: true): _ToggleFormatIntent(NoteFormat.bold),
  SingleActivator(LogicalKeyboardKey.keyI, control: true): _ToggleFormatIntent(NoteFormat.italic),
  SingleActivator(LogicalKeyboardKey.keyU, control: true): _ToggleFormatIntent(NoteFormat.underline),
  SingleActivator(LogicalKeyboardKey.keyX, control: true, shift: true): _ToggleFormatIntent(NoteFormat.strikethrough),
  SingleActivator(LogicalKeyboardKey.keyE, control: true): _ToggleFormatIntent(NoteFormat.code),
};

class _ToggleFormatIntent extends Intent {
  const _ToggleFormatIntent(this.format);

  final NoteFormat format;
}

/// Ctrl+B / Ctrl+I / Ctrl+U / Ctrl+Shift+X / Ctrl+E in the notes: wraps or unwraps the selection in Markdown.
class _NotesFormatAction extends Action<_ToggleFormatIntent> {
  _NotesFormatAction(this.state);

  final TaskNotesFieldState state;

  @override
  bool get isActionEnabled => state._focus.hasFocus;

  @override
  Object? invoke(_ToggleFormatIntent intent) {
    final controller = state.widget.controller;
    if (controller is TaskNotesController) controller.toggleFormat(intent.format);
    return null;
  }
}
