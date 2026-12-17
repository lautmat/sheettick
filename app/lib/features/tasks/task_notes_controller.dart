import 'package:flutter/material.dart';

import '../../core/tasks/note_attachments.dart';
import 'note_attachment_inline.dart';

/// The notes editor's text controller. Its buffer ([text]) holds each attachment reference (`![name](attachment:<id>)`
/// or `[name](attachment:<id>)`) as one placeholder code point so the field can draw the attachment inline (see
/// [buildTextSpan]) and the caret moves over it as a single character. [markdown] is the raw Markdown that is saved;
/// for notes without attachment references the buffer and [markdown] are the same string.
class TaskNotesController extends TextEditingController {
  TaskNotesController({String markdown = ''}) : super.fromValue(const TextEditingValue()) {
    _load(markdown);
  }

  /// Placeholder code point -> the reference it stands for.
  final Map<int, NoteAttachmentRef> _refsByPlaceholder = {};

  /// Reference -> its placeholder code point (the same attachment referenced twice shares one).
  final Map<NoteAttachmentRef, int> _placeholderByRef = {};

  int _nextPlaceholder = kNotePlaceholderFirst;

  void _load(String markdown) {
    _refsByPlaceholder.clear();
    _placeholderByRef.clear();
    _nextPlaceholder = kNotePlaceholderFirst;
    final buffer = StringBuffer();
    var last = 0;
    for (final match in findNoteAttachmentMatches(markdown)) {
      buffer.write(markdown.substring(last, match.start));
      buffer.writeCharCode(_placeholderFor(match.ref));
      last = match.end;
    }
    buffer.write(markdown.substring(last));
    value = TextEditingValue(text: buffer.toString(), selection: const TextSelection.collapsed(offset: 0));
  }

  int _placeholderFor(NoteAttachmentRef ref) {
    final existing = _placeholderByRef[ref];
    if (existing != null) return existing;
    while (_nextPlaceholder <= kNotePlaceholderLast && _refsByPlaceholder.containsKey(_nextPlaceholder)) {
      _nextPlaceholder++;
    }
    if (_nextPlaceholder > kNotePlaceholderLast) {
      throw StateError('Too many attachment references in one note.');
    }
    final code = _nextPlaceholder++;
    _placeholderByRef[ref] = code;
    _refsByPlaceholder[code] = ref;
    return code;
  }

  /// The raw Markdown saved to the Sheet: the buffer with every placeholder turned back into its reference.
  String get markdown => markdownOf(text);

  /// Converts a slice of the buffer (e.g. the selection) to Markdown.
  String markdownOf(String buffer) {
    if (_refsByPlaceholder.isEmpty) return buffer;
    final out = StringBuffer();
    for (final unit in buffer.codeUnits) {
      final ref = _refsByPlaceholder[unit];
      if (ref != null) {
        out.write(ref.markdown);
      } else {
        out.writeCharCode(unit);
      }
    }
    return out.toString();
  }

  /// True when [buffer] contains at least one attachment placeholder.
  bool hasPlaceholder(String buffer) => buffer.codeUnits.any(_refsByPlaceholder.containsKey);

  /// Inserts [refs] at the caret (replacing any selection), one per line.
  void insertReferences(List<NoteAttachmentRef> refs) {
    if (refs.isEmpty) return;
    final fresh = <int>[];
    try {
      for (final r in refs) {
        fresh.add(_placeholderFor(r));
      }
    } on StateError {
      return;
    }
    final snippet = fresh.map(String.fromCharCode).join('\n');
    final current = value;
    final text = current.text;
    final selection = current.selection.isValid ? current.selection : TextSelection.collapsed(offset: text.length);
    final start = selection.start.clamp(0, text.length);
    final end = selection.end.clamp(start, text.length);
    value = TextEditingValue(
      text: text.replaceRange(start, end, snippet),
      selection: TextSelection.collapsed(offset: start + snippet.length),
    );
  }

  @override
  TextSpan buildTextSpan({required BuildContext context, TextStyle? style, required bool withComposing}) {
    final buffer = value.text;
    final composing = withComposing && value.isComposingRangeValid && !value.composing.isCollapsed ? value.composing : null;
    final composingStyle = style?.merge(const TextStyle(decoration: TextDecoration.underline)) ??
        const TextStyle(decoration: TextDecoration.underline);
    final children = <InlineSpan>[];
    final plain = StringBuffer();
    var plainStyle = style;

    void flush() {
      if (plain.isEmpty) return;
      children.add(TextSpan(text: plain.toString(), style: plainStyle));
      plain.clear();
    }

    for (var i = 0; i < buffer.length; i++) {
      final unit = buffer.codeUnitAt(i);
      final ref = _refsByPlaceholder[unit];
      if (ref != null) {
        flush();
        children.add(
          WidgetSpan(
            // Top-aligned: RenderEditable places a middle/baseline-aligned placeholder relative to the caret's line
            // box, which makes a tall image sit above the field (overlapping the label).
            alignment: PlaceholderAlignment.top,
            child: NoteAttachmentInline(key: NoteAttachmentInline.keyFor(ref.id), ref: ref),
          ),
        );
        continue;
      }
      final inComposing = composing != null && composing.start <= i && i < composing.end;
      final nextStyle = inComposing ? composingStyle : style;
      if (!identical(nextStyle, plainStyle)) {
        flush();
        plainStyle = nextStyle;
      }
      plain.writeCharCode(unit);
    }
    flush();
    if (children.length == 1 && children.first is TextSpan && (children.first as TextSpan).style == style) {
      return TextSpan(style: style, text: (children.first as TextSpan).text);
    }
    return TextSpan(style: style, children: children);
  }
}
