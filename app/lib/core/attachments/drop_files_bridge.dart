import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import 'attachment_input.dart';
import 'attachment_utils.dart';

/// Files dropped onto the app window from Explorer (Windows only; a no-op elsewhere). Overridable in tests.
abstract class DropFilesBridge {
  /// Files dropped before the listener was attached (e.g. while the app was starting).
  Future<List<PickedAttachment>> takePending();

  /// Files dropped while the app runs, one event per drop.
  Stream<List<PickedAttachment>> get updates;
}

class NoopDropFilesBridge implements DropFilesBridge {
  const NoopDropFilesBridge();

  @override
  Future<List<PickedAttachment>> takePending() async => const [];

  @override
  Stream<List<PickedAttachment>> get updates => const Stream.empty();
}

/// Talks to the Windows runner over `com.lmathieu.sheettick/drop`: the native side calls `onDroppedFiles` with the
/// paths, and `takeDroppedFiles` returns any drop that arrived before the listener was registered.
class MethodChannelDropFilesBridge implements DropFilesBridge {
  MethodChannelDropFilesBridge({bool? enabled}) : _enabled = enabled ?? (!kIsWeb && Platform.isWindows) {
    if (_enabled) {
      _channel.setMethodCallHandler((call) async {
        if (call.method == 'onDroppedFiles') {
          final files = await _readPaths(call.arguments);
          if (files.isNotEmpty && !_controller.isClosed) _controller.add(files);
        }
        return null;
      });
    }
  }

  final bool _enabled;
  final _controller = StreamController<List<PickedAttachment>>.broadcast();

  static const _channel = MethodChannel('com.lmathieu.sheettick/drop');

  @override
  Future<List<PickedAttachment>> takePending() async {
    if (!_enabled) return const [];
    try {
      return await _readPaths(await _channel.invokeMethod<Object?>('takeDroppedFiles'));
    } on MissingPluginException {
      return const [];
    } on PlatformException catch (e) {
      debugPrint('Could not read dropped files: ${e.message}');
      return const [];
    }
  }

  @override
  Stream<List<PickedAttachment>> get updates => _controller.stream;

  static Future<List<PickedAttachment>> _readPaths(Object? raw) async {
    if (raw is! List) return const [];
    final out = <PickedAttachment>[];
    for (final entry in raw) {
      if (entry is! String || entry.isEmpty) continue;
      final file = File(entry);
      if (!await file.exists()) continue;
      final name = sanitizeAttachmentName(withMimeExtension(p.basename(entry), inferMimeType(p.basename(entry))));
      out.add((name: name, path: entry, bytes: null, openStream: null, size: await file.length()));
    }
    return out;
  }

  void dispose() {
    if (_enabled) _channel.setMethodCallHandler(null);
    _controller.close();
  }
}
