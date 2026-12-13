import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/db/database.dart';
import '../../core/providers.dart';
import '../../core/theme/theme_choice.dart';

/// The theme picked on this device, kept in `device_state` so it never reaches the Sheet. Until it is read, and when
/// nothing was ever picked, it is [ThemeChoice.system].
class ThemeChoiceState extends AsyncNotifier<ThemeChoice> {
  @override
  Future<ThemeChoice> build() async {
    final stored = await ref.watch(appDatabaseProvider).getDeviceState(DeviceStateKeys.themeChoice);
    return ThemeChoice.parse(stored);
  }

  /// Saves [choice], then shows it. The write comes first, so a failing write leaves the app showing the choice that is
  /// still stored rather than one that would be gone at the next start.
  Future<void> choose(ThemeChoice choice) async {
    await ref.read(appDatabaseProvider).setDeviceState(DeviceStateKeys.themeChoice, choice.value);
    state = AsyncData(choice);
  }
}

final themeChoiceProvider = AsyncNotifierProvider<ThemeChoiceState, ThemeChoice>(ThemeChoiceState.new);

/// Accent colour picked on this device, kept in `device_state` so it never reaches the Sheet.
class AccentChoiceState extends AsyncNotifier<AccentChoice> {
  @override
  Future<AccentChoice> build() async {
    final stored = await ref.watch(appDatabaseProvider).getDeviceState(DeviceStateKeys.accentChoice);
    return AccentChoice.parse(stored);
  }

  Future<void> choose(AccentChoice choice) async {
    await ref.read(appDatabaseProvider).setDeviceState(DeviceStateKeys.accentChoice, choice.value);
    state = AsyncData(choice);
  }
}

final accentChoiceProvider = AsyncNotifierProvider<AccentChoiceState, AccentChoice>(AccentChoiceState.new);

/// Neutral light and dark themes with a crisp selectable accent colour.
ThemeData appTheme(Brightness brightness, {AccentChoice accent = AccentChoice.blue}) {
  final isDark = brightness == Brightness.dark;
  final seeded = ColorScheme.fromSeed(seedColor: Color(accent.argb), brightness: brightness);
  final scheme = isDark
      ? seeded.copyWith(
          surface: const Color(0xFF16181D),
          surfaceContainerLowest: const Color(0xFF121418),
          surfaceContainerLow: const Color(0xFF1D2026),
          surfaceContainer: const Color(0xFF232730),
          surfaceContainerHigh: const Color(0xFF2B303B),
          outlineVariant: const Color(0xFF2E333E),
        )
      : seeded.copyWith(
          surface: const Color(0xFFFFFFFF),
          surfaceContainerLowest: const Color(0xFFFFFFFF),
          surfaceContainerLow: const Color(0xFFF6F7F9),
          surfaceContainer: const Color(0xFFF0F2F5),
          surfaceContainerHigh: const Color(0xFFE7EAF0),
          outlineVariant: const Color(0xFFE3E6EC),
        );

  return ThemeData(
    colorScheme: scheme,
    useMaterial3: true,
    scaffoldBackgroundColor: scheme.surface,
    appBarTheme: AppBarTheme(
      backgroundColor: scheme.surface,
      foregroundColor: scheme.onSurface,
      scrolledUnderElevation: 0,
      surfaceTintColor: Colors.transparent,
    ),
    dividerTheme: DividerThemeData(color: scheme.outlineVariant, thickness: 1, space: 1),
    checkboxTheme: CheckboxThemeData(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(5)),
      visualDensity: VisualDensity.compact,
    ),
    popupMenuTheme: PopupMenuThemeData(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ),
    dialogTheme: DialogThemeData(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
    ),
  );
}

extension on ThemeChoice {
  String get label => switch (this) {
        ThemeChoice.system => 'System',
        ThemeChoice.light => 'Light',
        ThemeChoice.dark => 'Dark',
      };

  ThemeMode get mode => switch (this) {
        ThemeChoice.system => ThemeMode.system,
        ThemeChoice.light => ThemeMode.light,
        ThemeChoice.dark => ThemeMode.dark,
      };
}

/// The [ThemeMode] to run the app in.
ThemeMode themeModeOf(ThemeChoice? choice) => (choice ?? ThemeChoice.system).mode;

/// App bar button to pick System/Light/Dark and accent colour.
class ThemeMenu extends ConsumerWidget {
  const ThemeMenu({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final current = ref.watch(themeChoiceProvider).value ?? ThemeChoice.system;
    final currentAccent = ref.watch(accentChoiceProvider).value ?? AccentChoice.blue;
    return PopupMenuButton<dynamic>(
      key: const Key('themeMenu'),
      tooltip: 'Theme',
      icon: const Icon(Icons.brightness_6_outlined),
      onSelected: (value) {
        if (value is ThemeChoice) {
          ref.read(themeChoiceProvider.notifier).choose(value);
        } else if (value is AccentChoice) {
          ref.read(accentChoiceProvider.notifier).choose(value);
        }
      },
      itemBuilder: (_) => <PopupMenuEntry<dynamic>>[
        for (final c in ThemeChoice.values)
          CheckedPopupMenuItem<ThemeChoice>(
            key: Key('theme-${c.value}'),
            value: c,
            checked: c == current,
            child: Text(c.label),
          ),
        const PopupMenuDivider(),
        for (final a in AccentChoice.values)
          CheckedPopupMenuItem<AccentChoice>(
            key: Key('accent-${a.value}'),
            value: a,
            checked: a == currentAccent,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 12,
                  height: 12,
                  decoration: BoxDecoration(color: Color(a.argb), shape: BoxShape.circle),
                ),
                const SizedBox(width: 8),
                Text(a.label),
              ],
            ),
          ),
      ],
    );
  }
}
