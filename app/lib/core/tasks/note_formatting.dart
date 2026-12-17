import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/services.dart' show TextSelection;

/// Inline character formatting for task notes. Each format is stored as Markdown (or an inline `<u>` tag for
/// underline, which Markdown has no syntax for) so the Sheet stays readable and the rendered notes show it.
enum NoteFormat { bold, italic, underline, strikethrough, code }

/// The opening and closing markers [format] writes around text.
class NoteFormatMarkers {
  const NoteFormatMarkers(this.open, this.close);

  final String open;
  final String close;
}

const _markers = <NoteFormat, NoteFormatMarkers>{
  NoteFormat.bold: NoteFormatMarkers('**', '**'),
  NoteFormat.italic: NoteFormatMarkers('*', '*'),
  NoteFormat.underline: NoteFormatMarkers('<u>', '</u>'),
  NoteFormat.strikethrough: NoteFormatMarkers('~~', '~~'),
  NoteFormat.code: NoteFormatMarkers('`', '`'),
};

NoteFormatMarkers noteFormatMarkers(NoteFormat format) => _markers[format]!;

/// Where the markers around the text at [coreStart]..[coreEnd] in [text] are, for [format]: the inner text range and
/// how many marker characters sit before and after it. Null when the range is not formatted. The `*` family is told
/// apart by the length of its asterisk runs: an odd run is italic, a run of two or more is bold, so `***both***` is
/// both. A range inside an enclosing formatted run resolves to that whole run, so a partial selection toggles the word.
({int start, int end, int open, int close})? _markersAround(String text, int coreStart, int coreEnd, NoteFormat format) {
  final core = text.substring(coreStart, coreEnd);
  switch (format) {
    case NoteFormat.bold:
      final l = _runAfter(core, 0, '*');
      final t = _runBefore(core, core.length, '*');
      if (l >= 2 && t >= 2 && core.length >= l + t + 1) {
        return (start: coreStart + 2, end: coreEnd - 2, open: 2, close: 2);
      }
    case NoteFormat.italic:
      final l = _runAfter(core, 0, '*');
      final t = _runBefore(core, core.length, '*');
      if (l.isOdd && t.isOdd && core.length >= l + t + 1) {
        return (start: coreStart + 1, end: coreEnd - 1, open: 1, close: 1);
      }
    case NoteFormat.strikethrough:
      final l = _runAfter(core, 0, '~');
      final t = _runBefore(core, core.length, '~');
      if (l >= 2 && t >= 2 && core.length >= l + t + 1) {
        return (start: coreStart + 2, end: coreEnd - 2, open: 2, close: 2);
      }
    case NoteFormat.code:
      final l = _runAfter(core, 0, '`');
      final t = _runBefore(core, core.length, '`');
      if (l >= 1 && t >= 1 && core.length >= l + t + 1) {
        return (start: coreStart + 1, end: coreEnd - 1, open: 1, close: 1);
      }
    case NoteFormat.underline:
      if (core.length >= 3 + 4 + 1 && core.startsWith('<u>') && core.endsWith('</u>')) {
        return (start: coreStart + 3, end: coreEnd - 4, open: 3, close: 4);
      }
  }
  final pattern = switch (format) {
    NoteFormat.bold => RegExp(r'\*\*(?=\S)[^\n]*?(?<=\S)\*\*'),
    NoteFormat.italic => RegExp(r'(?<![\w*\\])\*(?![\s*])[^*\n]+?(?<![\s*])\*(?![\w*])'),
    NoteFormat.underline => RegExp(r'<u>[^\n]+?</u>'),
    NoteFormat.strikethrough => RegExp(r'~~(?=\S)[^\n]+?(?<=\S)~~'),
    NoteFormat.code => RegExp(r'`[^`\n]+`'),
  };
  final open = noteFormatMarkers(format).open.length;
  final close = noteFormatMarkers(format).close.length;
  for (final m in pattern.allMatches(text)) {
    // A selection that sits inside the run, or includes some of its markers, toggles the whole run.
    if (m.start <= coreStart && coreEnd <= m.end) {
      return (start: m.start + open, end: m.end - close, open: open, close: close);
    }
  }
  return null;
}

/// Applies [format] to the selected text in [text], or to the word under a collapsed caret (an empty pair of markers
/// is inserted where there is no word). Running it again on text that is already formatted removes the markers, so
/// each shortcut toggles its format.
///
/// Whitespace at the edges of a selection stays outside the markers, a selection across several lines is formatted
/// line by line (list bullets stay outside the markers), and a selection inside a formatted word toggles the word.
({String text, TextSelection selection}) toggleNoteFormat(String text, TextSelection selection, NoteFormat format) {
  final markers = noteFormatMarkers(format);
  final rawStart = selection.isValid ? selection.start : text.length;
  final rawEnd = selection.isValid ? selection.end : text.length;
  final start = rawStart.clamp(0, text.length);
  final end = rawEnd.clamp(start, text.length);
  if (start == end) {
    if (_pairAroundCaret(text, start, format, markers)) return _toggleAtCaret(text, start, format, markers);
    final word = _wordAt(text, start);
    if (word == null) return _toggleAtCaret(text, start, format, markers);
    final edit = _toggleRange(text, word.$1, word.$2, format);
    // Keep the caret collapsed, moving with the markers that were added or removed around it.
    final delta = edit.text.length - text.length;
    final mapped = (start + (delta < 0 ? -markers.open.length : markers.open.length)).clamp(0, edit.text.length);
    return (text: edit.text, selection: TextSelection.collapsed(offset: mapped));
  }
  final selected = text.substring(start, end);
  if (!selected.contains('\n')) return _toggleRange(text, start, end, format);
  return _toggleLines(text, start, end, format);
}

({String text, TextSelection selection}) _toggleAtCaret(String text, int pos, NoteFormat format, NoteFormatMarkers markers) {
  if (_pairAroundCaret(text, pos, format, markers)) {
    final next = text.substring(0, pos - markers.open.length) + text.substring(pos + markers.close.length);
    return (text: next, selection: TextSelection.collapsed(offset: pos - markers.open.length));
  }
  final next = text.substring(0, pos) + markers.open + markers.close + text.substring(pos);
  return (text: next, selection: TextSelection.collapsed(offset: pos + markers.open.length));
}

bool _pairAroundCaret(String text, int pos, NoteFormat format, NoteFormatMarkers markers) {
  if (format == NoteFormat.underline) {
    return pos >= markers.open.length &&
        text.substring(pos - markers.open.length, pos) == markers.open &&
        text.substring(pos).startsWith(markers.close);
  }
  final ch = markers.open[0];
  final before = _runBefore(text, pos, ch);
  final after = _runAfter(text, pos, ch);
  if (format == NoteFormat.italic) {
    // An odd run of asterisks either side: `*|*` (the `**` of `****` is the bold pair, not italic).
    return before.isOdd && after.isOdd && before + after >= 2 && text[pos - 1] == ch;
  }
  return before >= markers.open.length && after >= markers.close.length;
}

/// The word under the caret at [pos] (letters and digits, with inner apostrophes and underscores), or null when
/// there is none.
(int, int)? _wordAt(String text, int pos) {
  final isLetter = RegExp(r'[\p{L}\p{N}]', unicode: true);
  bool letterAt(int i) => i >= 0 && i < text.length && isLetter.hasMatch(text[i]);
  int start;
  int end;
  if (letterAt(pos - 1)) {
    start = pos - 1;
    end = pos;
  } else if (letterAt(pos)) {
    start = pos;
    end = pos + 1;
  } else {
    return null;
  }
  bool joiner(int i) => i >= 0 && i < text.length && (text[i] == "'" || text[i] == '’' || text[i] == '_');
  void growEnd() {
    while (end < text.length && letterAt(end)) {
      end++;
    }
    while (end + 1 < text.length && joiner(end) && letterAt(end + 1)) {
      end += 2;
      while (end < text.length && letterAt(end)) {
        end++;
      }
    }
  }

  void growStart() {
    while (start > 0 && letterAt(start - 1)) {
      start--;
    }
    while (start - 2 >= 0 && joiner(start - 1) && letterAt(start - 2)) {
      start -= 2;
      while (start > 0 && letterAt(start - 1)) {
        start--;
      }
    }
  }

  growEnd();
  growStart();
  return (start, end);
}

/// Wraps or unwraps [start]..[end] (single line). With [wrap] null it toggles, based on whether the text is already
/// formatted; with [wrap] true/false it always wraps or always unwraps.
({String text, TextSelection selection}) _toggleRange(
  String text,
  int start,
  int end,
  NoteFormat format, {
  bool? wrap,
}) {
  final markers = noteFormatMarkers(format);
  final selected = text.substring(start, end);
  var lead = 0;
  while (lead < selected.length && _isSpace(selected.codeUnitAt(lead))) {
    lead++;
  }
  var trail = 0;
  while (trail < selected.length - lead && _isSpace(selected.codeUnitAt(selected.length - 1 - trail))) {
    trail++;
  }
  final coreStart = start + lead;
  final coreEnd = end - trail;
  if (coreStart >= coreEnd) {
    if (wrap == false) return (text: text, selection: TextSelection(baseOffset: start, extentOffset: end));
    final next = text.substring(0, start) + markers.open + selected + markers.close + text.substring(end);
    return (
      text: next,
      selection: TextSelection(baseOffset: start + markers.open.length, extentOffset: end + markers.open.length),
    );
  }
  final core = text.substring(coreStart, coreEnd);
  final around = _markersAround(text, coreStart, coreEnd, format);
  final unwrap = wrap == null ? around != null : !wrap;
  if (!unwrap) {
    final next = text.substring(0, coreStart) + markers.open + core + markers.close + text.substring(coreEnd);
    return (
      text: next,
      selection: TextSelection(baseOffset: coreStart + markers.open.length, extentOffset: coreEnd + markers.open.length),
    );
  }
  if (around == null) return (text: text, selection: TextSelection(baseOffset: start, extentOffset: end));
  final next = text.substring(0, around.start - around.open) +
      text.substring(around.start, around.end) +
      text.substring(around.end + around.close);
  final shift = around.start - around.open;
  return (
    text: next,
    selection: TextSelection(baseOffset: shift, extentOffset: shift + (around.end - around.start)),
  );
}

({String text, TextSelection selection}) _toggleLines(String text, int start, int end, NoteFormat format) {
  final lines = text.substring(start, end).split('\n');
  final contentful = [for (final line in lines) if (_contentOf(line).trim().isNotEmpty) line];
  if (contentful.isEmpty) return _toggleRange(text, start, end, format);
  final allWrapped = contentful.every((line) {
    final content = _contentOf(line);
    final index = line.length - content.length;
    return _markersAround(line, index, index + content.trimRight().length, format) != null;
  });
  final buffer = StringBuffer();
  for (var i = 0; i < lines.length; i++) {
    if (i > 0) buffer.write('\n');
    final line = lines[i];
    final content = _contentOf(line);
    if (content.trim().isEmpty) {
      buffer.write(line);
      continue;
    }
    final contentStart = line.length - content.length;
    final already = _markersAround(line, contentStart, contentStart + content.trimRight().length, format) != null;
    // Unwrapping takes every line off; wrapping leaves the lines already formatted as they are.
    if (allWrapped) {
      buffer.write(_toggleRange(line, contentStart, line.length, format, wrap: false).text);
    } else if (already) {
      buffer.write(line);
    } else {
      buffer.write(_toggleRange(line, contentStart, line.length, format, wrap: true).text);
    }
  }
  final selected = buffer.toString();
  return (
    text: text.substring(0, start) + selected + text.substring(end),
    selection: TextSelection(baseOffset: start, extentOffset: start + selected.length),
  );
}

/// A line without its leading list bullet (`- `, `* `, `+ `, `1. `) or indentation.
String _contentOf(String line) {
  final match = RegExp(r'^(\s*(?:[-+*]|\d+[.)])\s+)').firstMatch(line);
  return match == null ? line.trimLeft() : line.substring(match.end);
}

int _runBefore(String text, int index, String ch) {
  var count = 0;
  for (var i = index - 1; i >= 0 && text[i] == ch; i--) {
    count++;
  }
  return count;
}

int _runAfter(String text, int index, String ch) {
  var count = 0;
  for (var i = index; i < text.length && text[i] == ch; i++) {
    count++;
  }
  return count;
}

bool _isSpace(int unit) => unit == 0x20 || unit == 0x09 || unit == 0x0A || unit == 0x0D;

/// A run of text inside [start]..[end] carrying one or more [NoteFormat]s, for styling the notes while editing.
class NoteFormatSpan {
  const NoteFormatSpan(this.start, this.end, this.formats);

  final int start;
  final int end;
  final Set<NoteFormat> formats;
}

final _codePattern = RegExp(r'`[^`\n]+`');
final _underlinePattern = RegExp(r'<u>[^\n]+?</u>');
final _strikePattern = RegExp(r'~~(?=\S)[^\n]+?(?<=\S)~~');
/// One to three asterisks either side of non-space text: one is italic, two bold, three both. An asterisk touching a
/// word character (`2 * 3 * 4`, `a_b_c`) is not a marker.
final _asteriskRunPattern = RegExp(r'(?<![\w*\\])(\*{1,3})(?=[^\s*])([^\n]+?)(?<=[^\s*])\1(?![\w*])');

/// The formatting inside [text] (the editor's buffer), merged into non-overlapping spans. Markers are not part of a
/// span: only the text they wrap is styled. Backtick code and `<u>` take precedence over emphasis.
List<NoteFormatSpan> noteFormatSpans(String text) {
  final ranges = <({int start, int end, NoteFormat format})>[];
  var covered = <(int, int)>[];

  void add(RegExp pattern, NoteFormat format, {required int openLength, required int closeLength, bool skipCovered = true}) {
    for (final m in pattern.allMatches(text)) {
      final start = m.start + openLength;
      final end = m.end - closeLength;
      if (end <= start) continue;
      if (skipCovered && covered.any((c) => start < c.$2 && c.$1 < end)) continue;
      ranges.add((start: start, end: end, format: format));
    }
  }

  add(_codePattern, NoteFormat.code, openLength: 1, closeLength: 1);
  covered = [for (final r in ranges) (r.start, r.end)];
  add(_underlinePattern, NoteFormat.underline, openLength: 3, closeLength: 4);
  covered = [for (final r in ranges) (r.start, r.end)];
  for (final m in _asteriskRunPattern.allMatches(text)) {
    final run = m.group(1)!.length;
    final start = m.start + run;
    final end = m.end - run;
    if (end <= start) continue;
    if (run >= 2) ranges.add((start: start, end: end, format: NoteFormat.bold));
    if (run.isOdd) ranges.add((start: start, end: end, format: NoteFormat.italic));
  }
  add(_strikePattern, NoteFormat.strikethrough, openLength: 2, closeLength: 2, skipCovered: false);
  if (ranges.isEmpty) return const [];

  final boundaries = <int>{for (final r in ranges) ...[r.start, r.end]}.toList()..sort();
  final spans = <NoteFormatSpan>[];
  for (var i = 0; i + 1 < boundaries.length; i++) {
    final start = boundaries[i];
    final end = boundaries[i + 1];
    if (start >= end) continue;
    final active = <NoteFormat>{
      for (final r in ranges)
        if (r.start <= start && r.end >= end) r.format,
    };
    if (active.isEmpty) continue;
    if (spans.isNotEmpty && spans.last.end == start && setEquals(spans.last.formats, active)) {
      spans[spans.length - 1] = NoteFormatSpan(spans.last.start, end, spans.last.formats);
    } else {
      spans.add(NoteFormatSpan(start, end, active));
    }
  }
  return spans;
}
