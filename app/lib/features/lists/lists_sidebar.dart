import 'package:drift/drift.dart' show BooleanExpressionOperators;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/db/database.dart';
import '../../core/providers.dart';
import '../../core/tasks/smart_lists.dart';
import '../../core/tasks/tags.dart';
import '../../core/tasks/task_dates.dart';
import '../../core/tasks/task_postpone.dart';
import '../../core/sync/sync_controller.dart';
import '../../core/tasks/task_bulk.dart';
import '../../core/tasks/task_status.dart';
import '../common/colour_dialog.dart';
import '../common/local_edit.dart';
import '../common/name_dialog.dart';
import '../common/pick_dialog.dart';
import '../import/import_dialog.dart';
import '../tasks/task_drag.dart';
import 'lists_providers.dart';

/// Screens at least this wide keep the sidebar beside the list; narrower ones put it in a drawer.
const kSidebarBreakpoint = 720.0;
const kSidebarWidth = 280.0;

/// Open task counts shown in the sidebar.
class SidebarCounts {
  const SidebarCounts({
    this.smart = const {},
    this.todayOverdue = 0,
    this.lists = const {},
    this.tags = const {},
  });

  final Map<SmartList, int> smart;
  final int todayOverdue;
  final Map<String, int> lists;
  final Map<String, int> tags;
}

final sidebarCountsProvider = StreamProvider<SidebarCounts>((ref) {
  final db = ref.watch(appDatabaseProvider);
  final zone = ref.watch(deviceZoneProvider).value;
  final query = db.select(db.tasks)
    ..where((t) => t.deleted.equals(false) & t.status.equals(TaskStatus.open.value));
  return query.watch().map((tasks) {
    final now = DateTime.now();
    final wallNow = TaskDates(zone: zone).wallOf(now);
    final smart = <SmartList, int>{
      SmartList.today: 0,
      SmartList.tomorrow: 0,
      SmartList.next7Days: 0,
      SmartList.all: 0,
      SmartList.noDate: 0,
    };
    var overdue = 0;
    final lists = <String, int>{};
    final tags = <String, int>{};

    for (final task in tasks) {
      final listId = task.listId;
      if (listId != null) {
        lists[listId] = (lists[listId] ?? 0) + 1;
      }
      for (final tag in parseTags(task.tags)) {
        final key = tag.toLowerCase();
        tags[key] = (tags[key] ?? 0) + 1;
      }
      for (final s in smart.keys) {
        if (smartListHas(s, task, now: now, zone: zone)) {
          smart[s] = smart[s]! + 1;
        }
      }
      final day = TaskDates.fromRow(
        dueAt: task.dueAt,
        allDay: task.allDay,
        tz: task.tz,
        deviceZone: zone,
      ).due;
      if (day != null && daysBetween(wallNow, day) < 0) {
        overdue++;
      }
    }

    return SidebarCounts(smart: smart, todayOverdue: overdue, lists: lists, tags: tags);
  });
});

/// Folder ids collapsed in the sidebar.
class CollapsedFolders extends Notifier<Set<String>> {
  @override
  Set<String> build() => const {};

  void toggle(String folderId) {
    state = state.contains(folderId)
        ? state.where((id) => id != folderId).toSet()
        : {...state, folderId};
  }
}

final collapsedFoldersProvider = NotifierProvider<CollapsedFolders, Set<String>>(CollapsedFolders.new);

/// Folders with their lists, the Archived lists, tags, and buttons to add a list or a folder.
class ListsSidebar extends ConsumerWidget {
  const ListsSidebar({super.key, this.footer});

  final Widget? footer;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lists = ref.watch(sidebarListsProvider).value ?? const <TaskList>[];
    final folders = ref.watch(foldersProvider).value ?? const <Folder>[];
    final tags = ref.watch(tagsProvider).value ?? const <Tag>[];
    final collapsedFolders = ref.watch(collapsedFoldersProvider);
    final folderIds = {for (final f in folders) f.id};
    // A list whose folder was deleted shows at the top level.
    bool inFolder(TaskList l) => !l.isInbox && l.folderId != null && folderIds.contains(l.folderId);
    final live = lists.where((l) => !l.archived).toList();
    final archived = lists.where((l) => l.archived && !l.isInbox).toList();
    final tagEntries = tagTree(tags);
    final scheme = Theme.of(context).colorScheme;
    final headerStyle = Theme.of(context).textTheme.labelMedium?.copyWith(
          color: scheme.onSurfaceVariant,
          letterSpacing: 0.6,
          fontWeight: FontWeight.w600,
        );

    final listView = ListView(
      padding: const EdgeInsets.symmetric(vertical: 8),
      children: [
        for (final s in SmartList.values.where((s) => s.index < SmartList.completed.index)) _SmartTile(smart: s),
        const Divider(height: 16, indent: 12, endIndent: 12),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 2, 6, 2),
          child: Row(
            children: [
              Text('LISTS', style: headerStyle),
              const Spacer(),
              IconButton(
                key: const Key('newList'),
                tooltip: 'New list',
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                icon: const Icon(Icons.add, size: 17),
                onPressed: () => _newList(context, ref),
              ),
              IconButton(
                key: const Key('newFolder'),
                tooltip: 'New folder',
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                icon: const Icon(Icons.create_new_folder_outlined, size: 16),
                onPressed: () => _newFolder(context, ref),
              ),
            ],
          ),
        ),
        for (final l in live.where((l) => !inFolder(l))) _ListTile(list: l),
        for (final f in folders) ...[
          _FolderHeader(folder: f, collapsed: collapsedFolders.contains(f.id)),
          if (!collapsedFolders.contains(f.id))
            for (final l in live.where((l) => l.folderId == f.id && !l.isInbox)) _ListTile(list: l, indented: true),
        ],
        if (archived.isNotEmpty) _ArchivedSection(lists: archived),
        const Divider(height: 16, indent: 12, endIndent: 12),
        for (final s in SmartList.values.where((s) => s.index >= SmartList.completed.index)) _SmartTile(smart: s),
        const Divider(height: 16, indent: 12, endIndent: 12),
        Padding(
          key: const Key('tagsHeader'),
          padding: const EdgeInsets.fromLTRB(16, 2, 6, 2),
          child: Row(
            children: [
              Text('TAGS', style: headerStyle),
              const Spacer(),
              IconButton(
                key: const Key('newTag'),
                tooltip: 'New tag',
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                icon: const Icon(Icons.add, size: 17),
                onPressed: () => _newTag(context, ref),
              ),
            ],
          ),
        ),
        for (final entry in tagEntries) _TagTile(tag: entry.tag, depth: entry.depth),
        if (kDevTools)
          ListTile(
            key: const Key('importTickTick'),
            visualDensity: const VisualDensity(vertical: -2),
            leading: const Icon(Icons.download_outlined, size: 18),
            title: const Text('Import from TickTick (dev)'),
            onTap: () => showTickTickImportDialog(context),
          ),
      ],
    );
    if (footer == null) return listView;
    return Column(
      children: [
        Expanded(child: listView),
        const Divider(height: 1),
        footer!,
      ],
    );
  }
}

// ---- Lists ------------------------------------------------------------------------------------------------------

const _smartIcons = {
  SmartList.today: Icons.today_outlined,
  SmartList.tomorrow: Icons.event_outlined,
  SmartList.next7Days: Icons.date_range_outlined,
  SmartList.all: Icons.all_inbox_outlined,
  SmartList.noDate: Icons.event_busy_outlined,
  SmartList.completed: Icons.check_circle_outline,
  SmartList.wontDo: Icons.block_outlined,
  SmartList.trash: Icons.delete_outline,
};

/// One of the built-in lists that show tasks from every list.
class _SmartTile extends ConsumerWidget {
  const _SmartTile({required this.smart});

  final SmartList smart;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final counts = ref.watch(sidebarCountsProvider).value ?? const SidebarCounts();
    final count = counts.smart[smart] ?? 0;
    final overdue = smart == SmartList.today ? counts.todayOverdue : 0;

    final tile = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
      child: ListTile(
        key: Key('smart-${smart.name}'),
        visualDensity: const VisualDensity(vertical: -2),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        selectedTileColor: scheme.primaryContainer.withValues(alpha: 0.45),
        selected: ref.watch(selectedSmartListProvider) == smart,
        leading: Icon(_smartIcons[smart]),
        title: Text(smart.label),
        trailing: (count == 0 && overdue == 0)
            ? null
            : Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (overdue > 0)
                    Container(
                      margin: const EdgeInsets.only(right: 6),
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                      decoration: BoxDecoration(
                        color: scheme.errorContainer,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        '$overdue',
                        style: Theme.of(context).textTheme.labelSmall?.copyWith(
                              color: scheme.onErrorContainer,
                              fontWeight: FontWeight.w600,
                            ),
                      ),
                    ),
                  if (count > 0)
                    Text(
                      '$count',
                      style: Theme.of(context).textTheme.labelMedium?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                ],
              ),
        onTap: () {
          openSmartList(ref, smart);
          Scaffold.maybeOf(context)?.closeDrawer();
        },
      ),
    );
    // Dropping tasks on Today or Tomorrow gives them that day.
    final day = switch (smart) {
      SmartList.today => PostponeTarget.today,
      SmartList.tomorrow => PostponeTarget.tomorrow,
      _ => null,
    };
    return day == null ? tile : DayDropTarget(target: day, child: tile);
  }
}

class _ListTile extends ConsumerWidget {
  const _ListTile({required this.list, this.indented = false});

  final TaskList list;
  final bool indented;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final inOther = ref.watch(selectedSmartListProvider) != null || ref.watch(selectedTagIdProvider) != null;
    final activeId = inOther ? null : ref.watch(activeListProvider).value?.id;
    final scheme = Theme.of(context).colorScheme;
    // Tasks dropped on a list go to the end of it, outside any section.
    return TaskDropTarget(
      accepts: (dragged) => !list.archived && dragged.any((t) => t.listId != list.id),
      onDrop: (dragged) => dropTasksOnList(ref, dragged, list),
      child: _tile(context, ref, scheme, activeId),
    );
  }

  Widget _tile(BuildContext context, WidgetRef ref, ColorScheme scheme, String? activeId) {
    final counts = ref.watch(sidebarCountsProvider).value ?? const SidebarCounts();
    final count = counts.lists[list.id] ?? 0;

    final tile = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
      child: ListTile(
        key: Key('list-${list.id}'),
        visualDensity: const VisualDensity(vertical: -2),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        selectedTileColor: scheme.primaryContainer.withValues(alpha: 0.45),
        contentPadding: EdgeInsets.only(left: indented ? 24 : 12, right: list.isInbox ? 12 : 0),
        selected: activeId == list.id,
        leading: list.isInbox
            ? const Icon(Icons.inbox_outlined)
            : Icon(Icons.circle, size: 12, color: parseHexColour(list.color) ?? scheme.outlineVariant),
        title: Text(list.name.isEmpty ? '(untitled)' : list.name, overflow: TextOverflow.ellipsis),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (count > 0)
              Padding(
                padding: EdgeInsets.only(right: list.isInbox ? 0 : 2),
                child: Text(
                  '$count',
                  style: Theme.of(context).textTheme.labelMedium?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ),
            if (!list.isInbox) _ListMenu(list: list),
          ],
        ),
        onTap: () {
          openList(ref, list.id);
          Scaffold.maybeOf(context)?.closeDrawer();
        },
      ),
    );
    if (list.isInbox) return tile;
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onSecondaryTapDown: (d) => _showListContextMenu(context, ref, d.globalPosition, list),
      child: tile,
    );
  }
}

Future<void> _showListContextMenu(
  BuildContext context,
  WidgetRef ref,
  Offset globalPosition,
  TaskList list,
) async {
  final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
  final action = await showMenu<_ListAction>(
    context: context,
    position: RelativeRect.fromRect(globalPosition & Size.zero, Offset.zero & overlay.size),
    items: const [
      PopupMenuItem(value: _ListAction.rename, child: Text('Rename')),
      PopupMenuItem(value: _ListAction.colour, child: Text('Colour')),
      PopupMenuItem(value: _ListAction.move, child: Text('Move to folder')),
      PopupMenuItem(value: _ListAction.archive, child: Text('Archive')),
      PopupMenuItem(value: _ListAction.delete, child: Text('Delete')),
    ],
  );
  if (action == null || !context.mounted) return;
  switch (action) {
    case _ListAction.rename:
      await _renameList(context, ref, list);
    case _ListAction.colour:
      await _colourList(context, ref, list);
    case _ListAction.move:
      await _moveList(context, ref, list);
    case _ListAction.archive:
      if (ref.read(selectedListIdProvider) == list.id) ref.read(selectedListIdProvider.notifier).select(null);
      await updateRow(ref, 'lists', list.id, {'archived': true});
    case _ListAction.delete:
      await _deleteList(context, ref, list);
  }
}

enum _ListAction { rename, colour, move, archive, delete }

class _ListMenu extends ConsumerWidget {
  const _ListMenu({required this.list});

  final TaskList list;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return PopupMenuButton<_ListAction>(
      key: Key('listMenu-${list.id}'),
      tooltip: 'List options',
      onSelected: (action) {
        switch (action) {
          case _ListAction.rename:
            _renameList(context, ref, list);
          case _ListAction.colour:
            _colourList(context, ref, list);
          case _ListAction.move:
            _moveList(context, ref, list);
          case _ListAction.archive:
            // Leave the list on screen if it was the one open; the Inbox takes its place.
            if (ref.read(selectedListIdProvider) == list.id) ref.read(selectedListIdProvider.notifier).select(null);
            updateRow(ref, 'lists', list.id, {'archived': true});
          case _ListAction.delete:
            _deleteList(context, ref, list);
        }
      },
      itemBuilder: (_) => const [
        PopupMenuItem(value: _ListAction.rename, child: Text('Rename')),
        PopupMenuItem(value: _ListAction.colour, child: Text('Colour')),
        PopupMenuItem(value: _ListAction.move, child: Text('Move to folder')),
        PopupMenuItem(value: _ListAction.archive, child: Text('Archive')),
        PopupMenuItem(value: _ListAction.delete, child: Text('Delete')),
      ],
    );
  }
}

class _ArchivedSection extends ConsumerWidget {
  const _ArchivedSection({required this.lists});

  final List<TaskList> lists;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ExpansionTile(
      key: const Key('archived'),
      leading: const Icon(Icons.archive_outlined),
      title: Text('Archived (${lists.length})'),
      children: [
        for (final l in lists)
          ListTile(
            key: Key('archived-${l.id}'),
            contentPadding: const EdgeInsets.only(left: 32, right: 8),
            title: Text(l.name.isEmpty ? '(untitled)' : l.name, overflow: TextOverflow.ellipsis),
            trailing: IconButton(
              tooltip: 'Restore',
              icon: const Icon(Icons.unarchive_outlined),
              onPressed: () => updateRow(ref, 'lists', l.id, {'archived': false}),
            ),
          ),
      ],
    );
  }
}

Future<void> _newList(BuildContext context, WidgetRef ref) async {
  final name = await showDialog<String>(
    context: context,
    builder: (_) => const NameDialog(title: 'New list'),
  );
  if (name == null || name.trim().isEmpty) return;
  // Read the lists when the name is in, not when the sidebar was built: the snapshot may still be loading.
  final lists = await ref.read(sidebarListsProvider.future);
  final writer = await ref.read(localWriterProvider.future);
  final id = await writer.insert('lists', {
    'name': name.trim(),
    'sort_order': nextSortOrder(lists.map((l) => l.sortOrder)),
  });
  openList(ref, id);
  ref.read(syncControllerProvider.notifier).requestSoon();
}

Future<void> _renameList(BuildContext context, WidgetRef ref, TaskList list) async {
  final name = await showDialog<String>(
    context: context,
    builder: (_) => NameDialog(title: 'Rename list', initial: list.name),
  );
  if (name == null || name.trim().isEmpty || name.trim() == list.name) return;
  await updateRow(ref, 'lists', list.id, {'name': name.trim()});
}

Future<void> _colourList(BuildContext context, WidgetRef ref, TaskList list) async {
  // '' means "no colour"; null means the dialog was cancelled.
  final picked = await showDialog<String>(
    context: context,
    builder: (_) => ColourDialog(current: list.color),
  );
  if (picked == null) return;
  await updateRow(ref, 'lists', list.id, {'color': picked.isEmpty ? null : picked});
}

Future<void> _moveList(BuildContext context, WidgetRef ref, TaskList list) async {
  // Wait for the first emission, so the dialog never opens with the folders missing.
  final folders = await ref.read(foldersProvider.future);
  if (!context.mounted) return;
  // '' means "no folder"; null means the dialog was cancelled.
  final picked = await showDialog<String>(
    context: context,
    builder: (_) => PickDialog(
      title: 'Move to folder',
      noneLabel: 'No folder',
      options: [for (final f in folders) (id: f.id, name: f.name)],
      current: list.folderId,
    ),
  );
  if (picked == null) return;
  await updateRow(ref, 'lists', list.id, {'folder_id': picked.isEmpty ? null : picked});
}

/// Tombstones the list. Its live tasks go to the end of the Inbox first, so none is left in a deleted list.
Future<void> _deleteList(BuildContext context, WidgetRef ref, TaskList list) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Delete list?'),
      content: Text('"${list.name}" is removed. Its tasks move to the Inbox.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Delete')),
      ],
    ),
  );
  if (confirmed != true) return;
  final lists = await ref.read(sidebarListsProvider.future);
  final inbox = lists.where((l) => l.isInbox).firstOrNull;
  if (inbox == null) return;
  // Leave the list on screen if it was the one open; the Inbox takes its place.
  if (ref.read(selectedListIdProvider) == list.id) ref.read(selectedListIdProvider.notifier).select(null);
  final writer = await ref.read(localWriterProvider.future);
  final tasks = await writer.store.rowsById('tasks');
  final moving = [
    for (final t in tasks.values)
      if (t.fields['list_id'] == list.id && t.fields['deleted'] != true) t,
  ]..sort((a, b) {
    final byOrder = ((a.fields['sort_order'] as num?)?.toDouble() ?? 0).compareTo(
      (b.fields['sort_order'] as num?)?.toDouble() ?? 0,
    );
    return byOrder != 0 ? byOrder : '${a.fields['created_at']}'.compareTo('${b.fields['created_at']}');
  });
  await moveTasksToListEnd(writer, [for (final t in moving) t.id], inbox.id);
  await writer.delete('lists', list.id);
  ref.read(syncControllerProvider.notifier).requestSoon();
}

// ---- Folders ----------------------------------------------------------------------------------------------------

enum _FolderAction { rename, delete }

class _FolderHeader extends ConsumerWidget {
  const _FolderHeader({required this.folder, required this.collapsed});

  final Folder folder;
  final bool collapsed;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ListTile(
      key: Key('folder-${folder.id}'),
      dense: true,
      leading: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            key: Key('folderToggle-${folder.id}'),
            tooltip: collapsed ? 'Expand folder' : 'Collapse folder',
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 24, minHeight: 24),
            icon: Icon(collapsed ? Icons.chevron_right : Icons.expand_more, size: 18),
            onPressed: () => ref.read(collapsedFoldersProvider.notifier).toggle(folder.id),
          ),
          const SizedBox(width: 2),
          const Icon(Icons.folder_outlined, size: 18),
        ],
      ),
      title: Text(
        folder.name.isEmpty ? '(untitled)' : folder.name,
        style: Theme.of(context).textTheme.titleSmall,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: PopupMenuButton<_FolderAction>(
        key: Key('folderMenu-${folder.id}'),
        tooltip: 'Folder options',
        onSelected: (action) {
          switch (action) {
            case _FolderAction.rename:
              _renameFolder(context, ref, folder);
            case _FolderAction.delete:
              _deleteFolder(context, ref, folder);
          }
        },
        itemBuilder: (_) => const [
          PopupMenuItem(value: _FolderAction.rename, child: Text('Rename')),
          PopupMenuItem(value: _FolderAction.delete, child: Text('Delete')),
        ],
      ),
    );
  }
}

Future<void> _newFolder(BuildContext context, WidgetRef ref) async {
  final name = await showDialog<String>(
    context: context,
    builder: (_) => const NameDialog(title: 'New folder'),
  );
  if (name == null || name.trim().isEmpty) return;
  final folders = await ref.read(foldersProvider.future);
  final writer = await ref.read(localWriterProvider.future);
  await writer.insert('folders', {'name': name.trim(), 'sort_order': nextSortOrder(folders.map((f) => f.sortOrder))});
  ref.read(syncControllerProvider.notifier).requestSoon();
}

Future<void> _renameFolder(BuildContext context, WidgetRef ref, Folder folder) async {
  final name = await showDialog<String>(
    context: context,
    builder: (_) => NameDialog(title: 'Rename folder', initial: folder.name),
  );
  if (name == null || name.trim().isEmpty || name.trim() == folder.name) return;
  await updateRow(ref, 'folders', folder.id, {'name': name.trim()});
}

Future<void> _deleteFolder(BuildContext context, WidgetRef ref, Folder folder) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Delete folder?'),
      content: Text('"${folder.name}" is removed. Its lists stay and move to the top level.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Delete')),
      ],
    ),
  );
  if (confirmed != true) return;
  final writer = await ref.read(localWriterProvider.future);
  await writer.delete('folders', folder.id);
  ref.read(syncControllerProvider.notifier).requestSoon();
}

// ---- Tags -------------------------------------------------------------------------------------------------------

class _TagTile extends ConsumerWidget {
  const _TagTile({required this.tag, required this.depth});

  final Tag tag;
  final int depth;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final inSmart = ref.watch(selectedSmartListProvider) != null;
    final activeTagId = inSmart ? null : ref.watch(selectedTagIdProvider);
    final colour = parseHexColour(tag.color);
    final scheme = Theme.of(context).colorScheme;
    final counts = ref.watch(sidebarCountsProvider).value ?? const SidebarCounts();
    final count = counts.tags[tag.name.toLowerCase()] ?? 0;
    final indent = depth > 4 ? 4 : depth;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
      child: ListTile(
        key: Key('tag-${tag.id}'),
        visualDensity: const VisualDensity(vertical: -2),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        selectedTileColor: scheme.primaryContainer.withValues(alpha: 0.45),
        contentPadding: EdgeInsets.only(left: 12.0 + 16.0 * indent, right: 0),
        selected: activeTagId == tag.id,
        leading: colour != null
            ? Icon(Icons.circle, size: 12, color: colour)
            : const Icon(Icons.tag, size: 16),
        title: Text(tag.name.isEmpty ? '(untitled)' : tag.name, overflow: TextOverflow.ellipsis),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (count > 0)
              Text(
                '$count',
                style: Theme.of(context).textTheme.labelMedium?.copyWith(color: scheme.onSurfaceVariant),
              ),
            _TagMenu(tag: tag),
          ],
        ),
        onTap: () {
          openTag(ref, tag.id);
          Scaffold.maybeOf(context)?.closeDrawer();
        },
      ),
    );
  }
}

enum _TagAction { rename, colour, nest, delete }

class _TagMenu extends ConsumerWidget {
  const _TagMenu({required this.tag});

  final Tag tag;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return PopupMenuButton<_TagAction>(
      key: Key('tagMenu-${tag.id}'),
      tooltip: 'Tag options',
      onSelected: (action) {
        switch (action) {
          case _TagAction.rename:
            _renameTag(context, ref, tag);
          case _TagAction.colour:
            _colourTag(context, ref, tag);
          case _TagAction.nest:
            _nestTag(context, ref, tag);
          case _TagAction.delete:
            _deleteTag(context, ref, tag);
        }
      },
      itemBuilder: (_) => const [
        PopupMenuItem(value: _TagAction.rename, child: Text('Rename')),
        PopupMenuItem(value: _TagAction.colour, child: Text('Colour')),
        PopupMenuItem(value: _TagAction.nest, child: Text('Nest under')),
        PopupMenuItem(value: _TagAction.delete, child: Text('Delete')),
      ],
    );
  }
}

Future<void> _newTag(BuildContext context, WidgetRef ref) async {
  final name = await showDialog<String>(
    context: context,
    builder: (_) => const NameDialog(title: 'New tag'),
  );
  if (name == null || cleanTagName(name) == null) return;
  final writer = await ref.read(localWriterProvider.future);
  await ensureTag(writer, name);
  ref.read(syncControllerProvider.notifier).requestSoon();
}

Future<void> _renameTag(BuildContext context, WidgetRef ref, Tag tag) async {
  final name = await showDialog<String>(
    context: context,
    builder: (_) => NameDialog(title: 'Rename tag', initial: tag.name),
  );
  if (name == null) return;
  final writer = await ref.read(localWriterProvider.future);
  final result = await renameTag(writer, tag.id, name);
  if (result == null) return;
  if (result.mergedIntoId != null && ref.read(selectedTagIdProvider) == tag.id) {
    ref.read(selectedTagIdProvider.notifier).select(result.mergedIntoId);
  }
  ref.read(syncControllerProvider.notifier).requestSoon();
}

Future<void> _colourTag(BuildContext context, WidgetRef ref, Tag tag) async {
  final picked = await showDialog<String>(
    context: context,
    builder: (_) => ColourDialog(current: tag.color),
  );
  if (picked == null) return;
  await updateRow(ref, 'tags', tag.id, {'color': picked.isEmpty ? null : picked});
}

Future<void> _nestTag(BuildContext context, WidgetRef ref, Tag tag) async {
  final allTags = await ref.read(tagsProvider.future);
  if (!context.mounted) return;
  final forbidden = tagSubtreeKeys(allTags, tag.name);
  final candidates = [
    for (final t in allTags)
      if (!forbidden.contains(t.name.trim().toLowerCase())) t,
  ];
  final currentParentKey = cleanTagName(tag.parent ?? '')?.toLowerCase();
  final currentId = currentParentKey == null
      ? null
      : candidates.where((t) => t.name.trim().toLowerCase() == currentParentKey).map((t) => t.id).firstOrNull;
  final picked = await showDialog<String>(
    context: context,
    builder: (_) => PickDialog(
      title: 'Nest under tag',
      noneLabel: 'No parent (top level)',
      options: [for (final t in candidates) (id: t.id, name: t.name)],
      current: currentId,
    ),
  );
  if (picked == null) return;
  final parentName = picked.isEmpty ? null : candidates.where((t) => t.id == picked).map((t) => t.name).firstOrNull;
  final writer = await ref.read(localWriterProvider.future);
  await setTagParent(writer, tag.id, parentName);
  ref.read(syncControllerProvider.notifier).requestSoon();
}

Future<void> _deleteTag(BuildContext context, WidgetRef ref, Tag tag) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Delete tag?'),
      content: Text('#${tag.name} is removed from all tasks.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Delete')),
      ],
    ),
  );
  if (confirmed != true) return;
  if (ref.read(selectedTagIdProvider) == tag.id) ref.read(selectedTagIdProvider.notifier).select(null);
  final writer = await ref.read(localWriterProvider.future);
  await deleteTag(writer, tag.id);
  ref.read(syncControllerProvider.notifier).requestSoon();
}
