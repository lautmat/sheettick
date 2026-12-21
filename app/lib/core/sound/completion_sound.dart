import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Plays the short chime heard when a task is completed. Overridable in tests.
abstract class CompletionSoundPlayer {
  Future<void> playComplete();
}

class NoopCompletionSoundPlayer implements CompletionSoundPlayer {
  const NoopCompletionSoundPlayer();

  @override
  Future<void> playComplete() async {}
}

/// Talks to `MainActivity` (Android) and `FlutterWindow` (Windows) over `com.lmathieu.sheettick/sound`.
class MethodChannelCompletionSoundPlayer implements CompletionSoundPlayer {
  MethodChannelCompletionSoundPlayer({bool? enabled})
    : _enabled = enabled ?? (!kIsWeb && (Platform.isAndroid || Platform.isWindows));

  final bool _enabled;

  static const _channel = MethodChannel('com.lmathieu.sheettick/sound');
  static const _asset = 'assets/complete.wav';

  @override
  Future<void> playComplete() async {
    if (!_enabled) return;
    try {
      await _channel.invokeMethod<void>('playComplete', {'asset': _asset});
    } on MissingPluginException {
      // No platform side (for example, in unit/widget tests).
    } on PlatformException catch (e) {
      debugPrint('Could not play completion sound: ${e.message}');
    }
  }
}
