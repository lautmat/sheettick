import 'package:flutter_test/flutter_test.dart';
import 'package:sheettick/core/tasks/note_attachments.dart';

void main() {
  group('note attachment references', () {
    test('builds image and file Markdown, escaping brackets and backslashes in the name', () {
      expect(noteAttachmentImageMarkdown('att-1', 'pasted-image.png'), '![pasted-image.png](attachment:att-1)');
      expect(noteAttachmentFileMarkdown('att-2', 'report.pdf'), '[report.pdf](attachment:att-2)');
      expect(
        noteAttachmentImageMarkdown('att-3', r'a [weird] \ name.png'),
        r'![a \[weird\] \\ name.png](attachment:att-3)',
      );
    });

    test('finds every reference in order with the same labels back', () {
      const md = 'Before ![shot](attachment:a1) and [report.pdf](attachment:a2)\n![x](attachment:a1) after';
      final found = findNoteAttachmentMatches(md);
      expect(found.map((m) => m.ref), const [
        NoteAttachmentRef(id: 'a1', label: 'shot', image: true),
        NoteAttachmentRef(id: 'a2', label: 'report.pdf', image: false),
        NoteAttachmentRef(id: 'a1', label: 'x', image: true),
      ]);
      for (final m in found) {
        expect(md.substring(m.start, m.end), m.ref.markdown);
      }
    });

    test('a reference with an escaped closing bracket in its name round-trips', () {
      final md = noteAttachmentImageMarkdown('id1', 'a]b.png');
      final found = findNoteAttachmentMatches(md);
      expect(found.single.ref.label, 'a]b.png');
      expect(found.single.ref.markdown, md);
    });

    test('leaves web links, mail links and remote images alone', () {
      const md = 'See [the shop](https://example.com) and ![a cat](https://tracker.example/pixel.png)';
      expect(findNoteAttachmentMatches(md), isEmpty);
    });

    test('placeholder range helpers', () {
      expect(isNotePlaceholder(kNotePlaceholderFirst), isTrue);
      expect(isNotePlaceholder(kNotePlaceholderLast), isTrue);
      expect(isNotePlaceholder('a'.codeUnitAt(0)), isFalse);
    });
  });
}
