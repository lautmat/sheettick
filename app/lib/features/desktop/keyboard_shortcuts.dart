import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/db/database.dart';
import '../lists/lists_providers.dart';
import '../search/search_screen.dart';
import '../tasks/selection_bar.dart';
import '../tasks/task_pane_providers.dart';
import '../tasks/task_selection.dart';
import 'command_palette.dart';
import 'desktop_providers.dart';

/// Entries shown in the Ctrl+/ shortcuts help dialog.
const kKeyboardShortcuts = <({String keys, String action})>[
  (keys: '↑ / ↓', action: 'Navigate through tasks'),
  (keys: 'Enter', action: 'Open focused task'),
  (keys: 'Ctrl+N', action: 'New task'),
  (keys: 'Ctrl+K', action: 'Command palette'),
  (keys: 'Ctrl+F', action: 'Search'),
  (keys: 'Ctrl+D', action: 'Complete focused / selected task(s)'),
  (keys: 'Ctrl+1', action: 'Set date to Today'),
  (keys: 'Ctrl+2', action: 'Set date to Tomorrow'),
  (keys: 'Ctrl+M', action: 'Move to list'),
  (keys: 'Delete', action: 'Move to Trash'),
  (keys: 'Ctrl+/', action: 'Keyboard shortcuts'),
  (keys: 'Ctrl+B', action: 'Bold (in notes)'),
  (keys: 'Ctrl+I', action: 'Italic (in notes)'),
  (keys: 'Ctrl+U', action: 'Underline (in notes)'),
  (keys: 'Ctrl+Shift+X', action: 'Strikethrough (in notes)'),
  (keys: 'Ctrl+E', action: 'Inline code (in notes)'),
];

/// Task id currently highlighted by arrow-key navigation in the visible list.
class KeyboardTaskId extends Notifier<String?> {
  @override
  String? build() {
    ref.listen(selectedListIdProvider, (_, _) => state = null);
    ref.listen(selectedSmartListProvider, (_, _) => state = null);
    return null;
  }

  void select(String? id) => state = id;
}

final keyboardTaskIdProvider = NotifierProvider<KeyboardTaskId, String?>(KeyboardTaskId.new);

/// Moves [delta] steps (-1 up, +1 down) from [currentId] inside [tasks], clamping at the ends.
String? stepTaskId(List<Task> tasks, String? currentId, int delta) {
  if (tasks.isEmpty) return null;
  final current = currentId == null ? -1 : tasks.indexWhere((t) => t.id == currentId);
  if (current < 0) return delta >= 0 ? tasks.first.id : tasks.last.id;
  final next = (current + delta).clamp(0, tasks.length - 1);
  return tasks[next].id;
}

/// Shows the keyboard shortcuts reference dialog.
Future<void> showKeyboardShortcutsDialog(BuildContext context) {
  return showDialog<void>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      key: const Key('shortcutsHelpDialog'),
      title: const Text('Keyboard shortcuts'),
      content: SizedBox(
        width: 360,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final s in kKeyboardShortcuts)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 96,
                        child: Text(s.keys, style: Theme.of(dialogContext).textTheme.labelLarge),
                      ),
                      Expanded(child: Text(s.action)),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Close')),
      ],
    ),
  );
}

bool isEditingTextFocus() {
  final ctx = FocusManager.instance.primaryFocus?.context;
  if (ctx == null) return false;
  return ctx.widget is EditableText || ctx.findAncestorWidgetOfExactType<EditableText>() != null;
}

List<Task> _targetTasks(WidgetRef ref) {
  if (ref.read(selectingProvider)) return ref.read(selectedTasksProvider);
  final id = ref.read(keyboardTaskIdProvider) ?? ref.read(selectedTaskIdProvider);
  if (id == null) return const [];
  final hit = ref.read(shownTasksProvider).where((t) => t.id == id).firstOrNull;
  return hit == null ? const [] : [hit];
}

/// Handles a hardware [KeyEvent] while [InboxScreen] is the current route. Returns true when handled.
bool handleInboxKeyEvent(BuildContext context, WidgetRef ref, KeyEvent event) {
  if (event is! KeyDownEvent) return false;
  if (!(ModalRoute.of(context)?.isCurrent ?? false)) return false;

  final hw = HardwareKeyboard.instance;
  final ctrl = hw.isControlPressed && !hw.isAltPressed && !hw.isMetaPressed;
  final key = event.logicalKey;

  if (ctrl) {
    if (key == LogicalKeyboardKey.slash || event.character == '/') {
      showKeyboardShortcutsDialog(context);
      return true;
    }
    if (key == LogicalKeyboardKey.keyK) {
      showCommandPalette(context);
      return true;
    }
    if (key == LogicalKeyboardKey.keyF) {
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const SearchScreen()));
      return true;
    }
    if (key == LogicalKeyboardKey.keyN) {
      final smart = ref.read(selectedSmartListProvider);
      if (smart != null && smart.index > 4) {
        ref.read(selectedSmartListProvider.notifier).select(null);
      }
      ref.read(quickAddRequestProvider.notifier).request();
      return true;
    }
    if (isEditingTextFocus()) return false;
    final targets = _targetTasks(ref);
    if (targets.isEmpty) return false;
    if (key == LogicalKeyboardKey.keyD) {
      runBulkAction(context, ref, targets, BulkAction.complete);
      if (targets.any((t) => t.id == ref.read(keyboardTaskIdProvider))) {
        ref.read(keyboardTaskIdProvider.notifier).select(null);
      }
      return true;
    }
    if (key == LogicalKeyboardKey.digit1 || key == LogicalKeyboardKey.numpad1) {
      runBulkAction(context, ref, targets, BulkAction.today);
      return true;
    }
    if (key == LogicalKeyboardKey.digit2 || key == LogicalKeyboardKey.numpad2) {
      runBulkAction(context, ref, targets, BulkAction.tomorrow);
      return true;
    }
    if (key == LogicalKeyboardKey.keyM) {
      runBulkAction(context, ref, targets, BulkAction.move);
      return true;
    }
    return false;
  }

  if (hw.isAltPressed || hw.isMetaPressed || isEditingTextFocus()) return false;

  if (key == LogicalKeyboardKey.arrowDown || key == LogicalKeyboardKey.arrowUp) {
    final shown = ref.read(shownTasksProvider);
    final open = shown.where((t) => t.status == 0).toList();
    final tasks = open.isNotEmpty ? open : shown;
    final current = ref.read(keyboardTaskIdProvider) ?? ref.read(selectedTaskIdProvider);
    final next = stepTaskId(tasks, current, key == LogicalKeyboardKey.arrowDown ? 1 : -1);
    ref.read(keyboardTaskIdProvider.notifier).select(next);
    return true;
  }
  if (key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.numpadEnter) {
    final targets = _targetTasks(ref);
    if (targets.length == 1) {
      openTask(context, ref, targets.single);
      return true;
    }
    return false;
  }
  if (key == LogicalKeyboardKey.delete) {
    final targets = _targetTasks(ref);
    if (targets.isNotEmpty) {
      runBulkAction(context, ref, targets, BulkAction.trash);
      return true;
    }
    return false;
  }
  if (key == LogicalKeyboardKey.escape && ref.read(keyboardTaskIdProvider) != null && !ref.read(selectingProvider)) {
    ref.read(keyboardTaskIdProvider.notifier).select(null);
    return true;
  }
  return false;
}
