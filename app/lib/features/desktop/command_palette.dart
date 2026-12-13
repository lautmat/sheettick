import 'package:drift/drift.dart' hide Column;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/db/database.dart';
import '../../core/providers.dart';
import '../../core/tasks/smart_lists.dart';
import '../../core/tasks/task_status.dart';
import '../lists/lists_providers.dart';
import '../tasks/task_pane_providers.dart';

final _paletteOpenTasksProvider = StreamProvider<List<Task>>((ref) {
  final db = ref.watch(appDatabaseProvider);
  final query = db.select(db.tasks)
    ..where((t) => t.deleted.equals(false) & t.status.equals(TaskStatus.open.value))
    ..orderBy([(t) => OrderingTerm.asc(t.sortOrder)]);
  return query.watch();
});

/// Shows the Ctrl+K command palette to jump to smart lists, lists, tags, or open tasks.
Future<void> showCommandPalette(BuildContext context) {
  return showDialog<void>(
    context: context,
    builder: (_) => CommandPaletteDialog(hostContext: context),
  );
}

class _PaletteEntry {
  const _PaletteEntry({
    required this.key,
    required this.icon,
    required this.title,
    this.subtitle,
    required this.onSelect,
  });

  final Key key;
  final IconData icon;
  final String title;
  final String? subtitle;
  final VoidCallback onSelect;
}

class CommandPaletteDialog extends ConsumerStatefulWidget {
  const CommandPaletteDialog({super.key, required this.hostContext});

  final BuildContext hostContext;

  @override
  ConsumerState<CommandPaletteDialog> createState() => _CommandPaletteDialogState();
}

class _CommandPaletteDialogState extends ConsumerState<CommandPaletteDialog> {
  final _controller = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  List<_PaletteEntry> _entries() {
    final q = _query.trim().toLowerCase();
    bool matches(String text) => q.isEmpty || text.toLowerCase().contains(q);

    final lists = ref.watch(sidebarListsProvider).value ?? const <TaskList>[];
    final tags = ref.watch(tagsProvider).value ?? const <Tag>[];
    final tasks = ref.watch(_paletteOpenTasksProvider).value ?? const <Task>[];
    final listNames = {for (final l in lists) l.id: l.isInbox ? 'Inbox' : l.name};

    final items = <_PaletteEntry>[];

    for (final s in SmartList.values) {
      if (!matches(s.label)) continue;
      items.add(
        _PaletteEntry(
          key: Key('palette-smart-${s.name}'),
          icon: Icons.auto_awesome_outlined,
          title: s.label,
          subtitle: 'Smart list',
          onSelect: () {
            openSmartList(ref, s);
            Navigator.of(context).pop();
          },
        ),
      );
    }

    for (final l in lists.where((l) => !l.archived)) {
      final label = l.isInbox && l.name.isEmpty ? 'Inbox' : l.name;
      if (!matches(label)) continue;
      items.add(
        _PaletteEntry(
          key: Key('palette-list-${l.id}'),
          icon: l.isInbox ? Icons.inbox_outlined : Icons.list_alt_outlined,
          title: label.isEmpty ? '(untitled)' : label,
          subtitle: 'List',
          onSelect: () {
            openList(ref, l.id);
            Navigator.of(context).pop();
          },
        ),
      );
    }

    for (final tag in tags) {
      if (!matches(tag.name) && !matches('#${tag.name}')) continue;
      items.add(
        _PaletteEntry(
          key: Key('palette-tag-${tag.id}'),
          icon: Icons.label_outline,
          title: '#${tag.name}',
          subtitle: 'Tag',
          onSelect: () {
            openTag(ref, tag.id);
            Navigator.of(context).pop();
          },
        ),
      );
    }

    var taskCount = 0;
    for (final task in tasks) {
      if (!matches(task.title)) continue;
      items.add(
        _PaletteEntry(
          key: Key('palette-task-${task.id}'),
          icon: Icons.check_circle_outline,
          title: task.title.isEmpty ? '(untitled)' : task.title,
          subtitle: listNames[task.listId] ?? 'Task',
          onSelect: () {
            Navigator.of(context).pop();
            if (widget.hostContext.mounted) {
              openTask(widget.hostContext, ref, task);
            }
          },
        ),
      );
      if (++taskCount >= 12) break;
    }

    return items;
  }

  @override
  Widget build(BuildContext context) {
    final entries = _entries();
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 48),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520, maxHeight: 460),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
              child: TextField(
                key: const Key('commandPaletteField'),
                controller: _controller,
                autofocus: true,
                decoration: const InputDecoration(
                  prefixIcon: Icon(Icons.search),
                  hintText: 'Jump to list, tag, or task…',
                  border: InputBorder.none,
                ),
                onChanged: (v) => setState(() => _query = v),
                onSubmitted: (_) {
                  if (entries.isNotEmpty) entries.first.onSelect();
                },
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: entries.isEmpty
                  ? const Center(child: Text('No matches'))
                  : ListView.builder(
                      itemCount: entries.length,
                      itemBuilder: (_, i) {
                        final item = entries[i];
                        return ListTile(
                          key: item.key,
                          dense: true,
                          leading: Icon(item.icon, size: 18),
                          title: Text(item.title, overflow: TextOverflow.ellipsis),
                          trailing: item.subtitle == null
                              ? null
                              : Text(
                                  item.subtitle!,
                                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                                      ),
                                ),
                          onTap: item.onSelect,
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
