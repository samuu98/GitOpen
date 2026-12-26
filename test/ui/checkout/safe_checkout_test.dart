import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/git_actions_service.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/operations/operations_notifier.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/commits/commit_info.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/commits/commit_signature.dart';
import 'package:gitopen/domain/files/file_tree_entry.dart';
import 'package:gitopen/domain/refs/stash.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/domain/status/repo_status.dart';
import 'package:gitopen/domain/status/working_file_entry.dart';
import 'package:gitopen/ui/checkout/safe_checkout.dart';
import 'package:gitopen/ui/common/hold_button.dart';
import 'package:gitopen/ui/dialogs/checkout_changes_dialog.dart';
import 'package:gitopen/ui/git/git_actions_controller.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

import '../../_helpers/hold_button.dart';
import '../../_helpers/operations.dart';
import '../../_helpers/restore_points.dart';
import '../../_helpers/screenshot.dart';

const _repo = RepoLocation(RepoId('repo'), 'unused', 'repo');

final _selection = DiscardSelection(
  head: 'head',
  restored: {for (var i = 0; i < 12; i++) 'docs/edited$i.txt': 'old'},
  deleted: const {'new/one.txt': 'a', 'new/two.txt': 'b'},
);

class _Read implements GitReadOperations {
  _Read([this.entries = const [_edited]]);

  static const _edited = WorkingFileEntry(
    path: 'docs/edited.txt',
    indexState: WorkingFileState.unmodified,
    workingTreeState: WorkingFileState.modified,
  );

  final List<WorkingFileEntry> entries;
  bool exists = true;
  final List<String> checked = [];

  @override
  Stream<CommitInfo> getCommits(RepoLocation repo, CommitQuery query) {
    expect(query.refSpec, 'refs/heads/docs');
    final who = CommitSignature('Ada', 'ada@example.com', DateTime(2026));
    return Stream.value(
      CommitInfo(
        sha: CommitSha('d' * 40),
        parentShas: const [],
        author: who,
        committer: who,
        summary: 'Docs',
        message: 'Docs',
      ),
    );
  }

  @override
  Future<List<FileTreeEntry>> getFileTree(
    RepoLocation repo,
    CommitSha sha,
    String path, {
    bool recursive = false,
  }) async => [
    for (final path in ['docs/guide.txt', 'notes'])
      FileTreeEntry(
        name: path.split('/').last,
        fullPath: path,
        kind: FileTreeKind.blob,
      ),
  ];

  @override
  Future<bool> commitExists(RepoLocation repo, String ref) async {
    checked.add(ref);
    return exists;
  }

  @override
  Future<List<Stash>> getStashes(RepoLocation repo) async => [
    Stash(
      index: 0,
      sha: CommitSha('5' * 40),
      message: 'On main: Auto-stash before checkout to docs',
      createdAt: DateTime(2026),
    ),
  ];

  @override
  Future<RepoStatus> getStatus(RepoLocation repo) async =>
      RepoStatus(isDetached: false, isBare: false, entries: entries);

  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError();
}

class _Write implements GitWriteOperations {
  List<String> undiscardable = const [];
  PullRequestCheckout? pullRequest;

  @override
  Future<GitResult<List<String>>> undiscardablePaths(RepoLocation r) async =>
      GitSuccess(undiscardable);

  @override
  Future<GitResult<DiscardSelection>> selectDiscard(RepoLocation r) async =>
      GitSuccess(_selection);

  @override
  Future<GitResult<PullRequestCheckout>> resolvePullRequest(
    RepoLocation r,
    String fetched,
    int number,
  ) async => GitSuccess(pullRequest!);

  @override
  dynamic noSuchMethod(Invocation i) =>
      fail('Unexpected write: ${i.memberName}');
}

class _Actions implements GitActionsController {
  final calls = <Object?>[];
  ActionResult result = const ActionResult(ActionOutcome.success);
  ActionResult? refusal;

  /// What a checkout waits for, if anything.
  Completer<void>? answer;

  @override
  Future<ActionResult> fetchPullRequest(
    BuildContext context,
    RepoLocation repo,
    int number,
  ) async => const ActionResult(ActionOutcome.success);

  @override
  Future<ActionResult> checkoutPullRequest(
    RepoLocation repo,
    PullRequestCheckout request, {
    DiscardSelection? discard,
    Future<bool> Function(List<String> files)? confirmUncovered,
  }) async {
    calls.add((request.branch, discard));
    return result;
  }

  @override
  Future<ActionResult> checkout(
    RepoLocation repo,
    String ref, {
    bool detach = false,
    DiscardSelection? discard,
    Future<bool> Function(List<String> files)? confirmUncovered,
  }) async {
    calls.add((ref, discard));
    await answer?.future;
    final refused = refusal;
    refusal = null;
    return refused ?? result;
  }

  @override
  Future<ActionResult> stashSave(
    RepoLocation repo,
    String message, {
    bool includeUntracked = false,
    List<String> paths = const [],
  }) async {
    calls.add('stash');
    await stashed?.future;
    return const ActionResult(ActionOutcome.success);
  }

  /// What a stash waits for, if anything.
  Completer<void>? stashed;

  @override
  Future<ActionResult> stashPop(
    BuildContext context,
    RepoLocation repo,
    Stash stash,
  ) async {
    calls.add('pop ${stash.message}');
    return const ActionResult(ActionOutcome.success);
  }

  @override
  Future<ActionResult> restorePoint(
    RepoLocation repo,
    String id, {
    bool Function()? shownByCaller,
  }) async {
    calls.add(id);
    return const ActionResult(ActionOutcome.success);
  }

  @override
  dynamic noSuchMethod(Invocation i) =>
      fail('Unexpected action: ${i.memberName}');
}

void main() {
  setUpAll(loadAppFonts);

  late _Write writes;
  late _Actions actions;
  late OperationsNotifier operations;
  late _Read reads;

  setUp(() {
    reads = _Read();
    writes = _Write();
    actions = _Actions();
  });

  /// Runs [open] from a button in a small window with large text.
  Future<void> start(
    WidgetTester tester,
    Future<bool> Function(BuildContext context, WidgetRef ref) open,
  ) async {
    await tester.binding.setSurfaceSize(const Size(640, 400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          gitReadOperationsProvider.overrideWithValue(reads),
          gitWriteOperationsProvider.overrideWithValue(writes),
          gitActionsControllerProvider.overrideWithValue(actions),
          gitActionsServiceProvider.overrideWithValue(
            GitActionsService(
              write: writes,
              restorePoints: FakeRestorePoints(),
              resolveProfile: (_) async => null,
              errorText: (error) => '$error',
            ),
          ),
          operationsProvider.overrideWith(
            (ref) => operations = OperationsNotifier(InMemoryActivityLog()),
          ),
        ],
        child: MaterialApp(
          theme: ThemeData(extensions: [AppPalette.dark()]),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: const TextScaler.linear(1.3)),
            child: child!,
          ),
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) => TextButton(
                onPressed: () => open(context, ref),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, String label) async {
    await tester.tap(find.text(label));
    await tester.pumpAndSettle();
  }

  Future<bool> toDocs(BuildContext context, WidgetRef ref) =>
      safeCheckout(context: context, ref: ref, repo: _repo, targetRef: 'docs');

  Future<bool> toPullRequest(BuildContext context, WidgetRef ref) =>
      checkoutPullRequest(context: context, ref: ref, repo: _repo, number: 7);

  WorkingFileEntry entry(String path, WorkingFileState state) =>
      WorkingFileEntry(
        path: path,
        indexState: WorkingFileState.unmodified,
        workingTreeState: state,
      );

  testWidgets('the question names the files, and Enter keeps them', (
    tester,
  ) async {
    reads = _Read([
      for (var i = 1; i <= 13; i++)
        entry('src/f$i.txt', WorkingFileState.modified),
    ]);
    await start(tester, toDocs);
    expect(find.textContaining('changes in 13 files:'), findsOneWidget);
    expect(find.textContaining('src/f10.txt\nand 3 more'), findsOneWidget);
    expect(find.textContaining('src/f11.txt'), findsNothing);
    // Discard is the far one, not between the two that lose nothing.
    double at(String label) => tester.getCenter(find.text(label)).dx;
    expect(
      at(HoldButton.heldLabel('Discard')),
      lessThan(at('Cancel')),
    );
    expect(at('Stash'), lessThan(at('Keep & switch')));
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(actions.calls, [('docs', null)]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('when git refuses to keep the changes, the question comes back '
      'with the files in the way and what works', (tester) async {
    actions.refusal = const ActionResult(
      ActionOutcome.failed,
      message: 'Checkout failed: error: Your local changes',
      severity: MessageSeverity.error,
      inTheWay: ['docs/edited.txt'],
    );
    await start(tester, toDocs);
    await tap(tester, 'Keep & switch');
    expect(find.byType(CheckoutChangesDialog), findsOneWidget);
    expect(
      find.textContaining('different on "docs".\ndocs/edited.txt\n'),
      findsOneWidget,
    );
    expect(find.textContaining('Nothing has moved.'), findsOneWidget);
    expect(find.text('Keep & switch'), findsNothing);
    expect(find.text(HoldButton.heldLabel('Discard')), findsOneWidget);
    expect(actions.calls, [('docs', null)]);

    // Stash is the main button.
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(actions.calls, [('docs', null), 'stash', ('docs', null)]);
    expect(find.byType(CheckoutChangesDialog), findsNothing);
    expect(tester.takeException(), isNull);
  });

  const failed = ActionResult(
    ActionOutcome.failed,
    message: 'Checkout failed: the disk is full',
    severity: MessageSeverity.error,
  );

  testWidgets('a switch that fails after the stash offers the changes back', (
    tester,
  ) async {
    actions.result = failed;
    await start(tester, toDocs);
    await tap(tester, 'Stash');
    expect(actions.calls, ['stash', ('docs', null)]);
    expect(find.text('Bring back your changes?'), findsOneWidget);
    expect(
      find.textContaining('The switch to "docs" did not happen'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    await tap(tester, 'Bring back');
    expect(
      actions.calls.last,
      'pop On main: Auto-stash before checkout to docs',
    );
  });

  testWidgets('and says where they are when nobody can be asked any more', (
    tester,
  ) async {
    actions.stashed = Completer<void>();
    await start(tester, toDocs);
    await tap(tester, 'Stash');
    unawaited(
      tester
          .state<NavigatorState>(find.byType(Navigator))
          .pushReplacement(
            MaterialPageRoute<void>(builder: (_) => const SizedBox()),
          ),
    );
    await tester.pumpAndSettle();
    actions.stashed!.complete();
    await tester.pumpAndSettle();
    expect(actions.calls, ['stash']);
    expect(operations.state.single.repo, _repo);
    expect(
      operations.state.single.errorMessage,
      'The switch to "docs" did not happen. Your changes are in the stash '
      '"Auto-stash before checkout to docs".',
    );
  });

  testWidgets('a file that git ignores stops the switch before a stash that '
      'would leave it there', (tester) async {
    actions.refusal = const ActionResult(
      ActionOutcome.failed,
      message: 'Checkout failed: error: untracked files',
      severity: MessageSeverity.error,
      inTheWay: ['docs/edited.txt', '.env'],
    );
    await start(tester, toDocs);
    await tap(tester, 'Keep & switch');
    expect(find.byType(CheckoutChangesDialog), findsNothing);
    expect(actions.calls, [('docs', null)]);
    expect(
      operations.state.single.errorMessage,
      'Nothing has moved. "docs" has its own copy of this file, which would '
      'replace what is here:\n.env\nMove or rename it first.',
    );
  });

  testWidgets('a refusal is told also when the view that asked is gone', (
    tester,
  ) async {
    actions
      ..refusal = const ActionResult(
        ActionOutcome.failed,
        message: 'Checkout failed: error: Your local changes',
        severity: MessageSeverity.error,
        inTheWay: ['docs/edited.txt'],
      )
      ..answer = Completer<void>();
    await start(tester, toDocs);
    await tap(tester, 'Keep & switch');
    unawaited(
      tester
          .state<NavigatorState>(find.byType(Navigator))
          .pushReplacement(
            MaterialPageRoute<void>(builder: (_) => const SizedBox()),
          ),
    );
    await tester.pumpAndSettle();
    actions.answer!.complete();
    await tester.pumpAndSettle();
    expect(find.byType(CheckoutChangesDialog), findsNothing);
    expect(
      operations.state.single.errorMessage,
      'Checkout failed: error: Your local changes',
    );
  });

  testWidgets('new files that the branch has no place for are not a question', (
    tester,
  ) async {
    reads = _Read([
      entry('new.txt', WorkingFileState.untracked),
      entry('drafts/', WorkingFileState.untracked),
    ]);
    await start(tester, toDocs);
    expect(find.byType(CheckoutChangesDialog), findsNothing);
    expect(actions.calls, [('docs', null)]);
  });

  // The last one is a folder where the branch has a file.
  for (final path in ['docs/guide.txt', 'Docs/', 'notes/today.txt']) {
    testWidgets('a new $path in the way of the branch is asked about', (
      tester,
    ) async {
      reads = _Read([
        entry('new.txt', WorkingFileState.untracked),
        entry(path, WorkingFileState.untracked),
      ]);
      await start(tester, toDocs);
      expect(find.byType(CheckoutChangesDialog), findsOneWidget);
      expect(actions.calls, isEmpty);
    });
  }

  testWidgets('Discard lists every file and offers its restore point', (
    tester,
  ) async {
    await start(tester, toDocs);
    await holdToConfirm(tester, 'Discard');
    await tester.pumpAndSettle();
    for (final path in [
      ..._selection.restored.keys,
      ..._selection.deleted.keys,
    ]) {
      expect(find.textContaining(path), findsOneWidget);
    }
    await tap(tester, 'Cancel');
    expect(actions.calls, isEmpty);

    actions.result = const ActionResult(
      ActionOutcome.failed,
      restorePoint: 'point',
    );
    await tap(tester, 'Open');
    await holdToConfirm(tester, 'Discard');
    await tester.pumpAndSettle();
    await tap(tester, 'Discard and switch');
    expect(actions.calls, [('docs', _selection)]);
    await tap(tester, 'Restore');
    expect(actions.calls.last, 'point');
    expect(tester.takeException(), isNull);
  });

  testWidgets('Discard is not offered over a nested repository', (
    tester,
  ) async {
    writes.undiscardable = ['vendor/lib'];
    await start(tester, toDocs);
    expect(find.byType(HoldButton), findsNothing);
    expect(find.textContaining('vendor/lib'), findsOneWidget);
    await tap(tester, 'Keep & switch');
    expect(actions.calls, [('docs', null)]);
  });

  testWidgets('a pull request over own commits gets a new branch', (
    tester,
  ) async {
    writes.pullRequest = const PullRequestCheckout(
      branch: 'pr/7',
      sha: 'new',
      tip: 'own',
      ownCommits: true,
      isCurrent: true,
      freeName: 'pr/7-2',
    );
    await start(tester, toPullRequest);
    await tap(tester, 'Cancel');
    expect(actions.calls, isEmpty);
    await tap(tester, 'Open');
    await tap(tester, 'Create branch');
    await tap(tester, 'Keep & switch');
    expect(actions.calls, [('pr/7-2', null)]);
  });

  testWidgets('a pull request open in another worktree is only named', (
    tester,
  ) async {
    writes.pullRequest = const PullRequestCheckout(
      branch: 'pr/7',
      sha: 'new',
      tip: 'old',
      worktree: 'D:/trees/seven',
      freeName: 'pr/7-2',
    );
    await start(tester, toPullRequest);
    expect(actions.calls, isEmpty);
    expect(
      operations.state.single.errorMessage,
      contains('D:/trees/seven'),
    );
  });

  testWidgets('the current pull request moves forward without a question', (
    tester,
  ) async {
    writes.pullRequest = const PullRequestCheckout(
      branch: 'pr/7',
      sha: 'new',
      tip: 'old',
      isCurrent: true,
      freeName: 'pr/7-2',
    );
    await start(tester, toPullRequest);
    expect(actions.calls, [('pr/7', null)]);
  });

  for (final choice in ['Discard', 'Stash']) {
    testWidgets('a branch deleted while the dialog is open prevents $choice', (
      tester,
    ) async {
      final read = _Read();
      bool? result;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            gitReadOperationsProvider.overrideWithValue(read),
            gitWriteOperationsProvider.overrideWithValue(_Write()),
            gitActionsControllerProvider.overrideWithValue(_Actions()),
          ],
          child: MaterialApp(
            theme: ThemeData(extensions: [AppPalette.dark()]),
            home: Scaffold(
              body: Consumer(
                builder: (context, ref, _) => TextButton(
                  onPressed: () async {
                    result = await safeCheckout(
                      context: context,
                      ref: ref,
                      repo: const RepoLocation(
                        RepoId('repo'),
                        'unused',
                        'repo',
                      ),
                      targetRef: 'docs',
                    );
                  },
                  child: const Text('Switch branch'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Switch branch'));
      await tester.pumpAndSettle();
      read.exists = false;
      if (choice == 'Discard') {
        await holdToConfirm(tester, choice);
      } else {
        await tester.tap(find.text(choice));
      }
      await tester.pumpAndSettle();
      expect(result, isFalse);
      expect(read.checked, ['refs/heads/docs', 'refs/heads/docs']);
    });
  }
}
