import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sheettick/app.dart';
import 'package:sheettick/core/auth/auth_controller.dart';
import 'package:sheettick/core/db/database.dart';
import 'package:sheettick/core/providers.dart';
import 'package:sheettick/core/sync/local_store.dart';
import 'package:sheettick/core/sync/local_writer.dart';
import 'package:sheettick/core/tasks/note_formatting.dart';
import 'package:sheettick/core/tasks/note_markdown.dart';
import 'package:sheettick/features/tasks/notes_field.dart';

import '../support/fake_auth_service.dart';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late AppDatabase db;
  late DriftLocalStore store;
  LocalWriter writer() => LocalWriter(store, deviceId: 'win-test');

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    store = DriftLocalStore(db);
  });

  tearDown(() => db.close());

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> unmount(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 1));
  }

  Future<void> openTask(WidgetTester tester, {String content = ''}) async {
    await tester.runAsync(() async {
      final inbox = await writer().insert('lists', {'name': 'Inbox', 'is_inbox': true});
      await writer().insert('tasks', {'list_id': inbox, 'title': 'Format me', 'content': content});
    });
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          deviceIdProvider.overrideWith((ref) => 'win-test'),
          authServiceProvider.overrideWithValue(FakeAuthService()),
        ],
        child: const SheetTickApp(),
      ),
    );
    await settle(tester);
    await tester.tap(find.text('Format me'));
    await settle(tester);
  }

  Future<void> openEditor(WidgetTester tester) async {
    if (find.byKey(const Key('taskNotesField')).evaluate().isEmpty) {
      await tester.tap(find.byKey(const Key('taskNotesRendered')));
      await tester.pump();
      await tester.pump();
      await settle(tester);
    }
  }

  Future<void> sendCtrl(WidgetTester tester, LogicalKeyboardKey key, {bool shift = false}) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(key);
    if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await settle(tester);
  }

  TextEditingController notesController(WidgetTester tester) =>
      tester.widget<TextField>(find.byKey(const Key('taskNotesField'))).controller!;

  Future<Task> onlyTask() async => (await db.select(db.tasks).getSingle());

  testWidgets('Ctrl+B bolds the selected text and bumps the saved Markdown', (tester) async {
    await openTask(tester, content: 'buy milk');
    await openEditor(tester);
    final c = notesController(tester);
    c.selection = const TextSelection(baseOffset: 4, extentOffset: 8);
    await tester.pump();
    await sendCtrl(tester, LogicalKeyboardKey.keyB);
    expect(c.text, 'buy **milk**');
    await tester.pump(const Duration(milliseconds: 1600));
    await settle(tester);
    expect((await onlyTask()).content, 'buy **milk**');
    // Pressing again unwraps it.
    await sendCtrl(tester, LogicalKeyboardKey.keyB);
    expect(c.text, 'buy milk');
    await unmount(tester);
  });

  testWidgets('Ctrl+I, Ctrl+U, Ctrl+Shift+X and Ctrl+E apply italic, underline, strikethrough and code', (tester) async {
    await openTask(tester, content: 'alpha beta');
    await openEditor(tester);
    final c = notesController(tester);
    c.selection = const TextSelection(baseOffset: 0, extentOffset: 5);
    await tester.pump();
    await sendCtrl(tester, LogicalKeyboardKey.keyI);
    expect(c.text, '*alpha* beta');
    c.selection = const TextSelection(baseOffset: 8, extentOffset: 12);
    await tester.pump();
    await sendCtrl(tester, LogicalKeyboardKey.keyU);
    expect(c.text, '*alpha* <u>beta</u>');
    await tester.enterText(find.byKey(const Key('taskNotesField')), 'one two three');
    await tester.pump();
    final c2 = notesController(tester);
    c2.selection = const TextSelection(baseOffset: 0, extentOffset: 3);
    await sendCtrl(tester, LogicalKeyboardKey.keyX, shift: true);
    expect(c2.text, '~~one~~ two three');
    // "~~one~~ two three": "three" is at 12..17.
    c2.selection = const TextSelection(baseOffset: 12, extentOffset: 17);
    await sendCtrl(tester, LogicalKeyboardKey.keyE);
    expect(c2.text, '~~one~~ two `three`');
    await unmount(tester);
  });

  testWidgets('with no selection the shortcut formats the word under the caret', (tester) async {
    await openTask(tester, content: 'make sure the notes look right');
    await openEditor(tester);
    final c = notesController(tester);
    c.selection = const TextSelection.collapsed(offset: 16); // inside "notes"
    await tester.pump();
    await sendCtrl(tester, LogicalKeyboardKey.keyB);
    expect(c.text, 'make sure the **notes** look right');
    expect(c.selection.isCollapsed, isTrue);
    await sendCtrl(tester, LogicalKeyboardKey.keyB);
    expect(c.text, 'make sure the notes look right');
    await unmount(tester);
  });

  testWidgets('the editor styles the text as it is typed (bold, italic, underline, strike, code inside the field)',
      (tester) async {
    await openTask(tester, content: 'x **bold** *ital* <u>under</u> ~~gone~~ `code` y');
    await openEditor(tester);
    final editable = tester.renderObject<RenderEditable>(
      find.descendant(of: find.byKey(const Key('taskNotesField')), matching: find.byWidgetPredicate((w) => w.runtimeType.toString() == '_Editable')),
    );
    TextStyle? styleOf(String word) {
      TextStyle? found;
      void walk(InlineSpan span, TextStyle? inherited) {
        if (span is TextSpan) {
          final st = inherited == null ? span.style : (span.style == null ? inherited : inherited.merge(span.style));
          if (span.text != null && span.text!.contains(word)) found = st;
          for (final child in span.children ?? const <InlineSpan>[]) {
            walk(child, st);
          }
        }
      }
      walk(editable.text!, null);
      return found;
    }

    expect(styleOf('bold')?.fontWeight, FontWeight.bold);
    expect(styleOf('ital')?.fontStyle, FontStyle.italic);
    expect(styleOf('under')?.decoration, TextDecoration.underline);
    expect(styleOf('gone')?.decoration, TextDecoration.lineThrough);
    expect(styleOf('code')?.fontFamily, 'monospace');
    await unmount(tester);
  });

  testWidgets('the rendered notes show underline, and it combines with bold and italic', (tester) async {
    await openTask(tester, content: 'a <u>under</u> b <u>**both**</u> c');
    // Notes with text start rendered.
    final rich = tester.widgetList<RichText>(find.byType(RichText));
    final seen = <String, TextStyle?>{};
    void walk(InlineSpan span, TextStyle? inherited) {
      if (span is TextSpan) {
        final st = inherited == null ? span.style : (span.style == null ? inherited : inherited.merge(span.style));
        if (span.text != null && span.text!.trim().isNotEmpty) seen[span.text!.trim()] = st;
        for (final child in span.children ?? const <InlineSpan>[]) {
          walk(child, st);
        }
      }
    }
    for (final r in rich) {
      walk(r.text, null);
    }
    expect(seen['under']?.decoration, TextDecoration.underline);
    expect(seen['both']?.decoration, TextDecoration.underline);
    expect(seen['both']?.fontWeight, FontWeight.bold);
    expect(find.textContaining('<u>'), findsNothing, reason: 'the tags are not shown literally');
    await unmount(tester);
  });

  testWidgets('the Shortcuts widget maps the documented keys to the formatting intents', (tester) async {
    await openTask(tester, content: '');
    await openEditor(tester);
    final shortcuts = tester.widget<Shortcuts>(
      find.ancestor(of: find.byKey(const Key('taskNotesField')), matching: find.byType(Shortcuts)).first,
    );
    expect(shortcuts.shortcuts[const SingleActivator(LogicalKeyboardKey.keyB, control: true)], isNotNull);
    expect(shortcuts.shortcuts[const SingleActivator(LogicalKeyboardKey.keyI, control: true)], isNotNull);
    expect(shortcuts.shortcuts[const SingleActivator(LogicalKeyboardKey.keyU, control: true)], isNotNull);
    expect(shortcuts.shortcuts[const SingleActivator(LogicalKeyboardKey.keyX, control: true, shift: true)], isNotNull);
    expect(shortcuts.shortcuts[const SingleActivator(LogicalKeyboardKey.keyE, control: true)], isNotNull);
    await unmount(tester);
  });

  testWidgets('noteFormatShortcuts exposes one entry per format', (tester) async {
    expect(kNoteFormatShortcuts, hasLength(NoteFormat.values.length));
  });

  test('the notes markdown extension parses <u> into an underlined span', () {
    expect(noteMarkdownExtensionSet.inlineSyntaxes.any((s) => s is UnderlineSyntax), isTrue);
    expect(noteMarkdownBuilders.keys, contains('u'));
    // Sanity-check the syntax pattern directly.
    final m = UnderlineSyntax().pattern.firstMatch('<u>hi</u>');
    expect(m?[1], 'hi');
    expect(UnderlineSyntax().pattern.firstMatch('<u>unclosed'), isNull);
  });

  testWidgets('the formatting shortcuts do not fire when the notes field is not focused', (tester) async {
    await openTask(tester, content: 'keep me');
    await openEditor(tester);
    final c = notesController(tester);
    final before = c.text;
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump();
    await sendCtrl(tester, LogicalKeyboardKey.keyB);
    expect(c.text, before, reason: 'no selection change happened and the action is disabled without focus');
    await unmount(tester);
  });

  testWidgets('a formatting shortcut does not fire in the task title field', (tester) async {
    await openTask(tester, content: '');
    await openEditor(tester);
    final notes = notesController(tester);
    final before = notes.text;
    final title = tester.widget<TextField>(find.byKey(const Key('taskTitleField')));
    title.controller!.selection = const TextSelection(baseOffset: 0, extentOffset: 4);
    await tester.tap(find.byKey(const Key('taskTitleField')));
    await tester.pump();
    await sendCtrl(tester, LogicalKeyboardKey.keyB);
    expect(notes.text, before);
    await unmount(tester);
  });
}
