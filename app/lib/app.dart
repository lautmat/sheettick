import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/providers.dart';
import 'core/sync/sync_controller.dart';
import 'core/theme/theme_choice.dart';
import 'features/android/android_bridge.dart';
import 'features/common/theme.dart';
import 'features/common/undo.dart';
import 'features/desktop/desktop_providers.dart';
import 'features/inbox/inbox_screen.dart';
import 'features/reminders/reminders_providers.dart';
import 'features/share/share_providers.dart';
import 'features/tasks/drop_target.dart';

class SheetTickApp extends ConsumerStatefulWidget {
  const SheetTickApp({super.key});

  @override
  ConsumerState<SheetTickApp> createState() => _SheetTickAppState();
}

class _SheetTickAppState extends ConsumerState<SheetTickApp> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// Regaining focus is a sync trigger.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // A notification button may have changed a task from another isolate, which this connection does not see. Read
      // the tasks again, so neither the lists nor the notification plan work from old rows.
      final db = ref.read(appDatabaseProvider);
      db.markTablesUpdated([db.tasks]);
      ref.read(syncControllerProvider.notifier).sync();
      // A reminder may have been snoozed from its notification while the app was closed.
      ref.read(planRevisionProvider.notifier).bump();
    }
  }

  @override
  Widget build(BuildContext context) {
    // Keeps the platform's reminders in step with the tasks for as long as the app runs.
    ref.watch(remindersBindingProvider);
    // The tray, the hotkey and hide-to-tray, on Windows.
    ref.watch(desktopBindingProvider);
    // Android Share / PROCESS_TEXT intents.
    ref.watch(shareBindingProvider);
    // Android home-screen widgets, Quick Settings tile, and deep-link actions.
    ref.watch(androidBindingProvider);
    // Files dropped on the Windows window from Explorer.
    ref.watch(dropFilesBindingProvider);
    final accent = ref.watch(accentChoiceProvider).value ?? AccentChoice.blue;
    return MaterialApp(
      navigatorKey: ref.watch(navigatorKeyProvider),
      title: 'SheetTick',
      theme: appTheme(Brightness.light, accent: accent),
      darkTheme: appTheme(Brightness.dark, accent: accent),
      themeMode: themeModeOf(ref.watch(themeChoiceProvider).value),
      builder: (context, child) => UndoHost(child: child ?? const SizedBox.shrink()),
      home: const InboxScreen(),
    );
  }
}
