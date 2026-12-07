import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/providers.dart';
import '../../core/tasks/smart_lists.dart';
import '../desktop/desktop_providers.dart';
import '../lists/lists_providers.dart';
import '../reminders/reminders_providers.dart';
import '../smart/smart_providers.dart';
import '../tasks/task_detail_screen.dart';
import '../tasks/task_pane_providers.dart';
import 'android_widget_snapshot.dart';

/// Deep-link actions delivered from Android home-screen widgets or the Quick Settings tile.
enum AndroidLaunchActionType {
  quickAdd('quick_add'),
  voiceQuickAdd('voice_quick_add'),
  openToday('open_today'),
  openTask('open_task');

  const AndroidLaunchActionType(this.wire);
  final String wire;

  static AndroidLaunchActionType? parse(String? raw) {
    for (final value in values) {
      if (value.wire == raw) return value;
    }
    return null;
  }
}

class AndroidLaunchAction {
  const AndroidLaunchAction({required this.type, this.taskId});

  final AndroidLaunchActionType type;
  final String? taskId;

  static AndroidLaunchAction? fromMap(Object? raw) {
    if (raw is! Map) return null;
    final type = AndroidLaunchActionType.parse(raw['action'] as String?);
    if (type == null) return null;
    final taskId = (raw['taskId'] as String?)?.trim();
    if (type == AndroidLaunchActionType.openTask && (taskId == null || taskId.isEmpty)) {
      return null;
    }
    return AndroidLaunchAction(type: type, taskId: taskId);
  }
}

/// Platform bridge for Android home-screen widgets and Quick Settings tile launch actions.
abstract class AndroidBridge {
  Future<void> updateTodayWidget(TodayWidgetSnapshot snapshot);
  Future<AndroidLaunchAction?> takeInitialAction();
  Stream<AndroidLaunchAction> get actions;
  void dispose() {}
}

/// Captures spoken text for quick-add via Android's speech recognizer activity.
abstract class VoiceInputService {
  bool get isSupported;
  Future<String?> captureSpeech();
}

const kAndroidWidgetsChannelName = 'com.lmathieu.sheettick/android_widgets';

class MethodChannelAndroidBridge implements AndroidBridge {
  MethodChannelAndroidBridge({bool? enabled}) : _enabled = enabled ?? (!kIsWeb && Platform.isAndroid) {
    if (_enabled) {
      _channel.setMethodCallHandler((call) async {
        if (call.method == 'onAction') {
          final parsed = AndroidLaunchAction.fromMap(call.arguments);
          if (parsed != null && !_actions.isClosed) _actions.add(parsed);
        }
      });
    }
  }

  static const _channel = MethodChannel(kAndroidWidgetsChannelName);
  final bool _enabled;
  final _actions = StreamController<AndroidLaunchAction>.broadcast();

  @override
  Future<void> updateTodayWidget(TodayWidgetSnapshot snapshot) async {
    if (!_enabled) return;
    try {
      await _channel.invokeMethod<void>('updateTodayWidget', snapshot.toMethodArgs());
    } on MissingPluginException {
      // Ignored in tests / non-Android runtimes.
    }
  }

  @override
  Future<AndroidLaunchAction?> takeInitialAction() async {
    if (!_enabled) return null;
    try {
      return AndroidLaunchAction.fromMap(await _channel.invokeMethod<Object?>('takeInitialAction'));
    } on MissingPluginException {
      return null;
    }
  }

  @override
  Stream<AndroidLaunchAction> get actions => _actions.stream;

  @override
  void dispose() {
    if (_enabled) _channel.setMethodCallHandler(null);
    _actions.close();
  }
}

class MethodChannelVoiceInputService implements VoiceInputService {
  MethodChannelVoiceInputService({bool? supported})
    : isSupported = supported ?? (!kIsWeb && Platform.isAndroid);

  static const _channel = MethodChannel(kAndroidWidgetsChannelName);

  @override
  final bool isSupported;

  @override
  Future<String?> captureSpeech() async {
    if (!isSupported) return null;
    try {
      final spoken = await _channel.invokeMethod<String>('recognizeSpeech');
      final trimmed = spoken?.trim() ?? '';
      return trimmed.isEmpty ? null : trimmed;
    } on PlatformException catch (e) {
      if (e.code == 'UNAVAILABLE') {
        throw StateError(e.message ?? 'Voice input is not available on this device.');
      }
      return null;
    } on MissingPluginException {
      return null;
    }
  }
}

final androidBridgeProvider = Provider<AndroidBridge>((ref) {
  final bridge = MethodChannelAndroidBridge();
  ref.onDispose(bridge.dispose);
  return bridge;
});

final voiceInputProvider = Provider<VoiceInputService>((ref) => MethodChannelVoiceInputService());

/// Requests the quick-add bar to start voice capture once on screen (from the Android quick-add widget mic button).
final voiceQuickAddRequestProvider = NotifierProvider<QuickAddRequest, int>(QuickAddRequest.new);

void _ensureAddBarVisible(Ref ref) {
  ref.read(navigatorKeyProvider).currentState?.popUntil((route) => route.isFirst);
  final smart = ref.read(selectedSmartListProvider);
  if (smart != null && smart.index > 4) {
    ref.read(selectedSmartListProvider.notifier).select(null);
  }
}

/// Applies an [AndroidLaunchAction] from a widget or Quick Settings tile inside the running app.
Future<void> handleAndroidLaunchAction(Ref ref, AndroidLaunchAction action) async {
  switch (action.type) {
    case AndroidLaunchActionType.quickAdd:
      _ensureAddBarVisible(ref);
      ref.read(quickAddRequestProvider.notifier).request();
      return;
    case AndroidLaunchActionType.voiceQuickAdd:
      _ensureAddBarVisible(ref);
      ref.read(quickAddRequestProvider.notifier).request();
      ref.read(voiceQuickAddRequestProvider.notifier).request();
      return;
    case AndroidLaunchActionType.openToday:
      ref.read(navigatorKeyProvider).currentState?.popUntil((route) => route.isFirst);
      ref.read(selectedTagIdProvider.notifier).select(null);
      ref.read(selectedSmartListProvider.notifier).select(SmartList.today);
      return;
    case AndroidLaunchActionType.openTask:
      final taskId = action.taskId;
      if (taskId == null) return;
      final nav = ref.read(navigatorKeyProvider).currentState;
      nav?.popUntil((route) => route.isFirst);
      final isSplit = nav != null && MediaQuery.sizeOf(nav.context).width >= kSplitBreakpoint;
      final db = ref.read(appDatabaseProvider);
      final task = await (db.select(db.tasks)..where((t) => t.id.equals(taskId))).getSingleOrNull();
      if (task == null || task.deleted || nav == null || !nav.mounted) return;
      if (isSplit) {
        ref.read(selectedTaskIdProvider.notifier).select(task.id);
        return;
      }
      await nav.push(MaterialPageRoute<void>(builder: (_) => TaskDetailScreen(task: task)));
  }
}

/// Pushes Today's task snapshot to Android home-screen widgets and wires launch deep links. Watched by [SheetTickApp].
final androidBindingProvider = Provider<void>((ref) {
  final bridge = ref.watch(androidBridgeProvider);
  String? lastPayload;

  void syncSnapshot() {
    final tasks = ref.read(allTasksProvider).value;
    final hidden = ref.read(hiddenListIdsProvider).value;
    final zone = ref.read(deviceZoneProvider);
    final lists = ref.read(sidebarListsProvider).value;
    if (tasks == null || hidden == null || zone.isLoading || lists == null) return;

    final visible = tasks.where((t) => !hidden.contains(t.listId));
    final listNames = {for (final l in lists) l.id: l.name};
    final snapshot = buildTodayWidgetSnapshot(
      visible,
      listNamesById: listNames,
      now: DateTime.now(),
      zone: zone.value,
    );
    final payload = '${snapshot.totalCount}|${snapshot.toJsonString()}';
    if (payload == lastPayload) return;
    lastPayload = payload;
    unawaited(bridge.updateTodayWidget(snapshot));
  }

  ref.listen(allTasksProvider, (_, _) => syncSnapshot());
  ref.listen(hiddenListIdsProvider, (_, _) => syncSnapshot());
  ref.listen(deviceZoneProvider, (_, _) => syncSnapshot());
  ref.listen(sidebarListsProvider, (_, _) => syncSnapshot());
  syncSnapshot();

  unawaited(
    bridge.takeInitialAction().then((action) {
      if (action != null) return handleAndroidLaunchAction(ref, action);
    }),
  );
  final sub = bridge.actions.listen((action) {
    unawaited(handleAndroidLaunchAction(ref, action));
  });
  ref.onDispose(sub.cancel);
});
