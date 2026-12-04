import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/db/database.dart';
import '../../core/providers.dart';
import '../../core/tasks/smart_lists.dart';

/// The list the user picked in the sidebar, by id. Null means the Inbox.
class SelectedListId extends Notifier<String?> {
  @override
  String? build() => null;

  void select(String? id) => state = id;
}

final selectedListIdProvider = NotifierProvider<SelectedListId, String?>(SelectedListId.new);

/// The smart list on screen, or null when the picked list (or tag / Inbox) is. It wins over [selectedListIdProvider]
/// and [selectedTagIdProvider].
class SelectedSmartList extends Notifier<SmartList?> {
  @override
  SmartList? build() => null;

  void select(SmartList? list) => state = list;
}

final selectedSmartListProvider = NotifierProvider<SelectedSmartList, SmartList?>(SelectedSmartList.new);

/// The tag selected in the sidebar, by id, or null when a list or smart list is shown.
class SelectedTagId extends Notifier<String?> {
  @override
  String? build() => null;

  void select(String? id) => state = id;
}

final selectedTagIdProvider = NotifierProvider<SelectedTagId, String?>(SelectedTagId.new);

/// Shows the list [id] (null: the Inbox), leaving any smart list or tag view.
void openList(WidgetRef ref, String? id) {
  ref.read(selectedSmartListProvider.notifier).select(null);
  ref.read(selectedTagIdProvider.notifier).select(null);
  ref.read(selectedListIdProvider.notifier).select(id);
}

/// Shows the smart list [list], leaving any tag view.
void openSmartList(WidgetRef ref, SmartList list) {
  ref.read(selectedTagIdProvider.notifier).select(null);
  ref.read(selectedSmartListProvider.notifier).select(list);
}

/// Shows tasks carrying tag [tagId], leaving any smart list.
void openTag(WidgetRef ref, String tagId) {
  ref.read(selectedSmartListProvider.notifier).select(null);
  ref.read(selectedTagIdProvider.notifier).select(tagId);
}

/// The list on screen: the picked list while it is live (not deleted, not archived), otherwise the Inbox. Null
/// until the Inbox exists, which is before the first sign-in has synced it down.
final activeListProvider = StreamProvider<TaskList?>((ref) {
  final db = ref.watch(appDatabaseProvider);
  final picked = ref.watch(selectedListIdProvider);
  final query = db.select(db.lists)..where((l) => l.deleted.equals(false) & l.archived.equals(false));
  return query.watch().map((rows) {
    final hit = picked == null ? null : rows.where((l) => l.id == picked).firstOrNull;
    return hit ?? rows.where((l) => l.isInbox).firstOrNull;
  });
});

/// Every list that is not deleted, archived ones included: the sidebar shows them all. The Inbox comes first.
final sidebarListsProvider = StreamProvider<List<TaskList>>((ref) {
  final db = ref.watch(appDatabaseProvider);
  final query = db.select(db.lists)
    ..where((l) => l.deleted.equals(false))
    ..orderBy([
      (l) => OrderingTerm.desc(l.isInbox),
      (l) => OrderingTerm.asc(l.sortOrder),
      (l) => OrderingTerm.asc(l.name),
    ]);
  return query.watch();
});

/// Folders that are not deleted, in their order.
final foldersProvider = StreamProvider<List<Folder>>((ref) {
  final db = ref.watch(appDatabaseProvider);
  final query = db.select(db.folders)
    ..where((f) => f.deleted.equals(false))
    ..orderBy([(f) => OrderingTerm.asc(f.sortOrder), (f) => OrderingTerm.asc(f.name)]);
  return query.watch();
});

/// Live tags from the `tags` tab, in order.
final tagsProvider = StreamProvider<List<Tag>>((ref) {
  final db = ref.watch(appDatabaseProvider);
  final query = db.select(db.tags)
    ..where((t) => t.deleted.equals(false))
    ..orderBy([(t) => OrderingTerm.asc(t.sortOrder), (t) => OrderingTerm.asc(t.name)]);
  return query.watch();
});

/// The currently selected tag while it still exists, or null.
final activeTagProvider = StreamProvider<Tag?>((ref) {
  final db = ref.watch(appDatabaseProvider);
  final picked = ref.watch(selectedTagIdProvider);
  if (picked == null) return Stream.value(null);
  final query = db.select(db.tags)..where((t) => t.id.equals(picked) & t.deleted.equals(false));
  return query.watchSingleOrNull();
});
