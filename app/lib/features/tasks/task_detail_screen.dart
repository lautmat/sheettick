import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/attachments/attachment_input.dart';
import '../../core/db/database.dart';
import '../../core/providers.dart';
import '../../core/tasks/task_bulk.dart';
import '../../core/tasks/task_postpone.dart';
import '../../core/tasks/task_skip.dart';
import '../../core/tasks/task_status.dart';
import '../common/local_edit.dart';
import '../common/undo.dart';
import 'attachment_actions.dart';
import 'attachments_section.dart';
import 'checklist_section.dart';
import 'drop_target.dart';
import 'complete_task.dart';
import 'notes_field.dart';
import 'postpone_action.dart';
import 'repeat_history_section.dart';
import 'skip_action.dart';
import 'subtasks_section.dart';
import 'task_attributes.dart';
import 'task_notes_controller.dart';
import 'task_pane_providers.dart';
import 'task_providers.dart';

/// One task on its own page: its title and Markdown notes, its priority and tags, its status, and Delete.
///
/// Title and notes are saved when the page closes and before a status change, not on every keystroke; priority and
/// tags are saved as they change. A field the user did
/// not change is never written, so a change that came from the Sheet while the page was open is not overwritten.
class TaskDetailScreen extends ConsumerStatefulWidget {
  const TaskDetailScreen({super.key, required this.task, this.embedded = false});

  /// The task as the page opened. Its title and notes are the first saved baseline.
  final Task task;

  /// True when shown in the pane beside the list: closing clears the selection instead of popping a route.
  final bool embedded;

  @override
  ConsumerState<TaskDetailScreen> createState() => _TaskDetailScreenState();
}

class _TaskDetailScreenState extends ConsumerState<TaskDetailScreen> {
  late final _title = TextEditingController(text: widget.task.title);
  late final _notes = TaskNotesController(markdown: widget.task.content);

  // What is stored as of the last save: an edit is a difference from these.
  late var _savedTitle = widget.task.title;
  late var _savedNotes = widget.task.content;

  String get _id => widget.task.id;

  late final Future<void> Function() _flushHook = _saveEdits;
  TaskPaneFlush? _flush;
  Timer? _autosaveTimer;
  final _notesFieldKey = GlobalKey<TaskNotesFieldState>();
  late final DroppedFilesHandler _onFilesDropped = _attachDroppedFiles;
  DropTargets? _dropTargets;

  @override
  void initState() {
    super.initState();
    _title.addListener(_scheduleAutosave);
    _notes.addListener(_scheduleAutosave);
    if (widget.embedded) {
      final flush = ref.read(taskPaneFlushProvider);
      flush.run = _flushHook;
      _flush = flush;
    }
    final targets = ref.read(dropTargetsProvider);
    _dropTargets = targets;
    targets.register(_onFilesDropped);
  }

  /// Files dropped on the window while this task is open become attachments of it, referenced at the notes caret.
  Future<void> _attachDroppedFiles(List<PickedAttachment> files) async {
    final notes = _notesFieldKey.currentState;
    if (notes != null && notes.mounted) {
      // Show the notes editor so the inserted references are visible, then attach at the caret.
      notes.startEditing();
      TaskNotesField.attachDroppedFiles(notes, files);
      return;
    }
    // The notes field is scrolled out of view and not built: attach the files without a note reference.
    if (!mounted) return;
    await addAttachments(ref, taskId: _id, picked: files);
  }

  void _scheduleAutosave() {
    _autosaveTimer?.cancel();
    _autosaveTimer = Timer(const Duration(milliseconds: 1500), () {
      if (mounted) unawaited(_saveEdits());
    });
  }

  @override
  void dispose() {
    _autosaveTimer?.cancel();
    _title.removeListener(_scheduleAutosave);
    _notes.removeListener(_scheduleAutosave);
    // The pane that replaces this one has registered itself by now; only clear our own hook.
    if (_flush != null && identical(_flush!.run, _flushHook)) _flush!.run = null;
    _dropTargets?.unregister(_onFilesDropped);
    _title.dispose();
    _notes.dispose();
    super.dispose();
  }

  /// Writes the fields the user changed. A blank title is not saved, so the last real title stays.
  Future<void> _saveEdits() async {
    _autosaveTimer?.cancel();
    // Nothing is written until the row has loaded, and never to a task that sync has deleted.
    final taskAsync = ref.read(taskProvider(_id));
    if (taskAsync.isLoading || (taskAsync.value?.deleted ?? false)) return;
    final title = _title.text.trim();
    final notes = _notes.markdown;
    final changes = <String, Object?>{
      if (title.isNotEmpty && title != _savedTitle) 'title': title,
      if (notes != _savedNotes) 'content': notes,
    };
    if (changes.isEmpty) return;
    await updateRow(ref, 'tasks', _id, changes, undo: 'Task edited');
    _savedTitle = title.isEmpty ? _savedTitle : title;
    _savedNotes = notes;
  }

  /// Saves the edits, then leaves the page. Pass [save] false to drop them, as after a delete.
  Future<void> _close({bool save = true}) async {
    if (save) await _saveEdits();
    if (!mounted) return;
    if (widget.embedded) {
      ref.read(selectedTaskIdProvider.notifier).select(null);
    } else {
      Navigator.of(context).pop();
    }
  }

  /// Saves the edits first, then sets the status. The page stays open to show the change.
  Future<void> _setStatus(TaskStatus status) async {
    await _saveEdits();
    final task = ref.read(taskProvider(_id)).value ?? widget.task;
    if (!mounted) return;
    await setStatusWithSubtasks(context, ref, task, status);
  }

  /// Saves the edits first, then moves a repeating task to its next occurrence.
  Future<void> _skip() async {
    await _saveEdits();
    final task = ref.read(taskProvider(_id)).value ?? widget.task;
    if (!mounted) return;
    await skipTaskOccurrence(context, ref, task);
  }

  /// Saves the edits first, then postpones the task.
  Future<void> _postpone(PostponeTarget target) async {
    await _saveEdits();
    final task = ref.read(taskProvider(_id)).value ?? widget.task;
    await postponeWithUndo(ref, [task], target);
  }

  /// Moves the task to the Trash, and its subtasks with it: left behind they would show up as tasks of their own.
  Future<void> _delete() async {
    final writer = await ref.read(localWriterProvider.future);
    final ids = await withSubtasks(writer, [_id]);
    if (!mounted) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(ids.length > 1 ? 'Move this task and its subtasks to Trash?' : 'Move this task to Trash?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Move to Trash')),
        ],
      ),
    );
    if (confirmed != true) return;
    // Read again: the subtasks may have changed (a sync, the other pane) while the question was open, and Undo must
    // cover exactly the rows the delete takes.
    final rows = [for (final id in await withSubtasks(writer, [_id])) (tab: 'tasks', id: id)];
    await changeWithUndo<int>(
      ref,
      'Task moved to Trash',
      rows,
      (writer) => trashTasks(writer, [_id]),
    );
    await _close(save: false);
  }

  @override
  Widget build(BuildContext context) {
    final task = ref.watch(taskProvider(_id)).value ?? widget.task;
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    final done = task.status == TaskStatus.completed.value;
    final wontDo = task.status == TaskStatus.wontDo.value;

    final scheme = theme.colorScheme;
    final menuButton = PopupMenuButton<String>(
      key: const Key('taskMenu'),
      tooltip: 'Task options',
      onSelected: (value) => switch (value) {
        'wontDo' => _setStatus(TaskStatus.wontDo),
        'reopen' => _setStatus(TaskStatus.open),
        'skip' => _skip(),
        _ when postponeTargetOf(value) != null => _postpone(postponeTargetOf(value)!),
        _ => _delete(),
      },
      itemBuilder: (_) => [
        if (canSkipOccurrence(task)) const PopupMenuItem(value: 'skip', child: Text('Skip this occurrence')),
        if (wontDo)
          const PopupMenuItem(value: 'reopen', child: Text('Reopen'))
        else
          const PopupMenuItem(value: 'wontDo', child: Text("Won't do")),
        const PopupMenuItem(value: 'delete', child: Text('Delete')),
        ...postponeMenuEntries(task, now: DateTime.now(), zone: ref.watch(deviceZoneProvider).value),
      ],
    );
    final completeButton = IconButton(
      key: const Key('taskCompleteToggle'),
      tooltip: done ? 'Reopen' : 'Complete',
      icon: Icon(
        done ? Icons.check_circle : Icons.check_circle_outline,
        color: done ? scheme.primary : null,
      ),
      onPressed: () => _setStatus(done ? TaskStatus.open : TaskStatus.completed),
    );
    final bodyList = ListView(
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 24),
      children: [
        TextField(
          key: const Key('taskTitleField'),
          controller: _title,
          maxLines: null,
          style: theme.textTheme.titleLarge,
          textInputAction: TextInputAction.done,
          decoration: const InputDecoration(hintText: 'Title', border: InputBorder.none, isDense: true),
        ),
        if (done || wontDo)
          Padding(
            padding: const EdgeInsets.only(top: 4, bottom: 4),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainer,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  done ? 'Completed' : "Won't do",
                  style: theme.textTheme.labelMedium?.copyWith(color: muted),
                ),
              ),
            ),
          ),
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerLow,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: scheme.outlineVariant),
          ),
          child: TaskAttributes(task: task),
        ),
        const SizedBox(height: 12),
        ChecklistSection(task: task),
        const SizedBox(height: 6),
        SubtasksSection(task: task, embedded: widget.embedded),
        const SizedBox(height: 6),
        AttachmentsSection(task: task),
        RepeatHistorySection(task: task),
        const SizedBox(height: 14),
        Text('Notes', style: theme.textTheme.labelMedium?.copyWith(color: muted)),
        const SizedBox(height: 6),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerLow,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: scheme.outlineVariant),
          ),
          child: TaskNotesField(key: _notesFieldKey, controller: _notes, taskId: _id),
        ),
      ],
    );

    return PopScope(
      canPop: widget.embedded,
      onPopInvokedWithResult: (didPop, _) async {
        if (!didPop) await _close();
      },
      child: Scaffold(
        appBar: widget.embedded
            ? null
            : AppBar(
                automaticallyImplyLeading: true,
                bottom: const PreferredSize(preferredSize: Size.fromHeight(1), child: Divider(height: 1)),
                actions: [completeButton, menuButton],
              ),
        body: widget.embedded
            ? Column(
                children: [
                  SizedBox(
                    height: 48,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: Row(
                        children: [
                          completeButton,
                          if (done || wontDo)
                            Text(
                              done ? 'Completed' : "Won't do",
                              style: theme.textTheme.labelMedium?.copyWith(color: muted),
                            ),
                          const Spacer(),
                          menuButton,
                          IconButton(
                            key: const Key('taskPaneClose'),
                            tooltip: 'Close',
                            icon: const Icon(Icons.close, size: 20),
                            onPressed: _close,
                          ),
                        ],
                      ),
                    ),
                  ),
                  const Divider(height: 1),
                  Expanded(child: bodyList),
                ],
              )
            : bodyList,
      ),
    );
  }
}
