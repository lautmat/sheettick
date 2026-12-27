import '../parse/quick_add.dart';
import '../reminders/reminder_trigger.dart';
import '../sync/local_writer.dart';
import 'tags.dart';
import 'task_dates.dart';

/// A task made from quick-add text.
class CreatedTask {
  const CreatedTask({required this.id, this.missingList});

  final String id;

  /// The list the text named with `^` when no live list has that name; the task went to the fallback list instead.
  final String? missingList;
}

/// Creates the task [parsed] describes, in one transaction.
///
/// It goes to the list the text named with `^` (matched by name, ignoring case; archived and deleted lists do not
/// count), else to [fallbackListId]. A name that matches no list does not create one: the task goes to the fallback list
/// and the name is returned as [CreatedTask.missingList] so the caller can say so. Tags are added the way the task page
/// adds them (see [ensureTag]), so a new tag also gets its row in the `tags` tab. The task is written once, with its
/// tags, so it starts at version 1.
///
/// When the text names no date, the task is due all day on [defaultDay] (a wall-clock reading; only its day is used), so
/// a new task shows in Today. Without [defaultDay] it has no date.
Future<CreatedTask> createQuickAddTask(
  LocalWriter writer,
  QuickAddResult parsed, {
  required String fallbackListId,
  String? taskId,
  DateTime? defaultDay,
  int defaultPriority = 0,
  String? defaultTag,
  String? content,
}) {
  return writer.store.transaction(() async {
    var listId = fallbackListId;
    String? missing;
    final name = parsed.listName?.trim();
    if (name != null && name.isNotEmpty) {
      final lists = (await writer.store.rowsById('lists')).values
          .map((r) => r.fields)
          .where((f) => f['deleted'] != true && f['archived'] != true);
      final hit = lists.where((f) => ((f['name'] as String?) ?? '').trim().toLowerCase() == name.toLowerCase()).firstOrNull;
      if (hit != null) {
        listId = hit['id'] as String;
      } else {
        missing = name;
      }
    }
    var tags = <String>[];
    for (final raw in parsed.tags) {
      final tag = await ensureTag(writer, raw);
      if (tag != null) tags = withTag(tags, tag);
    }
    if (defaultTag != null) {
      final tag = await ensureTag(writer, defaultTag);
      if (tag != null) tags = withTag(tags, tag);
    }
    final priority = parsed.priority ?? (defaultPriority != 0 ? defaultPriority : null);
    final notes = content?.trim() ?? '';
    final id = await writer.insert('tasks', {
      'id': ?taskId,
      'list_id': listId,
      'title': parsed.title,
      if (notes.isNotEmpty) 'content': notes,
      'priority': ?priority,
      if (!parsed.dates.isEmpty) ...{
        ...parsed.dates.toFields(),
        if (!parsed.dates.allDay) 'reminders': encodeReminders([defaultTimedReminder]),
      } else if (defaultDay != null)
        ...TaskDates(due: DateTime.utc(defaultDay.year, defaultDay.month, defaultDay.day), allDay: true).toFields(),
      if (parsed.rrule != null) 'rrule': parsed.rrule,
      if (tags.isNotEmpty) 'tags': formatTags(tags),
    });
    return CreatedTask(id: id, missingList: missing);
  });
}
