import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/db/database.dart';
import '../../core/providers.dart';
import '../../core/tasks/priority.dart';
import '../../core/tasks/task_defaults.dart';
import '../lists/lists_providers.dart';

/// Per-device defaults for new tasks, as stored in `device_state`.
class TaskDefaultsState extends AsyncNotifier<TaskDefaults> {
  @override
  Future<TaskDefaults> build() => loadTaskDefaults(ref.watch(appDatabaseProvider));

  Future<void> choose(TaskDefaults value) async {
    await saveTaskDefaults(ref.read(appDatabaseProvider), value);
    state = AsyncData(value);
  }
}

final taskDefaultsProvider = AsyncNotifierProvider<TaskDefaultsState, TaskDefaults>(TaskDefaultsState.new);

/// Opens the per-device task defaults dialog. Changes are saved immediately.
Future<void> showTaskDefaultsDialog(BuildContext context) =>
    showDialog<void>(context: context, builder: (_) => const _TaskDefaultsDialog());

class _TaskDefaultsDialog extends ConsumerWidget {
  const _TaskDefaultsDialog();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final defaults = ref.watch(taskDefaultsProvider).value;
    final lists = (ref.watch(sidebarListsProvider).value ?? const <TaskList>[])
        .where((l) => !l.deleted && !l.archived)
        .toList();
    final selectedList = defaults?.listId != null && lists.any((l) => l.id == defaults!.listId) ? defaults!.listId! : '';
    final small = Theme.of(context).textTheme.bodySmall;

    return AlertDialog(
      title: const Text('Task defaults'),
      content: SizedBox(
        width: 360,
        child: defaults == null
            ? const LinearProgressIndicator()
            : SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Default date'),
                    DropdownButton<DefaultDate>(
                      key: const Key('defaultDateField'),
                      isExpanded: true,
                      value: defaults.date,
                      items: [for (final d in DefaultDate.values) DropdownMenuItem(value: d, child: Text(d.label))],
                      onChanged: (d) => d == null
                          ? null
                          : ref.read(taskDefaultsProvider.notifier).choose(defaults.copyWith(date: d)),
                    ),
                    const SizedBox(height: 12),
                    const Text('Default priority'),
                    DropdownButton<Priority>(
                      key: const Key('defaultPriorityField'),
                      isExpanded: true,
                      value: defaults.priority,
                      items: [for (final p in Priority.values) DropdownMenuItem(value: p, child: Text(p.label))],
                      onChanged: (p) => p == null
                          ? null
                          : ref.read(taskDefaultsProvider.notifier).choose(defaults.copyWith(priority: p)),
                    ),
                    const SizedBox(height: 12),
                    const Text('Default list'),
                    DropdownButton<String>(
                      key: const Key('defaultListField'),
                      isExpanded: true,
                      value: selectedList,
                      items: [
                        const DropdownMenuItem(value: '', child: Text('Current list (Inbox in smart lists)')),
                        for (final l in lists)
                          DropdownMenuItem(value: l.id, child: Text(l.name.isEmpty ? '(untitled)' : l.name)),
                      ],
                      onChanged: (id) => id == null
                          ? null
                          : ref
                                .read(taskDefaultsProvider.notifier)
                                .choose(id.isEmpty ? defaults.copyWith(clearList: true) : defaults.copyWith(listId: id)),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Set on this device only. Adding a task in Today, Tomorrow, or No Date uses that list\'s date.',
                      style: small,
                    ),
                  ],
                ),
              ),
      ),
      actions: [TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Close'))],
    );
  }
}
