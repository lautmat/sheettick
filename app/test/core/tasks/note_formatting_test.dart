import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sheettick/core/tasks/note_formatting.dart';

TextSelection _sel(int start, [int? end]) => TextSelection(baseOffset: start, extentOffset: end ?? start);

void main() {
  group('toggleNoteFormat on a selection', () {
    const wrapped = <NoteFormat, String>{
      NoteFormat.bold: '**word**',
      NoteFormat.italic: '*word*',
      NoteFormat.underline: '<u>word</u>',
      NoteFormat.strikethrough: '~~word~~',
      NoteFormat.code: '`word`',
    };
    const openLen = <NoteFormat, int>{
      NoteFormat.bold: 2,
      NoteFormat.italic: 1,
      NoteFormat.underline: 3,
      NoteFormat.strikethrough: 2,
      NoteFormat.code: 1,
    };

    for (final e in wrapped.entries) {
      test('${e.key.name} wraps "word" and unwraps it again', () {
        final on = toggleNoteFormat('a word b', _sel(2, 6), e.key);
        expect(on.text, 'a ${e.value} b');
        expect(on.selection, _sel(2 + openLen[e.key]!, 6 + openLen[e.key]!), reason: 'the selection stays on the word');
        final off = toggleNoteFormat(on.text, on.selection, e.key);
        expect(off.text, 'a word b');
        expect(off.selection, _sel(2, 6));
      });
    }

    test('edge whitespace stays outside the markers', () {
      final r = toggleNoteFormat('x  word  y', _sel(1, 9), NoteFormat.bold);
      expect(r.text, 'x  **word**  y');
      expect(r.selection, _sel(5, 9));
    });

    test('selecting the markers too unwraps in one step', () {
      final r = toggleNoteFormat('a **word** b', _sel(2, 10), NoteFormat.bold);
      expect(r.text, 'a word b');
      expect(r.selection, _sel(2, 6));
      expect(toggleNoteFormat(r.text, r.selection, NoteFormat.bold).text, 'a **word** b');
    });

    test('a selection inside a formatted word toggles the whole word', () {
      final r = toggleNoteFormat('a **word** b', _sel(5, 7), NoteFormat.bold);
      expect(r.text, 'a word b');
      expect(r.selection, _sel(2, 6), reason: 'the unwrapped word stays selected');
    });

    test('bold and italic tell each other apart', () {
      final b = toggleNoteFormat('***word***', _sel(3, 7), NoteFormat.bold);
      expect(b.text, '*word*');
      final i = toggleNoteFormat(b.text, b.selection, NoteFormat.italic);
      expect(i.text, 'word');
      expect(toggleNoteFormat('**word**', _sel(2, 6), NoteFormat.italic).text, '***word***', reason: 'italic on bold adds italic');
      expect(toggleNoteFormat('*word*', _sel(1, 5), NoteFormat.bold).text, '***word***', reason: 'bold on italic adds bold');
      expect(toggleNoteFormat('***word***', _sel(3, 7), NoteFormat.bold).text, '*word*', reason: 'bold off leaves italic');
    });

    test('a selection across lines formats each line and leaves list bullets outside the markers', () {
      const text = '- one\n- two\n\n- three';
      final r = toggleNoteFormat(text, _sel(0, text.length), NoteFormat.bold);
      expect(r.text, '- **one**\n- **two**\n\n- **three**');
      expect(toggleNoteFormat(r.text, r.selection, NoteFormat.bold).text, text);
    });

    test('a mixed selection wraps all lines, then unwraps them all', () {
      const text = '**one**\nplain';
      final r = toggleNoteFormat(text, _sel(0, text.length), NoteFormat.bold);
      expect(r.text, '**one**\n**plain**');
      expect(toggleNoteFormat(r.text, r.selection, NoteFormat.bold).text, 'one\nplain');
    });

    test('numbers and punctuation are wrapped too', () {
      expect(toggleNoteFormat('see 42.', _sel(4, 6), NoteFormat.code).text, 'see `42`.');
    });
  });

  group('toggleNoteFormat with a caret', () {
    test('formats the word under the caret and a second time unwraps it', () {
      final first = toggleNoteFormat('hello world', _sel(8), NoteFormat.bold);
      expect(first.text, 'hello **world**');
      expect(first.selection, _sel(10), reason: 'the caret stays in the word');
      final second = toggleNoteFormat(first.text, first.selection, NoteFormat.bold);
      expect(second.text, 'hello world');
      expect(second.selection, _sel(8));
    });

    test('at a word boundary the word on the left wins', () {
      expect(toggleNoteFormat('hello world', _sel(5), NoteFormat.italic).text, '*hello* world');
      expect(toggleNoteFormat('hello world', _sel(0), NoteFormat.italic).text, '*hello* world');
    });

    test('works on an accented word and keeps apostrophes and underscores inside it', () {
      expect(toggleNoteFormat("l'été arrive", _sel(3), NoteFormat.italic).text, "*l'été* arrive");
      expect(toggleNoteFormat('snake_case here', _sel(3), NoteFormat.code).text, '`snake_case` here');
    });

    test('in whitespace it inserts an empty pair with the caret between the markers, then removes it', () {
      // Caret between the two spaces of "a  b": there is no word on either side.
      final first = toggleNoteFormat('a  b', _sel(2), NoteFormat.bold);
      expect(first.text, 'a **** b');
      expect(first.selection, _sel(4));
      final second = toggleNoteFormat(first.text, first.selection, NoteFormat.bold);
      expect(second.text, 'a  b');
      expect(second.selection, _sel(2));
    });
  });

  group('noteFormatSpans', () {
    const text = 'plain **bold** *ital* <u>under</u> ~~gone~~ `code`';
    Set<NoteFormat> formatsAt(String source, int index) {
      for (final s in noteFormatSpans(source)) {
        if (s.start <= index && index < s.end) return s.formats;
      }
      return const {};
    }

    test('finds each format around its text, markers excluded', () {
      expect(formatsAt(text, text.indexOf('bold')), {NoteFormat.bold});
      expect(formatsAt(text, text.indexOf('ital')), {NoteFormat.italic});
      expect(formatsAt(text, text.indexOf('under')), {NoteFormat.underline});
      expect(formatsAt(text, text.indexOf('gone')), {NoteFormat.strikethrough});
      expect(formatsAt(text, text.indexOf('code')), {NoteFormat.code});
      expect(formatsAt(text, 0), isEmpty);
    });

    test('nested formats combine on the inner text', () {
      const both = '***both*** and <u>**bu**</u>';
      expect(formatsAt(both, both.indexOf('both') + 1), {NoteFormat.bold, NoteFormat.italic});
      expect(formatsAt(both, both.indexOf('bu') + 1), {NoteFormat.bold, NoteFormat.underline});
    });

    test('does not treat arithmetic or unclosed markers as formatting', () {
      expect(noteFormatSpans('2 * 3 * 4 and **unclosed and <u>open'), isEmpty);
      expect(noteFormatSpans('a_b_c and snake_case_x'), isEmpty);
    });
  });
}
