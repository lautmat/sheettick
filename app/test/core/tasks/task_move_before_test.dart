import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sheettick/core/db/database.dart';
import 'package:sheettick/core/sync/local_store.dart';
import 'package:sheettick/core/sync/local_writer.dart';
import 'package:sheettick/core/tasks/task_bulk.dart';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late AppDatabase db;
  late LocalWriter writer;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    writer = LocalWriter(DriftLocalStore(db), deviceId: 'win-test');
  });

  tearDown(() => db.close());

  Future<String> add(String title, double order, [Map<String, Object?> fields = const {}]) =>
      writer.insert('tasks', {'list_id': 'L', 'title': title, 'sort_order': order, ...fields});

  Future<List<String>> titles() async {
    final rows = (await db.select(db.tasks).get()).where((t) => t.parentId == null).toList()
      ..sort((a, b) => a.sortOrder.compareTo(b.sortOrder));
    return [for (final t in rows) t.title];
  }

  test('several tasks go before a task in the order given', () async {
    final a = await add('A', 1);
    await add('B', 2);
    final c = await add('C', 3);
    final d = await add('D', 4);

    await moveTasksBefore(writer, [c, d], listId: 'L', beforeId: a);

    expect(await titles(), ['C', 'D', 'A', 'B']);
  });

  test('when the task to go before is one of them, they go before the next that is not', () async {
    final a = await add('A', 1);
    await add('B', 2);
    final c = await add('C', 3);

    await moveTasksBefore(writer, [a, c], listId: 'L', beforeId: a);

    expect(await titles(), ['A', 'C', 'B']);
  });

  test('a subtask picked with its parent stays under it', () async {
    final a = await add('A', 1);
    final b = await add('B', 2);
    final child = await add('Child', 1, {'parent_id': b});

    await moveTasksBefore(writer, [b, child], listId: 'L', beforeId: a);

    expect(await titles(), ['B', 'A']);
    expect((await db.select(db.tasks).get()).singleWhere((t) => t.id == child).parentId, b);
  });
}
