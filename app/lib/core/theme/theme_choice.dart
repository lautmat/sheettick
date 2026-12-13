/// Which theme the user picked on this device. Not synced: a phone may be dark and a desktop light.
enum ThemeChoice {
  /// Follow the system's light or dark setting. The default.
  system('system'),
  light('light'),
  dark('dark');

  const ThemeChoice(this.value);

  /// What is stored in `device_state`.
  final String value;

  /// The choice stored as [text]; anything else, or nothing, is [system].
  static ThemeChoice parse(String? text) {
    for (final c in values) {
      if (c.value == text) return c;
    }
    return system;
  }
}

/// Accent colour picked on this device (also kept in `device_state`, never synced).
enum AccentChoice {
  blue('blue', 'Blue', 0xFF2563EB),
  indigo('indigo', 'Indigo', 0xFF4F46E5),
  teal('teal', 'Teal', 0xFF0D9488),
  emerald('emerald', 'Emerald', 0xFF059669),
  amber('amber', 'Amber', 0xFFD97706),
  rose('rose', 'Rose', 0xFFE11D48),
  violet('violet', 'Violet', 0xFF7C3AED);

  const AccentChoice(this.value, this.label, this.argb);

  final String value;
  final String label;
  final int argb;

  static AccentChoice parse(String? text) {
    for (final c in values) {
      if (c.value == text) return c;
    }
    return blue;
  }
}
