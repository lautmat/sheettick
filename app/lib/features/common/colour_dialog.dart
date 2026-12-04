import 'package:flutter/material.dart';

/// Palette shared by lists and tags, stored as `#RRGGBB`.
const kItemColours = ['#E53935', '#FB8C00', '#FDD835', '#43A047', '#00897B', '#1E88E5', '#8E24AA', '#6D4C41'];

/// `#RRGGBB` as a [Color]. Null for no colour, or when hand-edited in the Sheet to an unreadable value.
Color? parseHexColour(String? hex) {
  if (hex == null || !RegExp(r'^#[0-9A-Fa-f]{6}$').hasMatch(hex)) return null;
  return Color(0xFF000000 | int.parse(hex.substring(1), radix: 16));
}

/// Dialog picking one of [kItemColours], `''` for no colour, or null on cancel.
class ColourDialog extends StatelessWidget {
  const ColourDialog({super.key, required this.current});

  final String? current;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Colour'),
      content: Wrap(
        spacing: 12,
        runSpacing: 12,
        children: [
          for (final hex in kItemColours)
            InkWell(
              key: Key('colour-$hex'),
              customBorder: const CircleBorder(),
              onTap: () => Navigator.pop(context, hex),
              child: CircleAvatar(
                backgroundColor: parseHexColour(hex),
                radius: 18,
                child: hex == current ? const Icon(Icons.check, color: Colors.white) : null,
              ),
            ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        TextButton(
          key: const Key('noColour'),
          onPressed: () => Navigator.pop(context, ''),
          child: const Text('No colour'),
        ),
      ],
    );
  }
}
