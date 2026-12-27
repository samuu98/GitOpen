import 'dart:async';

import 'package:bitsdojo_window/bitsdojo_window.dart';
import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/application/main_view_provider.dart';
import 'package:gitopen/application/operations/running_operation.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/settings/settings_open_provider.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/auto_refresh/repo_auto_refresh_scope.dart';
import 'package:gitopen/ui/command_palette/command_palette.dart';
import 'package:gitopen/ui/commit_graph/commit_graph_search_field.dart';
import 'package:gitopen/ui/common/page_list.dart';
import 'package:gitopen/ui/dialogs/branch_create_dialog.dart';
import 'package:gitopen/ui/git/git_actions_controller.dart';
import 'package:gitopen/ui/git/undo_actions.dart';
import 'package:gitopen/ui/operations/activity_panel.dart';
import 'package:gitopen/ui/operations/blocking_overlay.dart';
import 'package:gitopen/ui/operations/toast_overlay.dart';
import 'package:gitopen/ui/repositories/repositories_page.dart';
import 'package:gitopen/ui/repositories/repositories_providers.dart';
import 'package:gitopen/ui/settings/settings_page.dart';
import 'package:gitopen/ui/shell/branch_drawer.dart';
import 'package:gitopen/ui/shell/refresh_shown.dart';
import 'package:gitopen/ui/shell/repo_body.dart';
import 'package:gitopen/ui/shell/repo_selector.dart';
import 'package:gitopen/ui/shell/shell_body.dart';
import 'package:gitopen/ui/shell/side_rail.dart';
import 'package:gitopen/ui/shell/top_bar.dart';
import 'package:gitopen/ui/status_bar/status_bar.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:gitopen/ui/toolbar/git_toolbar.dart';
import 'package:gitopen/ui/toolbar/stash_dropdown.dart';
import 'package:gitopen/ui/welcome/welcome_screen.dart';
import 'package:gitopen/ui/working_copy/commit_box.dart';

/// A held key must not toggle Amend back or start another operation.
class _SinglePress extends LogicalKeySet {
  _SinglePress(LogicalKeySet binding) : super.fromSet(binding.keys);

  @override
  bool accepts(KeyEvent event, HardwareKeyboard state) =>
      event is KeyDownEvent && super.accepts(event, state);
}

/// The window: bar, rail, content and foot, with the shortcuts of the app.
class Shell extends ConsumerStatefulWidget {
  const Shell({super.key});

  @override
  ConsumerState<Shell> createState() => _ShellState();
}

class _ShellState extends ConsumerState<Shell> {
  /// Keeps the bar and the rail when the first repository opens and the scope
  /// of its refresh comes around them: the selector would stay dead.
  final GlobalKey _frame = GlobalKey();
  final _freeFoot = ValueNotifier<Rect?>(null);

  /// Around the page, to know what in it can have the focus.
  final FocusNode _page = FocusNode(
    debugLabel: 'page',
    canRequestFocus: false,
    skipTraversal: true,
  );

  /// The view whose list is to have the focus once it is there.
  MainView? _awaited;
  bool _looks = false;

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onAnyKey);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onAnyKey);
    _page.dispose();
    _freeFoot.dispose();
    super.dispose();
  }

  /// Who presses a key goes on from where they are.
  bool _onAnyKey(KeyEvent event) {
    if (event is KeyDownEvent) _awaited = null;
    return false;
  }

  /// Shows [view] from the keyboard, with the focus on its list. That may come
  /// much later: the focus goes to it then, unless the person pressed a key,
  /// moved the focus or left the page.
  void _goTo(MainView view) {
    showView(ref, view);
    // Leaving the shell scope itself would also leave its shortcuts.
    final focus = FocusManager.instance.primaryFocus;
    if (focus != _page.enclosingScope) focus?.unfocus();
    _awaited = view;
    WidgetsBinding.instance.ensureVisualUpdate();
    _lookAfterFrame();
  }

  void _lookAfterFrame() {
    if (_looks) return;
    _looks = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _looks = false;
      if (!mounted || _awaited == null) return;
      if (_look()) {
        _awaited = null;
      } else {
        // A list that comes makes a frame.
        _lookAfterFrame();
      }
    });
  }

  /// Whether there is nothing more to wait for.
  bool _look() {
    if (ref.read(mainViewProvider) != _awaited ||
        ref.read(settingsOpenProvider) ||
        !(ModalRoute.of(context)?.isCurrent ?? true)) {
      return true;
    }
    final now = FocusManager.instance.primaryFocus;
    // The page, or the person, put it somewhere.
    if (now != null && now is! FocusScopeNode) {
      _showKeys(now);
      return true;
    }
    final list = ListFocusNode.under(_page);
    if (list == null) return false;
    list.requestFocus();
    _showKeys(list);
    return true;
  }

  /// For a page that shows its own ring, and not before a key.
  static void _showKeys(FocusNode? node) {
    final at = node?.context;
    if (at != null) Actions.maybeInvoke(at, const ShowKeysIntent());
  }

  /// Opens the command palette and runs the chosen command with the Shell's
  /// own (live) context + ref, so actions outlive the dismissed palette.
  Future<void> _openCommandPalette() async {
    final cmd = await CommandPalette.show(context);
    if (cmd == null || !mounted) return;
    await cmd.run(context, ref);
  }

  /// Whether nothing is over the window and nothing runs.
  bool _canUndo() =>
      (ModalRoute.of(context)?.isCurrent ?? true) &&
      !ref.read(repoPopoverProvider).isShowing &&
      !ref.read(busyProvider).isBusy &&
      !ref
          .read(operationsProvider)
          .any((op) => op.status == OperationStatus.running);

  /// What the shortcuts do, by their name in the settings.
  Map<String, VoidCallback> _shortcuts(RepoLocation? repo) => {
    'openRepoSelector': ref.read(repoPopoverProvider).toggle,
    'openSettings': () => ref
        .read(settingsOpenProvider.notifier)
        .update((settingsOpen) => !settingsOpen),
    'commandPalette': () => unawaited(_openCommandPalette()),
    'viewHistory': () => _goTo(MainView.graph),
    'viewActivity': () => _goTo(MainView.activity),
    'viewRepositories': () => _goTo(MainView.repositories),
    if (repo != null) ...{
      if (!ref.watch(settingsOpenProvider) &&
          ref.watch(mainViewProvider) != MainView.repositories) ...{
        'undo': () => unawaited(
          ref.read(undoActionsProvider).undoLatest(context, repo),
        ),
        'redo': () => unawaited(
          ref.read(undoActionsProvider).redoLatest(context, repo),
        ),
      },
      'commit': () => askToCommit(ref, repo),
      'commitAndPush': () => askToCommit(ref, repo, thenPush: true),
      'focusMessage': () => focusCommitMessage(ref, repo),
      'amend': () => focusCommitMessage(ref, repo, amend: true),
      'push': () => unawaited(SyncActions(context, ref).push(repo)),
      'pull': () => unawaited(SyncActions(context, ref).pull(repo)),
      'stash': () => unawaited(StashActions(context, ref).stashSave(repo)),
      'newBranch': () => unawaited(BranchCreateDialog.show(context, repo)),
      // Through the shared git-actions controller, so it gets the same
      // progress + auth-retry as the menu's Fetch.
      'fetch': () => unawaited(
        ref.read(gitActionsControllerProvider).fetch(context, repo),
      ),
      'refresh': () => refreshShown(ref, repo),
      'searchCommits': () => focusCommitSearch(ref),
      'viewChanges': () => _goTo(MainView.changes),
      if (isOnGitHub(ref, repo))
        'viewPullRequests': () => _goTo(MainView.github),
      if (usesLfs(ref, repo)) 'viewLfs': () => _goTo(MainView.lfs),
      'toggleBranches': () => toggleBranchDrawer(ref),
      'showStashes': () => showStashes(ref),
    },
    if (ref.watch(mainViewProvider) == MainView.repositories &&
        !ref.watch(settingsOpenProvider))
      'refresh': () => ref.read(repositoryGlancesProvider.notifier).readAll(),
  };

  @override
  Widget build(BuildContext context) {
    ref.listen(operationsProvider, (before, now) {
      final switcher = ref.read(repoPopoverProvider);
      if (!switcher.isShowing && !ref.read(branchDrawerOpenProvider)) return;
      bool error(RunningOperation op) =>
          !op.quiet && op.status == OperationStatus.failed;
      final previous = before?.where(error).map((op) => op.id).toSet();
      if (!now.where(error).any((op) => previous?.contains(op.id) != true)) {
        return;
      }
      switcher.hide();
      if (!ref.read(appSettingsProvider).branchDrawerPinned) {
        ref.read(branchDrawerRequestProvider.notifier).state = false;
      }
    });
    final activeId = ref.watch(activeWorkspaceIdProvider);
    final workspaces = ref.watch(workspaceManagerProvider);
    final repo = activeId == null
        ? null
        : workspaces
              .firstWhereOrNull((w) => w.location.id == activeId)
              ?.location;
    final shellBody = shellBodyFor(
      settingsOpen: ref.watch(settingsOpenProvider),
      hasActiveRepo: repo != null,
    );
    final view = ref.watch(mainViewProvider);
    final bindings = ref.watch(
      appSettingsProvider.select((s) => s.keybindings),
    );
    final palette = AppPalette.of(context);

    final frame = Column(
      key: _frame,
      children: [
        TopBar(repo: repo),
        Expanded(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SideRail(repo: repo),
              Expanded(
                child: Focus(
                  focusNode: _page,
                  child: ColoredBox(
                    color: palette.bg1,
                    // Settings must win over the empty/welcome state, else a
                    // catalog with no repos makes the Settings button
                    // unreachable.
                    child: switch (shellBody) {
                      ShellBody.settings => const SettingsPage(),
                      ShellBody.welcome when view == MainView.activity =>
                        const ActivityPanel(),
                      ShellBody.welcome when view == MainView.repositories =>
                        const RepositoriesPage(),
                      ShellBody.welcome => const WelcomeScreen(),
                      ShellBody.repo => BranchDrawer(
                        repo: repo!,
                        // Not inside the body, whose banner speaks of one
                        // repository.
                        child: view == MainView.repositories
                            ? const RepositoriesPage()
                            : RepoBody(repo: repo),
                      ),
                    },
                  ),
                ),
              ),
            ],
          ),
        ),
        StatusBar(repo: repo, onFreeSpace: (space) => _freeFoot.value = space),
      ],
    );

    return CallbackShortcuts(
      bindings: {
        for (final MapEntry(key: action, value: run) in _shortcuts(
          repo,
        ).entries)
          if (bindings[action] case final keys?)
            if (action == 'undo' || action == 'redo')
              UndoActivator(keys, enabled: _canUndo): run
            else if (const {
              'push',
              'pull',
              'fetch',
              'stash',
              'newBranch',
              'amend',
              'focusMessage',
            }.contains(action))
              _SinglePress(keys): run
            else
              keys: run,
      },
      // A scope, not a node: the shortcuts keep working after a field lets the
      // focus go.
      child: FocusScope(
        autofocus: true,
        onKeyEvent: (_, event) {
          const help = CharacterActivator('?', includeRepeats: false);
          if (!help.accepts(event, HardwareKeyboard.instance) ||
              FocusManager.instance.primaryFocus?.context
                      ?.findAncestorStateOfType<EditableTextState>() !=
                  null) {
            return KeyEventResult.ignored;
          }
          openSettingsSection(ref, SettingsSectionId.keybindings);
          return KeyEventResult.handled;
        },
        child: Scaffold(
          backgroundColor: palette.bg1,
          body: WindowBorder(
            color: palette.border,
            width: 1,
            child: Stack(
              children: [
                if (repo == null)
                  frame
                else
                  RepoAutoRefreshScope(
                    repo: repo,
                    visible: shellBody == ShellBody.repo,
                    child: frame,
                  ),
                ValueListenableBuilder(
                  valueListenable: _freeFoot,
                  builder: (_, space, _) => ToastOverlay(freeSpace: space),
                ),
                const BlockingOverlay(),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
