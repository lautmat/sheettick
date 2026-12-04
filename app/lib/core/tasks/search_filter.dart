import '../db/database.dart';
import 'priority.dart';
import 'tags.dart';
import 'task_status.dart';

/// Optional criteria narrowing search results. Null means any value for that dimension.
class SearchFilter {
  const SearchFilter({this.listId, this.tag, this.priority, this.status});

  final String? listId;
  final String? tag;
  final Priority? priority;
  final TaskStatus? status;

  bool get isEmpty => listId == null && tag == null && priority == null && status == null;

  SearchFilter copyWith({
    String? listId,
    bool clearList = false,
    String? tag,
    bool clearTag = false,
    Priority? priority,
    bool clearPriority = false,
    TaskStatus? status,
    bool clearStatus = false,
  }) => SearchFilter(
    listId: clearList ? null : (listId ?? this.listId),
    tag: clearTag ? null : (tag ?? this.tag),
    priority: clearPriority ? null : (priority ?? this.priority),
    status: clearStatus ? null : (status ?? this.status),
  );

  bool matches(Task task) {
    if (task.deleted) return false;
    if (listId != null && task.listId != listId) return false;
    if (priority != null && Priority.of(task.priority) != priority) return false;
    if (status != null && task.status != status!.value) return false;
    if (tag != null && indexOfTag(parseTags(task.tags), tag!) < 0) return false;
    return true;
  }

  @override
  bool operator ==(Object other) =>
      other is SearchFilter &&
      other.listId == listId &&
      other.tag == tag &&
      other.priority == priority &&
      other.status == status;

  @override
  int get hashCode => Object.hash(listId, tag, priority, status);
}
