import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/db/database.dart';
import '../../core/providers.dart';
import '../../core/reminders/reminder_trigger.dart';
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
    final fields = result.toFields();
    if (!result.dates.isEmpty && !result.dates.allDay && parseReminders(task.reminders).isEmpty) {
      fields['reminders'] = encodeReminders([defaultTimedReminder]);
    }
    await updateRow(ref, 'tasks', task.id, fields, undo: 'Dates changed');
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
  bool _pickingDate = false;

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
    setState(() => _pickingDate = true);
    try {
      final picked = await showDatePicker(
        context: context,
        initialDate: _pickerDate(_dates.due ?? _today),
        firstDate: _firstDate,
        lastDate: _lastDate,
        helpText: 'Due date',
      );
      if (picked != null && mounted) _setDay(picked);
    } finally {
      if (mounted) setState(() => _pickingDate = false);
    }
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
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final due = _dates.due;
    final timed = due != null && !_dates.allDay;
    final wide = MediaQuery.sizeOf(context).width >= 680;
    final calendarDay = _pickerDate(due ?? _today);
    final calendarKey = ValueKey('inlineCal-${calendarDay.year}-${calendarDay.month}-${calendarDay.day}');
    final quickChips = Wrap(
      spacing: 6,
      runSpacing: 4,
      children: [
        ChoiceChip(
          key: const Key('dueToday'),
          visualDensity: VisualDensity.compact,
          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
          avatar: const Icon(Icons.wb_sunny_outlined, size: 15),
          label: const Text('Today'),
          selected: _isOn(_today),
          onSelected: (_) => _setDay(_today),
        ),
        ChoiceChip(
          key: const Key('dueTomorrow'),
          visualDensity: VisualDensity.compact,
          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
          avatar: const Icon(Icons.wb_twilight_outlined, size: 15),
          label: const Text('Tomorrow'),
          selected: _isOn(_tomorrow),
          onSelected: (_) => _setDay(_tomorrow),
        ),
        ChoiceChip(
          key: const Key('dueNextMonday'),
          visualDensity: VisualDensity.compact,
          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
          avatar: const Icon(Icons.next_week_outlined, size: 15),
          label: const Text('Next Monday'),
          selected: _isOn(nextMonday(_today)),
          onSelected: (_) => _setDay(nextMonday(_today)),
        ),
      ],
    );
    final settingsCard = Material(
      color: scheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: scheme.outlineVariant),
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _DueRow(
              wall: due,
              timed: !_dates.allDay,
              dateText: (w) => l10n.formatMediumDate(w),
              timeText: (w) => timeText(context, w),
              onPickDate: _pickDate,
              onPickTime: _pickTime,
              onClear: _clearDue,
            ),
              SwitchListTile(
              key: const Key('allDaySwitch'),
              dense: true,
              visualDensity: VisualDensity.compact,
              contentPadding: EdgeInsets.zero,
              title: const Text('All day'),
              value: _dates.allDay,
              onChanged: (on) => setState(() {
                _dates = _dates.withAllDay(on, defaultHour: _defaultHour);
                if (on) _durationMin = null;
              }),
            ),
            if (timed) ...[
              const Divider(height: 6),
              Row(
                children: [
                  const SizedBox(width: 44, child: Text('End')),
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton(
                        key: const Key('endTimeButton'),
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        onPressed: _pickEndTime,
                        child: Text(_endTimeLabel(context, due)),
                      ),
                    ),
                  ),
                  if (_durationMin != null)
                    IconButton(
                      key: const Key('durationClear'),
                      tooltip: 'Clear duration',
                      visualDensity: VisualDensity.compact,
                      icon: const Icon(Icons.close, size: 18),
                      onPressed: () => setState(() => _durationMin = null),
                    ),
                ],
              ),
              const SizedBox(height: 4),
              Wrap(
                spacing: 4,
                runSpacing: 4,
                children: [
                  for (final m in _durationPresets)
                    ChoiceChip(
                      key: Key('duration-$m'),
                      visualDensity: VisualDensity.compact,
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      label: Text(formatDurationMin(m)),
                      selected: _durationMin == m,
                      onSelected: (_) => setState(() => _durationMin = _durationMin == m ? null : m),
                    ),
                  if (_durationMin != null && !_durationPresets.contains(_durationMin))
                    ChoiceChip(
                      key: const Key('durationCustomSelected'),
                      visualDensity: VisualDensity.compact,
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      label: Text(formatDurationMin(_durationMin!)),
                      selected: true,
                      onSelected: (_) => setState(() => _durationMin = null),
                    ),
                ],
              ),
              const SizedBox(height: 2),
              Row(
                children: [
                  const SizedBox(width: 44, child: Text('Zone')),
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton(
                        key: const Key('timeZoneButton'),
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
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
    );
    final calendarBox = Container(
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: SizedBox(
        height: 272,
        child: _pickingDate
            ? const SizedBox.shrink()
            : KeyedSubtree(
                key: calendarKey,
                child: CalendarDatePicker(
                  key: const Key('inlineDueCalendar'),
                  initialDate: calendarDay,
                  currentDate: _pickerDate(_today),
                  firstDate: _firstDate,
                  lastDate: _lastDate,
                  onDateChanged: _setDay,
                ),
              ),
      ),
    );
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 20),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: wide ? 680 : 380, maxHeight: 680),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 16, 18, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Text('Due date', style: theme.textTheme.titleMedium),
                  const Spacer(),
                  IconButton(
                    tooltip: 'Close',
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.close, size: 18),
                    onPressed: () => Navigator.pop(context),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Flexible(
                child: SingleChildScrollView(
                  child: wide
                      ? Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            SizedBox(width: 300, child: calendarBox),
                            const SizedBox(width: 14),
                            Expanded(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  quickChips,
                                  const SizedBox(height: 10),
                                  settingsCard,
                                ],
                              ),
                            ),
                          ],
                        )
                      : Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            quickChips,
                            const SizedBox(height: 8),
                            settingsCard,
                            const SizedBox(height: 8),
                            calendarBox,
                          ],
                        ),
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  TextButton(
                    key: const Key('datesClear'),
                    onPressed: () => Navigator.pop(context, const TaskDateEdit(dates: TaskDates())),
                    child: const Text('Clear'),
                  ),
                  const Spacer(),
                  TextButton(
                    key: const Key('datesCancel'),
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Cancel'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(key: const Key('datesDone'), onPressed: _done, child: const Text('Done')),
                ],
              ),
            ],
          ),
        ),
      ),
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
