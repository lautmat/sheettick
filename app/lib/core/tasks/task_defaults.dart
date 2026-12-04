import 'dart:convert';

import '../db/database.dart';
import 'priority.dart';
import 'smart_lists.dart';
import 'task_dates.dart';

/// Which calendar day a new task gets when the quick-add text names no date.
enum DefaultDate {
  none('none', 'No date'),
  today('today', 'Today'),
  tomorrow('tomorrow', 'Tomorrow');

  const DefaultDate(this.value, this.label);

  final String value;
  final String label;

  static DefaultDate of(String? value) => values.firstWhere((d) => d.value == value, orElse: () => today);
}

/// Per-device defaults for new tasks created from the quick-add bar, stored in `device_state` (never synced).
///
/// Defaults match the existing app behavior: due today, no priority, and added to the list currently on screen
/// (`listId == null`, falling back to the Inbox from smart lists).
class TaskDefaults {
  const TaskDefaults({
    this.date = DefaultDate.today,
    this.priority = Priority.none,
    this.listId,
  });

  factory TaskDefaults.parse(String? raw) {
    if (raw == null || raw.isEmpty) return const TaskDefaults();
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, Object?>) return const TaskDefaults();
      final listRaw = decoded['list_id'];
      final listId = listRaw is String && listRaw.isNotEmpty ? listRaw : null;
      final prioRaw = decoded['priority'];
      return TaskDefaults(
        date: DefaultDate.of(decoded['date'] as String?),
        priority: Priority.of(prioRaw is int ? prioRaw : 0),
        listId: listId,
      );
    } catch (_) {
      return const TaskDefaults();
    }
  }

  final DefaultDate date;
  final Priority priority;

  /// Target list id when adding a task without `^list`, or null to use the list on screen (Inbox in smart lists).
  final String? listId;

  String encode() => jsonEncode({
    'date': date.value,
    'priority': priority.value,
    if (listId != null && listId!.isNotEmpty) 'list_id': listId,
  });

  TaskDefaults copyWith({
    DefaultDate? date,
    Priority? priority,
    String? listId,
    bool clearList = false,
  }) => TaskDefaults(
    date: date ?? this.date,
    priority: priority ?? this.priority,
    listId: clearList ? null : (listId ?? this.listId),
  );

  @override
  bool operator ==(Object other) =>
      other is TaskDefaults && other.date == date && other.priority == priority && other.listId == listId;

  @override
  int get hashCode => Object.hash(date, priority, listId);
}

Future<TaskDefaults> loadTaskDefaults(AppDatabase db) async =>
    TaskDefaults.parse(await db.getDeviceState(DeviceStateKeys.taskDefaults));

Future<void> saveTaskDefaults(AppDatabase db, TaskDefaults value) =>
    db.setDeviceState(DeviceStateKeys.taskDefaults, value.encode());

/// The default due day for a new task given [wallNow] (wall-clock reading in the device zone) and optional [smart]
/// list context. Adding in Today, Tomorrow, Next 7 Days, or No Date uses that smart list's own date rule; otherwise
/// [defaults.date] applies.
DateTime? defaultDueDay(TaskDefaults defaults, DateTime wallNow, {SmartList? smart}) {
  final today = dayOf(wallNow);
  switch (smart) {
    case SmartList.today:
    case SmartList.next7Days:
      return today;
    case SmartList.tomorrow:
      return today.add(const Duration(days: 1));
    case SmartList.noDate:
      return null;
    case SmartList.all:
    case SmartList.completed:
    case SmartList.wontDo:
    case SmartList.trash:
    case null:
      return switch (defaults.date) {
        DefaultDate.none => null,
        DefaultDate.today => today,
        DefaultDate.tomorrow => today.add(const Duration(days: 1)),
      };
  }
}

/// Resolves the fallback list id from [defaults] among live, unarchived [lists], or [currentListId] when unset or gone.
String resolveDefaultListId(TaskDefaults defaults, Iterable<TaskList> lists, String currentListId) {
  final wanted = defaults.listId;
  if (wanted == null) return currentListId;
  final live = lists.any((l) => l.id == wanted && !l.deleted && !l.archived);
  return live ? wanted : currentListId;
}
