import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/db/database.dart';
import '../../core/providers.dart';
import '../../core/tasks/priority.dart';
import '../../core/tasks/search_filter.dart';
import '../../core/tasks/task_status.dart';
import '../lists/lists_providers.dart';
import '../reminders/reminders_providers.dart';
import '../tasks/task_attributes.dart';
import '../tasks/task_detail_screen.dart';
import '../tasks/task_row_details.dart';

typedef SearchQuery = ({String text, SearchFilter filter});
typedef SearchResults = ({List<Task> tasks, Map<String, String> checklistMatches});

String _statusLabel(TaskStatus s) => switch (s) {
  TaskStatus.open => 'Open',
  TaskStatus.completed => 'Completed',
  TaskStatus.wontDo => "Won't Do",
};

/// Live tasks matching [query] (title, notes, or checklist items, narrowed by optional filters), best match first.
/// Refreshes whenever tasks or checklist items change.
final searchResultsProvider = FutureProvider.autoDispose.family<SearchResults, SearchQuery>((ref, query) async {
  final allTasks = ref.watch(allTasksProvider).value;
  ref.watch(checklistProgressProvider);
  final text = query.text.trim();
  final filter = query.filter;
  if (text.isEmpty && filter.isEmpty) {
    return (tasks: const <Task>[], checklistMatches: const <String, String>{});
  }
  if (text.isEmpty) {
    if (allTasks == null) return (tasks: const <Task>[], checklistMatches: const <String, String>{});
    final matched = [
      for (final t in allTasks)
        if (filter.matches(t)) t,
    ]..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return (tasks: matched.take(100).toList(), checklistMatches: const <String, String>{});
  }
  final db = ref.watch(appDatabaseProvider);
  final hits = await db.searchTasks(text, limit: filter.isEmpty ? 50 : 500);
  final filtered = filter.isEmpty ? hits : hits.where(filter.matches).take(50).toList();
  final checklistMatches = await db.matchedChecklistTitles(text);
  return (tasks: filtered, checklistMatches: checklistMatches);
});

/// Search over task titles, notes, and checklist items, with filters for list, tag, priority, and status.
class SearchScreen extends ConsumerStatefulWidget {
  const SearchScreen({super.key});

  @override
  ConsumerState<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends ConsumerState<SearchScreen> {
  final _controller = TextEditingController();
  SearchFilter _filter = const SearchFilter();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final lists = (ref.watch(sidebarListsProvider).value ?? const <TaskList>[])
        .where((l) => !l.archived && !l.deleted)
        .toList();
    final listNames = {for (final l in lists) l.id: l.name.isEmpty ? '(untitled)' : l.name};
    final tags = ref.watch(tagNamesProvider).value ?? const <String>[];
    final text = _controller.text.trim();

    return Scaffold(
      appBar: AppBar(
        title: TextField(
          key: const Key('searchField'),
          controller: _controller,
          autofocus: true,
          textInputAction: TextInputAction.search,
          decoration: const InputDecoration(
            hintText: 'Search tasks, notes, and checklists',
            border: InputBorder.none,
          ),
          onChanged: (_) => setState(() {}),
        ),
        actions: [
          if (_controller.text.isNotEmpty)
            IconButton(
              key: const Key('clearSearch'),
              tooltip: 'Clear',
              icon: const Icon(Icons.close),
              onPressed: () => setState(_controller.clear),
            ),
        ],
      ),
      body: Column(
        children: [
          _FilterBar(
            filter: _filter,
            lists: lists,
            listNames: listNames,
            tags: tags,
            onChanged: (next) => setState(() => _filter = next),
          ),
          const Divider(height: 1),
          Expanded(
            child: _Results(text: text, filter: _filter, listNames: listNames),
          ),
        ],
      ),
    );
  }
}

class _Pick<T> {
  const _Pick(this.value);

  final T? value;
}

class _FilterBar extends StatelessWidget {
  const _FilterBar({
    required this.filter,
    required this.lists,
    required this.listNames,
    required this.tags,
    required this.onChanged,
  });

  final SearchFilter filter;
  final List<TaskList> lists;
  final Map<String, String> listNames;
  final List<String> tags;
  final ValueChanged<SearchFilter> onChanged;

  @override
  Widget build(BuildContext context) {
    final listLabel = filter.listId == null ? 'List' : (listNames[filter.listId!] ?? 'List');
    final tagLabel = filter.tag == null ? 'Tag' : '#${filter.tag}';
    final prioLabel = filter.priority == null ? 'Priority' : filter.priority!.label;
    final statusLabel = filter.status == null ? 'Status' : _statusLabel(filter.status!);

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Row(
        children: [
          _FilterMenu<String>(
            buttonKey: const Key('filterList'),
            label: listLabel,
            selected: filter.listId != null,
            current: filter.listId,
            noneLabel: 'All lists',
            options: [for (final l in lists) (value: l.id, label: listNames[l.id]!)],
            onSelected: (v) => onChanged(v == null ? filter.copyWith(clearList: true) : filter.copyWith(listId: v)),
          ),
          const SizedBox(width: 8),
          _FilterMenu<String>(
            buttonKey: const Key('filterTag'),
            label: tagLabel,
            selected: filter.tag != null,
            current: filter.tag,
            noneLabel: 'All tags',
            options: [for (final t in tags) (value: t, label: '#$t')],
            onSelected: (v) => onChanged(v == null ? filter.copyWith(clearTag: true) : filter.copyWith(tag: v)),
          ),
          const SizedBox(width: 8),
          _FilterMenu<Priority>(
            buttonKey: const Key('filterPriority'),
            label: prioLabel,
            selected: filter.priority != null,
            current: filter.priority,
            noneLabel: 'All priorities',
            options: [for (final p in Priority.values.reversed) (value: p, label: p.label)],
            onSelected: (v) =>
                onChanged(v == null ? filter.copyWith(clearPriority: true) : filter.copyWith(priority: v)),
          ),
          const SizedBox(width: 8),
          _FilterMenu<TaskStatus>(
            buttonKey: const Key('filterStatus'),
            label: statusLabel,
            selected: filter.status != null,
            current: filter.status,
            noneLabel: 'All statuses',
            options: [for (final s in TaskStatus.values) (value: s, label: _statusLabel(s))],
            onSelected: (v) => onChanged(v == null ? filter.copyWith(clearStatus: true) : filter.copyWith(status: v)),
          ),
          if (!filter.isEmpty) ...[
            const SizedBox(width: 8),
            ActionChip(
              key: const Key('clearFilters'),
              label: const Text('Clear filters'),
              onPressed: () => onChanged(const SearchFilter()),
            ),
          ],
        ],
      ),
    );
  }
}

class _FilterMenu<T> extends StatelessWidget {
  const _FilterMenu({
    required this.buttonKey,
    required this.label,
    required this.selected,
    required this.current,
    required this.noneLabel,
    required this.options,
    required this.onSelected,
  });

  final Key buttonKey;
  final String label;
  final bool selected;
  final T? current;
  final String noneLabel;
  final List<({T value, String label})> options;
  final ValueChanged<T?> onSelected;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return PopupMenuButton<_Pick<T>>(
      key: buttonKey,
      onSelected: (picked) => onSelected(picked.value),
      itemBuilder: (_) => [
        PopupMenuItem(
          value: _Pick<T>(null),
          child: Row(
            children: [
              Expanded(child: Text(noneLabel)),
              if (current == null) const Icon(Icons.check, size: 18),
            ],
          ),
        ),
        for (final o in options)
          PopupMenuItem(
            value: _Pick<T>(o.value),
            child: Row(
              children: [
                Expanded(child: Text(o.label)),
                if (o.value == current) const Icon(Icons.check, size: 18),
              ],
            ),
          ),
      ],
      child: IgnorePointer(
        child: FilterChip(
          label: Text(label),
          selected: selected,
          onSelected: (_) {},
          backgroundColor: selected ? scheme.secondaryContainer : null,
        ),
      ),
    );
  }
}

class _Results extends ConsumerWidget {
  const _Results({required this.text, required this.filter, required this.listNames});

  final String text;
  final SearchFilter filter;
  final Map<String, String> listNames;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (text.isEmpty && filter.isEmpty) {
      return const _Message('Type to search the titles, notes, and checklists of your tasks.');
    }
    final results = ref.watch(searchResultsProvider((text: text, filter: filter)));
    final data = results.value;
    if (data == null) {
      // The local index answers within a frame, so a spinner on every keystroke would only flicker.
      return results.hasError ? _Message('Could not search: ${results.error}') : const SizedBox.shrink();
    }
    final tasks = data.tasks;
    if (tasks.isEmpty) {
      return _Message(
        text.isEmpty ? 'No tasks match those filters.' : 'No tasks match "$text".',
        key: const Key('searchEmpty'),
      );
    }
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    return ListView.builder(
      itemCount: tasks.length,
      itemBuilder: (_, index) {
        final t = tasks[index];
        final match = data.checklistMatches[t.id];
        return ListTile(
          key: Key('result-${t.id}'),
          title: Text(
            t.title.isEmpty ? '(untitled)' : t.title,
            style: t.status == TaskStatus.open.value
                ? null
                : TextStyle(decoration: TextDecoration.lineThrough, color: muted),
          ),
          subtitle: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(listNames[t.listId] ?? '', key: Key('resultList-${t.id}'), style: TextStyle(color: muted)),
              if (match != null)
                Text(
                  'Checklist: $match',
                  key: Key('resultChecklist-${t.id}'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: muted),
                ),
            ],
          ),
          onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => TaskDetailScreen(task: t))),
        );
      },
    );
  }
}

class _Message extends StatelessWidget {
  const _Message(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) =>
      Center(child: Padding(padding: const EdgeInsets.all(32), child: Text(text, textAlign: TextAlign.center)));
}
