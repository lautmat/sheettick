import 'dart:async' show unawaited;

import 'package:drift/drift.dart' show BooleanExpressionOperators;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/db/database.dart';
import '../../core/providers.dart';
import '../../core/tasks/task_bulk.dart';
import '../../core/tasks/task_completion.dart';
import '../../core/tasks/task_status.dart';
import '../../core/undo/undo.dart';
import '../common/undo.dart';

/// Sets [task] to [status], offering Undo. When completing an open task that still has open subtasks, asks whether to
/// complete those subtasks as well or keep them open.
Future<void> setStatusWithSubtasks(BuildContext context, WidgetRef ref, Task task, TaskStatus status) async {
  final zone = await ref.read(deviceZoneProvider.future);
  final writer = await ref.read(localWriterProvider.future);
  final finishing = status == TaskStatus.completed && task.status == TaskStatus.open.value;

  List<Task> openSubtasks = const [];
  if (finishing) {
    final ids = (await withSubtasks(writer, [task.id])).where((id) => id != task.id).toSet();
    if (ids.isNotEmpty) {
      final rows = await (ref.read(appDatabaseProvider).select(ref.read(appDatabaseProvider).tasks)
            ..where((t) => t.id.isIn(ids.toList()) & t.deleted.equals(false) & t.status.equals(TaskStatus.open.value)))
          .get();
      openSubtasks = rows;
    }
  }

  var completeAll = false;
  if (openSubtasks.isNotEmpty) {
    if (!context.mounted) return;
    final choice = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Complete subtasks too?'),
        content: Text(
          'This task has ${openSubtasks.length} open ${openSubtasks.length == 1 ? 'subtask' : 'subtasks'}.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Keep open')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Complete all')),
        ],
      ),
    );
    if (choice == null) return;
    completeAll = choice;
  }

  if (completeAll) {
    final allTasks = [task, ...openSubtasks];
    final now = DateTime.now();
    await changeWithUndo<List<RowRef>>(
      ref,
      'Task and subtasks completed',
      [for (final t in allTasks) (tab: 'tasks', id: t.id)],
      (writer) async {
        final created = <RowRef>[];
        for (final t in allTasks) {
          final next = await setTaskStatus(writer, t, TaskStatus.completed, now: now, zone: zone);
          if (next != null) created.add((tab: 'tasks', id: next));
        }
        return created;
      },
      created: (made) => made,
    );
    unawaited(ref.read(completionSoundPlayerProvider).playComplete());
    return;
  }

  await changeWithUndo<String?>(
    ref,
    switch (status) {
      TaskStatus.completed => 'Task completed',
      TaskStatus.wontDo => "Marked Won't Do",
      TaskStatus.open => 'Task reopened',
    },
    [(tab: 'tasks', id: task.id)],
    (writer) => setTaskStatus(writer, task, status, now: DateTime.now(), zone: zone),
    created: (next) => [if (next != null) (tab: 'tasks', id: next)],
  );
  if (finishing) {
    unawaited(ref.read(completionSoundPlayerProvider).playComplete());
  }
}
