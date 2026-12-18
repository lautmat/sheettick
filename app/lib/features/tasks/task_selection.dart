import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/db/database.dart';
import '../../core/providers.dart';
import '../../core/tasks/task_order.dart';
import '../inbox/inbox_providers.dart';
import '../inbox/list_rows.dart';
import '../lists/lists_providers.dart';
import '../sections/sections_providers.dart';
import '../smart/smart_providers.dart';

/// The ids of the tasks picked for a batch edit. Empty means no selection, and the screen is as usual.
///
/// The selection belongs to the list it was made in: showing another list or smart list drops it.
class TaskSelection extends Notifier<Set<String>> {
  /// The task the last pick was made on. A shift-click picks the tasks from here to the one clicked.
  String? _anchor;

  @override
  Set<String> build() {
    ref.listen(selectedListIdProvider, (_, _) => clear());
    ref.listen(selectedSmartListProvider, (_, _) => clear());
    ref.listen(selectedTagIdProvider, (_, _) => clear());
    return const {};
  }

  bool contains(String id) => state.contains(id);

  /// Picks [id] if it is not picked, drops it if it is. Dropping the last one ends the selection.
  void toggle(String id) {
    final next = {...state};
    if (!next.remove(id)) next.add(id);
    _anchor = next.isEmpty ? null : id;
    state = next;
  }

  /// Starts a selection with just [id], or adds it to the one under way.
  void add(String id) {
    _anchor = id;
    state = {...state, id};
  }

  /// Picks every task from the last picked one to [id], both included, in the order of [shown]: what a shift-click does.
  /// It replaces the selection, so moving the end of the range with another shift-click re-picks from the same start.
  /// With nothing picked yet, or an anchor that has left the screen, it picks just [id].
  void selectRange(String id, List<String> shown) {
    final from = _anchor == null ? -1 : shown.indexOf(_anchor!);
    final to = shown.indexOf(id);
    if (from < 0 || to < 0) {
      _anchor = id;
      state = {id};
      return;
    }
    final lo = from < to ? from : to;
    final hi = from > to ? from : to;
    state = {for (var i = lo; i <= hi; i++) shown[i]};
  }

  /// Replaces the selection by [ids].
  void select(Iterable<String> ids) {
    _anchor = null;
    state = {...ids};
  }

  void clear() {
    _anchor = null;
    if (state.isNotEmpty) state = const {};
  }
}

final taskSelectionProvider = NotifierProvider<TaskSelection, Set<String>>(TaskSelection.new);

/// Whether a selection is under way. Rows then show a tick instead of their check box and a tap picks them.
final selectingProvider = Provider<bool>((ref) => ref.watch(taskSelectionProvider).isNotEmpty);

/// The task rows the list on screen draws, top to bottom, the same way the screen builds them: by group where the list
/// is grouped, else by section, with pinned tasks at the head and folded sections and subtasks left out. A smart list
/// shows overdue tasks above the others. A range picked with Shift follows this order, so it covers what is seen
/// between the two clicks and nothing else.
final _screenRowIdsProvider = Provider<List<String>>((ref) {
  final smart = ref.watch(selectedSmartListProvider);
  if (smart != null) return ref.watch(smartListRenderedTasksProvider(smart));
  final tag = ref.watch(activeTagProvider).value;
  if (tag != null) return [for (final t in ref.watch(tagTasksProvider(tag.name)).value ?? const <Task>[]) t.id];
  final list = ref.watch(activeListProvider).value;
  if (list == null) return const <String>[];
  final tasks = ref.watch(listTasksProvider(list.id)).value;
  if (tasks == null) return const <String>[];
  final zone = ref.watch(deviceZoneProvider).value;
  final rows = buildListRows(
    sortTasks(tasks, TaskOrder.of(list.orderBy), zone: zone),
    ref.watch(sectionsProvider(list.id)).value ?? const <Section>[],
    listId: list.id,
    group: TaskGroup.of(list.groupBy),
    zone: zone,
    listNames: {
      for (final l in ref.watch(sidebarListsProvider).value ?? const <TaskList>[]) l.id: l.name,
    },
    completedCollapsed: ref.watch(completedCollapsedProvider).value ?? false,
    collapsedParents: ref.watch(collapsedParentsProvider).value ?? const <String>{},
  );
  return shownRowIds(rows);
});

/// The tasks on screen, in the order their rows are shown: those of the smart list, of the tag or of the list shown.
/// Empty while loading.
final shownTasksProvider = Provider<List<Task>>((ref) {
  final smart = ref.watch(selectedSmartListProvider);
  if (smart != null) return ref.watch(shownSmartTasksProvider(smart)) ?? const <Task>[];
  final tag = ref.watch(activeTagProvider).value;
  if (tag != null) return ref.watch(tagTasksProvider(tag.name)).value ?? const <Task>[];
  final list = ref.watch(activeListProvider).value;
  final tasks = list == null ? const <Task>[] : ref.watch(listTasksProvider(list.id)).value ?? const <Task>[];
  final byId = {for (final t in tasks) t.id: t};
  return [for (final id in ref.watch(_screenRowIdsProvider)) ?byId[id]];
});

/// The picked tasks that are still on screen, in the order they are shown. A task that left (done, moved, synced away)
/// drops out of the batch.
final selectedTasksProvider = Provider<List<Task>>((ref) {
  final ids = ref.watch(taskSelectionProvider);
  if (ids.isEmpty) return const <Task>[];
  return [
    for (final t in ref.watch(shownTasksProvider))
      if (ids.contains(t.id)) t,
  ];
});
