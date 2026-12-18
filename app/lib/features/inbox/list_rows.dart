import '../../core/db/database.dart';
import '../../core/tasks/task_order.dart';
import '../../core/tasks/task_pin.dart';
import '../../core/tasks/task_postpone.dart';
import '../../core/tasks/task_status.dart';
import '../../core/tasks/task_tree.dart';

/// A flat row descriptor for [ListView.builder] in a task list, so building widgets stays lazy even with thousands of
/// rows.
sealed class ListRow {
  const ListRow();
}

final class PinnedHeaderRow extends ListRow {
  const PinnedHeaderRow(this.count);

  final int count;
}

final class GroupHeaderRow extends ListRow {
  const GroupHeaderRow({required this.label, required this.count, this.dayTarget});

  final String label;
  final int count;
  final PostponeTarget? dayTarget;
}

final class DayDropRow extends ListRow {
  const DayDropRow(this.day);

  final PostponeTarget day;
}

final class NoSectionDropRow extends ListRow {
  const NoSectionDropRow({required this.listId, this.firstUnsectionedId});

  final String listId;
  final String? firstUnsectionedId;
}

final class EndDropRow extends ListRow {
  const EndDropRow({required this.listId, required this.label, this.sectionId});

  final String listId;
  final String label;
  final String? sectionId;
}

final class SectionHeaderRow extends ListRow {
  const SectionHeaderRow({required this.section, required this.count, this.firstTaskId});

  final Section section;
  final int count;
  final String? firstTaskId;
}

final class CompletedHeaderRow extends ListRow {
  const CompletedHeaderRow({required this.count, required this.collapsed});

  final int count;
  final bool collapsed;
}

final class TaskRow extends ListRow {
  const TaskRow({
    required this.task,
    this.depth = 0,
    this.above,
    this.section,
    this.menu = true,
    this.draggable = true,
    this.listId,
    this.reorder = false,
    this.dayTarget,
    this.keyPrefix = '',
    this.collapsed = false,
    this.moveUpBeforeId,
    this.canMoveDown = false,
    this.moveDownBeforeId,
  });

  final Task task;
  final int depth;
  final String? above;
  final String? section;
  final bool menu;
  final bool draggable;
  final String? listId;
  final bool reorder;
  final PostponeTarget? dayTarget;
  final String keyPrefix;
  final bool collapsed;
  final String? moveUpBeforeId;
  final bool canMoveDown;
  final String? moveDownBeforeId;
}

/// Builds the flat row descriptors for a list: pinned tasks first, then unsectioned tasks and sections (or groups when
/// [group] is not [TaskGroup.none]), then the Completed section at the foot.
List<ListRow> buildListRows(
  List<Task> items,
  List<Section> sections, {
  required String listId,
  bool manual = true,
  TaskGroup group = TaskGroup.none,
  String? zone,
  Map<String, String> listNames = const {},
  bool completedCollapsed = false,
  Set<String> collapsedParents = const {},
  DateTime? now,
}) {
  final known = {for (final s in sections) s.id};
  // Each block is a top-level task followed by the subtasks under it.
  final blocks = <List<({Task item, int depth})>>[];
  for (final row in arrangeTree(items, idOf: (t) => t.id, parentOf: (t) => t.parentId)) {
    if (row.depth == 0) {
      blocks.add([row]);
    } else {
      blocks.last.add(row);
    }
  }
  bool isDone(List<({Task item, int depth})> block) => block.first.item.status == TaskStatus.completed.value;
  final pinned = [for (final b in blocks) if (showsPinned(b.first.item)) b];
  final open = [for (final b in blocks) if (!isDone(b) && !showsPinned(b.first.item)) b];
  final head = <ListRow>[
    if (pinned.isNotEmpty) PinnedHeaderRow(pinned.length),
    for (final block in pinned)
      for (final row in _visibleBlock(block, collapsedParents))
        TaskRow(
          task: row.item,
          depth: row.depth,
          section: known.contains(block.first.item.sectionId) ? block.first.item.sectionId : null,
          menu: group == TaskGroup.none,
          collapsed: collapsedParents.contains(row.item.id),
        ),
  ];
  final done = [for (final b in blocks) if (isDone(b)) b];

  if (group != TaskGroup.none) {
    final groups = groupRows(
      [for (final b in open) ..._visibleBlock(b, collapsedParents)],
      group,
      now: now ?? DateTime.now(),
      zone: zone,
      listNames: listNames,
    );
    final days = group == TaskGroup.due
        ? const [PostponeTarget.today, PostponeTarget.tomorrow, PostponeTarget.noDate]
        : const <PostponeTarget>[];
    PostponeTarget? targetOf(String label) => days.where((d) => d.label == label).firstOrNull;

    return [
      ...head,
      for (final g in groups) ...[
        GroupHeaderRow(
          label: g.label,
          count: g.rows.where((r) => r.depth == 0).length,
          dayTarget: targetOf(g.label),
        ),
        for (final row in g.rows)
          TaskRow(
            task: row.item,
            depth: row.depth,
            menu: false,
            dayTarget: targetOf(g.label),
            keyPrefix: '${g.label}/',
            collapsed: collapsedParents.contains(row.item.id),
          ),
      ],
      for (final day in days)
        if (!groups.any((g) => g.label == day.label)) DayDropRow(day),
      ..._completedRows(done, known: known, collapsed: completedCollapsed, collapsedParents: collapsedParents, menu: false),
    ];
  }

  bool inSection(List<({Task item, int depth})> block, String id) => block.first.item.sectionId == id;
  final shown = <Object>[
    for (final b in open)
      if (!known.contains(b.first.item.sectionId)) ..._visibleBlock(b, collapsedParents),
  ];
  for (final s in sections) {
    shown.add(s);
    if (!s.collapsed) {
      for (final b in open.where((b) => inSection(b, s.id))) {
        shown.addAll(_visibleBlock(b, collapsedParents));
      }
    }
  }

  final rows = <ListRow>[...head];
  String? above;
  String? section;
  String? firstIn(String? sectionId) {
    for (final b in blocks) {
      final task = b.first.item;
      if (showsPinned(task)) continue;
      if ((known.contains(task.sectionId) ? task.sectionId : null) == sectionId) return task.id;
    }
    return null;
  }

  final unsectionedTopIds = [
    for (final b in open)
      if (!known.contains(b.first.item.sectionId)) b.first.item.id,
  ];
  final sectionTopIds = {
    for (final s in sections)
      s.id: [for (final b in open.where((b) => inSection(b, s.id))) b.first.item.id],
  };

  if (sections.isNotEmpty) {
    rows.add(NoSectionDropRow(listId: listId, firstUnsectionedId: firstIn(null)));
  }
  var topIndex = 0;
  for (final entry in shown) {
    if (entry is Section) {
      above = null;
      section = entry.id;
      topIndex = 0;
      final count = open.where((b) => inSection(b, entry.id)).fold(0, (n, b) => n + b.length);
      rows.add(SectionHeaderRow(section: entry, count: count, firstTaskId: firstIn(entry.id)));
    } else {
      final row = entry as ({Task item, int depth});
      String? moveUpBeforeId;
      var canMoveDown = false;
      String? moveDownBeforeId;
      if (manual && row.depth == 0) {
        final placeIds = section == null ? unsectionedTopIds : sectionTopIds[section]!;
        if (topIndex > 0) moveUpBeforeId = placeIds[topIndex - 1];
        if (topIndex + 1 < placeIds.length) {
          canMoveDown = true;
          moveDownBeforeId = topIndex + 2 < placeIds.length ? placeIds[topIndex + 2] : null;
        }
        topIndex++;
      }
      rows.add(
        TaskRow(
          task: row.item,
          depth: row.depth,
          above: above,
          section: section,
          listId: listId,
          reorder: manual,
          collapsed: collapsedParents.contains(row.item.id),
          moveUpBeforeId: moveUpBeforeId,
          canMoveDown: canMoveDown,
          moveDownBeforeId: moveDownBeforeId,
        ),
      );
      above = row.item.id;
    }
  }
  rows.add(
    EndDropRow(
      listId: listId,
      label: sections.isEmpty ? 'End of the list' : 'End of ${sections.last.name}',
      sectionId: sections.isEmpty ? null : sections.last.id,
    ),
  );
  rows.addAll(_completedRows(done, known: known, collapsed: completedCollapsed, collapsedParents: collapsedParents));
  return rows;
}

/// The ids of the task rows of [rows], in the order they are shown, top to bottom. A task listed in several tag groups
/// counts at its first place.
List<String> shownRowIds(List<ListRow> rows) {
  final seen = <String>{};
  return [
    for (final row in rows)
      if (row is TaskRow && seen.add(row.task.id)) row.task.id,
  ];
}

List<({Task item, int depth})> _visibleBlock(
  List<({Task item, int depth})> block,
  Set<String> collapsedParents,
) {
  if (collapsedParents.isEmpty || block.length == 1) return block;
  final visible = <({Task item, int depth})>[];
  int? skipBelow;
  for (final row in block) {
    if (skipBelow != null && row.depth > skipBelow) continue;
    skipBelow = null;
    visible.add(row);
    if (collapsedParents.contains(row.item.id)) skipBelow = row.depth;
  }
  return visible;
}

List<ListRow> _completedRows(
  List<List<({Task item, int depth})>> done, {
  required Set<String> known,
  required bool collapsed,
  Set<String> collapsedParents = const {},
  bool menu = true,
}) {
  if (done.isEmpty) return const [];
  final rows = <ListRow>[CompletedHeaderRow(count: done.length, collapsed: collapsed)];
  if (collapsed) return rows;
  String? above;
  for (final block in done) {
    final sectionId = block.first.item.sectionId;
    final section = known.contains(sectionId) ? sectionId : null;
    for (final row in _visibleBlock(block, collapsedParents)) {
      rows.add(
        TaskRow(
          task: row.item,
          depth: row.depth,
          above: above,
          section: section,
          menu: menu,
          draggable: false,
          keyPrefix: 'completed/',
          collapsed: collapsedParents.contains(row.item.id),
        ),
      );
      above = row.item.id;
    }
  }
  return rows;
}
