import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sheettick/core/db/database.dart';
import 'package:sheettick/core/parse/quick_add.dart';
import 'package:sheettick/core/sync/local_store.dart';
import 'package:sheettick/core/sync/local_writer.dart';
import 'package:sheettick/core/tasks/priority.dart';
import 'package:sheettick/core/tasks/quick_add_create.dart';
import 'package:sheettick/core/tasks/smart_lists.dart';
import 'package:sheettick/core/tasks/task_defaults.dart';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  // Wednesday 11 November 2026.
  final wallNow = DateTime(2026, 11, 11, 10, 30);

  test('parse defaults to today, no priority, current list on missing/corrupt input', () {
    expect(const TaskDefaults(), const TaskDefaults(date: DefaultDate.today, priority: Priority.none));
    expect(TaskDefaults.parse(null), const TaskDefaults());
    expect(TaskDefaults.parse(''), const TaskDefaults());
    expect(TaskDefaults.parse('not json'), const TaskDefaults());
    expect(TaskDefaults.parse('[]'), const TaskDefaults());
    expect(TaskDefaults.parse('{"date":"bogus","priority":-1,"list_id":""}'), const TaskDefaults());
    expect(TaskDefaults.parse('{"date":"bogus","priority":99,"list_id":""}'), const TaskDefaults(priority: Priority.high));
  });

  test('encode and parse round-trip all fields', () {
    const custom = TaskDefaults(date: DefaultDate.tomorrow, priority: Priority.medium, listId: 'list-work');
    expect(TaskDefaults.parse(custom.encode()), custom);

    final cleared = custom.copyWith(clearList: true);
    expect(cleared.listId, isNull);
    expect(TaskDefaults.parse(cleared.encode()), const TaskDefaults(date: DefaultDate.tomorrow, priority: Priority.medium));
  });

  test('defaultDueDay uses smart list date rules or defaults.date otherwise', () {
    const noneDefaults = TaskDefaults(date: DefaultDate.none);
    const tomorrowDefaults = TaskDefaults(date: DefaultDate.tomorrow);

    expect(defaultDueDay(noneDefaults, wallNow), isNull);
    expect(defaultDueDay(const TaskDefaults(), wallNow), DateTime.utc(2026, 11, 11));
    expect(defaultDueDay(tomorrowDefaults, wallNow), DateTime.utc(2026, 11, 12));

    expect(defaultDueDay(noneDefaults, wallNow, smart: SmartList.today), DateTime.utc(2026, 11, 11));
    expect(defaultDueDay(noneDefaults, wallNow, smart: SmartList.next7Days), DateTime.utc(2026, 11, 11));
    expect(defaultDueDay(noneDefaults, wallNow, smart: SmartList.tomorrow), DateTime.utc(2026, 11, 12));
    expect(defaultDueDay(tomorrowDefaults, wallNow, smart: SmartList.noDate), isNull);
    expect(defaultDueDay(tomorrowDefaults, wallNow, smart: SmartList.all), DateTime.utc(2026, 11, 12));
  });

  group('database persistence and quick-add creation', () {
    late AppDatabase db;
    late LocalWriter writer;

    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      writer = LocalWriter(DriftLocalStore(db), deviceId: 'win-test');
    });

    tearDown(() => db.close());

    test('loadTaskDefaults and saveTaskDefaults round-trip in device_state', () async {
      expect(await loadTaskDefaults(db), const TaskDefaults());
      const wanted = TaskDefaults(date: DefaultDate.none, priority: Priority.high, listId: 'work');
      await saveTaskDefaults(db, wanted);
      expect(await loadTaskDefaults(db), wanted);
    });

    test('resolveDefaultListId returns live target list or falls back when deleted/archived/missing', () async {
      final inbox = await writer.insert('lists', {'name': 'Inbox', 'is_inbox': true});
      final work = await writer.insert('lists', {'name': 'Work'});
      final arch = await writer.insert('lists', {'name': 'Old', 'archived': true});
      final lists = await db.select(db.lists).get();

      expect(resolveDefaultListId(const TaskDefaults(), lists, inbox), inbox);
      expect(resolveDefaultListId(TaskDefaults(listId: work), lists, inbox), work);
      expect(resolveDefaultListId(TaskDefaults(listId: arch), lists, inbox), inbox);
      expect(resolveDefaultListId(const TaskDefaults(listId: 'gone'), lists, inbox), inbox);
    });

    test('createQuickAddTask applies defaultPriority when text specifies none, and lets explicit !priority win', () async {
      final inbox = await writer.insert('lists', {'name': 'Inbox', 'is_inbox': true});
      final nowUtc = DateTime.utc(2026, 11, 11, 10);

      final defaulted = await createQuickAddTask(
        writer,
        parseQuickAdd('Plain task', now: nowUtc, zone: 'Europe/Paris'),
        fallbackListId: inbox,
        defaultPriority: Priority.medium.value,
      );
      final overridden = await createQuickAddTask(
        writer,
        parseQuickAdd('Urgent task !low', now: nowUtc, zone: 'Europe/Paris'),
        fallbackListId: inbox,
        defaultPriority: Priority.high.value,
      );

      final t1 = await (db.select(db.tasks)..where((t) => t.id.equals(defaulted.id))).getSingle();
      final t2 = await (db.select(db.tasks)..where((t) => t.id.equals(overridden.id))).getSingle();
      expect(t1.priority, Priority.medium.value);
      expect(t2.priority, Priority.low.value);
    });
  });
}
