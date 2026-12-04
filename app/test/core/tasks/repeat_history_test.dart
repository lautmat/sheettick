import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sheettick/core/db/database.dart';
import 'package:sheettick/core/sync/local_store.dart';
import 'package:sheettick/core/sync/local_writer.dart';
import 'package:sheettick/core/tasks/repeat_history.dart';
import 'package:sheettick/core/tasks/task_completion.dart';
import 'package:sheettick/core/tasks/task_skip.dart';
import 'package:sheettick/core/tasks/task_status.dart';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late AppDatabase db;
  late LocalWriter writer;
  late String inbox;
  const zone = 'Europe/Paris';

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    writer = LocalWriter(DriftLocalStore(db), deviceId: 'win-test');
    inbox = await writer.insert('lists', {'name': 'Inbox', 'is_inbox': true});
  });

  tearDown(() => db.close());

  test('tracks done, wontDo, and skipped occurrences and computes consecutive done streak', () async {
    final t1 = await writer.insert('tasks', {
      'list_id': inbox,
      'title': 'Vitamins',
      'due_at': '2026-11-01',
      'all_day': true,
      'rrule': 'RRULE:FREQ=DAILY',
    });
    Future<Task> task(String id) => (db.select(db.tasks)..where((t) => t.id.equals(id))).getSingle();

    // Day 1: done
    final t2Id = (await setTaskStatus(
      writer,
      await task(t1),
      TaskStatus.completed,
      now: DateTime.utc(2026, 11, 1, 9),
      zone: zone,
    ))!;
    // Day 2: won't do (breaks earlier streak, before newer completions)
    final t3Id = (await setTaskStatus(
      writer,
      await task(t2Id),
      TaskStatus.wontDo,
      now: DateTime.utc(2026, 11, 2, 9),
      zone: zone,
    ))!;
    // Day 3: done
    final t4Id = (await setTaskStatus(
      writer,
      await task(t3Id),
      TaskStatus.completed,
      now: DateTime.utc(2026, 11, 3, 9),
      zone: zone,
    ))!;
    // Day 4: done
    final t5Id = (await setTaskStatus(
      writer,
      await task(t4Id),
      TaskStatus.completed,
      now: DateTime.utc(2026, 11, 4, 9),
      zone: zone,
    ))!;

    var all = await db.select(db.tasks).get();
    var h = buildRepeatHistory(await task(t5Id), all, zone: zone);
    expect(h.streak, 2);
    expect(h.occurrences.map((o) => (o.day.day, o.outcome)), [
      (4, OccurrenceOutcome.done),
      (3, OccurrenceOutcome.done),
      (2, OccurrenceOutcome.wontDo),
      (1, OccurrenceOutcome.done),
    ]);

    // Skipping Day 5 adds ex_dates and stops the active streak at 0.
    expect(await skipOccurrence(writer, await task(t5Id), zone: zone), SkipOutcome.skipped);
    all = await db.select(db.tasks).get();
    h = buildRepeatHistory(await task(t5Id), all, zone: zone);
    expect(h.streak, 0);
    expect(h.occurrences.first.day, DateTime.utc(2026, 11, 5));
    expect(h.occurrences.first.outcome, OccurrenceOutcome.skipped);
  });

  test('ignores tasks in other lists, deleted rows, and different titles', () async {
    final otherList = await writer.insert('lists', {'name': 'Work'});
    final activeId = await writer.insert('tasks', {
      'list_id': inbox,
      'title': 'Stretch',
      'due_at': '2026-11-10',
      'all_day': true,
      'rrule': 'RRULE:FREQ=DAILY',
    });
    await writer.insert('tasks', {
      'list_id': otherList,
      'title': 'Stretch',
      'due_at': '2026-11-09',
      'all_day': true,
      'status': TaskStatus.completed.value,
    });
    final deletedId = await writer.insert('tasks', {
      'list_id': inbox,
      'title': 'Stretch',
      'due_at': '2026-11-08',
      'all_day': true,
      'status': TaskStatus.completed.value,
    });
    await writer.delete('tasks', deletedId);
    await writer.insert('tasks', {
      'list_id': inbox,
      'title': 'Meditate',
      'due_at': '2026-11-07',
      'all_day': true,
      'status': TaskStatus.completed.value,
    });

    final active = await (db.select(db.tasks)..where((t) => t.id.equals(activeId))).getSingle();
    final h = buildRepeatHistory(active, await db.select(db.tasks).get(), zone: zone);
    expect(h.occurrences, isEmpty);
    expect(h.streak, 0);
  });
}
