import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/tasks/shared_text.dart';
import '../desktop/desktop_providers.dart';
import '../lists/lists_providers.dart';

typedef RawSharePayload = ({String text, String subject});

/// Reads shared-text intents (`ACTION_SEND`, `ACTION_PROCESS_TEXT`) from Android. No-op on other platforms.
abstract class ShareBridge {
  Future<RawSharePayload?> takeInitialShare();
  Stream<RawSharePayload> get updates;
  void dispose() {}
}

class MethodChannelShareBridge implements ShareBridge {
  MethodChannelShareBridge({bool? enabled}) : _enabled = enabled ?? (!kIsWeb && Platform.isAndroid) {
    if (_enabled) {
      _channel.setMethodCallHandler((call) async {
        if (call.method == 'onShare') {
          final parsed = _fromMap(call.arguments);
          if (parsed != null && !_controller.isClosed) _controller.add(parsed);
        }
      });
    }
  }

  static const _channel = MethodChannel('com.lmathieu.sheettick/share');
  final bool _enabled;
  final _controller = StreamController<RawSharePayload>.broadcast();

  static RawSharePayload? _fromMap(Object? raw) {
    if (raw is! Map) return null;
    final text = (raw['text'] as String?) ?? '';
    final subject = (raw['subject'] as String?) ?? '';
    if (text.trim().isEmpty && subject.trim().isEmpty) return null;
    return (text: text, subject: subject);
  }

  @override
  Future<RawSharePayload?> takeInitialShare() async {
    if (!_enabled) return null;
    try {
      return _fromMap(await _channel.invokeMethod<Object?>('takeInitialShare'));
    } on MissingPluginException {
      return null;
    }
  }

  @override
  Stream<RawSharePayload> get updates => _controller.stream;

  @override
  void dispose() {
    if (_enabled) _channel.setMethodCallHandler(null);
    _controller.close();
  }
}

final shareBridgeProvider = Provider<ShareBridge>((ref) {
  final bridge = MethodChannelShareBridge();
  ref.onDispose(bridge.dispose);
  return bridge;
});

/// Pending shared draft waiting to prefill the quick-add bar.
class SharedDraftNotifier extends Notifier<SharedDraft?> {
  @override
  SharedDraft? build() => null;

  void setDraft(SharedDraft draft) => state = draft;

  SharedDraft? take() {
    final current = state;
    if (current != null) state = null;
    return current;
  }
}

final sharedDraftProvider = NotifierProvider<SharedDraftNotifier, SharedDraft?>(SharedDraftNotifier.new);

/// Handles an incoming share payload: returns to a list with an add bar, sets [sharedDraftProvider], and focuses quick add.
void receiveSharedPayload(Ref ref, RawSharePayload payload) {
  final draft = parseSharedPayload(text: payload.text, subject: payload.subject);
  if (draft == null) return;
  ref.read(navigatorKeyProvider).currentState?.popUntil((route) => route.isFirst);
  final smart = ref.read(selectedSmartListProvider);
  if (smart != null && smart.index > 4) {
    ref.read(selectedSmartListProvider.notifier).select(null);
  }
  ref.read(sharedDraftProvider.notifier).setDraft(draft);
  ref.read(quickAddRequestProvider.notifier).request();
}

/// Wires cold-start and warm Android share intents into [sharedDraftProvider]. Watched by [SheetTickApp].
final shareBindingProvider = Provider<void>((ref) {
  final bridge = ref.watch(shareBridgeProvider);
  unawaited(
    bridge.takeInitialShare().then((payload) {
      if (payload != null) receiveSharedPayload(ref, payload);
    }),
  );
  final sub = bridge.updates.listen((payload) => receiveSharedPayload(ref, payload));
  ref.onDispose(sub.cancel);
});
