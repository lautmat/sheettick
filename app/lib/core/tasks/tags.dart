import '../db/database.dart';
import '../sync/local_writer.dart';
import 'task_status.dart';

/// A tag name as it is stored: trimmed, inner whitespace collapsed to one space, without a leading `#`, and without
/// commas, which separate the names in a task's `tags` cell. Null when nothing is left.
String? cleanTagName(String raw) {
  final name = raw.replaceAll(',', ' ').trim().replaceFirst(RegExp(r'^#+'), '').trim().replaceAll(RegExp(r'\s+'), ' ');
  return name.isEmpty ? null : name;
}

/// The tag names in a task's `tags` cell, in their order. Blanks are dropped, and a name repeated in another case is
/// kept once, so a cell typed by hand in the Sheet reads the same as one the app wrote.
List<String> parseTags(String? cell) {
  final names = <String>[];
  for (final part in (cell ?? '').split(',')) {
    final name = cleanTagName(part);
    if (name != null && indexOfTag(names, name) < 0) names.add(name);
  }
  return names;
}

/// The `tags` cell for [names].
String formatTags(Iterable<String> names) => names.join(',');

/// Where [name] is in [names], ignoring case, or -1. Tag names match without regard to case, as in TickTick.
int indexOfTag(List<String> names, String name) {
  final key = name.toLowerCase();
  return names.indexWhere((n) => n.toLowerCase() == key);
}

/// [tags] with [name] added at the end, unless it is already there in some case.
List<String> withTag(List<String> tags, String name) => indexOfTag(tags, name) < 0 ? [...tags, name] : tags;

/// [tags] without [name], in any case.
List<String> withoutTag(List<String> tags, String name) {
  final key = name.toLowerCase();
  return [
    for (final t in tags)
      if (t.toLowerCase() != key) t,
  ];
}

/// The name to store for the tag [raw], or null when [raw] is blank.
///
/// A tag the `tags` tab already has, in any case, is stored with that tab's spelling. A new one gets a row in the tab,
/// at the end, so it syncs to the other devices.
Future<String?> ensureTag(LocalWriter writer, String raw) async => (await _ensureTagRow(writer, raw))?.name;

/// [ensureTag], and the id of the `tags` row it made (null when the tag was already there), for a caller that wants to
/// undo the new tag along with what used it.
Future<({String name, String? createdId})?> _ensureTagRow(LocalWriter writer, String raw) async {
  final cleaned = cleanTagName(raw);
  if (cleaned == null) return null;
  final defs = (await writer.store.rowsById('tags')).values.map((r) => r.fields).where((f) => f['deleted'] != true);
  final known = defs.where((f) => (f['name'] as String? ?? '').toLowerCase() == cleaned.toLowerCase()).firstOrNull;
  final name = (known?['name'] as String?) ?? cleaned;
  String? createdId;
  if (known == null) {
    final orders = defs.map((f) => (f['sort_order'] as num?)?.toDouble() ?? 0);
    createdId = await writer.insert('tags', {'name': name, 'sort_order': orders.fold<double>(0, (m, v) => v > m ? v : m) + 1});
  }
  return (name: name, createdId: createdId);
}

/// Adds the tag [raw] to each task of [taskIds] that lacks it (see [ensureTag] for how the name is chosen), in the
/// caller's transaction. Returns the name stored, how many tasks changed and the id of the `tags` row made, or null when
/// [raw] is blank.
Future<({String name, int changed, String? createdId})?> addTagToTasks(
  LocalWriter writer,
  Iterable<String> taskIds,
  String raw,
) async {
  final tag = await _ensureTagRow(writer, raw);
  if (tag == null) return null;
  var changed = 0;
  for (final id in taskIds) {
    final row = await writer.store.getRow('tasks', id);
    if (row == null) continue;
    final cell = row.fields['tags'] as String?;
    final tags = parseTags(cell);
    if (indexOfTag(tags, tag.name) >= 0) continue;
    await writer.update('tasks', id, {'tags': formatTags(withTag(tags, tag.name))});
    changed++;
  }
  return (name: tag.name, changed: changed, createdId: tag.createdId);
}

/// Adds the tag [raw] to the task [taskId] and returns the name stored, or null when [raw] is blank (see [ensureTag] for
/// how the name is chosen). The task's current `tags` value is read here rather than taken from the caller, so a change
/// that landed since the screen last drew is kept.
Future<String?> addTaskTag(LocalWriter writer, String taskId, String raw) async {
  final name = await ensureTag(writer, raw);
  if (name == null) return null;
  await _changeTags(writer, taskId, (tags) => withTag(tags, name));
  return name;
}

/// Removes the tag [name] from the task [taskId]. The tag stays in the `tags` tab for other tasks.
Future<void> removeTaskTag(LocalWriter writer, String taskId, String name) =>
    _changeTags(writer, taskId, (tags) => withoutTag(tags, name));

Future<void> _changeTags(LocalWriter writer, String taskId, List<String> Function(List<String>) change) async {
  final row = await writer.store.getRow('tasks', taskId) ?? (throw StateError('No tasks row $taskId'));
  final cell = row.fields['tags'] as String?;
  final next = formatTags(change(parseTags(cell)));
  if (next != (cell ?? '')) await writer.update('tasks', taskId, {'tags': next});
}

/// [tags] with [oldName] (in any case) replaced by [newName] at its first occurrence, without duplicating [newName].
List<String> renamedTags(List<String> tags, String oldName, String newName) {
  final oldKey = oldName.toLowerCase();
  final newKey = newName.toLowerCase();
  final out = <String>[];
  var seenNew = false;
  for (final t in tags) {
    final k = t.toLowerCase();
    if (k == oldKey) {
      if (!seenNew && indexOfTag(tags, newName) < 0 || (oldKey == newKey && !seenNew)) {
        out.add(newName);
        seenNew = true;
      } else if (oldKey != newKey && indexOfTag(tags, newName) >= 0 && !seenNew) {
        // Keep the existing [newName] at its position instead of emitting a duplicate.
      }
    } else if (k == newKey) {
      if (!seenNew) {
        out.add(newName);
        seenNew = true;
      }
    } else {
      out.add(t);
    }
  }
  return out;
}

/// Renames tag [tagId] to [newRaw], updating every live task carrying it and any child tags nested under it.
/// If another live tag already has the same name (ignoring case), merges [tagId] into that tag and tombstones [tagId].
/// Returns the canonical stored name and updated task count, or null if [newRaw] is blank or unchanged.
Future<({String name, int updatedTasks, String? mergedIntoId})?> renameTag(
  LocalWriter writer,
  String tagId,
  String newRaw,
) {
  final wanted = cleanTagName(newRaw);
  if (wanted == null) return Future.value(null);
  return writer.store.transaction(() async {
    final row = await writer.store.getRow('tags', tagId);
    if (row == null || row.fields['deleted'] == true) return null;
    final oldName = cleanTagName('${row.fields['name'] ?? ''}');
    if (oldName == null || wanted == oldName) return null;

    final allTags = await writer.store.rowsById('tags');
    final liveTags = [
      for (final e in allTags.entries)
        if (e.value.fields['deleted'] != true) (id: e.key, fields: e.value.fields),
    ];
    final target = liveTags
        .where(
          (t) => t.id != tagId && cleanTagName('${t.fields['name'] ?? ''}')?.toLowerCase() == wanted.toLowerCase(),
        )
        .firstOrNull;
    final canonical = target != null ? (cleanTagName('${target.fields['name'] ?? ''}') ?? wanted) : wanted;

    if (target != null) {
      // Merging into existing tag [target]: tombstone [tagId] and ensure no parent self-loop on [target].
      await writer.delete('tags', tagId);
      final targetParent = cleanTagName('${target.fields['parent'] ?? ''}');
      if (targetParent != null &&
          (targetParent.toLowerCase() == oldName.toLowerCase() ||
              targetParent.toLowerCase() == canonical.toLowerCase())) {
        await writer.update('tags', target.id, {'parent': null});
      }
    } else {
      await writer.update('tags', tagId, {'name': canonical});
    }

    for (final t in liveTags) {
      if (t.id == tagId || (target != null && t.id == target.id)) continue;
      final parent = cleanTagName('${t.fields['parent'] ?? ''}');
      if (parent != null && parent.toLowerCase() == oldName.toLowerCase()) {
        await writer.update('tags', t.id, {'parent': canonical});
      }
    }

    var updatedTasks = 0;
    final tasks = await writer.store.rowsById('tasks');
    for (final e in tasks.entries) {
      if (e.value.fields['deleted'] == true) continue;
      final cell = e.value.fields['tags'] as String?;
      final tags = parseTags(cell);
      if (indexOfTag(tags, oldName) < 0) continue;
      final next = formatTags(renamedTags(tags, oldName, canonical));
      if (next != (cell ?? '')) {
        await writer.update('tasks', e.key, {'tags': next});
      }
      updatedTasks++;
    }
    return (name: canonical, updatedTasks: updatedTasks, mergedIntoId: target?.id);
  });
}

/// Tombstones tag [tagId], removes it from every non-deleted task carrying it, and un-nests any child tags to top level.
/// Returns the number of task rows updated.
Future<int> deleteTag(LocalWriter writer, String tagId) {
  return writer.store.transaction(() async {
    final row = await writer.store.getRow('tags', tagId);
    if (row == null || row.fields['deleted'] == true) return 0;
    final name = cleanTagName('${row.fields['name'] ?? ''}');
    await writer.delete('tags', tagId);
    if (name == null) return 0;

    final allTags = await writer.store.rowsById('tags');
    for (final e in allTags.entries) {
      if (e.key == tagId || e.value.fields['deleted'] == true) continue;
      final parent = cleanTagName('${e.value.fields['parent'] ?? ''}');
      if (parent != null && parent.toLowerCase() == name.toLowerCase()) {
        await writer.update('tags', e.key, {'parent': null});
      }
    }

    var updatedTasks = 0;
    final tasks = await writer.store.rowsById('tasks');
    for (final e in tasks.entries) {
      if (e.value.fields['deleted'] == true) continue;
      final cell = e.value.fields['tags'] as String?;
      final tags = parseTags(cell);
      if (indexOfTag(tags, name) < 0) continue;
      await writer.update('tasks', e.key, {'tags': formatTags(withoutTag(tags, name))});
      updatedTasks++;
    }
    return updatedTasks;
  });
}

/// Nests tag [tagId] under [parentName] (or clears `parent` when null). Ignores invalid/cyclic parents.
Future<void> setTagParent(LocalWriter writer, String tagId, String? parentName) {
  return writer.store.transaction(() async {
    final rows = await writer.store.rowsById('tags');
    final row = rows[tagId];
    if (row == null || row.fields['deleted'] == true) return;
    final name = cleanTagName('${row.fields['name'] ?? ''}');
    if (name == null) return;

    final wanted = parentName == null ? null : cleanTagName(parentName);
    if (wanted == null) {
      if (cleanTagName('${row.fields['parent'] ?? ''}') != null) {
        await writer.update('tags', tagId, {'parent': null});
      }
      return;
    }

    final live = [
      for (final e in rows.entries)
        if (e.value.fields['deleted'] != true)
          (name: cleanTagName('${e.value.fields['name'] ?? ''}') ?? '', parent: cleanTagName('${e.value.fields['parent'] ?? ''}')),
    ];
    final targetName = live.where((t) => t.name.toLowerCase() == wanted.toLowerCase()).map((t) => t.name).firstOrNull;
    if (targetName == null) return;
    if (_subtreeKeys(live, name).contains(targetName.toLowerCase())) return;
    await writer.update('tags', tagId, {'parent': targetName});
  });
}

Set<String> _subtreeKeys(Iterable<({String name, String? parent})> items, String rootName) {
  final out = <String>{};
  final queue = <String>[rootName.toLowerCase()];
  while (queue.isNotEmpty) {
    final cur = queue.removeLast();
    if (!out.add(cur)) continue;
    for (final item in items) {
      if (item.parent?.toLowerCase() == cur) queue.add(item.name.toLowerCase());
    }
  }
  return out;
}

/// Lowercase tag names of [rootName] and all descendants nested beneath it in [tags]. Used to forbid cycles when
/// picking a parent tag.
Set<String> tagSubtreeKeys(Iterable<Tag> tags, String rootName) => _subtreeKeys(
  [for (final t in tags) (name: t.name.trim(), parent: cleanTagName(t.parent ?? ''))],
  rootName.trim(),
);

/// Flattens live [tags] into tree order `(tag, depth)` with nested children directly below their parent. Orphans whose
/// `parent` is missing or forms a cycle are placed at top level (`depth = 0`) so every tag remains reachable.
List<({Tag tag, int depth})> tagTree(Iterable<Tag> tags) {
  final live = [
    for (final t in tags)
      if (!t.deleted && cleanTagName(t.name) != null) t,
  ]..sort((a, b) {
      final byOrder = a.sortOrder.compareTo(b.sortOrder);
      return byOrder != 0 ? byOrder : a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
  final byKey = {for (final t in live) t.name.toLowerCase(): t};
  final children = <String, List<Tag>>{};
  final roots = <Tag>[];
  for (final t in live) {
    final parentKey = cleanTagName(t.parent ?? '')?.toLowerCase();
    final key = t.name.toLowerCase();
    if (parentKey != null && parentKey != key && byKey.containsKey(parentKey)) {
      children.putIfAbsent(parentKey, () => []).add(t);
    } else {
      roots.add(t);
    }
  }

  final out = <({Tag tag, int depth})>[];
  final visited = <String>{};
  void visit(Tag node, int depth) {
    if (!visited.add(node.id)) return;
    out.add((tag: node, depth: depth));
    for (final child in children[node.name.toLowerCase()] ?? const <Tag>[]) {
      visit(child, depth + 1);
    }
  }

  for (final r in roots) {
    visit(r, 0);
  }
  // Any tags caught in a pure cycle with no root are still appended at top level.
  for (final t in live) {
    if (!visited.contains(t.id)) visit(t, 0);
  }
  return out;
}

/// Open, non-deleted tasks carrying [tagName] (case-insensitive), sorted by manual order then creation time.
List<Task> tasksForTag(Iterable<Task> tasks, String tagName) {
  final out = [
    for (final t in tasks)
      if (!t.deleted && t.status == TaskStatus.open.value && indexOfTag(parseTags(t.tags), tagName) >= 0) t,
  ]..sort((a, b) {
      final byOrder = a.sortOrder.compareTo(b.sortOrder);
      return byOrder != 0 ? byOrder : a.createdAt.compareTo(b.createdAt);
    });
  return out;
}
