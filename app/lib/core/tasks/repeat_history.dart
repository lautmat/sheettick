import '../db/database.dart';
import 'recurrence.dart';
import 'task_dates.dart';
import 'task_status.dart';

/// How a past occurrence of a repeating task ended.
enum OccurrenceOutcome {
  done('Done'),
  wontDo("Won't do"),
  skipped('Skipped');

  const OccurrenceOutcome(this.label);

  final String label;
}

/// One past round of a repeating task.
class RepeatOccurrence {
  const RepeatOccurrence({required this.day, required this.outcome, this.completedAt});

  /// Calendar day of the occurrence (UTC midnight container).
  final DateTime day;
  final OccurrenceOutcome outcome;
  final DateTime? completedAt;
}

/// Past occurrences and consecutive completed streak of a repeating task.
class RepeatHistory {
  const RepeatHistory({required this.occurrences, required this.streak});

  /// Most recent first.
  final List<RepeatOccurrence> occurrences;

  /// Consecutive completed occurrences from the latest backwards before any Won't do or Skipped.
  final int streak;
}

String _normTitle(String title) => title.trim().toLowerCase();

DateTime _occurrenceDay(Task o, String? zone) {
  final due = TaskDates.fromRow(dueAt: o.dueAt, allDay: o.allDay, tz: o.tz, deviceZone: zone).due;
  if (due != null) return dayOf(due);
  final completed = TaskDates.fromRow(dueAt: o.completedAt, deviceZone: zone).due;
  if (completed != null) return dayOf(completed);
  final updated = DateTime.tryParse(o.updatedAt);
  return updated != null ? dayOf(TaskDates(zone: zone).wallOf(updated)) : DateTime.utc(2000);
}

/// Links past finished occurrences in the same list with the same title (plus skipped dates in `ex_dates`) without
/// changing the Sheet schema, returning them newest-first with the current completed streak.
RepeatHistory buildRepeatHistory(Task task, Iterable<Task> allTasks, {String? zone}) {
  final key = _normTitle(task.title);
  final entries = <RepeatOccurrence>[];
  final coveredDays = <String>{};

  if (key.isNotEmpty) {
    for (final other in allTasks) {
      if (other.id == task.id || other.deleted) continue;
      if (other.listId != task.listId) continue;
      if ((other.rrule ?? '').trim().isNotEmpty) continue;
      if (_normTitle(other.title) != key) continue;
      if (other.status != TaskStatus.completed.value && other.status != TaskStatus.wontDo.value) continue;

      final day = _occurrenceDay(other, zone);
      final outcome = other.status == TaskStatus.completed.value ? OccurrenceOutcome.done : OccurrenceOutcome.wontDo;
      final completedAt = other.completedAt != null ? DateTime.tryParse(other.completedAt!) : null;
      coveredDays.add(isoDay(day));
      entries.add(RepeatOccurrence(day: day, outcome: outcome, completedAt: completedAt));
    }
  }

  for (final iso in exDays(task.exDates)) {
    if (coveredDays.contains(iso)) continue;
    final parsed = DateTime.tryParse(iso);
    if (parsed == null) continue;
    entries.add(RepeatOccurrence(day: DateTime.utc(parsed.year, parsed.month, parsed.day), outcome: OccurrenceOutcome.skipped));
  }

  entries.sort((a, b) {
    final byDay = b.day.compareTo(a.day);
    if (byDay != 0) return byDay;
    return (b.completedAt ?? b.day).compareTo(a.completedAt ?? a.day);
  });

  var streak = 0;
  for (final o in entries) {
    if (o.outcome != OccurrenceOutcome.done) break;
    streak++;
  }
  return RepeatHistory(occurrences: entries, streak: streak);
}
