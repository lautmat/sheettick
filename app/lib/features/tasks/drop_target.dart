import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/attachments/attachment_input.dart';
import '../../core/providers.dart';
import '../desktop/desktop_providers.dart';

/// Handles files dropped on the app window, e.g. attaching them to the open task.
typedef DroppedFilesHandler = Future<void> Function(List<PickedAttachment> files);

/// The handlers of the open task pages, in the order they opened: a drop goes to the page on top (a pushed page over
/// the embedded pane, or the pane itself).
///
/// Plain registration, not provider state: pages register and unregister in their initState and dispose, where a
/// provider's state must not change. Only [receiveDroppedFiles] reads the list, when a drop arrives.
class DropTargets {
  final _handlers = <DroppedFilesHandler>[];

  void register(DroppedFilesHandler handler) => _handlers.add(handler);

  void unregister(DroppedFilesHandler handler) => _handlers.remove(handler);

  DroppedFilesHandler? get top => _handlers.isEmpty ? null : _handlers.last;
}

final dropTargetsProvider = Provider<DropTargets>((ref) => DropTargets());

/// Sends [files] dropped on the window to the page on top; with none open, says what to do.
Future<void> receiveDroppedFiles(Ref ref, List<PickedAttachment> files) async {
  if (files.isEmpty) return;
  final handler = ref.read(dropTargetsProvider).top;
  if (handler != null) {
    await handler(files);
    return;
  }
  final context = ref.read(navigatorKeyProvider).currentContext;
  if (context == null) return;
  ScaffoldMessenger.maybeOf(context)?.showSnackBar(
    const SnackBar(content: Text('Open a task to attach the dropped files to it.')),
  );
}

/// Wires files dropped on the Windows window (the runner's `WM_DROPFILES` handler) to [receiveDroppedFiles]. Watched
/// by [SheetTickApp].
final dropFilesBindingProvider = Provider<void>((ref) {
  final bridge = ref.watch(dropFilesBridgeProvider);
  unawaited(
    bridge.takePending().then((files) {
      if (files.isNotEmpty) unawaited(receiveDroppedFiles(ref, files));
    }),
  );
  final sub = bridge.updates.listen((files) => unawaited(receiveDroppedFiles(ref, files)));
  ref.onDispose(sub.cancel);
});
