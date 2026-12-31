import 'dart:async' show unawaited;
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/auth/auth_controller.dart';
import '../../core/db/database.dart';
import '../../core/parse/quick_add.dart';
import '../../core/providers.dart';
import '../../core/sync/background_sync.dart' show describeBackgroundSync;
import '../../core/sync/sync_controller.dart';
import '../../core/tasks/priority.dart';
import '../../core/tasks/quick_add_create.dart';
import '../../core/tasks/smart_lists.dart';
import '../../core/tasks/tags.dart';
import '../../core/tasks/task_badges.dart';
import '../../core/tasks/task_dates.dart';
import '../../core/tasks/task_defaults.dart';
import '../../core/tasks/task_duplicate.dart';
import '../../core/tasks/task_order.dart';
import '../../core/tasks/task_pin.dart';
import '../../core/tasks/task_postpone.dart';
import '../../core/tasks/task_skip.dart';
import '../../core/tasks/task_status.dart';
import '../../core/undo/undo.dart';
import '../android/android_bridge.dart';
import '../common/local_edit.dart';
import '../common/theme.dart';
import '../common/undo.dart';
import '../desktop/command_palette.dart';
import '../desktop/desktop_menu.dart';
import '../desktop/desktop_providers.dart';
import '../desktop/keyboard_shortcuts.dart';
import '../lists/lists_providers.dart';
import '../reminders/daily_alert_dialog.dart';
import 'background_sync_status.dart';
import 'list_rows.dart';
import 'quick_add_chips.dart';
import 'sync_log_screen.dart';
import '../lists/lists_sidebar.dart';
import '../lists/sort_group_dialog.dart';
import '../search/search_screen.dart';
import '../sections/sections_providers.dart';
import '../sections/sections_widgets.dart';
import '../share/share_providers.dart';
import '../smart/smart_providers.dart';
import '../tasks/complete_task.dart';
import '../tasks/date_labels.dart';
import '../tasks/postpone_action.dart';
import '../tasks/selection_bar.dart';
import '../tasks/skip_action.dart';
import '../tasks/swipe_actions.dart';
import '../tasks/task_attributes.dart';
import '../tasks/task_defaults_dialog.dart';
import '../tasks/task_detail_screen.dart';
import '../tasks/task_row_details.dart';
import '../tasks/task_drag.dart';
import '../tasks/task_pane_providers.dart';
import '../tasks/task_providers.dart';
import '../tasks/task_selection.dart';
import 'inbox_providers.dart';

class InboxScreen extends ConsumerStatefulWidget {
  const InboxScreen({super.key});

  @override
  ConsumerState<InboxScreen> createState() => _InboxScreenState();
}

class _InboxScreenState extends ConsumerState<InboxScreen> {
  bool _onKey(KeyEvent event) => handleInboxKeyEvent(context, ref, event);

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onKey);
    // App start is a sync trigger.
    Future.microtask(() => ref.read(syncControllerProvider.notifier).sync());
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    super.dispose();
  }

  /// Does [action] to the tasks picked. From here, not from the bar, so it can finish after the bar has gone.
  Future<void> _runBulk(BulkAction action) =>
      runBulkAction(context, ref, ref.read(selectedTasksProvider), action);

  @override
  Widget build(BuildContext context) {
    final active = ref.watch(activeListProvider);
    final smart = ref.watch(selectedSmartListProvider);
    final activeTag = smart != null ? null : ref.watch(activeTagProvider).value;
    final selecting = ref.watch(selectingProvider);
    final width = MediaQuery.sizeOf(context).width;
    final wide = width >= kSidebarBreakpoint;
    final collapsed = ref.watch(sidebarCollapsedProvider);
    final selectedId = width >= kSplitBreakpoint ? ref.watch(selectedTaskIdProvider) : null;
    final selectedTask = selectedId == null ? null : ref.watch(taskProvider(selectedId)).value;
    // Every picked task left the screen (done, moved, synced away): nothing is left to act on.
    ref.listen(selectedTasksProvider, (_, picked) {
      if (picked.isEmpty) ref.read(taskSelectionProvider.notifier).clear();
    });
    final showSidebarFooter = wide && !collapsed;
    final screen = Shortcuts(
      shortcuts: const <ShortcutActivator, Intent>{
        SingleActivator(LogicalKeyboardKey.arrowDown): DoNothingIntent(),
        SingleActivator(LogicalKeyboardKey.arrowUp): DoNothingIntent(),
        SingleActivator(LogicalKeyboardKey.enter): DoNothingIntent(),
        SingleActivator(LogicalKeyboardKey.numpadEnter): DoNothingIntent(),
      },
      child: PopScope(
      // Back ends a selection before it leaves the app.
      canPop: !selecting,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) ref.read(taskSelectionProvider.notifier).clear();
      },
      child: Scaffold(
        appBar: selecting
            ? const SelectionAppBar()
            : AppBar(
                leading: wide
                    ? IconButton(
                        key: const Key('toggleSidebar'),
                        tooltip: collapsed ? 'Show lists' : 'Hide lists',
                        icon: const Icon(Icons.menu_open),
                        onPressed: () => ref.read(sidebarCollapsedProvider.notifier).toggle(),
                      )
                    : null,
                title: Text(
                  smart?.label ?? (activeTag != null ? '#${activeTag.name}' : _titleOf(active.value)),
                ),
                bottom: const PreferredSize(preferredSize: Size.fromHeight(1), child: Divider(height: 1)),
                actions: [
                  if (smart == null && activeTag == null && active.value != null) ...[
                    SortGroupButton(list: active.value!),
                    NewSectionButton(listId: active.value!.id),
                  ],
                  IconButton(
                    key: const Key('commandPaletteButton'),
                    tooltip: 'Command palette (Ctrl+K)',
                    icon: const Icon(Icons.bolt_outlined),
                    onPressed: () => showCommandPalette(context),
                  ),
                  IconButton(
                    key: const Key('searchButton'),
                    tooltip: 'Search',
                    icon: const Icon(Icons.search),
                    onPressed: () =>
                        Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const SearchScreen())),
                  ),
                  if (!showSidebarFooter) ...const [
                    _SyncButton(),
                    DesktopMenu(),
                    ThemeMenu(),
                    _AccountMenu(),
                  ],
                ],
              ),
        drawer: wide ? null : const Drawer(child: SafeArea(child: ListsSidebar())),
        body: Column(
          children: [
            const _SyncBanner(),
            Expanded(
              child: smart != null
                  ? _SmartBody(smart: smart)
                  : activeTag != null
                  ? _TagBody(tag: activeTag)
                  : active.when(
                      data: (list) => list == null ? const _NoInbox() : _InboxBody(list: list),
                      loading: () => const Center(child: CircularProgressIndicator()),
                      error: (e, _) => Center(child: Text('Could not read the local database: $e')),
                    ),
            ),
          ],
        ),
        bottomNavigationBar: selecting
            ? SelectionBar(onAction: _runBulk)
            : (!wide
                ? Builder(
                    builder: (navCtx) {
                      final selectedIndex = smart == SmartList.today
                          ? 0
                          : (smart == null && activeTag == null && (active.value?.isInbox ?? true))
                              ? 1
                              : 2;
                      return NavigationBar(
                        key: const Key('mobileNavBar'),
                        height: 64,
                        selectedIndex: selectedIndex,
                        onDestinationSelected: (index) {
                          switch (index) {
                            case 0:
                              openSmartList(ref, SmartList.today);
                            case 1:
                              openList(ref, null);
                            case 2:
                              Scaffold.of(navCtx).openDrawer();
                            case 3:
                              Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const SearchScreen()));
                          }
                        },
                        destinations: const [
                          NavigationDestination(
                            key: Key('navToday'),
                            icon: Icon(Icons.today_outlined),
                            label: 'Today',
                          ),
                          NavigationDestination(
                            key: Key('navInbox'),
                            icon: Icon(Icons.inbox_outlined),
                            label: 'Inbox',
                          ),
                          NavigationDestination(
                            key: Key('navLists'),
                            icon: Icon(Icons.folder_outlined),
                            label: 'Lists',
                          ),
                          NavigationDestination(
                            key: Key('navSearch'),
                            icon: Icon(Icons.search),
                            label: 'Search',
                          ),
                        ],
                      );
                    },
                  )
                : null),
        floatingActionButton: (!wide && !selecting)
            ? FloatingActionButton(
                key: const Key('quickAddFab'),
                tooltip: 'Quick add task',
                onPressed: () {
                  final listId = active.value?.id ??
                      ref.read(sidebarListsProvider).value?.where((l) => l.isInbox).firstOrNull?.id;
                  if (listId == null) return;
                  showModalBottomSheet<void>(
                    context: context,
                    isScrollControlled: true,
                    builder: (sheetCtx) => Padding(
                      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(sheetCtx).bottom),
                      child: SafeArea(
                        child: _AddBar(
                          listId: listId,
                          smart: smart,
                          defaultTag: activeTag?.name,
                          fieldKey: const Key('quickAddSheetField'),
                          autofocus: true,
                          onCreated: () {
                            if (sheetCtx.mounted) Navigator.of(sheetCtx).pop();
                          },
                          onOpenCreated: (task) {
                            if (sheetCtx.mounted) Navigator.of(sheetCtx).pop();
                            if (context.mounted) unawaited(openTask(context, ref, task));
                          },
                        ),
                      ),
                    ),
                  );
                },
                child: const Icon(Icons.add),
              )
            : null,
      ),
    ),
    );
    if (!wide) return screen;
    final sidebarWidth = ref.watch(sidebarWidthProvider);
    final taskPaneWidth = ref.watch(taskPaneWidthProvider);
    return Row(
      children: [
        if (!collapsed) ...[
          SizedBox(
            width: sidebarWidth,
            child: Material(
              color: Theme.of(context).colorScheme.surfaceContainerLow,
              child: const SafeArea(
                right: false,
                child: ListsSidebar(
                  footer: Padding(
                    padding: EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    child: Row(
                      children: [
                        _AccountMenu(),
                        Spacer(),
                        _SyncButton(),
                        DesktopMenu(),
                        ThemeMenu(),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          _PaneSplitter(
            key: const Key('sidebarSplitter'),
            onDelta: (dx) => ref.read(sidebarWidthProvider.notifier).setTemp(ref.read(sidebarWidthProvider) + dx),
            onEnd: () => ref.read(sidebarWidthProvider.notifier).persist(),
          ),
        ],
        Expanded(child: screen),
        if (selectedTask != null && !selectedTask.deleted) ...[
          _PaneSplitter(
            key: const Key('taskPaneSplitter'),
            onDelta: (dx) => ref.read(taskPaneWidthProvider.notifier).setTemp(ref.read(taskPaneWidthProvider) - dx),
            onEnd: () => ref.read(taskPaneWidthProvider.notifier).persist(),
          ),
          SizedBox(
            key: const Key('taskPane'),
            width: taskPaneWidth,
            child: TaskDetailScreen(key: ValueKey(selectedTask.id), task: selectedTask, embedded: true),
          ),
        ],
      ],
    );
  }

  String _titleOf(TaskList? list) {
    if (list == null) return 'Inbox';
    if (list.name.isNotEmpty) return list.name;
    return list.isInbox ? 'Inbox' : '(untitled)';
  }
}

class _PaneSplitter extends StatelessWidget {
  const _PaneSplitter({
    super.key,
    required this.onDelta,
    required this.onEnd,
  });

  final ValueChanged<double> onDelta;
  final VoidCallback onEnd;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.resizeColumn,
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onHorizontalDragUpdate: (d) => onDelta(d.delta.dx),
        onHorizontalDragEnd: (_) => onEnd(),
        child: SizedBox(
          width: 6,
          height: double.infinity,
          child: Center(
            child: VerticalDivider(
              width: 1,
              thickness: 1,
              color: Theme.of(context).colorScheme.outlineVariant,
            ),
          ),
        ),
      ),
    );
  }
}

class _SyncButton extends ConsumerWidget {
  const _SyncButton();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final syncing = ref.watch(syncControllerProvider).isSyncing;
    if (syncing) {
      return const Padding(
        padding: EdgeInsets.all(14),
        child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)),
      );
    }
    return IconButton(
      tooltip: 'Sync now',
      icon: const Icon(Icons.sync),
      onPressed: () => ref.read(syncControllerProvider.notifier).sync(),
    );
  }
}

/// Who is signed in, and Sign out. Hidden while signed out.
class _AccountMenu extends ConsumerWidget {
  const _AccountMenu();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final session = ref.watch(authControllerProvider.select((s) => s.session));
    if (session == null) return const SizedBox.shrink();
    return PopupMenuButton<void>(
      key: const Key('accountMenu'),
      tooltip: 'Account',
      icon: const Icon(Icons.account_circle_outlined),
      itemBuilder: (_) => [
        if (session.email != null) PopupMenuItem<void>(enabled: false, child: Text(session.email!)),
        if (ref.read(backgroundSyncVisibleProvider))
          PopupMenuItem<void>(
            enabled: false,
            child: Consumer(
              builder: (context, ref, _) => Text(
                describeBackgroundSync(ref.watch(backgroundSyncRecordProvider).value, DateTime.now()),
                key: const Key('backgroundSyncStatus'),
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          ),
        PopupMenuItem<void>(
          key: const Key('dailyAlert'),
          onTap: () => showDailyAlertDialog(context),
          child: const Text('Daily alert…'),
        ),
        PopupMenuItem<void>(
          key: const Key('taskDefaults'),
          onTap: () => showTaskDefaultsDialog(context),
          child: const Text('Task defaults…'),
        ),
        PopupMenuItem<void>(
          key: const Key('lastSyncLog'),
          onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const SyncLogScreen())),
          child: const Text('Last sync…'),
        ),
        PopupMenuItem<void>(
          key: const Key('signOut'),
          onTap: () => ref.read(authControllerProvider.notifier).signOut(),
          child: const Text('Sign out'),
        ),
      ],
    );
  }
}

/// One line under the app bar when sign-in or sync needs attention.
class _SyncBanner extends ConsumerWidget {
  const _SyncBanner();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final status = ref.watch(syncControllerProvider);
    final auth = ref.watch(authControllerProvider);
    final scheme = Theme.of(context).colorScheme;

    String? text;
    Color? color;
    var offerSignIn = false;
    if (!auth.signedIn && !auth.restoring) {
      text = auth.error ?? 'Not signed in to Google: changes stay on this device.';
      color = auth.error == null ? scheme.secondaryContainer : scheme.errorContainer;
      offerSignIn = true;
    } else if (status.phase == SyncPhase.offline) {
      text = 'Offline: your changes are saved on this device and will sync when you are back online.';
      color = scheme.surfaceContainerHighest;
    } else if (status.phase == SyncPhase.error) {
      text = 'Sync failed: ${status.message}';
      color = scheme.errorContainer;
    }
    if (text == null) return const SizedBox.shrink();
    return Material(
      color: color,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Row(
          children: [
            Expanded(child: Text(text, key: const Key('syncBanner'))),
            if (offerSignIn)
              TextButton(
                key: const Key('bannerSignIn'),
                onPressed: auth.busy ? null : () => ref.read(authControllerProvider.notifier).signIn(),
                child: const Text('Sign in'),
              ),
          ],
        ),
      ),
    );
  }
}

/// Shown until the Inbox list has arrived from the Sheet (first sign-in on this device).
class _NoInbox extends ConsumerWidget {
  const _NoInbox();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final status = ref.watch(syncControllerProvider);
    final auth = ref.watch(authControllerProvider);
    final signedOut = !auth.signedIn;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.inbox_outlined, size: 56),
            const SizedBox(height: 16),
            Text(
              status.isSyncing ? 'Setting up your spreadsheet...' : 'Sign in to Google to set up your Inbox.',
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 16),
            if (signedOut)
              FilledButton.icon(
                key: const Key('signInButton'),
                onPressed: auth.busy || auth.restoring
                    ? null
                    : () => ref.read(authControllerProvider.notifier).signIn(),
                icon: const Icon(Icons.login),
                label: Text(auth.busy ? 'Waiting for Google...' : 'Sign in with Google'),
              )
            else
              FilledButton.icon(
                onPressed: status.isSyncing ? null : () => ref.read(syncControllerProvider.notifier).sync(),
                icon: const Icon(Icons.sync),
                label: const Text('Sync now'),
              ),
          ],
        ),
      ),
    );
  }
}

class _InboxBody extends ConsumerWidget {
  const _InboxBody({required this.list});

  final TaskList list;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tasks = ref.watch(listTasksProvider(list.id));
    final sections = ref.watch(sectionsProvider(list.id)).value ?? const <Section>[];
    final zone = ref.watch(deviceZoneProvider).value;
    final listNames = {
      for (final l in ref.watch(sidebarListsProvider).value ?? const <TaskList>[]) l.id: l.name,
    };
    final selecting = ref.watch(selectingProvider);
    final completedCollapsed = ref.watch(completedCollapsedProvider).value ?? false;
    final collapsedParents = ref.watch(collapsedParentsProvider).value ?? const <String>{};
    return Column(
      children: [
        if (!selecting) _AddBar(listId: list.id),
        Expanded(
          child: RefreshIndicator(
            onRefresh: () => ref.read(syncControllerProvider.notifier).sync(),
            child: tasks.when(
              data: (items) => items.isEmpty && sections.isEmpty
                  ? ListView(
                      physics: const AlwaysScrollableScrollPhysics(),
                      children: const [
                        Padding(
                          padding: EdgeInsets.all(48),
                          child: Center(child: Text('Nothing here. Add your first task below.')),
                        ),
                      ],
                    )
                  : DragAutoScroll(
                      builder: (context, controller) {
                        final rows = buildListRows(
                          sortTasks(items, TaskOrder.of(list.orderBy), zone: zone),
                          sections,
                          listId: list.id,
                          manual: TaskOrder.of(list.orderBy) == TaskOrder.manual,
                          group: TaskGroup.of(list.groupBy),
                          zone: zone,
                          listNames: listNames,
                          completedCollapsed: completedCollapsed,
                          collapsedParents: collapsedParents,
                        );
                        return ListView.builder(
                          controller: controller,
                          physics: const AlwaysScrollableScrollPhysics(),
                          itemCount: rows.length,
                          itemBuilder: (_, index) => _buildListRow(rows[index], zone),
                        );
                      },
                    ),
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (e, _) => Center(child: Text('Could not read tasks: $e')),
            ),
          ),
        ),
      ],
    );
  }
}

/// The heading above a group of tasks, with how many top-level tasks are in it.
class _GroupHeader extends StatelessWidget {
  const _GroupHeader({required this.label, required this.count});

  final String label;
  final int count;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      key: Key('group-$label'),
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
      child: Text('$label  $count', style: theme.textTheme.titleSmall?.copyWith(color: theme.colorScheme.primary)),
    );
  }
}

/// The heading over the pinned tasks at the head of a list.
class _PinnedHeader extends StatelessWidget {
  const _PinnedHeader({required this.count});

  final int count;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      key: const Key('pinnedHeader'),
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
      child: Row(
        children: [
          Icon(Icons.push_pin, size: 16, color: theme.colorScheme.primary),
          const SizedBox(width: 6),
          Text('Pinned  $count', style: theme.textTheme.titleSmall?.copyWith(color: theme.colorScheme.primary)),
        ],
      ),
    );
  }
}

/// What each smart list says when it has no tasks.
const _smartEmpty = {
  SmartList.today: 'Nothing due today.',
  SmartList.tomorrow: 'Nothing due tomorrow.',
  SmartList.next7Days: 'Nothing due in the next 7 days.',
  SmartList.all: 'No open tasks.',
  SmartList.noDate: 'Every open task has a date.',
  SmartList.completed: 'No completed tasks yet.',
  SmartList.wontDo: "No tasks marked Won't Do.",
  SmartList.trash: 'The Trash is empty.',
};

/// A smart list: tasks from every list, flat. Open smart lists carry an add bar whose default date follows the list
/// (Today gives today, Tomorrow gives tomorrow, No Date gives none); Trash rows carry a Restore button.
class _SmartBody extends ConsumerWidget {
  const _SmartBody({required this.smart});

  final SmartList smart;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final rows = ref.watch(smartListRowsProvider(smart));
    final zone = ref.watch(deviceZoneProvider).value;
    final lists = ref.watch(sidebarListsProvider).value ?? const <TaskList>[];
    final inbox = lists.where((l) => l.isInbox).firstOrNull;
    final selecting = ref.watch(selectingProvider);
    final canAdd = smart.index <= SmartList.noDate.index && inbox != null;
    return Column(
      children: [
        if (canAdd && !selecting) _AddBar(listId: inbox.id, smart: smart),
        Expanded(
          child: RefreshIndicator(
            onRefresh: () => ref.read(syncControllerProvider.notifier).sync(),
            child: rows.when(
              data: (items) => items.isEmpty
                  ? ListView(
                      physics: const AlwaysScrollableScrollPhysics(),
                      children: [
                        Padding(
                          padding: const EdgeInsets.all(48),
                          child: Center(child: Text(_smartEmpty[smart]!, key: const Key('smartEmpty'))),
                        ),
                      ],
                    )
                  : Builder(
                      builder: (_) {
                        final overdue = smart == SmartList.today
                            ? [for (final t in items) if (isOverdueTask(t, now: DateTime.now(), zone: zone)) t]
                            : const <Task>[];
                        final hasOverdue = overdue.isNotEmpty;
                        return ListView.builder(
                          physics: const AlwaysScrollableScrollPhysics(),
                          itemCount: items.length + (hasOverdue ? 1 : 0),
                          itemBuilder: (_, index) {
                            if (hasOverdue && index == 0) return _OverdueBar(tasks: overdue);
                            final t = items[index - (hasOverdue ? 1 : 0)];
                            if (smart == SmartList.trash) return _TrashTile(key: ValueKey(t.id), task: t);
                            if (t.status == TaskStatus.open.value) {
                              // No order to change here, but a row can be dragged to the sidebar.
                              return TaskDragShell(
                                key: ValueKey(t.id),
                                task: t,
                                depth: 0,
                                child: _TaskTile(task: t, menu: false, showList: true, shellHoldsPress: true),
                              );
                            }
                            return _TaskTile(key: ValueKey(t.id), task: t, menu: false, showList: true);
                          },
                        );
                      },
                    ),
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (e, _) => Center(child: Text('Could not read tasks: $e')),
            ),
          ),
        ),
      ],
    );
  }
}

class _TagBody extends ConsumerWidget {
  const _TagBody({required this.tag});

  final Tag tag;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final rows = ref.watch(tagTasksProvider(tag.name));
    final lists = ref.watch(sidebarListsProvider).value ?? const <TaskList>[];
    final inbox = lists.where((l) => l.isInbox).firstOrNull;
    final selecting = ref.watch(selectingProvider);
    return Column(
      children: [
        if (!selecting && inbox != null) _AddBar(listId: inbox.id, defaultTag: tag.name),
        Expanded(
          child: RefreshIndicator(
            onRefresh: () => ref.read(syncControllerProvider.notifier).sync(),
            child: rows.when(
              data: (items) => items.isEmpty
                  ? ListView(
                      physics: const AlwaysScrollableScrollPhysics(),
                      children: [
                        Padding(
                          padding: const EdgeInsets.all(48),
                          child: Center(child: Text('No tasks tagged #${tag.name}', key: const Key('tagEmpty'))),
                        ),
                      ],
                    )
                  : ListView.builder(
                      physics: const AlwaysScrollableScrollPhysics(),
                      itemCount: items.length,
                      itemBuilder: (_, index) {
                        final t = items[index];
                        return TaskDragShell(
                          key: ValueKey(t.id),
                          task: t,
                          depth: 0,
                          child: _TaskTile(task: t, menu: false, showList: true, shellHoldsPress: true),
                        );
                      },
                    ),
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (e, _) => Center(child: Text('Could not read tasks: $e')),
            ),
          ),
        ),
      ],
    );
  }
}

/// The line at the top of Today that counts the overdue tasks and postpones them all at once. Nothing when none is overdue.
class _OverdueBar extends ConsumerWidget {
  const _OverdueBar({required this.tasks});

  final List<Task> tasks;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (tasks.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    return ListTile(
      key: const Key('overdueBar'),
      dense: true,
      leading: Icon(Icons.schedule, color: theme.colorScheme.error),
      title: Text('${tasks.length} overdue', style: TextStyle(color: theme.colorScheme.error)),
      trailing: PopupMenuButton<PostponeTarget>(
        key: const Key('postponeOverdue'),
        tooltip: 'Postpone all overdue',
        onSelected: (target) => postponeWithUndo(ref, tasks, target),
        itemBuilder: (_) => [
          const PopupMenuItem(enabled: false, height: 32, child: Text('Postpone all to')),
          for (final t in [PostponeTarget.today, PostponeTarget.tomorrow, PostponeTarget.nextWeek])
            PopupMenuItem(value: t, child: Text(t.label)),
        ],
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
          child: Text('Postpone all', style: TextStyle(color: theme.colorScheme.primary)),
        ),
      ),
    );
  }
}

/// A task in the Trash: its title, and a button that puts it back.
class _TrashTile extends ConsumerWidget {
  const _TrashTile({super.key, required this.task});

  final Task task;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ListTile(
      title: Text(task.title.isEmpty ? '(untitled)' : task.title),
      trailing: IconButton(
        key: Key('restore-${task.id}'),
        tooltip: 'Restore',
        icon: const Icon(Icons.restore_from_trash_outlined),
        onPressed: () => updateRow(ref, 'tasks', task.id, {'deleted': false}, undo: 'Task restored'),
      ),
    );
  }
}

/// Builds one row widget from a [ListRow] descriptor on demand for [ListView.builder].
Widget _buildListRow(ListRow row, String? zone) {
  switch (row) {
    case PinnedHeaderRow(:final count):
      return _PinnedHeader(count: count);
    case GroupHeaderRow(:final label, :final count, :final dayTarget):
      final header = _GroupHeader(label: label, count: count);
      final key = ValueKey('header/$label');
      return dayTarget == null ? KeyedSubtree(key: key, child: header) : DayDropTarget(key: key, target: dayTarget, child: header);
    case DayDropRow(:final day):
      return DropRow(
        key: Key('dropDay-${day.name}'),
        label: day.label,
        accepts: (dragged) => dayAccepts(dragged, day, zone),
        onDrop: (ref, dragged) => dropTasksOnDay(ref, dragged, day),
      );
    case NoSectionDropRow(:final listId, :final firstUnsectionedId):
      return DropRow(
        key: const Key('dropNoSection'),
        label: 'No section',
        accepts: (_) => true,
        onDrop: (ref, dragged) => dropTasks(ref, dragged, listId: listId, beforeId: firstUnsectionedId),
      );
    case EndDropRow(:final listId, :final label, :final sectionId):
      return DropRow(
        key: const Key('dropEnd'),
        label: label,
        accepts: (_) => true,
        onDrop: (ref, dragged) => dropTasks(ref, dragged, listId: listId, sectionId: sectionId),
      );
    case SectionHeaderRow(:final section, :final count, :final firstTaskId):
      return SectionHeader(section: section, count: count, firstTaskId: firstTaskId);
    case CompletedHeaderRow(:final count, :final collapsed):
      return _CompletedHeader(count: count, collapsed: collapsed);
    case TaskRow(
      :final task,
      :final depth,
      :final above,
      :final section,
      :final menu,
      :final draggable,
      :final listId,
      :final reorder,
      :final dayTarget,
      :final keyPrefix,
      :final collapsed,
      :final moveUpBeforeId,
      :final canMoveDown,
      :final moveDownBeforeId,
    ):
      final key = ValueKey('$keyPrefix${task.id}');
      final tile = _TaskTile(
        task: task,
        depth: depth,
        above: above,
        section: section,
        listId: listId,
        moveUpBeforeId: moveUpBeforeId,
        canMoveDown: canMoveDown,
        moveDownBeforeId: moveDownBeforeId,
        menu: menu,
        shellHoldsPress: draggable && depth == 0,
        collapsed: collapsed,
      );
      if (!draggable) return KeyedSubtree(key: key, child: tile);
      final shell = TaskDragShell(
        key: dayTarget == null && keyPrefix.isEmpty ? key : null,
        task: task,
        depth: depth,
        listId: listId,
        section: section,
        reorder: reorder,
        child: tile,
      );
      if (dayTarget != null) return DayDropTarget(key: key, target: dayTarget, child: shell);
      if (keyPrefix.isNotEmpty) return KeyedSubtree(key: key, child: shell);
      return shell;
  }
}

/// The heading at the foot of a list over its completed tasks, with how many there are. Tapping it folds or unfolds them,
/// as TickTick does; the choice is kept on this device.
class _CompletedHeader extends ConsumerWidget {
  const _CompletedHeader({required this.count, required this.collapsed});

  /// The number of completed top-level tasks.
  final int count;
  final bool collapsed;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    return ListTile(
      key: const Key('completedHeader'),
      dense: true,
      leading: Icon(collapsed ? Icons.chevron_right : Icons.expand_more),
      title: Text('Completed', style: Theme.of(context).textTheme.titleSmall),
      trailing: Text('$count', key: const Key('completedCount'), style: TextStyle(color: muted)),
      onTap: () => ref.read(completedCollapsedProvider.notifier).toggle(),
    );
  }
}

class _TaskTile extends ConsumerStatefulWidget {
  const _TaskTile({
    super.key,
    required this.task,
    this.depth = 0,
    this.above,
    this.section,
    this.listId,
    this.moveUpBeforeId,
    this.canMoveDown = false,
    this.moveDownBeforeId,
    this.menu = true,
    this.shellHoldsPress = false,
    this.showList = false,
    this.collapsed = false,
  });

  final Task task;

  /// Whether the row names the task's list: in the smart lists, which gather tasks from every list.
  final bool showList;

  /// Whether this parent row's subtasks are collapsed on this device.
  final bool collapsed;

  /// Whether a [TaskDragShell] around the row can drag it. Then a long press is not the row's own: holding and moving
  /// drags, and holding and letting go selects (on a touch screen the shell does it, with a mouse see [MouseHold]).
  final bool shellHoldsPress;

  /// False in the smart lists, where a task has no section or place among its siblings to move to.
  final bool menu;

  /// How many levels the task is nested under a top-level task.
  final int depth;

  /// The id of the task shown directly above this one, or null when a heading or the list's start is above it.
  final String? above;

  /// The section the task is shown in, null when it is shown outside any section. A subtask is shown in its
  /// top-level task's section, whatever its own `section_id` says.
  final String? section;

  /// The list this row is shown in (null in smart lists and grouped/completed rows without manual order).
  final String? listId;
  final String? moveUpBeforeId;
  final bool canMoveDown;
  final String? moveDownBeforeId;

  @override
  ConsumerState<_TaskTile> createState() => _TaskTileState();
}

class _TaskTileState extends ConsumerState<_TaskTile> {
  bool _hovered = false;

  Task get task => widget.task;
  bool get showList => widget.showList;
  bool get collapsed => widget.collapsed;
  bool get shellHoldsPress => widget.shellHoldsPress;
  bool get menu => widget.menu;
  int get depth => widget.depth;
  String? get above => widget.above;
  String? get section => widget.section;
  String? get listId => widget.listId;
  String? get moveUpBeforeId => widget.moveUpBeforeId;
  bool get canMoveDown => widget.canMoveDown;
  String? get moveDownBeforeId => widget.moveDownBeforeId;

  bool get _done => task.status == TaskStatus.completed.value;

  Future<void> _toggle(BuildContext context, WidgetRef ref, bool done) {
    if (!kIsWeb && Platform.isAndroid) {
      unawaited(HapticFeedback.lightImpact());
    }
    return setStatusWithSubtasks(context, ref, task, done ? TaskStatus.completed : TaskStatus.open);
  }

  Future<void> _showContextMenu(BuildContext context, Offset globalPosition, List<PopupMenuEntry<String>> items) async {
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox?;
    if (overlay == null) return;
    final value = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(
        Rect.fromLTWH(globalPosition.dx, globalPosition.dy, 0, 0),
        Offset.zero & overlay.size,
      ),
      items: items,
    );
    if (value != null && context.mounted) {
      await _onMenu(context, ref, value);
    }
  }

  /// Makes this task a subtask of [parentId], or back to a top-level task when it is null. Its `section_id` is set to
  /// the section it is shown in, so an outdented task stays where it was rather than following a stale section.
  Future<void> _setParent(WidgetRef ref, String? parentId) async {
    await updateRow(ref, 'tasks', task.id, {'parent_id': parentId, 'section_id': section}, undo: 'Task moved');
  }

  /// A click on the row while a selection is under way: Shift picks the range from the last pick to this one, a plain
  /// click and Ctrl+click (which, as in TickTick, takes a picked task back out too) toggle it.
  void _pickInSelection(TaskSelection selection) {
    final hw = HardwareKeyboard.instance;
    final shift = hw.isShiftPressed && !hw.isAltPressed && !hw.isMetaPressed;
    if (shift) {
      selection.selectRange(task.id, [for (final t in ref.read(shownTasksProvider)) t.id]);
    } else {
      selection.toggle(task.id);
    }
  }

  /// A click on the row with no selection: the hold of a mouse picks the task, Ctrl+click picks it too (and a
  /// shift-click picks it), anything else opens it.
  void _tapRow(BuildContext context, WidgetRef ref, TaskSelection selection) {
    if (ref.read(mouseHoldProvider).take(task.id)) {
      selection.add(task.id);
      return;
    }
    final hw = HardwareKeyboard.instance;
    final ctrl = hw.isControlPressed && !hw.isAltPressed && !hw.isMetaPressed;
    final shift = hw.isShiftPressed && !hw.isAltPressed && !hw.isMetaPressed;
    if (ctrl || shift) {
      selection.add(task.id);
      return;
    }
    openTask(context, ref, task);
  }

  Future<void> _onMenu(BuildContext context, WidgetRef ref, String value) async {
    switch (value) {
      case 'select':
        ref.read(taskSelectionProvider.notifier).add(task.id);
      case 'section':
        await moveTaskToSection(context, ref, task);
      case 'list':
        await moveTaskToList(context, ref, task);
      case 'indent':
        await _setParent(ref, above);
      case 'outdent':
        await _setParent(ref, null);
      case 'skip':
        await skipTaskOccurrence(context, ref, task);
      case 'pin' || 'unpin':
        await changeWithUndo<void>(
          ref,
          value == 'pin' ? 'Task pinned' : 'Task unpinned',
          [(tab: 'tasks', id: task.id)],
          (writer) => setPinned(writer, task.id, value == 'pin', now: DateTime.now()),
        );
      case 'duplicate':
        final writer = await ref.read(localWriterProvider.future);
        final rows = await duplicateRows(writer, task.id);
        await changeWithUndo<List<RowRef>>(
          ref,
          'Task duplicated',
          rows,
          (writer) => duplicateTask(writer, task.id),
          created: (made) => made,
        );
      default:
        final target = postponeTargetOf(value);
        if (target != null) await postponeWithUndo(ref, [task], target);
    }
  }

  /// A left swipe: asks what to do with the task, and does it.
  Future<void> _swipeChoose(BuildContext context, WidgetRef ref, String? zone) async {
    final choice = await showSwipeChoices(context, task, now: DateTime.now(), zone: zone, canMove: menu && depth == 0);
    if (choice == null || !context.mounted) return;
    await runBulkAction(context, ref, [task], choice);
  }

  @override
  Widget build(BuildContext context) {
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    // The box is drawn in the priority's colour, as in TickTick; a done task's box keeps the theme's colour.
    final flag = _done ? null : priorityColor(Priority.of(task.priority));
    final tags = parseTags(task.tags);
    final zone = ref.watch(deviceZoneProvider).value;
    final headline = task.dates(zone).headline(DateTime.now());
    final selecting = ref.watch(selectingProvider);
    final picked = ref.watch(taskSelectionProvider.select((s) => s.contains(task.id)));
    final selection = ref.read(taskSelectionProvider.notifier);
    final listName = showList
        ? ref.watch(
            sidebarListsProvider.select((v) => v.value?.where((l) => l.id == task.listId).firstOrNull?.name),
          )
        : null;
    final checklist = ref.watch(checklistProgressProvider.select((v) => v.value?[task.id]));
    final subtasks = ref.watch(subtaskProgressProvider.select((progress) => progress[task.id]));
    final attachmentCount = ref.watch(attachmentCountsProvider.select((v) => v.value?[task.id] ?? 0));
    final actions = <PopupMenuEntry<String>>[
      if (canSkipOccurrence(task)) const PopupMenuItem(value: 'skip', child: Text('Skip this occurrence')),
      if (menu) ...[
        // A subtask is filed under its parent's section, so only a top-level task moves on its own.
        if (depth == 0) const PopupMenuItem(value: 'section', child: Text('Move to section')),
        if (depth == 0) const PopupMenuItem(value: 'list', child: Text('Move to list')),
        if (above != null && task.parentId != above) const PopupMenuItem(value: 'indent', child: Text('Indent')),
        if (task.parentId != null) const PopupMenuItem(value: 'outdent', child: Text('Outdent')),
      ],
      // Only an open top-level task can be pinned to the head of its list. A pin left on any task can be taken off.
      if (isPinned(task))
        const PopupMenuItem(value: 'unpin', child: Text('Unpin'))
      else if (depth == 0 && task.status == TaskStatus.open.value)
        const PopupMenuItem(value: 'pin', child: Text('Pin')),
      const PopupMenuItem(value: 'duplicate', child: Text('Duplicate')),
      ...postponeMenuEntries(task, now: DateTime.now(), zone: zone),
    ];
    final menuItems = <PopupMenuEntry<String>>[const PopupMenuItem(value: 'select', child: Text('Select')), ...actions];
    // A past due is red until the task is done or dropped; due today uses the accent colour.
    final overdue = (headline?.overdue ?? false) && task.status == TaskStatus.open.value;
    final isToday = headline != null && headline.days == 0 && task.status == TaskStatus.open.value;
    final primary = Theme.of(context).colorScheme.primary;
    final wide = MediaQuery.sizeOf(context).width >= kSidebarBreakpoint;
    final details = TaskRowDetails(
      taskId: task.id,
      date: headline == null ? null : headlineText(context, headline, durationMin: task.durationMin),
      dateColor: overdue ? Theme.of(context).colorScheme.error : (isToday ? primary : null),
      checklist: checklist,
      subtasks: subtasks,
      attachmentCount: attachmentCount,
      reminder: hasReminder(task),
      repeats: isRepeating(task),
      note: hasNote(task),
      listName: listName,
      tags: tags,
    );
    final scheme = Theme.of(context).colorScheme;
    final tile = AnimatedOpacity(
      opacity: _done ? 0.6 : 1.0,
      duration: const Duration(milliseconds: 180),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: BoxDecoration(
            border: Border(
              bottom: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.45), width: 0.5),
            ),
          ),
          child: ListTile(
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
              contentPadding: EdgeInsetsDirectional.only(start: 10 + 28.0 * depth, end: 8),
              selected:
                  picked || ref.watch(selectedTaskIdProvider) == task.id || ref.watch(keyboardTaskIdProvider) == task.id,
              selectedTileColor: primary.withValues(alpha: 0.12),
              hoverColor: scheme.surfaceContainerLow,
              // While a selection is under way the check box gives way to a tick that says whether the row is picked.
              leading: selecting
                  ? Padding(
                      padding: const EdgeInsets.all(12),
                      child: Icon(
                        picked ? Icons.check_circle : Icons.radio_button_unchecked,
                        key: Key('taskPick-${task.id}'),
                        color: picked ? primary : muted,
                      ),
                    )
                  : Checkbox(
                      key: Key('taskCheck-${task.id}'),
                      value: _done,
                      side: flag == null ? null : BorderSide(color: flag, width: 2),
                      onChanged: (v) {
                        final hw = HardwareKeyboard.instance;
                        if (hw.isControlPressed && !hw.isAltPressed && !hw.isMetaPressed) {
                          selection.add(task.id);
                        } else {
                          _toggle(context, ref, v ?? false);
                        }
                      },
                    ),
              title: Text(
                task.title.isEmpty ? '(untitled)' : task.title,
                // A row is two lines at most: the title has both only when there is nothing to say under it.
                maxLines: details.isEmpty ? 2 : 1,
                overflow: TextOverflow.ellipsis,
                style: _done
                    ? TextStyle(decoration: TextDecoration.lineThrough, color: muted)
                    : const TextStyle(fontWeight: FontWeight.w500),
              ),
              subtitle: details.isEmpty ? null : details,
              onTap: selecting
                  ? () => _pickInSelection(selection)
                  : () => _tapRow(context, ref, selection),
              // A long press picks a row that cannot be dragged. For one that can, see [shellHoldsPress].
              onLongPress: selecting || shellHoldsPress ? null : () => selection.add(task.id),
              trailing: selecting
                  ? null
                  : Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (_hovered && task.status == TaskStatus.open.value && !isToday)
                          IconButton(
                            key: Key('hoverToday-${task.id}'),
                            tooltip: 'Today',
                            visualDensity: VisualDensity.compact,
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                            icon: Icon(Icons.today_outlined, size: 17, color: muted),
                            onPressed: () => postponeWithUndo(ref, [task], PostponeTarget.today),
                          ),
                        if (_hovered && (isPinned(task) || (depth == 0 && task.status == TaskStatus.open.value)))
                          IconButton(
                            key: Key('hoverPin-${task.id}'),
                            tooltip: isPinned(task) ? 'Unpin' : 'Pin',
                            visualDensity: VisualDensity.compact,
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                            icon: Icon(
                              isPinned(task) ? Icons.push_pin : Icons.push_pin_outlined,
                              size: 17,
                              color: isPinned(task) ? primary : muted,
                            ),
                            onPressed: () => _onMenu(context, ref, isPinned(task) ? 'unpin' : 'pin'),
                          ),
                        if (!showList && (subtasks?.total ?? 0) > 0)
                          IconButton(
                            key: Key('fold-${task.id}'),
                            tooltip: collapsed ? 'Expand subtasks' : 'Collapse subtasks',
                            visualDensity: VisualDensity.compact,
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                            icon: Icon(collapsed ? Icons.chevron_right : Icons.expand_more, size: 20),
                            onPressed: () => ref.read(collapsedParentsProvider.notifier).toggle(task.id),
                          ),
                        AnimatedOpacity(
                          opacity: _hovered || !wide ? 1.0 : 0.0,
                          duration: const Duration(milliseconds: 120),
                          child: PopupMenuButton<String>(
                            key: Key('taskMenu-${task.id}'),
                            tooltip: 'Task options',
                            onSelected: (value) => _onMenu(context, ref, value),
                            itemBuilder: (_) => menuItems,
                          ),
                        ),
                      ],
                    ),
            ),
        ),
      ),
    );
    final customActions = <CustomSemanticsAction, VoidCallback>{
      if (!selecting && depth == 0 && listId != null && moveUpBeforeId != null)
        const CustomSemanticsAction(label: 'Move up'): () =>
            moveTaskTo(ref, task, listId: listId!, sectionId: section, beforeId: moveUpBeforeId),
      if (!selecting && depth == 0 && listId != null && canMoveDown)
        const CustomSemanticsAction(label: 'Move down'): () =>
            moveTaskTo(ref, task, listId: listId!, sectionId: section, beforeId: moveDownBeforeId),
      if (!selecting && depth == 0)
        const CustomSemanticsAction(label: 'Move to list'): () => moveTaskToList(context, ref, task),
    };
    Widget row = customActions.isNotEmpty
        ? Semantics(customSemanticsActions: customActions, child: tile)
        : tile;
    row = MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onSecondaryTapDown: selecting ? null : (d) => _showContextMenu(context, d.globalPosition, menuItems),
        child: row,
      ),
    );
    // Swipes are for a finger, on a row that is not being picked for a batch.
    if (selecting || !isTouchPlatform(context)) return row;
    return TaskSwipe(
      task: task,
      done: _done,
      onToggle: () => _toggle(context, ref, !_done),
      onChoose: () => _swipeChoose(context, ref, zone),
      child: row,
    );
  }
}

class _AddBar extends ConsumerStatefulWidget {
  const _AddBar({
    required this.listId,
    this.smart,
    this.defaultTag,
    this.fieldKey = const Key('addTaskField'),
    this.autofocus = false,
    this.onCreated,
    this.onOpenCreated,
  });

  /// The list on screen: where a task goes when its text names no list and no default list is configured.
  final String listId;
  final SmartList? smart;
  final String? defaultTag;
  final Key fieldKey;
  final bool autofocus;
  final VoidCallback? onCreated;
  final ValueChanged<Task>? onOpenCreated;

  @override
  ConsumerState<_AddBar> createState() => _AddBarState();
}

class _AddBarState extends ConsumerState<_AddBar> {
  final _controller = TextEditingController();
  final _focus = FocusNode();

  /// A chip's menu is open, which takes the keyboard focus off the field; the chips must stay until it closes.
  bool _chipMenuOpen = false;
  bool _listening = false;
  String _pendingNotes = '';

  @override
  void initState() {
    super.initState();
    // The preview under the field follows what is typed, and the chips come and go with the focus.
    _controller.addListener(() => setState(() {}));
    _focus.addListener(() => setState(() {}));
    // On a hardware keyboard the Inbox screen's shortcut guard swallows Enter before the text input sees it, so the
    // field handles it itself, ahead of that guard.
    _focus.onKeyEvent = _onKeyEvent;
    // A hotkey request that brought this bar on screen is answered once it is there.
    WidgetsBinding.instance.addPostFrameCallback((_) => _answerFocusRequest());
  }

  KeyEventResult _onKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (event.logicalKey != LogicalKeyboardKey.enter && event.logicalKey != LogicalKeyboardKey.numpadEnter) {
      return KeyEventResult.ignored;
    }
    final hw = HardwareKeyboard.instance;
    if (hw.isControlPressed || hw.isAltPressed || hw.isMetaPressed || hw.isShiftPressed) return KeyEventResult.ignored;
    // An Enter that confirms an IME composition belongs to the IME, not to the task.
    if (!_controller.value.composing.isCollapsed) return KeyEventResult.ignored;
    unawaited(_add());
    return KeyEventResult.handled;
  }

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  /// The quick-add hotkey or an incoming Android share asks for the keyboard focus and optional prefill.
  void _answerFocusRequest() {
    if (!mounted) return;
    final draft = ref.read(sharedDraftProvider.notifier).take();
    if (draft != null) {
      setState(() => _pendingNotes = draft.notes);
      _setText(draft.titleText);
      ref.read(quickAddRequestProvider.notifier).take();
      return;
    }
    if (ref.read(quickAddRequestProvider.notifier).take()) _focus.requestFocus();
    if (ref.read(voiceQuickAddRequestProvider.notifier).take()) {
      unawaited(_captureVoice());
    }
  }

  Future<void> _captureVoice() async {
    final voice = ref.read(voiceInputProvider);
    if (_listening || !voice.isSupported) return;
    setState(() => _listening = true);
    try {
      final spoken = await voice.captureSpeech();
      if (!mounted || spoken == null || spoken.trim().isEmpty) return;
      final current = _controller.text.trim();
      final next = current.isEmpty ? spoken.trim() : '$current ${spoken.trim()}';
      _setText(next);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    } finally {
      if (mounted) setState(() => _listening = false);
    }
  }

  QuickAddResult _parse(String text, String? zone) =>
      parseQuickAdd(text, now: TaskDates(zone: zone).wallOf(DateTime.now()), zone: zone);

  /// A chip changed the text: put it in the field with the cursor at the end, and keep the keyboard.
  void _setText(String text) {
    _controller.value = TextEditingValue(text: text, selection: TextSelection.collapsed(offset: text.length));
    _focus.requestFocus();
  }

  Future<void> _add({bool openDetails = false}) async {
    final text = _controller.text.trim();
    if (text.isEmpty) return;
    final notes = _pendingNotes;
    // Cleared first so a second tap or Enter cannot add the same task twice while the write is in flight; the
    // text is put back if the write fails, so nothing the user typed is lost.
    _controller.clear();
    if (notes.isNotEmpty) setState(() => _pendingNotes = '');
    String? missingList;
    Task? createdTask;
    try {
      final zone = await ref.read(deviceZoneProvider.future);
      final defaults = await ref.read(taskDefaultsProvider.future);
      final lists = await ref.read(sidebarListsProvider.future);
      final writer = await ref.read(localWriterProvider.future);
      final fallbackListId = resolveDefaultListId(defaults, lists, widget.listId);
      final created = await createQuickAddTask(
        writer,
        _parse(text, zone),
        fallbackListId: fallbackListId,
        defaultDay: defaultDueDay(defaults, TaskDates(zone: zone).wallOf(DateTime.now()), smart: widget.smart),
        defaultPriority: defaults.priority.value,
        defaultTag: widget.defaultTag,
        content: notes,
      );
      missingList = created.missingList;
      if (openDetails) {
        final db = ref.read(appDatabaseProvider);
        createdTask = await (db.select(db.tasks)..where((t) => t.id.equals(created.id))).getSingleOrNull();
      }
    } catch (e) {
      if (!mounted) return;
      if (_controller.text.isEmpty) _controller.text = text;
      if (notes.isNotEmpty && _pendingNotes.isEmpty) setState(() => _pendingNotes = notes);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not save the task: $e')));
      return;
    }
    ref.read(syncControllerProvider.notifier).requestSoon();
    if (missingList != null && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('There is no list called "$missingList", so the task was added to this list.')),
      );
    }
    if (openDetails && createdTask != null && mounted) {
      if (widget.onOpenCreated != null) {
        widget.onOpenCreated!(createdTask);
      } else {
        unawaited(openTask(context, ref, createdTask));
      }
      return;
    }
    // The field keeps the keyboard after a task, so the next one can be typed straight away.
    if (mounted) _focus.requestFocus();
    widget.onCreated?.call();
  }

  /// What the text will become, in a few words, or null when it is plain text or the device zone is not known yet
  /// (without it "today" could be the wrong day, so no preview is better than a wrong one).
  String? _previewText(String? zone) {
    final text = _controller.text.trim();
    if (text.isEmpty || zone == null) return null;
    final parsed = _parse(text, zone);
    if (!parsed.hasFields) return null;
    final parts = <String>[
      if (!parsed.dates.isEmpty)
        datesSummary(
          context,
          TaskDates(due: parsed.dates.due, allDay: parsed.dates.allDay, zone: zone),
          DateTime.now(),
        ),
      if (parsed.rrule != null) 'repeats',
      for (final tag in parsed.tags) '#$tag',
      if (parsed.listName != null) '^${parsed.listName}',
      if (parsed.priority != null && parsed.priority != 0) '${Priority.of(parsed.priority!).label} priority',
    ];
    return parts.join('  ·  ');
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(quickAddRequestProvider, (_, _) => WidgetsBinding.instance.addPostFrameCallback((_) => _answerFocusRequest()));
    ref.listen(voiceQuickAddRequestProvider, (_, _) => WidgetsBinding.instance.addPostFrameCallback((_) => _answerFocusRequest()));
    ref.listen(sharedDraftProvider, (_, next) {
      if (next != null) WidgetsBinding.instance.addPostFrameCallback((_) => _answerFocusRequest());
    });
    final zone = ref.watch(deviceZoneProvider).value;
    final voiceSupported = ref.watch(voiceInputProvider).isSupported;
    final preview = _previewText(zone);
    final scheme = Theme.of(context).colorScheme;
    final inlineCard = !widget.autofocus;
    final content = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_pendingNotes.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: InputChip(
              key: const Key('sharedNotesChip'),
              avatar: const Icon(Icons.link, size: 16),
              label: Text(_pendingNotes, maxLines: 1, overflow: TextOverflow.ellipsis),
              onDeleted: () => setState(() => _pendingNotes = ''),
            ),
          ),
        if (preview != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 2),
            child: Text(
              preview,
              key: const Key('quickAddPreview'),
              style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.primary),
            ),
          ),
        Row(
          // Keyed because the preview above and the chips below can both appear in one frame: without it the row,
          // and the field with its keyboard, would be built anew.
          key: const Key('addTaskRow'),
          children: [
            if (inlineCard) ...[
              Icon(Icons.add, size: 18, color: _focus.hasFocus ? scheme.primary : scheme.onSurfaceVariant),
              const SizedBox(width: 8),
            ],
            Expanded(
              child: TextField(
                key: widget.fieldKey,
                controller: _controller,
                focusNode: _focus,
                autofocus: widget.autofocus,
                textInputAction: TextInputAction.done,
                decoration: const InputDecoration(
                  hintText: 'Add a task: "call Sam fri 3pm #work !high"',
                  border: InputBorder.none,
                  isDense: true,
                  contentPadding: EdgeInsets.symmetric(vertical: 8),
                ),
                // Keeps focus after a submit, as on a hardware keyboard, and lets [onSubmitted] do the adding.
                onEditingComplete: () {},
                onSubmitted: (_) => _add(),
              ),
            ),
            if (voiceSupported)
              IconButton(
                key: const Key('voiceAddButton'),
                tooltip: 'Voice input',
                visualDensity: VisualDensity.compact,
                icon: Icon(_listening ? Icons.mic : Icons.mic_none_outlined),
                onPressed: _listening ? null : _captureVoice,
              ),
            IconButton(
              key: const Key('addTaskDetailsButton'),
              tooltip: 'Add and edit details',
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.more_horiz),
              onPressed: _controller.text.trim().isEmpty ? null : () => _add(openDetails: true),
            ),
            IconButton(
              key: const Key('addTaskButton'),
              tooltip: 'Add task',
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.add),
              onPressed: _add,
            ),
          ],
        ),
        // Only while the field is in use, so the bar is no taller the rest of the time.
        if (zone != null && (_focus.hasFocus || _controller.text.isNotEmpty || _chipMenuOpen))
          Padding(
            padding: const EdgeInsets.only(right: 8, top: 4),
            child: QuickAddChips(
              text: _controller.text,
              zone: zone,
              onEdit: _setText,
              onMenu: (open) => setState(() => _chipMenuOpen = open),
            ),
          ),
      ],
    );
    if (!inlineCard) {
      return SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
          child: content,
        ),
      );
    }
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 10, 16, 6),
      padding: const EdgeInsets.fromLTRB(12, 2, 4, 2),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: _focus.hasFocus ? scheme.primary : scheme.outlineVariant),
      ),
      child: content,
    );
  }
}
