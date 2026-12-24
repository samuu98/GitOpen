import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/git_actions_service.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/operations/operations_notifier.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/domain/status/repo_status.dart';
import 'package:gitopen/domain/status/working_file_entry.dart';
import 'package:gitopen/ui/checkout/safe_checkout.dart';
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
  bool exists = true;
  final List<String> checked = [];

  @override
  Future<bool> commitExists(RepoLocation repo, String ref) async {
    checked.add(ref);
    return exists;
  }

  @override
  Future<RepoStatus> getStatus(RepoLocation repo) async => const RepoStatus(
    isDetached: false,
    isBare: false,
    entries: [
      WorkingFileEntry(
        path: 'docs/edited.txt',
        indexState: WorkingFileState.unmodified,
        workingTreeState: WorkingFileState.modified,
      ),
    ],
  );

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
    return result;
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

  setUp(() {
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
          gitReadOperationsProvider.overrideWithValue(_Read()),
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

  testWidgets('Discard lists every file and offers its restore point', (
    tester,
  ) async {
    await start(tester, toDocs);
    await tap(tester, 'Discard');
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
    await tap(tester, 'Discard');
    await holdToConfirm(tester, 'Discard and switch');
    await tester.pumpAndSettle();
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
    expect(find.text('Discard'), findsNothing);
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
      await tester.tap(find.text(choice));
      await tester.pumpAndSettle();
      expect(result, isFalse);
      expect(read.checked, ['refs/heads/docs', 'refs/heads/docs']);
    });
  }
}
