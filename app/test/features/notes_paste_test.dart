import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:sheettick/app.dart';
import 'package:sheettick/core/attachments/attachment_cache.dart';
import 'package:sheettick/core/attachments/clipboard_bridge.dart';
import 'package:sheettick/core/auth/auth_controller.dart';
import 'package:sheettick/core/db/database.dart';
import 'package:sheettick/core/providers.dart';
import 'package:sheettick/core/sync/local_store.dart';
import 'package:sheettick/core/sync/local_writer.dart';
import 'package:sheettick/core/tasks/note_attachments.dart';
import 'package:sheettick/features/tasks/attachments_section.dart';

import '../support/fake_auth_service.dart';

// Valid 1x1 transparent PNG.
final _samplePng = Uint8List.fromList(
  img.encodePng(img.Image(width: 1, height: 1, numChannels: 4)),
);

class _FakeClipboard implements ClipboardReader {
  _FakeClipboard(this.content);
  ClipboardContent content;
  @override
  Future<ClipboardContent> read() async => content;
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late AppDatabase db;
  late DriftLocalStore store;
  late Directory cacheDir;
  late AttachmentCache cache;
  LocalWriter writer() => LocalWriter(store, deviceId: 'win-test');

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    store = DriftLocalStore(db);
    cacheDir = Directory.systemTemp.createTempSync('sheettick_paste_');
    cache = AttachmentCache(cacheDir);
  });

  tearDown(() async {
    await db.close();
    if (cacheDir.existsSync()) cacheDir.deleteSync(recursive: true);
  });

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

  Future<void> openTask(WidgetTester tester, ClipboardReader clipboard) async {
    await tester.runAsync(() async {
      final inbox = await writer().insert('lists', {'name': 'Inbox', 'is_inbox': true});
      await writer().insert('tasks', {'list_id': inbox, 'title': 'Paste target'});
    });
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          deviceIdProvider.overrideWith((ref) => 'win-test'),
          authServiceProvider.overrideWithValue(FakeAuthService()),
          attachmentCacheProvider.overrideWith((_) async => cache),
          clipboardReaderProvider.overrideWithValue(clipboard),
        ],
        child: const SheetTickApp(),
      ),
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 1));
    });
    await settle(tester);
    await tester.tap(find.text('Paste target'));
    await settle(tester);
    expect(find.byKey(const Key('taskNotesField')), findsOneWidget, reason: 'empty notes edit straight away');
  }

  Future<List<Task>> tasks() async => await db.select(db.tasks).get();
  Future<List<Attachment>> attachments() async => await db.select(db.attachments).get();

  Future<void> leaveNotes(WidgetTester tester) async {
    // Focusing another field is a tap outside the notes: they show rendered again.
    final title = find.byKey(const Key('taskTitleField'));
    await tester.ensureVisible(title);
    await tester.pump();
    await tester.tap(title);
    await tester.pump();
    await settle(tester);
  }

  Future<void> pasteWithCtrlV(WidgetTester tester) async {
    await tester.ensureVisible(find.byKey(const Key('taskNotesField')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('taskNotesField')));
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await settle(tester);
    // Let the notes autosave (1.5 s debounce) run.
    await tester.pump(const Duration(milliseconds: 1600));
    await settle(tester);
  }

  testWidgets('Ctrl+V with an image attaches it and inserts an inline reference that renders in the notes', (tester) async {
    final clipboard = _FakeClipboard(
      ClipboardContent(image: (name: 'pasted-image.png', path: null, bytes: _samplePng, openStream: null, size: _samplePng.length)),
    );
    await openTask(tester, clipboard);

    await pasteWithCtrlV(tester);

    final rows = await attachments();
    expect(rows, hasLength(1));
    final att = rows.single;
    expect(att.name, 'pasted-image.png');
    expect(att.mime, 'image/png');
    expect(att.driveFileId, '', reason: 'uploaded by the next sync');

    final task = (await tasks()).single;
    expect(task.content, '![pasted-image.png](attachment:${att.id})');
    expect(task.dirty, isTrue, reason: 'saved like any other edit');

    // Leaving the field renders the image inline from the cache.
    await leaveNotes(tester);
    expect(find.byKey(const Key('taskNotesRendered')), findsOneWidget);
    await settle(tester);
    expect(find.byKey(ValueKey('noteAttachmentImage-${att.id}')), findsOneWidget);
    final image = tester.widget<Image>(find.descendant(
      of: find.byKey(ValueKey('noteAttachmentImage-${att.id}')),
      matching: find.byType(Image),
    ));
    expect(image.image, isA<FileImage>());
    await unmount(tester);
  });

  testWidgets('a desktop DIB on the clipboard is converted to PNG and attached', (tester) async {
    // 32-bit BI_RGB DIB with all-zero alpha, like a Windows screenshot.
    final dib = ByteData(40 + 2 * 1 * 4);
    dib.setUint32(0, 40, Endian.little);
    dib.setInt32(4, 2, Endian.little);
    dib.setInt32(8, 1, Endian.little);
    dib.setUint16(12, 1, Endian.little);
    dib.setUint16(14, 32, Endian.little);
    dib.setUint32(20, 8, Endian.little);
    final clipboard = _FakeClipboard(
      ClipboardContent(
        image: (name: 'pasted-image.png', path: null, bytes: dib.buffer.asUint8List(), openStream: null, size: dib.lengthInBytes),
      ),
    );
    await openTask(tester, clipboard);
    await pasteWithCtrlV(tester);

    final att = (await attachments()).single;
    expect(att.name, 'pasted-image.png');
    expect(att.mime, 'image/png');
    expect(att.size, greaterThan(8), reason: 're-encoded PNG, not the raw DIB');
    expect((await tasks()).single.content, '![pasted-image.png](attachment:${att.id})');
    await unmount(tester);
  });

  testWidgets('Ctrl+V with a copied file attaches the file and inserts a link', (tester) async {
    final source = File('${cacheDir.path}${Platform.pathSeparator}report.pdf');
    await tester.runAsync(() => source.writeAsBytes('PDF-DATA'.codeUnits));
    final clipboard = _FakeClipboard(
      ClipboardContent(files: [(name: 'report.pdf', path: source.path, bytes: null, openStream: null, size: 8)]),
    );
    await openTask(tester, clipboard);
    await pasteWithCtrlV(tester);

    final att = (await attachments()).single;
    expect(att.name, 'report.pdf');
    expect(att.mime, 'application/pdf');
    expect(att.size, 8);
    expect((await tasks()).single.content, '[report.pdf](attachment:${att.id})');
    expect(await tester.runAsync(() => cache.findCached(att.id, preferredName: att.name)), isNotNull);
    await unmount(tester);
  });

  testWidgets('plain text on the clipboard pastes as text, with no attachment', (tester) async {
    final clipboard = _FakeClipboard(const ClipboardContent(text: 'hello from the clipboard'));
    // Flutter's own paste reads the system clipboard; serve the same text through the engine channel.
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.getData') return <String, dynamic>{'text': 'hello from the clipboard'};
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));

    await openTask(tester, clipboard);
    await pasteWithCtrlV(tester);

    expect(await attachments(), isEmpty);
    expect((await tasks()).single.content, 'hello from the clipboard');
    await unmount(tester);
  });

  testWidgets('while editing, the pasted image shows inline in the field with the caret after it, not the Markdown link',
      (tester) async {
    final clipboard = _FakeClipboard(
      ClipboardContent(image: (name: 'pasted-image.png', path: null, bytes: _samplePng, openStream: null, size: _samplePng.length)),
    );
    await openTask(tester, clipboard);
    await pasteWithCtrlV(tester);

    final fieldFinder = find.byKey(const Key('taskNotesField'));
    expect(fieldFinder, findsOneWidget, reason: 'still editing');
    final att = (await attachments()).single;
    // The image is rendered inside the editable field itself (a placeholder widget), not as the raw link text.
    expect(find.byKey(ValueKey('noteInlineAttachment-${att.id}')), findsOneWidget);
    expect(find.textContaining('attachment:'), findsNothing);
    expect(
      find.descendant(of: fieldFinder, matching: find.textContaining('pasted-image.png')),
      findsNothing,
      reason: 'the name is not shown as text in the field for an image',
    );
    final inlineImage = find.descendant(
      of: find.byKey(ValueKey('noteInlineAttachment-${att.id}')),
      matching: find.byType(Image),
    );
    expect(inlineImage, findsOneWidget);
    expect(tester.widget<Image>(inlineImage).image, isA<FileImage>());

    // The caret sits after the single placeholder that stands for the reference.
    final field = tester.widget<TextField>(fieldFinder);
    expect(field.controller!.selection, const TextSelection.collapsed(offset: 1));
    expect(field.controller!.text.codeUnits.where(isNotePlaceholder), hasLength(1));
    // The saved Markdown is the full reference.
    expect((await tasks()).single.content, '![pasted-image.png](attachment:${att.id})');
    await unmount(tester);
  });

  testWidgets('the notes field grows to fit a tall inline image, so the text does not overlap it', (tester) async {
    // A screenshot-sized image: at the 240 px preview width it is taller than the 6-line minimum of the field.
    final big = Uint8List.fromList(img.encodePng(img.Image(width: 1240, height: 820, numChannels: 4)));
    final clipboard = _FakeClipboard(
      ClipboardContent(image: (name: 'pasted-image.png', path: null, bytes: big, openStream: null, size: big.length)),
    );
    await openTask(tester, clipboard);
    await pasteWithCtrlV(tester);
    final att = (await attachments()).single;
    final field = tester.getRect(find.byKey(const Key('taskNotesField')));
    final inline = tester.getRect(find.byKey(ValueKey('noteInlineAttachment-${att.id}')));
    expect(inline.height, greaterThan(150));
    expect(inline.bottom, lessThanOrEqualTo(field.bottom + 0.5), reason: 'the field grows to fit the image');
    final editable = tester.getRect(find.descendant(of: find.byKey(const Key('taskNotesField')), matching: find.byType(EditableText)));
    expect(editable.bottom, greaterThanOrEqualTo(inline.bottom - 1));
    await unmount(tester);
  });

  testWidgets('the inline preview stays inside the notes field, not over the Notes label', (tester) async {
    final clipboard = _FakeClipboard(
      ClipboardContent(image: (name: 'pasted-image.png', path: null, bytes: _samplePng, openStream: null, size: _samplePng.length)),
    );
    await openTask(tester, clipboard);
    await pasteWithCtrlV(tester);
    final att = (await attachments()).single;
    final field = tester.getRect(find.byKey(const Key('taskNotesField')));
    final inline = tester.getRect(find.byKey(ValueKey('noteInlineAttachment-${att.id}')));
    expect(inline.top, greaterThanOrEqualTo(field.top), reason: 'the image must not be painted above the field');
    expect(inline.bottom, lessThanOrEqualTo(field.bottom + 0.5));
    expect(inline.left, greaterThanOrEqualTo(field.left));
    expect(inline.right, lessThanOrEqualTo(field.right));
    await unmount(tester);
  });

  testWidgets('typing around an inline image keeps the Markdown in the right place', (tester) async {
    final clipboard = _FakeClipboard(
      ClipboardContent(image: (name: 'pasted-image.png', path: null, bytes: _samplePng, openStream: null, size: _samplePng.length)),
    );
    await openTask(tester, clipboard);
    await pasteWithCtrlV(tester);
    await tester.enterText(find.byKey(const Key('taskNotesField')), 'before ${String.fromCharCode(0xE000)} after');
    await tester.pump(const Duration(milliseconds: 1600));
    await settle(tester);
    final att = (await attachments()).single;
    expect((await tasks()).single.content, 'before ![pasted-image.png](attachment:${att.id}) after');
    await unmount(tester);
  });

  testWidgets('Ctrl+C in the notes copies an inline image reference as its Markdown', (tester) async {
    final clipboard = _FakeClipboard(
      ClipboardContent(image: (name: 'pasted-image.png', path: null, bytes: _samplePng, openStream: null, size: _samplePng.length)),
    );
    final copied = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied.add(((call.arguments as Map)['text'] as String?) ?? '');
        return null;
      }
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await openTask(tester, clipboard);
    await pasteWithCtrlV(tester);
    final att = (await attachments()).single;
    final fieldFinder = find.byKey(const Key('taskNotesField'));
    final controller = tester.widget<TextField>(fieldFinder).controller!;
    controller.selection = TextSelection(baseOffset: 0, extentOffset: controller.text.length);
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(copied, ['![pasted-image.png](attachment:${att.id})']);
    await unmount(tester);
  });

  testWidgets('the toolbar Paste button also takes a clipboard image', (tester) async {
    final clipboard = _FakeClipboard(
      ClipboardContent(image: (name: 'pasted-image.png', path: null, bytes: _samplePng, openStream: null, size: _samplePng.length)),
    );
    await openTask(tester, clipboard);
    final fieldFinder = find.byKey(const Key('taskNotesField'));
    final field = tester.widget<TextField>(fieldFinder);
    final editable = tester.state<EditableTextState>(find.descendant(of: fieldFinder, matching: find.byType(EditableText)));
    // Build the context menu the way the field does, then press its Paste item.
    final toolbar = field.contextMenuBuilder!(tester.element(fieldFinder), editable);
    final items = (toolbar as AdaptiveTextSelectionToolbar).buttonItems!;
    items.firstWhere((i) => i.type == ContextMenuButtonType.paste).onPressed!();
    await settle(tester);
    await tester.pump(const Duration(milliseconds: 1600));
    await settle(tester);
    expect(await attachments(), hasLength(1));
    expect((await tasks()).single.content, contains('](attachment:'));
    await unmount(tester);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('a pasted file shows as a link in the rendered notes, and tapping it opens the attachment', (tester) async {
    final source = File('${cacheDir.path}${Platform.pathSeparator}report.pdf');
    await tester.runAsync(() => source.writeAsBytes('PDF-DATA'.codeUnits));
    final clipboard = _FakeClipboard(
      ClipboardContent(files: [(name: 'report.pdf', path: source.path, bytes: null, openStream: null, size: 8)]),
    );
    final opened = <String>[];
    late String taskId;
    await tester.runAsync(() async {
      final inbox = await writer().insert('lists', {'name': 'Inbox', 'is_inbox': true});
      taskId = await writer().insert('tasks', {'list_id': inbox, 'title': 'Paste target'});
    });
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          deviceIdProvider.overrideWith((ref) => 'win-test'),
          authServiceProvider.overrideWithValue(FakeAuthService()),
          attachmentCacheProvider.overrideWith((_) async => cache),
          clipboardReaderProvider.overrideWithValue(clipboard),
          openAttachmentFileProvider.overrideWithValue((path, {required mimeType}) async {
            opened.add('$path|$mimeType');
          }),
        ],
        child: const SheetTickApp(),
      ),
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 1));
    });
    await settle(tester);
    await tester.tap(find.text('Paste target'));
    await settle(tester);
    await pasteWithCtrlV(tester);
    expect((await attachments()), hasLength(1));

    await leaveNotes(tester);
    expect(find.byKey(const Key('taskNotesRendered')), findsOneWidget);
    final link = find.descendant(of: find.byKey(const Key('taskNotesRendered')), matching: find.text('report.pdf'));
    expect(link, findsOneWidget);
    await tester.ensureVisible(link);
    await tester.pump();
    await tester.runAsync(() async {
      await tester.tap(link);
    });
    await settle(tester);
    expect(opened, hasLength(1));
    expect(opened.single, endsWith('report.pdf|application/pdf'));
    expect(taskId, isNotEmpty);
    await unmount(tester);
  });

  testWidgets('a deleted attachment shows the image description instead of a broken picture', (tester) async {
    late String taskId;
    await tester.runAsync(() async {
      final inbox = await writer().insert('lists', {'name': 'Inbox', 'is_inbox': true});
      taskId = await writer().insert('tasks', {
        'list_id': inbox,
        'title': 'Gone',
        'content': 'See ![shot](attachment:missing-id)',
      });
    });
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          deviceIdProvider.overrideWith((ref) => 'win-test'),
          authServiceProvider.overrideWithValue(FakeAuthService()),
          attachmentCacheProvider.overrideWith((_) async => cache),
        ],
        child: const SheetTickApp(),
      ),
    );
    await settle(tester);
    await tester.tap(find.text('Gone'));
    await settle(tester);
    expect(find.text('[image: shot]'), findsOneWidget);
    expect(find.byType(Image), findsNothing);
    await unmount(tester);
    expect(taskId, isNotEmpty);
  });
}
