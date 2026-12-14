import 'package:drift/drift.dart' hide Column;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/db/database.dart';
import '../../core/providers.dart';
import '../../core/sync/local_writer.dart';
import '../../core/sync/sync_controller.dart';
import '../../core/tasks/task_status.dart';
import '../common/local_edit.dart';
import 'complete_task.dart';
import 'date_labels.dart';
import 'task_detail_screen.dart';
import 'task_pane_providers.dart';

/// Direct subtasks of [parentId] that are open or completed (not deleted or won't do), open first then manual order.
final subtasksProvider = StreamProvider.family<List<Task>, String>((ref, parentId) {
  final db = ref.watch(appDatabaseProvider);
  final query = db.select(db.tasks)
    ..where((t) => t.parentId.equals(parentId) & t.deleted.equals(false) & t.status.isIn(const [0, 2]))
    ..orderBy([
      (t) => OrderingTerm.asc(t.status),
      (t) => OrderingTerm.asc(t.sortOrder),
      (t) => OrderingTerm.asc(t.createdAt),
    ]);
  return query.watch();
});

Future<List<Task>> _subtasksNow(AppDatabase db, String parentId) => (db.select(db.tasks)
      ..where((t) => t.parentId.equals(parentId) & t.deleted.equals(false)))
    .get();

/// Inline list of subtasks and an "Add a subtask" field on [TaskDetailScreen], matching TickTick's task detail view.
class SubtasksSection extends ConsumerStatefulWidget {
  const SubtasksSection({super.key, required this.task, this.embedded = false});

  final Task task;
  final bool embedded;

  @override
  ConsumerState<SubtasksSection> createState() => _SubtasksSectionState();
}

class _SubtasksSectionState extends ConsumerState<SubtasksSection> {
  final _controller = TextEditingController();

  /// Serializes sequential inserts so pressing Enter rapidly assigns strictly increasing `sort_order`.
  Future<void> _queued = Future<void>.value();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    if (widget.task.deleted) return;
    final title = _controller.text.trim();
    if (title.isEmpty) return;
    _controller.clear();
    final db = ref.read(appDatabaseProvider);
    final sync = ref.read(syncControllerProvider.notifier);
    final writerFuture = ref.read(localWriterProvider.future);
    final parent = widget.task;
    _queued = _queued.then((_) => _insert(title, db, sync, writerFuture, parent));
  }

  Future<void> _insert(
    String title,
    AppDatabase db,
    SyncController sync,
    Future<LocalWriter> writerFuture,
    Task parent,
  ) async {
    try {
      final writer = await writerFuture;
      final existing = await _subtasksNow(db, parent.id);
      await writer.insert('tasks', {
        'list_id': parent.listId,
        'parent_id': parent.id,
        if (parent.sectionId != null) 'section_id': parent.sectionId,
        'title': title,
        'sort_order': nextSortOrder(existing.map((s) => s.sortOrder)),
      });
      sync.requestSoon();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not save the subtask: $e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.task.deleted) return const SizedBox.shrink();
    final subtasks = ref.watch(subtasksProvider(widget.task.id)).value ?? const <Task>[];
    final zone = ref.watch(deviceZoneProvider).value;
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (subtasks.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text('Subtasks', style: Theme.of(context).textTheme.titleSmall),
          for (final s in subtasks) _SubtaskTile(task: s, zone: zone, embedded: widget.embedded, muted: muted),
        ],
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: TextField(
            key: const Key('addSubtaskField'),
            controller: _controller,
            textInputAction: TextInputAction.done,
            decoration: InputDecoration(
              hintText: 'Add a subtask',
              prefixIcon: const Icon(Icons.subdirectory_arrow_right, size: 18),
              isDense: true,
              filled: true,
              fillColor: Theme.of(context).colorScheme.surfaceContainerLow,
              contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide.none),
            ),
            onSubmitted: (_) => _submit(),
          ),
        ),
      ],
    );
  }
}

class _SubtaskTile extends ConsumerWidget {
  const _SubtaskTile({required this.task, required this.zone, required this.embedded, required this.muted});

  final Task task;
  final String? zone;
  final bool embedded;
  final Color muted;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final done = task.status == TaskStatus.completed.value;
    final headline = task.dates(zone).headline(DateTime.now());
    return ListTile(
      key: Key('detailSubtask-${task.id}'),
      dense: true,
      contentPadding: const EdgeInsets.only(right: 8),
      leading: Checkbox(
        key: Key('detailSubtaskCheck-${task.id}'),
        value: done,
        onChanged: (_) =>
            setStatusWithSubtasks(context, ref, task, done ? TaskStatus.open : TaskStatus.completed),
      ),
      title: Text(
        task.title.isEmpty ? '(untitled)' : task.title,
        style: done ? TextStyle(decoration: TextDecoration.lineThrough, color: muted) : null,
      ),
      subtitle: headline == null
          ? null
          : Text(
              headlineText(context, headline, durationMin: task.durationMin),
              style: TextStyle(color: headline.overdue && !done ? Theme.of(context).colorScheme.error : muted),
            ),
      onTap: () {
        if (embedded) {
          openTask(context, ref, task);
        } else {
          Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => TaskDetailScreen(task: task)));
        }
      },
    );
  }
}
