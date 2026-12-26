import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/application/commit_graph/commit_node.dart';
import 'package:gitopen/application/git/branch_preview.dart';
import 'package:gitopen/application/git/git_actions_service.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/git/merge_outcome.dart';
import 'package:gitopen/application/git/repo_state_provider.dart';
import 'package:gitopen/application/operations/operations_notifier.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/settings/app_settings_notifier.dart';
import 'package:gitopen/domain/commits/commit_info.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/commits/commit_signature.dart';
import 'package:gitopen/domain/refs/branch.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/domain/status/repo_status.dart';
import 'package:gitopen/ui/commit_graph/commit_graph_panel.dart';
import 'package:gitopen/ui/commit_graph/commit_graph_providers.dart';
import 'package:gitopen/ui/commit_graph/commit_row.dart';
import 'package:gitopen/ui/common/app_context_menu.dart';
import 'package:gitopen/ui/git/git_actions_controller.dart';
import 'package:gitopen/ui/merge_preview/open_preview.dart';
import 'package:gitopen/ui/merge_preview/preview_card.dart';
import 'package:gitopen/ui/sidebar/branch_tree.dart';
import 'package:gitopen/ui/sidebar/branch_tree_view.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:gitopen/ui/working_copy/add_to_commit.dart';

import '../../_helpers/fake_settings_store.dart';
import '../../_helpers/hold_button.dart';
import '../../_helpers/operations.dart';
import '../../_helpers/restore_points.dart';

final _repo = RepoLocation(RepoId.newId(), 'unused', 'test');
final _head = CommitSha('b' * 40);
final _parent = CommitSha('a' * 40);
final _seen = HistoryState(
  worktree: 'unused',
  branch: 'refs/heads/main',
  head: _head,
);
const _author = 'Ada';

CommitInfo _commit(CommitSha sha, CommitSha parent, String summary) {
  final author = CommitSignature(_author, 'a@x.io', DateTime.utc(2026, 9));
  return CommitInfo(
    sha: sha,
    parentShas: [parent],
    author: author,
    committer: author,
    summary: summary,
    message: summary,
  );
}

class _Reads implements GitReadOperations {
  HistoryState history = _seen;
  Completer<HistoryState>? checking;
  bool replayable = true;

  @override
  Future<HistoryState> getHistory(RepoLocation repo) async =>
      checking?.future ?? history;

  @override
  Future<bool> canReplay(
    RepoLocation repo,
    CommitSha sha,
    HistoryState history,
  ) async => replayable;

  @override
  Future<String?> getCommitFullMessage(
    RepoLocation repo,
    CommitSha sha,
  ) async => 'original';

  @override
  Stream<CommitInfo> getCommits(RepoLocation repo, CommitQuery query) =>
      Stream.value(_commit(_head, _parent, 'tip'));

  @override
  Future<({String upstream, int commits})?> countPublished(
    RepoLocation repo,
    CommitSha onto,
    HistoryState history,
  ) async => null;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

class _Preview implements BranchPreviewReader {
  BranchPreview? shown;
  final checked = Completer<PreviewTips?>();
  int checks = 0;

  @override
  Stream<BranchPreview> foresee(RepoLocation repo, PreviewRequest request) =>
      shown?.request == request ? Stream.value(shown!) : const Stream.empty();

  @override
  Future<PreviewTips?> tips(RepoLocation repo, PreviewRequest request) {
    checks++;
    return checked.future;
  }
}

class _Actions implements GitActionsController {
  final merged = <String>[];

  @override
  Future<ActionResult> merge(
    RepoLocation repo,
    String ref,
    MergeStrategy strategy,
  ) async {
    merged.add(ref);
    return const ActionResult(ActionOutcome.success);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

/// Records the history each action was sent with.
class _Write implements GitWriteOperations {
  final List<(String, HistoryState)> sent = [];

  @override
  Future<GitResult<void>> checkHistory(
    RepoLocation r,
    HistoryState expected,
  ) async => const GitSuccess(null);

  @override
  Future<GitResult<List<String>>> rebasePaths(
    RepoLocation r,
    String onto,
    HistoryState expected, {
    required bool scripted,
  }) async => const GitSuccess([]);

  @override
  Future<GitResult<void>> reset(
    RepoLocation r,
    CommitSha to,
    ResetMode mode,
    HistoryState expected,
  ) async {
    sent.add(('${mode.name} ${to.value[0]}', expected));
    return const GitSuccess(null);
  }

  GitResult<RebaseOutcome> _sent(String what, HistoryState expected) {
    sent.add((what, expected));
    return const GitSuccess(RebaseUpToDate());
  }

  @override
  Future<GitResult<RebaseOutcome>> rebase(
    RepoLocation r,
    String upstream,
    HistoryState expected, {
    String? point,
    OnRebaseEnded? onEnded,
  }) async => _sent('rebase', expected);

  @override
  Future<GitResult<RebaseOutcome>> interactiveRebase(
    RepoLocation r,
    RebaseStart start,
    List<RebaseTodoEntry> plan, {
    String? point,
    OnRebaseEnded? onEnded,
  }) async => _sent('interactive', start.history);

  @override
  Future<GitResult<RebaseOutcome>> rewordCommit(
    RepoLocation r,
    CommitSha sha,
    String message,
    HistoryState expected, {
    String? point,
    OnRebaseEnded? onEnded,
  }) async => _sent('reword $message', expected);

  @override
  Future<GitResult<RebaseOutcome>> editAtCommit(
    RepoLocation r,
    CommitSha sha,
    HistoryState expected, {
    String? point,
    OnRebaseEnded? onEnded,
  }) async => _sent('edit', expected);

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

void main() {
  late _Reads reads;
  late _Write write;
  late _Preview preview;
  late ProviderContainer container;

  final branches = [
    Branch(
      name: 'main',
      fullName: 'refs/heads/main',
      isRemote: false,
      isCurrent: true,
      ahead: 0,
      behind: 0,
      tipSha: _head,
    ),
    Branch(
      name: 'other',
      fullName: 'refs/heads/other',
      isRemote: false,
      isCurrent: false,
      ahead: 0,
      behind: 0,
      tipSha: _parent,
    ),
  ];

  /// Like the shell, shows [child] only while its repository is the open one.
  Future<void> pump(
    WidgetTester tester,
    Widget child, {
    _Actions? actions,
  }) async {
    reads = _Reads();
    write = _Write();
    preview = _Preview();
    container = ProviderContainer(
      overrides: [
        gitReadOperationsProvider.overrideWithValue(reads),
        gitActionsServiceProvider.overrideWithValue(
          GitActionsService(
            write: write,
            restorePoints: FakeRestorePoints(),
            resolveProfile: (_) async => null,
            errorText: (error) => '$error',
          ),
        ),
        operationsProvider.overrideWith(
          (ref) => OperationsNotifier(InMemoryActivityLog()),
        ),
        repoStateProvider(
          _repo,
        ).overrideWith((ref) async => InProgressOp.none),
        bisectStateProvider(_repo).overrideWith((ref) async => null),
        repoStatusProvider(_repo).overrideWith(
          (ref) async => const RepoStatus(
            isDetached: false,
            isBare: false,
            currentBranch: 'main',
            entries: [],
          ),
        ),
        branchPreviewReaderProvider.overrideWithValue(preview),
        if (actions != null)
          gitActionsControllerProvider.overrideWithValue(actions),
        appSettingsProvider.overrideWith(
          (ref) => AppSettingsNotifier(FakeSettingsStore()),
        ),
        localBranchesProvider(_repo).overrideWith((ref) async => branches),
        branchesProvider(_repo).overrideWith((ref) async => branches),
        branchDivergenceProvider(_repo).overrideWith(
          (ref) async => const <String, ({int ahead, int behind})>{},
        ),
        commitGraphDataProvider(_repo).overrideWith(
          (ref) async => GraphData(
            [
              CommitNode(
                commit: _commit(_head, _parent, 'tip'),
                lane: 0,
                color: 0,
                topSegments: const [],
                bottomSegments: const [],
              ),
            ],
            const {},
            0,
            hasMore: false,
            headSha: _head,
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    container.read(activeWorkspaceIdProvider.notifier).state = _repo.id;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: ThemeData(
            extensions: [
              AppPalette.dark(),
              const AppSpacing.desktop(),
              const AppRadii.desktop(),
              const AppTypography.desktop(),
              const AppMotion.standard(),
            ],
          ),
          home: Scaffold(
            body: Consumer(
              builder: (_, ref, _) =>
                  ref.watch(activeWorkspaceIdProvider) == _repo.id
                  ? child
                  : const SizedBox(),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    // The test font is wider than the real one, so the rows of the menu
    // overflow in tests only.
    final original = FlutterError.onError;
    FlutterError.onError = (details) {
      if (details.exceptionAsString().contains('overflowed by')) return;
      original?.call(details);
    };
    addTearDown(() => FlutterError.onError = original);
  }

  Future<void> openMenu(WidgetTester tester, Finder row) async {
    await tester.tap(row, buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('More'));
    await tester.pumpAndSettle();
  }

  Future<void> openGraphMenu(WidgetTester tester) async {
    await pump(tester, CommitGraphPanel(repo: _repo));
    await openMenu(tester, find.byType(CommitRow));
  }

  Future<void> press(WidgetTester tester, String label) async {
    await tester.ensureVisible(find.text(label).last);
    await tester.tap(find.text(label).last);
    await tester.pumpAndSettle();
  }

  /// Presses the button that confirms the action that sends [sent].
  Future<void> confirmWith(
    WidgetTester tester,
    String label,
    String sent,
  ) async {
    if (!sent.startsWith('hard')) return press(tester, label);
    await holdToConfirm(tester, label);
    await tester.pumpAndSettle();
  }

  List<String?> errors() => [
    for (final op in container.read(operationsProvider)) op.errorMessage,
  ];

  // Menu entry, button that confirms it (null: it runs at once), what is sent.
  const actions = [
    ('Reword message…', 'OK', 'reword typed'),
    ('Edit (amend) here', 'Pause here', 'edit'),
    ('Undo last commit (soft reset)', 'Undo commit', 'soft a'),
    ('Reset (hard)', 'Reset', 'hard b'),
    ('Reset (soft)', null, 'soft b'),
    ('Reset (mixed)', null, 'mixed b'),
  ];

  for (final (item, confirm, sent) in actions) {
    testWidgets('$item is sent with the history the menu was opened on', (
      tester,
    ) async {
      await openGraphMenu(tester);
      // The repository moves on while the dialog is open.
      reads.history = HistoryState(worktree: 'unused', head: _parent);
      await press(tester, item);
      if (sent.startsWith('reword')) {
        await tester.enterText(find.byType(TextField).last, 'typed');
      }
      if (confirm != null) await confirmWith(tester, confirm, sent);
      expect(write.sent, [(sent, _seen)]);
    });

    if (confirm == null) continue;
    testWidgets('$item does nothing once another repository is open', (
      tester,
    ) async {
      await openGraphMenu(tester);
      await press(tester, item);
      if (sent.startsWith('reword')) {
        await tester.enterText(find.byType(TextField).last, 'typed');
      }
      container.read(activeWorkspaceIdProvider.notifier).state = RepoId.newId();
      await tester.pumpAndSettle();
      expect(find.byType(CommitGraphPanel), findsNothing);

      await confirmWith(tester, confirm, sent);
      expect(write.sent, isEmpty);
      expect(errors(), contains(historyChangedMessage));
      expect(
        errors().where((e) => e!.contains('typed')),
        hasLength(sent.startsWith('reword') ? 1 : 0),
      );
    });
  }

  testWidgets('Reword and Edit are off on a commit that cannot be '
      'replayed', (tester) async {
    await pump(tester, CommitGraphPanel(repo: _repo));
    reads.replayable = false;
    await openMenu(tester, find.byType(CommitRow));
    bool isOn(String label) => tester
        .widgetList<AppContextMenuRow>(find.byType(AppContextMenuRow))
        .singleWhere((row) => row.label == label)
        .enabled;
    expect(isOn('Reword message…'), isFalse);
    expect(isOn('Edit (amend) here'), isFalse);
    expect(isOn('Reset (hard)'), isTrue);
  });

  testWidgets('Undo is off when HEAD is no longer that commit', (
    tester,
  ) async {
    await pump(tester, CommitGraphPanel(repo: _repo));
    reads.history = HistoryState(
      worktree: 'unused',
      branch: 'refs/heads/main',
      head: _parent,
    );
    await openMenu(tester, find.byType(CommitRow));
    final undo = tester
        .widgetList<AppContextMenuRow>(find.byType(AppContextMenuRow))
        .singleWhere((row) => row.label == 'Undo last commit (soft reset)');
    expect(undo.enabled, isFalse);
  });

  Widget sidebar() => CustomScrollView(
    slivers: [BranchTreeView(nodes: BranchTree.build(branches), repo: _repo)],
  );

  testWidgets('sidebar: an interactive rebase checks the repository and the '
      'history', (tester) async {
    for (final moved in [false, true]) {
      await pump(tester, sidebar());
      await openMenu(tester, find.text('other'));
      await press(tester, 'Interactive rebase onto this…');
      reads.history = HistoryState(worktree: 'unused', head: _parent);
      if (moved) {
        container.read(activeWorkspaceIdProvider.notifier).state =
            RepoId.newId();
        await tester.pumpAndSettle();
      }
      await press(tester, 'Start rebase');
      expect(write.sent, moved ? isEmpty : [('interactive', _seen)]);
      expect(errors().contains(historyChangedMessage), moved);
      await tester.pumpWidget(const SizedBox());
    }
  });

  for (final change in [
    'Escape',
    'rebase',
    'strategy',
    'reopen',
    'close during history',
    'unchanged',
  ]) {
    testWidgets('confirming a preview waits for reads: $change', (
      tester,
    ) async {
      final actions = _Actions();
      await pump(tester, CommitGraphPanel(repo: _repo), actions: actions);
      const request = PreviewRequest(
        action: PreviewAction.merge,
        source: PreviewEnd.local('other'),
        target: PreviewEnd.local('main'),
      );
      final tips = PreviewTips(source: _parent, target: _head, head: _head);
      preview.shown = BranchPreview(
        request: request,
        tips: tips,
        result: PreviewResult.fastForward,
        conflicts: const NoConflicts(),
      );
      final provider = openPreviewProvider(_repo.id);
      final cards = container.read(provider.notifier)..open(request);
      await tester.pumpAndSettle();
      final card = tester.widget<PreviewCard>(find.byType(PreviewCard));
      card.onConfirm(card.preview.requireValue);
      expect(preview.checks, 1);
      switch (change) {
        case 'Escape':
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          expect(container.read(provider), isNull);
        case 'rebase':
          cards.act(PreviewAction.rebase);
        case 'strategy':
          cards.mergeBy(MergeStrategy.squash);
        case 'reopen':
          cards
            ..close()
            ..open(request);
        case 'close during history':
          reads.checking = Completer();
      }
      final after = container.read(provider);
      preview.checked.complete(tips);
      await tester.pump();
      if (reads.checking case final checking?) {
        expect(container.read(provider), same(after));
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        checking.complete(_seen);
        await tester.pump();
      }
      final confirmed = change == 'unchanged';
      expect(actions.merged, confirmed ? [request.source.ref] : isEmpty);
      expect(
        container.read(provider),
        confirmed || reads.checking != null ? isNull : same(after),
      );
    });
  }

  testWidgets('reopening an addition while staging cancels confirmation', (
    tester,
  ) async {
    await pump(tester, AdditionCard(repo: _repo));
    final request = PreviewRequest(
      action: PreviewAction.addTo,
      source: const PreviewEnd.head(),
      target: PreviewEnd.commit(_parent),
    );
    preview.shown = BranchPreview(
      request: request,
      tips: PreviewTips(source: _head, target: _parent, head: _head),
      result: PreviewResult.rewritten,
      conflicts: const NoConflicts(),
    );
    final provider = openAdditionProvider(_repo.id);
    final cards = container.read(provider.notifier)..open(request);
    await tester.pumpAndSettle();
    final card = tester.widget<PreviewCard>(find.byType(PreviewCard));
    card.onConfirm(card.preview.requireValue);
    cards
      ..close()
      ..open(request);
    final reopened = container.read(provider);
    await tester.pump();
    expect(preview.checks, 0);
    expect(container.read(provider), same(reopened));
  });

  testWidgets('to merge or to rebase, the menus open the preview', (
    tester,
  ) async {
    const main = PreviewEnd.local('main');
    const other = PreviewEnd.local('other');
    final commit = PreviewEnd.commit(_head);
    for (final (view, row, item, action, source, target) in [
      (
        sidebar(),
        find.text('other'),
        'Merge or move…',
        PreviewAction.merge,
        other,
        main,
      ),
      (
        sidebar(),
        find.text('other'),
        'Merge into current',
        PreviewAction.merge,
        other,
        main,
      ),
      (
        sidebar(),
        find.text('other'),
        'Rebase current onto this',
        PreviewAction.rebase,
        main,
        other,
      ),
      (
        sidebar(),
        find.text('main'),
        'Merge or move…',
        PreviewAction.merge,
        main,
        other,
      ),
      (
        CommitGraphPanel(repo: _repo),
        find.byType(CommitRow),
        'Merge into current',
        PreviewAction.merge,
        commit,
        main,
      ),
      (
        CommitGraphPanel(repo: _repo),
        find.byType(CommitRow),
        'Rebase current onto this',
        PreviewAction.rebase,
        main,
        commit,
      ),
    ]) {
      await pump(tester, view);
      await openMenu(tester, row);
      await press(tester, item);
      final open = container.read(openPreviewProvider(_repo.id))!;
      expect(
        open.request,
        PreviewRequest(action: action, source: source, target: target),
      );
      expect(open.chooses, isTrue);
      expect(write.sent, isEmpty);
      await tester.pumpWidget(const SizedBox());
    }
  });
}
