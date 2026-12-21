import 'dart:io' show Directory, File;

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sheettick/core/db/database.dart';
import 'package:sheettick/core/db/fts.dart';

import '../../support/schema_doc.dart';

const _now = '2026-10-19T13:05:00Z';

TasksCompanion _task(
  String id,
  String title, {
  String content = '',
  bool deleted = false,
}) => TasksCompanion.insert(
  id: id,
  createdAt: _now,
  updatedAt: _now,
  title: Value(title),
  content: Value(content),
  deleted: Value(deleted),
);

void main() {
  late AppDatabase db;

  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  group('tables', () {
    test('a task round-trips with schema defaults and empty bookkeeping', () async {
      await db.into(db.tasks).insert(_task('t1', 'Buy milk'));
      final t = await (db.select(db.tasks)..where((r) => r.id.equals('t1'))).getSingle();
      expect(t.title, 'Buy milk');
      expect(t.kind, 'TEXT');
      expect(t.status, 0);
      expect(t.priority, 0);
      expect(t.repeatFrom, 'DUE');
      expect(t.version, 1);
      expect(t.deleted, isFalse);
      expect(t.allDay, isFalse);
      expect(t.listId, isNull);
      expect(t.dirty, isFalse);
      expect(t.sheetRow, isNull);
      expect(t.syncedHash, isNull);
      expect(t.baseSnapshot, isNull);
    });

    test('a list and meta rows round-trip', () async {
      await db.into(db.lists).insert(
        ListsCompanion.insert(
          id: 'l1',
          createdAt: _now,
          updatedAt: _now,
          name: const Value('Inbox'),
          isInbox: const Value(true),
        ),
      );
      await db.into(db.meta).insert(MetaCompanion.insert(key: 'schema_version', value: const Value('1')));
      final l = await db.select(db.lists).getSingle();
      expect(l.isInbox, isTrue);
      expect(l.view, 'list');
      expect(l.kind, 'TASK');
      final m = await db.select(db.meta).getSingle();
      expect((m.key, m.value), ('schema_version', '1'));
    });

    test('primary keys reject duplicate ids', () async {
      await db.into(db.tasks).insert(_task('t1', 'a'));
      expect(() => db.into(db.tasks).insert(_task('t1', 'b')), throwsA(anything));
    });
  });

  group('full-text search', () {
    test('matches title and content by prefix, ignoring case and accents', () async {
      await db.into(db.tasks).insert(_task('t1', 'Call the dentist', content: 'ask about the invoice'));
      await db.into(db.tasks).insert(_task('t2', 'Réunion équipe'));
      await db.into(db.tasks).insert(_task('t3', 'Unrelated'));

      expect((await db.searchTasks('DENT')).map((t) => t.id), ['t1']);
      expect((await db.searchTasks('invoi')).map((t) => t.id), ['t1']);
      expect((await db.searchTasks('reunion equipe')).map((t) => t.id), ['t2']);
      expect(await db.searchTasks('nothing-like-this'), isEmpty);
    });

    test('follows updates and deletes of the task row', () async {
      await db.into(db.tasks).insert(_task('t1', 'alpha'));
      await (db.update(db.tasks)..where((t) => t.id.equals('t1'))).write(
        const TasksCompanion(title: Value('bravo')),
      );
      expect(await db.searchTasks('alpha'), isEmpty);
      expect((await db.searchTasks('bravo')).map((t) => t.id), ['t1']);

      await (db.delete(db.tasks)..where((t) => t.id.equals('t1'))).go();
      expect(await db.searchTasks('bravo'), isEmpty);
    });

    test('excludes tombstoned tasks', () async {
      await db.into(db.tasks).insert(_task('t1', 'visible'));
      await db.into(db.tasks).insert(_task('t2', 'visible too', deleted: true));
      expect((await db.searchTasks('visible')).map((t) => t.id), ['t1']);
    });

    test('user text with FTS operators or quotes never throws', () async {
      await db.into(db.tasks).insert(_task('t1', 'say "hello" world'));
      for (final q in ['"', 'a OR', 'AND', 'x*', '(', 'title:foo', '--', ' ', '']) {
        await db.searchTasks(q);
      }
      expect((await db.searchTasks('"hello"')).map((t) => t.id), ['t1']);
    });

    test('toFtsQuery', () {
      expect(toFtsQuery('foo bar'), '"foo"* "bar"*');
      expect(toFtsQuery('say "hi"'), '"say"* """hi"""*');
      expect(toFtsQuery('  -- ( '), isNull);
      expect(toFtsQuery(''), isNull);
    });

    test('matches checklist item titles, follows updates/deletes, and ignores deleted items', () async {
      await db.into(db.tasks).insert(_task('t1', 'Hardware store'));
      await db.into(db.tasks).insert(_task('t2', 'Deleted task', deleted: true));
      await db.into(db.checklist).insert(
        ChecklistCompanion.insert(
          id: 'c1',
          createdAt: _now,
          updatedAt: _now,
          taskId: const Value('t1'),
          title: const Value('Brass screws'),
        ),
      );
      await db.into(db.checklist).insert(
        ChecklistCompanion.insert(
          id: 'c2',
          createdAt: _now,
          updatedAt: _now,
          taskId: const Value('t1'),
          title: const Value('Paintbrush'),
          deleted: const Value(true),
        ),
      );
      await db.into(db.checklist).insert(
        ChecklistCompanion.insert(
          id: 'c3',
          createdAt: _now,
          updatedAt: _now,
          taskId: const Value('t2'),
          title: const Value('Brass hinge'),
        ),
      );

      expect((await db.searchTasks('brass')).map((t) => t.id), ['t1']);
      expect(await db.matchedChecklistTitles('brass'), {'t1': 'Brass screws'});
      expect(await db.searchTasks('paintbrush'), isEmpty);

      await (db.update(db.checklist)..where((c) => c.id.equals('c1'))).write(
        const ChecklistCompanion(title: Value('Copper wire')),
      );
      expect(await db.searchTasks('brass'), isEmpty);
      expect((await db.searchTasks('copper')).map((t) => t.id), ['t1']);

      await (db.delete(db.checklist)..where((c) => c.id.equals('c1'))).go();
      expect(await db.searchTasks('copper'), isEmpty);
    });
  });

  group('docs/sheet-schema.md is canonical', () {
    // Read in setUpAll, not while the group is registered: a missing file then fails these tests with a clear
    // error instead of aborting the whole test run.
    late SchemaDoc doc;
    setUpAll(() => doc = SchemaDoc());

    List<String> dbColumns(String table) => db.allTables
        .firstWhere((t) => t.actualTableName == table)
        .$columns
        .map((c) => c.name)
        .toList();

    const localOnly = {'dirty', 'sheet_row', 'synced_hash', 'base_snapshot'};

    for (final table in ['tasks', 'lists', 'folders', 'sections', 'checklist', 'tags', 'attachments']) {
      test('$table columns match the doc, plus sync columns and local bookkeeping', () {
        final fromDoc = {...doc.tabColumns(table), ...doc.syncColumns};
        final fromDb = dbColumns(table).toSet();
        expect(fromDb.difference(localOnly), fromDoc);
        expect(fromDb.intersection(localOnly), localOnly);
      });
    }

    test('meta columns match the doc', () {
      expect(dbColumns('meta').toSet(), doc.tabColumns('meta').toSet());
    });
  });

  group('sqlite concurrency pragmas', () {
    AppDatabase openFileDb(File file) => AppDatabase(
      NativeDatabase.createInBackground(
        file,
        setup: (raw) {
          for (final pragma in kSqliteSetupPragmas) {
            raw.execute(pragma);
          }
        },
      ),
    );

    test('sets busy_timeout before WAL mode and allows concurrent readers/waiting writers', () async {
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
      expect(kSqliteSetupPragmas.first, contains('busy_timeout'));
      expect(kSqliteSetupPragmas.last.toLowerCase(), contains('journal_mode = wal'));

      final dir = await Directory.systemTemp.createTemp('sheettick_wal_test_');
      final file = File(p.join(dir.path, 'sheettick.sqlite'));
      final connA = openFileDb(file);
      final connB = openFileDb(file);
      addTearDown(() async {
        await connA.close();
        await connB.close();
        if (dir.existsSync()) await dir.delete(recursive: true);
      });

      final mode = await connA.customSelect('PRAGMA journal_mode;').getSingle();
      final timeout = await connA.customSelect('PRAGMA busy_timeout;').getSingle();
      expect('${mode.data.values.first}'.toLowerCase(), 'wal');
      expect(timeout.data.values.first, 5000);

      await connA.setDeviceState('k1', 'initial');

      // Hold a write transaction open on connA, then verify connB can read immediately and its write waits on its own
      // isolate until connA commits instead of failing with SqliteException(5): database is locked.
      late Future<void> pendingWriteB;
      await connA.transaction(() async {
        await connA.setDeviceState('k1', 'from_a');
        expect(await connB.getDeviceState('k1'), 'initial');
        pendingWriteB = connB.setDeviceState('k2', 'from_b');
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await pendingWriteB;

      expect(await connA.getDeviceState('k1'), 'from_a');
      expect(await connA.getDeviceState('k2'), 'from_b');
    });
  });
}
