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
          surfaceContainerLow: const Color(0xFF1C1F26),
          surfaceContainer: const Color(0xFF232730),
          surfaceContainerHigh: const Color(0xFF2B303B),
          outlineVariant: const Color(0xFF2D323E),
        )
      : seeded.copyWith(
          surface: const Color(0xFFFFFFFF),
          surfaceContainerLowest: const Color(0xFFFFFFFF),
          surfaceContainerLow: const Color(0xFFF7F8FA),
          surfaceContainer: const Color(0xFFF2F4F7),
          surfaceContainerHigh: const Color(0xFFEAECEF),
          outlineVariant: const Color(0xFFE5E7EB),
        );

  final baseText = (isDark ? ThemeData.dark() : ThemeData.light()).textTheme;
  final textTheme = baseText.copyWith(
    titleLarge: baseText.titleLarge?.copyWith(fontSize: 20, fontWeight: FontWeight.w600, letterSpacing: -0.3),
    titleMedium: baseText.titleMedium?.copyWith(fontSize: 16, fontWeight: FontWeight.w600, letterSpacing: -0.15),
    titleSmall: baseText.titleSmall?.copyWith(fontSize: 13, fontWeight: FontWeight.w600),
    bodyLarge: baseText.bodyLarge?.copyWith(fontSize: 14.5),
    bodyMedium: baseText.bodyMedium?.copyWith(fontSize: 14),
    bodySmall: baseText.bodySmall?.copyWith(fontSize: 12.5),
    labelMedium: baseText.labelMedium?.copyWith(fontSize: 12, fontWeight: FontWeight.w500),
  );

  return ThemeData(
    colorScheme: scheme,
    useMaterial3: true,
    scaffoldBackgroundColor: scheme.surface,
    textTheme: textTheme,
    appBarTheme: AppBarTheme(
      backgroundColor: scheme.surface,
      foregroundColor: scheme.onSurface,
      scrolledUnderElevation: 0,
      surfaceTintColor: Colors.transparent,
    ),
    dividerTheme: DividerThemeData(color: scheme.outlineVariant, thickness: 1, space: 1),
    checkboxTheme: CheckboxThemeData(
      shape: const CircleBorder(),
      side: BorderSide(width: 1.75, color: scheme.outline),
      visualDensity: VisualDensity.compact,
    ),
    chipTheme: ChipThemeData(
      backgroundColor: scheme.surfaceContainerLow,
      selectedColor: scheme.primaryContainer.withValues(alpha: 0.55),
      side: BorderSide(color: scheme.outlineVariant),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      labelStyle: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500, color: scheme.onSurface),
    ),
    cardTheme: CardThemeData(
      color: scheme.surfaceContainerLow,
      elevation: 0,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: scheme.outlineVariant),
      ),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: scheme.surface,
      indicatorColor: scheme.primary.withValues(alpha: 0.14),
      surfaceTintColor: Colors.transparent,
    ),
    floatingActionButtonTheme: const FloatingActionButtonThemeData(
      shape: CircleBorder(),
      elevation: 2,
    ),
    popupMenuTheme: PopupMenuThemeData(
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ),
    dialogTheme: DialogThemeData(
      surfaceTintColor: Colors.transparent,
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
