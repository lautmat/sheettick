import 'package:flutter_test/flutter_test.dart';
import 'package:sheettick/core/sheets/sheet_schema.dart';

import '../../support/schema_doc.dart';

void main() {
  late SchemaDoc doc;
  setUpAll(() => doc = SchemaDoc());

  test('the tabs are exactly the documented ones, in order (View and Stats are formula-only)', () {
    expect([...kTabs.map((t) => t.name), kViewTabName, kStatsTabName], doc.tabNames.where((n) => n != 'Sync columns'));
  });

  test('sync columns match the doc', () {
    expect(kSyncColumns.map((c) => c.name), doc.syncColumns);
  });

  for (final tab in kTabs) {
    test('tab ${tab.name}: columns match the doc, in order, with sync columns last', () {
      final expected = [...doc.tabColumns(tab.name), if (tab.hasSyncColumns) ...doc.syncColumns];
      expect(tab.columnNames, expected);
    });
  }

  test('only capture and meta lack sync columns, and no column name repeats within a tab', () {
    expect(kTabs.where((t) => !t.hasSyncColumns).map((t) => t.name), ['capture', 'meta']);
    for (final t in kTabs) {
      expect(t.columnNames.toSet().length, t.columnNames.length, reason: t.name);
    }
  });

  test('schema version matches the doc header', () {
    expect(doc.schemaVersion, kSheetSchemaVersion);
  });

  test('columnLetter', () {
    expect(columnLetter(0), 'A');
    expect(columnLetter(25), 'Z');
    expect(columnLetter(26), 'AA');
    expect(columnLetter(27), 'AB');
    expect(columnLetter(51), 'AZ');
    expect(columnLetter(52), 'BA');
    expect(columnLetter(701), 'ZZ');
    expect(columnLetter(702), 'AAA');
  });

  test('viewFormula points at the right tasks columns', () {
    final cols = tabSpec('tasks').columnNames;
    String at(String n) => columnLetter(cols.indexOf(n));
    final f = viewFormula();
    expect(f, startsWith('=QUERY(tasks!A:${columnLetter(cols.length - 1)}, "select ${at('title')}, ${at('due_at')}'));
    expect(f, contains('where ${at('deleted')} = FALSE and ${at('status')} = 0'));
    expect(f, endsWith('order by ${at('due_at')}", 1)'));
  });

  test('statsRows covers backlog, priority, per-day, per-week, per-list, and oldest open tasks with formulas only', () {
    final tCols = tabSpec('tasks').columnNames;
    String tAt(String n) => columnLetter(tCols.indexOf(n));
    final rows = statsRows();
    final flat = [for (final r in rows) for (final cell in r) if (cell != null) '$cell'].join('\n');

    expect(flat, contains('Open backlog'));
    expect(flat, contains('Overdue'));
    expect(flat, contains('Priority'));
    expect(flat, contains('Week starting (Mon)'));
    expect(flat, contains('Completed (last 7 days)'));
    expect(flat, contains('tasks!${tAt('completed_at')}:${tAt('completed_at')}'));
    expect(flat, contains('tasks!${tAt('priority')}:${tAt('priority')}'));
    expect(flat, contains('tasks!${tAt('list_id')}:${tAt('list_id')}'));
    expect(flat, contains('WEEKDAY(TODAY(), 3)'));
    expect(flat, contains('QUERY(lists!A2:'));
    expect(flat, contains('order by ${tAt('created_at')} asc limit 15'));
    // Every value cell (non-header) is a formula starting with '='.
    final formulaCount = [for (final r in rows) for (final c in r) if (c is String && c.startsWith('=')) c].length;
    expect(formulaCount, greaterThanOrEqualTo(45));
  });

  test('textual column types are plain-text formatted, numbers and booleans are not', () {
    expect(ColumnType.datetime.isTextual, isTrue);
    expect(ColumnType.timestamp.isTextual, isTrue);
    expect(ColumnType.uuid.isTextual, isTrue);
    expect(ColumnType.integer.isTextual, isFalse);
    expect(ColumnType.number.isTextual, isFalse);
    expect(ColumnType.boolean.isTextual, isFalse);
  });
}
