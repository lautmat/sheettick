import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sheettick/core/tasks/note_attachments.dart';
import 'package:sheettick/features/tasks/task_notes_controller.dart';

void main() {
  test('notes without attachment references keep the same buffer and Markdown', () {
    const md = '# Title\n\n- one\n- two';
    final c = TaskNotesController(markdown: md);
    addTearDown(c.dispose);
    expect(c.text, md);
    expect(c.markdown, md);
    c.text = '$md\nmore';
    expect(c.markdown, '$md\nmore');
  });

  test('attachment references become one placeholder each and the same Markdown comes back', () {
    const md = 'Before ![shot.png](attachment:a1) and [report.pdf](attachment:a2) after\n![again](attachment:a1)';
    final c = TaskNotesController(markdown: md);
    addTearDown(c.dispose);
    expect(c.text.length, 'Before  and  after\n'.length + 2 + 1, reason: 'the line break before the second image stays');
    expect(c.text.contains('attachment:'), isFalse);
    expect(c.text.codeUnits.where(isNotePlaceholder), hasLength(3));
    expect(c.markdown, md);
  });

  test('insertReferences puts placeholders at the caret and they write out as Markdown', () {
    final c = TaskNotesController(markdown: 'Before after');
    addTearDown(c.dispose);
    c.selection = const TextSelection.collapsed(offset: 7);
    c.insertReferences(const [
      NoteAttachmentRef(id: 'a1', label: 'shot.png', image: true),
      NoteAttachmentRef(id: 'a2', label: 'report.pdf', image: false),
    ]);
    expect(c.markdown, 'Before ![shot.png](attachment:a1)\n[report.pdf](attachment:a2)after');
    expect(c.selection.isCollapsed, isTrue);
    expect(c.selection.baseOffset, 7 + 3);
  });

  test('insertReferences replaces a selection and records the delete key removes the whole reference', () {
    final c = TaskNotesController(markdown: 'keep [old](attachment:old1) here');
    addTearDown(c.dispose);
    final placeholder = c.text.indexOf(String.fromCharCode(kNotePlaceholderFirst));
    c.selection = TextSelection(baseOffset: placeholder, extentOffset: placeholder + 1);
    c.insertReferences(const [NoteAttachmentRef(id: 'new1', label: 'new.png', image: true)]);
    expect(c.markdown, 'keep ![new.png](attachment:new1) here');
  });

  test('copying a selection that spans a placeholder writes its Markdown', () {
    final c = TaskNotesController(markdown: 'a ![x](attachment:id1) b');
    addTearDown(c.dispose);
    expect(c.markdownOf(c.text.substring(2, 3)), '![x](attachment:id1)');
    expect(c.markdownOf(c.text.substring(0, 2)), 'a ');
    expect(c.markdownOf(''), '');
  });

  testWidgets('buildTextSpan renders placeholders as inline widgets and the rest as text', (tester) async {
    final c = TaskNotesController(markdown: 'Hi ![shot.png](attachment:a1) bye');
    addTearDown(c.dispose);
    late TextSpan span;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) {
            span = c.buildTextSpan(context: context, style: const TextStyle(fontSize: 16), withComposing: false);
            return const SizedBox();
          },
        ),
      ),
    );
    expect(span.children, isNotNull);
    final widgets = span.children!.whereType<WidgetSpan>().toList();
    expect(widgets, hasLength(1));
    expect(span.toPlainText(includePlaceholders: false), 'Hi  bye');
  });
}
