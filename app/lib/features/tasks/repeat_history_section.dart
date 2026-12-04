import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/db/database.dart';
import '../../core/providers.dart';
import '../../core/tasks/repeat_history.dart';
import '../reminders/reminders_providers.dart';

/// Shows past occurrences (done, won't do, skipped) and the current completed streak for a repeating task.
class RepeatHistorySection extends ConsumerStatefulWidget {
  const RepeatHistorySection({super.key, required this.task});

  final Task task;

  @override
  ConsumerState<RepeatHistorySection> createState() => _RepeatHistorySectionState();
}

class _RepeatHistorySectionState extends ConsumerState<RepeatHistorySection> {
  static const _initialLimit = 10;
  var _showAll = false;

  @override
  Widget build(BuildContext context) {
    if ((widget.task.rrule ?? '').trim().isEmpty) return const SizedBox.shrink();
    final allTasks = ref.watch(allTasksProvider).value ?? const <Task>[];
    final zone = ref.watch(deviceZoneProvider).value;
    final history = buildRepeatHistory(widget.task, allTasks, zone: zone);
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    final l10n = MaterialLocalizations.of(context);
    final shown = _showAll || history.occurrences.length <= _initialLimit
        ? history.occurrences
        : history.occurrences.take(_initialLimit).toList();

    return Column(
      key: const Key('repeatHistorySection'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Divider(height: 32),
        Row(
          children: [
            Text('History', style: theme.textTheme.titleSmall),
            const Spacer(),
            Row(
              key: const Key('repeatStreak'),
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.local_fire_department_outlined,
                  size: 16,
                  color: history.streak > 0 ? theme.colorScheme.primary : muted,
                ),
                const SizedBox(width: 4),
                Text(
                  '${history.streak} streak',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: history.streak > 0 ? theme.colorScheme.primary : muted,
                    fontWeight: history.streak > 0 ? FontWeight.w600 : null,
                  ),
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (history.occurrences.isEmpty)
          Text('No past occurrences yet.', key: const Key('repeatHistoryEmpty'), style: TextStyle(color: muted))
        else ...[
          for (var i = 0; i < shown.length; i++) _row(context, l10n, shown[i], i),
          if (history.occurrences.length > _initialLimit)
            TextButton(
              key: const Key('repeatHistoryToggle'),
              onPressed: () => setState(() => _showAll = !_showAll),
              child: Text(_showAll ? 'Show fewer' : 'Show all (${history.occurrences.length})'),
            ),
        ],
      ],
    );
  }

  Widget _row(BuildContext context, MaterialLocalizations l10n, RepeatOccurrence o, int index) {
    final scheme = Theme.of(context).colorScheme;
    final (icon, color) = switch (o.outcome) {
      OccurrenceOutcome.done => (Icons.check_circle_outline, scheme.primary),
      OccurrenceOutcome.wontDo => (Icons.block_outlined, scheme.onSurfaceVariant),
      OccurrenceOutcome.skipped => (Icons.skip_next_outlined, scheme.onSurfaceVariant),
    };
    return Padding(
      key: Key('repeatOccurrence-$index'),
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: 10),
          Expanded(child: Text(l10n.formatMediumDate(o.day))),
          Text(o.outcome.label, style: TextStyle(color: color)),
        ],
      ),
    );
  }
}
