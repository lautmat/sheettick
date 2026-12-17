/// An attachment reference inside task notes: `![name](attachment:<id>)` (shown inline) or
/// `[name](attachment:<id>)` (a file link).
class NoteAttachmentRef {
  const NoteAttachmentRef({required this.id, required this.label, required this.image});

  final String id;
  final String label;
  final bool image;

  String get markdown => image
      ? '![${escapeNoteLabel(label)}](attachment:$id)'
      : '[${escapeNoteLabel(label)}](attachment:$id)';

  @override
  bool operator ==(Object other) => other is NoteAttachmentRef && other.id == id && other.label == label && other.image == image;

  @override
  int get hashCode => Object.hash(id, label, image);
}

/// Matches an attachment reference in notes Markdown, capturing the leading `!` (present for images), the label
/// (which may contain backslash-escaped brackets) and the attachment id.
final noteAttachmentRefPattern = RegExp(r'(!?)\[((?:\\.|[^\]\\])*)\]\(attachment:([^)\s]+)\)');

/// A reference found in [markdown] at [start]..[end] (UTF-16 code units).
class NoteAttachmentMatch {
  const NoteAttachmentMatch({required this.start, required this.end, required this.ref});

  final int start;
  final int end;
  final NoteAttachmentRef ref;
}

/// Escapes characters in an attachment name so it can sit inside a Markdown link label.
String escapeNoteLabel(String text) =>
    text.replaceAll(r'\', r'\\').replaceAll('[', r'\[').replaceAll(']', r'\]').replaceAll('\n', ' ');

String unescapeNoteLabel(String text) => text.replaceAllMapped(RegExp(r'\\(.)'), (m) => m[1]!);

/// Markdown for an image attachment shown inline in the notes.
String noteAttachmentImageMarkdown(String attachmentId, String name) =>
    NoteAttachmentRef(id: attachmentId, label: name, image: true).markdown;

/// Markdown for a file attachment linked from the notes.
String noteAttachmentFileMarkdown(String attachmentId, String name) =>
    NoteAttachmentRef(id: attachmentId, label: name, image: false).markdown;

/// All attachment references in [markdown], in order.
List<NoteAttachmentMatch> findNoteAttachmentMatches(String markdown) {
  final matches = <NoteAttachmentMatch>[];
  for (final m in noteAttachmentRefPattern.allMatches(markdown)) {
    matches.add(
      NoteAttachmentMatch(
        start: m.start,
        end: m.end,
        ref: NoteAttachmentRef(id: m[3]!, label: unescapeNoteLabel(m[2]!), image: m[1] == '!'),
      ),
    );
  }
  return matches;
}

/// The Unicode Private Use Area range used by the notes editor to hold one code point per attachment reference in its
/// text buffer, so the caret moves over a reference as one character and the span laid out by the field matches the
/// buffer's length one-to-one.
const int kNotePlaceholderFirst = 0xE000;
const int kNotePlaceholderLast = 0xF8FF;

/// True when [codeUnit] is inside the placeholder range.
bool isNotePlaceholder(int codeUnit) => codeUnit >= kNotePlaceholderFirst && codeUnit <= kNotePlaceholderLast;
