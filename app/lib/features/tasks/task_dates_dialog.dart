import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/db/database.dart';
import '../../core/providers.dart';
import '../../core/tasks/task_dates.dart';
import '../../core/tasks/task_status.dart';
import '../common/local_edit.dart';
import 'date_labels.dart';

/// The hour a date gets when it first gets a time.
const _defaultHour = 9;

final _firstDate = DateTime(2000);
final _lastDate = DateTime(2100);

/// The chip on a task's page that shows its due and opens [showTaskDatesDialog]. A change is written at once.
class TaskDatesChip extends ConsumerWidget {
  const TaskDatesChip({super.key, required this.task});

  final Task task;

  Future<void> _edit(BuildContext context, WidgetRef ref) async {
    final zone = await ref.read(deviceZoneProvider.future);
    if (!context.mounted) return;
    final current = task.dates(zone);
    final result = await showTaskDatesDialog(context, initial: current, zone: zone);
    if (result == null || (result.isEmpty && current.isEmpty)) return;
    // The page may have gone while the dialog was open; a disposed widget's ref must not be used.
    if (!context.mounted) return;
    await updateRow(ref, 'tasks', task.id, result.toFields(), undo: 'Dates changed');
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final zone = ref.watch(deviceZoneProvider).value;
    final now = DateTime.now();
    final dates = task.dates(zone);
    final open = task.status == TaskStatus.open.value;
    final overdue = open && (dates.headline(now)?.overdue ?? false);
    return ActionChip(
      key: const Key('taskDates'),
      avatar: Icon(
        Icons.event_outlined,
        size: 18,
        color: overdue ? Theme.of(context).colorScheme.error : null,
      ),
      label: Text(
        datesSummary(context, dates, now),
        style: overdue ? TextStyle(color: Theme.of(context).colorScheme.error) : null,
      ),
      onPressed: () => _edit(context, ref),
    );
  }
}

/// Asks for a task's due, and whether it is an all-day date. Null when the user cancels or changes nothing;
/// [TaskDates.isEmpty] when they clear it. [zone] is the device's IANA zone, which timed values are set in.
Future<TaskDates?> showTaskDatesDialog(BuildContext context, {required TaskDates initial, required String? zone}) {
  return showDialog<TaskDates>(
    context: context,
    builder: (_) => _TaskDatesDialog(initial: initial, zone: zone),
  );
}

class _TaskDatesDialog extends StatefulWidget {
  const _TaskDatesDialog({required this.initial, required this.zone});

  final TaskDates initial;
  final String? zone;

  @override
  State<_TaskDatesDialog> createState() => _TaskDatesDialogState();
}

class _TaskDatesDialogState extends State<_TaskDatesDialog> {
  /// The dates as the dialog opened, on the device's zone. A new task starts as an all-day date.
  late final TaskDates _baseline = TaskDates(
    due: widget.initial.due,
    allDay: widget.initial.isEmpty ? true : widget.initial.allDay,
    zone: widget.zone,
  );
  late TaskDates _dates = _baseline;

  /// Today's wall-clock reading where the dates are shown.
  DateTime get _today => _dates.wallOf(DateTime.now());

  /// The calendar day after today, as a UTC midnight.
  DateTime get _tomorrow {
    final today = _today;
    return DateTime.utc(today.year, today.month, today.day + 1);
  }

  /// Whether the due falls on the calendar day [day].
  bool _isOn(DateTime day) {
    final due = _dates.due;
    return due != null && daysBetween(day, due) == 0;
  }

  /// [seed] kept inside the range the picker accepts, as a local date for it.
  DateTime _pickerDate(DateTime seed) {
    final day = DateTime(seed.year, seed.month, seed.day);
    if (day.isBefore(_firstDate)) return _firstDate;
    if (day.isAfter(_lastDate)) return _lastDate;
    return day;
  }

  /// Sets the due to the calendar day [day]. A timed due keeps its time of day, or gets [_defaultHour]:00 when it had
  /// none.
  void _setDay(DateTime day) {
    final current = _dates.due;
    final hour = _dates.allDay ? 0 : (current?.hour ?? _defaultHour);
    final minute = _dates.allDay ? 0 : (current?.minute ?? 0);
    setState(() => _dates = _dates.withDue(DateTime.utc(day.year, day.month, day.day, hour, minute)));
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _pickerDate(_dates.due ?? _today),
      firstDate: _firstDate,
      lastDate: _lastDate,
      helpText: 'Due date',
    );
    if (picked == null || !mounted) return;
    _setDay(picked);
  }

  Future<void> _pickTime() async {
    final current = _dates.due;
    if (current == null) return;
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: current.hour, minute: current.minute),
      helpText: 'Due time',
    );
    if (picked == null || !mounted) return;
    final wall = DateTime.utc(current.year, current.month, current.day, picked.hour, picked.minute);
    setState(() => _dates = _dates.withDue(wall));
  }

  void _clearDue() => setState(() => _dates = _dates.withDue(null));

  void _done() => Navigator.pop(context, _dates == _baseline ? null : _dates);

  @override
  Widget build(BuildContext context) {
    final l10n = MaterialLocalizations.of(context);
    return AlertDialog(
      title: const Text('Due date'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 8,
              children: [
                ChoiceChip(
                  key: const Key('dueToday'),
                  label: const Text('Today'),
                  selected: _isOn(_today),
                  onSelected: (_) => _setDay(_today),
                ),
                ChoiceChip(
                  key: const Key('dueTomorrow'),
                  label: const Text('Tomorrow'),
                  selected: _isOn(_tomorrow),
                  onSelected: (_) => _setDay(_tomorrow),
                ),
                ChoiceChip(
                  key: const Key('dueNextMonday'),
                  label: const Text('Next Monday'),
                  selected: _isOn(nextMonday(_today)),
                  onSelected: (_) => _setDay(nextMonday(_today)),
                ),
              ],
            ),
            SwitchListTile(
              key: const Key('allDaySwitch'),
              contentPadding: EdgeInsets.zero,
              title: const Text('All day'),
              value: _dates.allDay,
              onChanged: (on) => setState(() => _dates = _dates.withAllDay(on, defaultHour: _defaultHour)),
            ),
            _DueRow(
              wall: _dates.due,
              timed: !_dates.allDay,
              dateText: (w) => l10n.formatMediumDate(w),
              timeText: (w) => timeText(context, w),
              onPickDate: _pickDate,
              onPickTime: _pickTime,
              onClear: _clearDue,
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const Key('datesClear'),
          onPressed: () => Navigator.pop(context, const TaskDates()),
          child: const Text('Clear'),
        ),
        TextButton(
          key: const Key('datesCancel'),
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(key: const Key('datesDone'), onPressed: _done, child: const Text('Done')),
      ],
    );
  }
}

/// The due line of the dialog: a label, then the date and time buttons, or "Set date" while there is none. The button
/// at the end removes the due.
class _DueRow extends StatelessWidget {
  const _DueRow({
    required this.wall,
    required this.timed,
    required this.dateText,
    required this.timeText,
    required this.onPickDate,
    required this.onPickTime,
    required this.onClear,
  });

  final DateTime? wall;
  final bool timed;
  final String Function(DateTime) dateText;
  final String Function(DateTime) timeText;
  final VoidCallback onPickDate;
  final VoidCallback onPickTime;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final w = wall;
    return Row(
      children: [
        const SizedBox(width: 52, child: Text('Due')),
        Expanded(
          child: Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              TextButton(
                key: const Key('dueDateButton'),
                onPressed: onPickDate,
                child: Text(w == null ? 'Set date' : dateText(w)),
              ),
              if (w != null && timed)
                TextButton(key: const Key('dueTimeButton'), onPressed: onPickTime, child: Text(timeText(w))),
            ],
          ),
        ),
        if (w != null)
          IconButton(
            key: const Key('dueClear'),
            tooltip: 'Remove due date',
            icon: const Icon(Icons.close, size: 18),
            onPressed: onClear,
          ),
      ],
    );
  }
}
