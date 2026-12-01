import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/providers.dart';
import '../../core/reminders/daily_alert.dart';
import 'reminders_providers.dart';

/// This device's daily alert, as stored.
class DailyAlertState extends AsyncNotifier<DailyAlertSetting> {
  @override
  Future<DailyAlertSetting> build() => loadDailyAlert(ref.watch(appDatabaseProvider));

  /// Saves [setting], shows it, and has the notifications planned again. The write comes first, so a failing write
  /// leaves the app showing what is still stored.
  Future<void> choose(DailyAlertSetting setting) async {
    await saveDailyAlert(ref.read(appDatabaseProvider), setting);
    state = AsyncData(setting);
    ref.read(planRevisionProvider.notifier).bump();
  }
}

final dailyAlertProvider = AsyncNotifierProvider<DailyAlertState, DailyAlertSetting>(DailyAlertState.new);

/// The settings of the daily alert: on or off, and its time. A change is saved at once.
Future<void> showDailyAlertDialog(BuildContext context) =>
    showDialog<void>(context: context, builder: (_) => const _DailyAlertDialog());

class _DailyAlertDialog extends ConsumerStatefulWidget {
  const _DailyAlertDialog();

  @override
  ConsumerState<_DailyAlertDialog> createState() => _DailyAlertDialogState();
}

class _DailyAlertDialogState extends ConsumerState<_DailyAlertDialog> {
  /// The system said it will not show notifications.
  var _blocked = false;

  Future<void> _toggle(DailyAlertSetting setting, bool on) async {
    final scheduler = ref.read(reminderSchedulerProvider);
    await ref.read(dailyAlertProvider.notifier).choose(setting.copyWith(enabled: on));
    final allowed = !on || await scheduler.requestPermission();
    if (mounted) setState(() => _blocked = !allowed);
  }

  Future<void> _pickTime(DailyAlertSetting setting) async {
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: setting.hour, minute: setting.minute),
    );
    if (picked == null || !mounted) return;
    await ref.read(dailyAlertProvider.notifier).choose(setting.copyWith(hour: picked.hour, minute: picked.minute));
  }

  @override
  Widget build(BuildContext context) {
    final setting = ref.watch(dailyAlertProvider).value;
    final small = Theme.of(context).textTheme.bodySmall;
    return AlertDialog(
      title: const Text('Daily alert'),
      content: SizedBox(
        width: 360,
        child: setting == null
            ? const LinearProgressIndicator()
            : SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SwitchListTile(
                      key: const Key('dailyAlertSwitch'),
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Notify me of what is due today'),
                      value: setting.enabled,
                      onChanged: (on) => _toggle(setting, on),
                    ),
                    ListTile(
                      key: const Key('dailyAlertTime'),
                      contentPadding: EdgeInsets.zero,
                      enabled: setting.enabled,
                      title: const Text('Time'),
                      trailing: Text(setting.time, style: Theme.of(context).textTheme.titleMedium),
                      onTap: () => _pickTime(setting),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Set on this device only. It counts today\'s and overdue tasks, and stays quiet on a day with none. '
                      'On Windows it shows while the app is running.',
                      style: small,
                    ),
                    if (_blocked) ...[
                      const SizedBox(height: 8),
                      Text(
                        'Notifications are off, so the alert will not show until you turn them on in your device settings.',
                        key: const Key('dailyAlertBlocked'),
                        style: small?.copyWith(color: Theme.of(context).colorScheme.error),
                      ),
                    ],
                  ],
                ),
              ),
      ),
      actions: [TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Close'))],
    );
  }
}
