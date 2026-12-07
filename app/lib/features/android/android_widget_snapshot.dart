import 'dart:convert';

import '../../core/db/database.dart';
import '../../core/tasks/smart_lists.dart';
import '../../core/tasks/task_dates.dart';

/// Compact representation of one open task in Today's home-screen widget.
class WidgetTaskItem {
  const WidgetTaskItem({
    required this.id,
    required this.title,
    required this.subtitle,
    required this.priority,
  });

  final String id;
  final String title;
  final String subtitle;
  final int priority;

  Map<String, Object?> toJson() => {
    'id': id,
    'title': title,
    'subtitle': subtitle,
    'priority': priority,
  };
}

/// Serialized payload handed to the Android home-screen Today widget.
class TodayWidgetSnapshot {
  const TodayWidgetSnapshot({
    required this.totalCount,
    required this.items,
  });

  final int totalCount;
  final List<WidgetTaskItem> items;

  String toJsonString() => jsonEncode([for (final item in items) item.toJson()]);

  Map<String, Object?> toMethodArgs() => {
    'count': totalCount,
    'itemsJson': toJsonString(),
  };
}

String _formatSubtitle(Task task, {required DateTime now, String? zone, String? listName}) {
  final dates = TaskDates.fromRow(
    dueAt: task.dueAt,
    allDay: task.allDay,
    tz: task.tz,
    deviceZone: zone,
  );
  final head = dates.headline(now);
  final parts = <String>[];
  if (head != null) {
    if (head.days < 0) {
      parts.add('Overdue');
    } else if (head.timed) {
      final hh = head.wall.hour.toString().padLeft(2, '0');
      final mm = head.wall.minute.toString().padLeft(2, '0');
      parts.add('$hh:$mm');
    }
  }
  if (listName != null && listName.isNotEmpty) {
    parts.add(listName);
  }
  return parts.join(' · ');
}

/// Builds a [TodayWidgetSnapshot] matching the ordering and visibility rules of SheetTick's Today smart list.
TodayWidgetSnapshot buildTodayWidgetSnapshot(
  Iterable<Task> visibleTasks, {
  required Map<String, String> listNamesById,
  required DateTime now,
  String? zone,
  int maxItems = 30,
}) {
  final rows = smartListRows(SmartList.today, visibleTasks, now: now, zone: zone);
  final items = <WidgetTaskItem>[
    for (final task in rows.take(maxItems))
      WidgetTaskItem(
        id: task.id,
        title: task.title.trim().isEmpty ? '(untitled)' : task.title.trim(),
        subtitle: _formatSubtitle(
          task,
          now: now,
          zone: zone,
          listName: listNamesById[task.listId],
        ),
        priority: task.priority,
      ),
  ];
  return TodayWidgetSnapshot(totalCount: rows.length, items: items);
}
