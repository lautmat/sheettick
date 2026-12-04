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

const _durationPresets = [15, 30, 45, 60, 120];

final _firstDate = DateTime(2000);
final _lastDate = DateTime(2100);

/// Result of [showTaskDatesDialog]: updated [dates] together with optional [durationMin] for timed tasks.
class TaskDateEdit {
  const TaskDateEdit({required this.dates, this.durationMin});

  final TaskDates dates;
  final int? durationMin;

  Map<String, Object?> toFields() => {
    ...dates.toFields(),
    'duration_min': dates.isEmpty || dates.allDay ? null : durationMin,
  };
}

/// The chip on a task's page that shows its due and opens [showTaskDatesDialog]. A change is written at once.
class TaskDatesChip extends ConsumerWidget {
  const TaskDatesChip({super.key, required this.task});

  final Task task;

  Future<void> _edit(BuildContext context, WidgetRef ref) async {
    final deviceZone = await ref.read(deviceZoneProvider.future);
    if (!context.mounted) return;
    final current = task.dates(deviceZone);
    final hasTime = !current.isEmpty && !current.allDay;
    final storedTz = cleanTimeZone(task.tz);
    // Keep the task's own stored zone (fixed or floating) when editing an already-timed task, and default newly timed
    // tasks to the device's zone.
    final initialZone = hasTime ? (storedTz == null || locationOf(storedTz) == null ? null : storedTz) : deviceZone;
    final initialDates = hasTime
        ? TaskDates.fromRow(dueAt: task.dueAt, allDay: task.allDay, tz: storedTz, deviceZone: initialZone)
        : current;
    final initialDuration = hasTime && (task.durationMin ?? 0) > 0 ? task.durationMin : null;
    final result = await showTaskDatesDialog(
      context,
      initial: initialDates,
      zone: initialZone,
      deviceZone: deviceZone,
      initialDurationMin: initialDuration,
    );
    if (result == null) return;
    if (result.dates.isEmpty &&
        task.dueAt == null &&
        task.startAt == null &&
        !task.allDay &&
        task.durationMin == null &&
        task.tz == null) {
      return;
    }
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
        datesSummary(context, dates, now, durationMin: task.durationMin, storedTz: task.tz, showZone: true),
        style: overdue ? TextStyle(color: Theme.of(context).colorScheme.error) : null,
      ),
      onPressed: () => _edit(context, ref),
    );
  }
}

/// Asks for a task's due, whether it is all-day, and for timed tasks an optional duration/end time and time zone.
/// Null when the user cancels or changes nothing; an empty [TaskDates] in [TaskDateEdit] when they clear it.
Future<TaskDateEdit?> showTaskDatesDialog(
  BuildContext context, {
  required TaskDates initial,
  required String? zone,
  String? deviceZone,
  int? initialDurationMin,
}) {
  return showDialog<TaskDateEdit>(
    context: context,
    builder: (_) => _TaskDatesDialog(
      initial: initial,
      zone: zone,
      deviceZone: deviceZone ?? zone,
      initialDurationMin: initialDurationMin,
    ),
  );
}

class _TaskDatesDialog extends StatefulWidget {
  const _TaskDatesDialog({
    required this.initial,
    required this.zone,
    required this.deviceZone,
    this.initialDurationMin,
  });

  final TaskDates initial;
  final String? zone;
  final String? deviceZone;
  final int? initialDurationMin;

  @override
  State<_TaskDatesDialog> createState() => _TaskDatesDialogState();
}

class _TaskDatesDialogState extends State<_TaskDatesDialog> {
  /// The dates as the dialog opened. A new task starts as an all-day date.
  late final TaskDates _baseline = TaskDates(
    due: widget.initial.due,
    allDay: widget.initial.isEmpty ? true : widget.initial.allDay,
    zone: widget.zone,
  );
  late final int? _baselineDurationMin =
      _baseline.allDay || _baseline.isEmpty ? null : widget.initialDurationMin;

  late TaskDates _dates = _baseline;
  late int? _durationMin = _baselineDurationMin;

  /// Today's wall-clock reading on the device.
  DateTime get _today => TaskDates(zone: widget.deviceZone).wallOf(DateTime.now());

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

  Future<void> _pickEndTime() async {
    final start = _dates.due;
    if (start == null) return;
    final seed = start.add(Duration(minutes: _durationMin ?? 60));
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: seed.hour, minute: seed.minute),
      helpText: 'End time',
    );
    if (picked == null || !mounted) return;
    setState(() => _durationMin = durationFromWallTimes(start.hour, start.minute, picked.hour, picked.minute));
  }

  Future<void> _pickZone() async {
    final choice = await showDialog<_ZoneChoice>(
      context: context,
      builder: (_) => _TimeZoneDialog(current: _dates.zone, deviceZone: widget.deviceZone),
    );
    if (choice == null || !mounted) return;
    setState(() => _dates = _dates.withZone(choice.zone));
  }

  void _clearDue() => setState(() {
    _dates = _dates.withDue(null);
    _durationMin = null;
  });

  void _done() {
    final dur = _dates.isEmpty || _dates.allDay ? null : _durationMin;
    if (_dates.isEmpty && _baseline.isEmpty && _baselineDurationMin == null) {
      Navigator.pop(context);
      return;
    }
    if (_dates == _baseline && dur == _baselineDurationMin) {
      Navigator.pop(context);
      return;
    }
    Navigator.pop(context, TaskDateEdit(dates: _dates, durationMin: dur));
  }

  String _zoneLabel() {
    final z = _dates.zone;
    if (z == null) return 'Floating (follows device)';
    if (z == widget.deviceZone) return '$z (device)';
    return z;
  }

  String _endTimeLabel(BuildContext context, DateTime start) {
    final d = _durationMin;
    if (d == null || d <= 0) return 'Add end time';
    final end = start.add(Duration(minutes: d));
    final extraDays = daysBetween(start, end);
    final formatted = timeText(context, end);
    return extraDays > 0 ? '$formatted (+${extraDays}d)' : formatted;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = MaterialLocalizations.of(context);
    final due = _dates.due;
    final timed = due != null && !_dates.allDay;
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
              onChanged: (on) => setState(() {
                _dates = _dates.withAllDay(on, defaultHour: _defaultHour);
                if (on) _durationMin = null;
              }),
            ),
            _DueRow(
              wall: due,
              timed: !_dates.allDay,
              dateText: (w) => l10n.formatMediumDate(w),
              timeText: (w) => timeText(context, w),
              onPickDate: _pickDate,
              onPickTime: _pickTime,
              onClear: _clearDue,
            ),
            if (timed) ...[
              Row(
                children: [
                  const SizedBox(width: 52, child: Text('End')),
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton(
                        key: const Key('endTimeButton'),
                        onPressed: _pickEndTime,
                        child: Text(_endTimeLabel(context, due)),
                      ),
                    ),
                  ),
                  if (_durationMin != null)
                    IconButton(
                      key: const Key('durationClear'),
                      tooltip: 'Clear duration',
                      icon: const Icon(Icons.close, size: 18),
                      onPressed: () => setState(() => _durationMin = null),
                    ),
                ],
              ),
              const SizedBox(height: 4),
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  for (final m in _durationPresets)
                    ChoiceChip(
                      key: Key('duration-$m'),
                      label: Text(formatDurationMin(m)),
                      selected: _durationMin == m,
                      onSelected: (_) => setState(() => _durationMin = _durationMin == m ? null : m),
                    ),
                  if (_durationMin != null && !_durationPresets.contains(_durationMin))
                    ChoiceChip(
                      key: const Key('durationCustomSelected'),
                      label: Text(formatDurationMin(_durationMin!)),
                      selected: true,
                      onSelected: (_) => setState(() => _durationMin = null),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  const SizedBox(width: 52, child: Text('Zone')),
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton(
                        key: const Key('timeZoneButton'),
                        onPressed: _pickZone,
                        child: Text(_zoneLabel(), overflow: TextOverflow.ellipsis),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const Key('datesClear'),
          onPressed: () => Navigator.pop(context, const TaskDateEdit(dates: TaskDates())),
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

class _ZoneChoice {
  const _ZoneChoice(this.zone);

  final String? zone;
}

class _TimeZoneDialog extends StatefulWidget {
  const _TimeZoneDialog({required this.current, required this.deviceZone});

  final String? current;
  final String? deviceZone;

  @override
  State<_TimeZoneDialog> createState() => _TimeZoneDialogState();
}

class _TimeZoneDialogState extends State<_TimeZoneDialog> {
  final _search = TextEditingController();
  late final List<String> _allZones = knownTimeZones();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final q = _search.text.trim().toLowerCase();
    final showFloating = q.isEmpty || 'floating follows device'.contains(q);
    final dev = widget.deviceZone;
    final showDevice = dev != null && (q.isEmpty || 'device $dev'.toLowerCase().contains(q));
    final zones = [
      for (final z in _allZones)
        if (q.isEmpty || z.toLowerCase().contains(q)) z,
    ];
    final items = <(Key?, String, String?, bool)>[
      if (showFloating) (const Key('tzFloating'), 'Floating (follows device)', null, widget.current == null),
      if (showDevice) (const Key('tzDevice'), 'Device ($dev)', dev, widget.current == dev),
      for (final z in zones) (Key('tz-$z'), z, z, widget.current == z && z != dev),
    ];

    return AlertDialog(
      title: const Text('Time zone'),
      content: SizedBox(
        width: 340,
        height: 360,
        child: Column(
          children: [
            TextField(
              key: const Key('tzSearchField'),
              controller: _search,
              decoration: const InputDecoration(
                prefixIcon: Icon(Icons.search),
                hintText: 'Search city or zone',
                isDense: true,
              ),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: ListView.builder(
                itemCount: items.length,
                itemBuilder: (_, index) {
                  final (key, label, value, selected) = items[index];
                  return ListTile(
                    key: key,
                    dense: true,
                    title: Text(label),
                    trailing: selected ? const Icon(Icons.check, size: 18) : null,
                    onTap: () => Navigator.pop(context, _ZoneChoice(value)),
                  );
                },
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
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
