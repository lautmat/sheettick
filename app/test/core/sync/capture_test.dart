import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_test/flutter_test.dart';
import 'package:sheettick/core/sheets/sheet_schema.dart';
import 'package:sheettick/core/sync/capture_processor.dart';

import '../../support/fake_sheets_backend.dart';
import '../../support/hooked_backend.dart';
import '../../support/test_device.dart';

class _DelayedAfterReadBackend extends HookedBackend {
  _DelayedAfterReadBackend(super.inner);

  Future<void> Function()? pauseAfterNextRead;

  @override
  Future<List<List<List<Object?>>>> readRanges(String spreadsheetId, List<String> ranges) async {
    final out = await super.readRanges(spreadsheetId, ranges);
    final hook = pauseAfterNextRead;
    pauseAfterNextRead = null;
    if (hook != null) await hook();
    return out;
  }
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late FakeSheetsBackend backend;
  late HookedBackend hookedA;
  late _DelayedAfterReadBackend hookedB;
  late TestDevice a;
  late TestDevice b;

  setUp(() async {
    backend = FakeSheetsBackend();
    hookedA = HookedBackend(backend);
    hookedB = _DelayedAfterReadBackend(backend);
    a = await TestDevice.create(backend, id: 'win-0001', engineBackend: hookedA);
    b = await TestDevice.create(backend, id: 'and-0002', engineBackend: hookedB);
    // Complete initial bootstrap pull (Inbox) so subsequent sync counts reflect only new changes.
    await a.sync();
    await b.sync();
  });

  tearDown(() async {
    await a.close();
    await b.close();
  });

  test('untaken capture rows are parsed via quick-add into Inbox and marked taken without deleting them', () async {
    await backend.appendRows(a.spreadsheetId, 'capture', [
      ['Pay water bill tomorrow !high #bills', 'gmail', '2026-10-19T08:00:00Z'],
      ['Buy milk ^Shopping', 'homeassistant', '2026-10-19T08:05:00Z', false],
      ['', 'blank', '2026-10-19T08:06:00Z', false],
      ['Already handled', 'claude', '2026-10-19T07:00:00Z', true],
    ]);

    final syncRes = await a.sync();
    expect(syncRes.inserted, 2);

    // Rows in capture are marked taken, never deleted (header + 4 rows remain).
    final captureRows = backend.rawRows(a.spreadsheetId, 'capture');
    expect(captureRows, hasLength(5));
    expect(captureRows[1][3], isTrue);
    expect(captureRows[2][3], isTrue);
    expect(captureRows[3].length < 4 || captureRows[3][3] != true, isTrue); // blank text ignored
    expect(captureRows[4][3], isTrue);

    final tasks = [
      for (final r in (await a.store.rowsById('tasks')).values)
        if (r.fields['deleted'] != true) r.fields,
    ];
    expect(tasks, hasLength(2));

    final bill = tasks.firstWhere((t) => t['title'] == 'Pay water bill');
    expect(bill['list_id'], a.inboxId);
    expect(bill['priority'], 5);
    expect(bill['due_at'], '2026-10-20'); // tomorrow relative to created_at 2026-10-19
    expect(bill['tags'], 'bills');

    final milk = tasks.firstWhere((t) => t['title'] == 'Buy milk');
    expect(milk['list_id'], a.inboxId); // missing ^Shopping list falls back to Inbox

    // Re-syncing creates nothing twice.
    await b.sync();
    final bTasks = (await b.store.rowsById('tasks')).values;
    expect(bTasks, hasLength(2));
    expect(tasks.where((t) => t['title'] == 'Already handled'), isEmpty);
  });

  test('named ^list creates the task in that list instead of Inbox', () async {
    final workId = await a.writer.insert('lists', {'name': 'Work', 'sort_order': 1.0});
    await a.sync();

    await backend.appendRows(a.spreadsheetId, 'capture', [
      ['Send invoice ^Work !medium', 'apps-script', '2026-10-19T09:00:00Z', false],
    ]);

    await a.sync();
    final tasks = (await a.store.rowsById('tasks')).values.map((r) => r.fields).toList();
    expect(tasks, hasLength(1));
    expect(tasks.single['list_id'], workId);
    expect(tasks.single['priority'], 3);
    expect(tasks.single['title'], 'Send invoice');
  });

  test('two devices pulling sequentially right after initial read create the task only once', () async {
    await backend.appendRows(a.spreadsheetId, 'capture', [
      ['Book dentist fri 3pm #health', 'homeassistant', '2026-10-19T08:00:00Z'],
    ]);

    // While device B pauses right after its initial batchGet, device A runs its full sync.
    hookedB.pauseAfterNextRead = () => a.sync();
    await b.sync();
    // Next sync on B pulls the task A created without creating a duplicate.
    await b.sync();

    final aTasks = (await a.store.rowsById('tasks')).values.toList();
    final bTasks = (await b.store.rowsById('tasks')).values.toList();
    final sheetTasks = backend.rawRows(a.spreadsheetId, 'tasks').skip(1).toList();
    expect(aTasks, hasLength(1));
    expect(bTasks, hasLength(1));
    expect(sheetTasks, hasLength(1));
    expect(aTasks.single.id, bTasks.single.id);
    expect(backend.rawRows(a.spreadsheetId, 'capture')[1][3], isTrue);
  });

  test('two devices pulling concurrently with Future.wait do not create the task twice', () async {
    await backend.appendRows(a.spreadsheetId, 'capture', [
      ['Order coffee beans #shop', 'claude', '2026-10-19T09:00:00Z'],
    ]);

    await Future.wait([a.sync(), b.sync()]);
    await a.sync();
    await b.sync();

    final aTasks = (await a.store.rowsById('tasks')).values.toList();
    final bTasks = (await b.store.rowsById('tasks')).values.toList();
    final sheetTasks = backend.rawRows(a.spreadsheetId, 'tasks').skip(1).toList();
    expect(aTasks, hasLength(1));
    expect(bTasks, hasLength(1));
    expect(sheetTasks, hasLength(1));
    expect(aTasks.single.id, bTasks.single.id);
    expect(backend.rawRows(a.spreadsheetId, 'capture')[1][3], isTrue);
  });

  test('an active claim by another device is respected until it expires', () async {
    await backend.appendRows(a.spreadsheetId, 'capture', [
      ['Recent task', 'form', '2026-10-19T08:59:00Z', 'claim:and-0002|2026-10-19T08:59:30Z'],
      ['Stale claimed task', 'form', '2026-10-19T08:50:00Z', 'claim:dead-9999|2026-10-19T08:55:00Z'],
    ]);

    await a.sync();
    final tasks = (await a.store.rowsById('tasks')).values.map((r) => r.fields).toList();
    expect(tasks, hasLength(1));
    expect(tasks.single['title'], 'Stale claimed task');
    expect(backend.rawRows(a.spreadsheetId, 'capture')[1][3], 'claim:and-0002|2026-10-19T08:59:30Z');
    expect(backend.rawRows(a.spreadsheetId, 'capture')[2][3], isTrue);
    expect(tabSpec('capture').columnNames, ['text', 'source', 'created_at', 'taken', 'note']);
  });

  test('optional column E (note) populates task content when present and stays empty when omitted', () async {
    await backend.appendRows(a.spreadsheetId, 'capture', [
      ['Call plumber tomorrow #home', 'whatsapp', '2026-10-19T08:00:00Z', false, 'From **Alice**: leak under sink'],
      ['Buy milk', 'muse', '2026-10-19T08:05:00Z', false, '   '],
      ['Take umbrella', 'muse', '2026-10-19T08:10:00Z', false],
    ]);

    await a.sync();
    final tasks = (await a.store.rowsById('tasks')).values.map((r) => r.fields).toList();
    expect(tasks, hasLength(3));

    final plumber = tasks.firstWhere((t) => t['title'] == 'Call plumber');
    expect(plumber['content'], 'From **Alice**: leak under sink');

    final milk = tasks.firstWhere((t) => t['title'] == 'Buy milk');
    expect(milk['content'] == null || milk['content'] == '', isTrue);

    final umbrella = tasks.firstWhere((t) => t['title'] == 'Take umbrella');
    expect(umbrella['content'] == null || umbrella['content'] == '', isTrue);
  });

  test('parseCaptureTab accepts legacy 4-column capture header without note', () {
    final parsed = parseCaptureTab([
      ['text', 'source', 'created_at', 'taken'],
      ['Legacy row', 'muse', '2026-10-19T08:00:00Z', false],
    ]);
    expect(parsed.rows, hasLength(1));
    expect(parsed.rows.single.text, 'Legacy row');
    expect(parsed.rows.single.note, '');
  });
}
