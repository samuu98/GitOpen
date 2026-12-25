import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/branch_deletion_flow.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/operations/operations_notifier.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/refs/branch.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/dialogs/delete_branch_dialog.dart';
import 'package:gitopen/ui/git/action_runner.dart';
import 'package:gitopen/ui/sidebar/sidebar_shared.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

import '../../_helpers/hold_button.dart';
import '../../_helpers/operations.dart';
import '../../_helpers/restore_points.dart';

class _Inspector with NoServers {
  @override
  Future<BranchDeleteStatus> inspect(RepoLocation repo, String branch) async =>
      BranchDeleteStatus(
        exists: true,
        sha: branch,
        worktree: branch == 'two'
            ? const WorktreeDeleteStatus(
                path: '/tmp/two',
                branch: 'two',
                isMain: false,
                dirty: false,
                locked: false,
                ignored: ['build/', '.env'],
              )
            : null,
      );

  @override
  Future<int> countCommits(
    RepoLocation repo,
    Set<String> from,
    Set<String> survivors,
  ) async => from.contains('two') ? 3 : 0;

  @override
  Future<WorktreeDeleteStatus?> inspectWorktree(
    RepoLocation repo,
    String path,
  ) async => null;
}

class _Write implements GitWriteOperations {
  final List<String> deletes = [];

  /// How long git takes.
  Duration pause = Duration.zero;

  @override
  Future<GitResult<void>> deleteBranchAt(
    RepoLocation repo,
    String name,
    String sha, {
    String? worktree,
  }) async {
    deletes.add('$name $sha');
    if (pause > Duration.zero) await Future<void>.delayed(pause);
    return const GitSuccess(null);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

/// One branch that can lose commits or move after the dialog opened.
class _OneBranch with NoServers {
  _OneBranch({this.lost = 0});

  @override
  int lost;
  String sha = 'shown';
  String? inUse;

  /// Holds the servers' answer until it completes.
  Completer<void>? servers;

  @override
  Future<RepositoryTips> readTips(RepoLocation repo) async {
    await servers?.future;
    return super.readTips(repo);
  }

  @override
  Future<BranchDeleteStatus> inspect(RepoLocation repo, String branch) async =>
      BranchDeleteStatus(exists: true, sha: sha, inUse: inUse);

  @override
  Future<WorktreeDeleteStatus?> inspectWorktree(
    RepoLocation repo,
    String path,
  ) async => null;
}

class _SlashedRemote extends _OneBranch {
  @override
  Future<List<String>> remotes(RepoLocation repo) async => ['team/origin'];
}

const _feature = Branch(
  name: 'feature',
  fullName: 'refs/heads/feature',
  isRemote: false,
  isCurrent: false,
  ahead: 0,
  behind: 0,
);

/// Opens [DeleteBranchesDialog] over a host that can also watch the sidebar
/// provider, so a failing reload reaches the runner as a refresh failure.
Future<void> _openBatch(
  WidgetTester tester,
  _Write write, {
  bool failRefresh = false,
  _OneBranch? inspector,
  List<Branch> branches = const [_feature],
}) async {
  const repo = RepoLocation(RepoId('test'), 'unused', 'test');
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        branchDeletionFlowProvider.overrideWithValue(
          BranchDeletionFlow(
            inspector: inspector ?? _OneBranch(),
            write: write,
            restorePoints: FakeRestorePoints(),
          ),
        ),
        operationsProvider.overrideWith(
          (ref) => OperationsNotifier(InMemoryActivityLog()),
        ),
        if (failRefresh)
          sidebarDataProvider(repo).overrideWith(
            (ref) async => throw StateError('sidebar reload failed'),
          ),
      ],
      child: MaterialApp(
        theme: ThemeData(extensions: [AppPalette.dark()]),
        home: Builder(
          builder: (context) => Scaffold(
            body: Column(
              children: [
                if (failRefresh)
                  Consumer(
                    builder: (context, ref, _) => Text(
                      'sidebar:'
                      '${ref.watch(sidebarDataProvider(repo)).hasError}',
                    ),
                  ),
                ElevatedButton(
                  onPressed: () => DeleteBranchesDialog.show(
                    context,
                    repo: repo,
                    branches: branches,
                    allBranches: branches,
                  ),
                  child: const Text('open'),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.text('open'));
  if (inspector?.servers == null) {
    await tester.pumpAndSettle();
  } else {
    // The spinner never settles while the servers are asked.
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
  }
}

void main() {
  testWidgets('batch dialog lists worktree path and deletion status', (
    tester,
  ) async {
    const repo = RepoLocation(RepoId('test'), 'unused', 'test');
    const branches = [
      Branch(
        name: 'one',
        fullName: 'refs/heads/one',
        isRemote: false,
        isCurrent: false,
        ahead: 0,
        behind: 0,
      ),
      Branch(
        name: 'two',
        fullName: 'refs/heads/two',
        isRemote: false,
        isCurrent: false,
        ahead: 0,
        behind: 0,
      ),
    ];
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          branchDeletionFlowProvider.overrideWithValue(
            BranchDeletionFlow(
              inspector: _Inspector(),
              write: _Write(),
              restorePoints: FakeRestorePoints(),
            ),
          ),
        ],
        child: MaterialApp(
          theme: ThemeData(extensions: [AppPalette.dark()]),
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () => DeleteBranchesDialog.show(
                  context,
                  repo: repo,
                  branches: branches,
                  allBranches: branches,
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('Delete 2 branches?'), findsOneWidget);
    expect(find.text('one'), findsWidgets);
    expect(find.text('two'), findsWidgets);
    expect(find.textContaining('/tmp/two'), findsOneWidget);
    expect(
      find.textContaining('3 commits exist only here'),
      findsOneWidget,
    );
    expect(find.textContaining('build/, .env'), findsOneWidget);
  });

  testWidgets('the server side is never ticked by default', (tester) async {
    final write = _Write();
    const local = Branch(
      name: 'feature',
      fullName: 'refs/heads/feature',
      isRemote: false,
      isCurrent: false,
      upstreamFullName: 'refs/remotes/origin/feature',
      ahead: 0,
      behind: 0,
    );
    await _openBatch(tester, write, branches: [local]);
    expect(find.text('origin/feature'), findsOneWidget);
    expect(find.byIcon(Icons.check_box), findsOneWidget);
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(write.deletes, ['feature shown']);
    expect(find.text('Deleted 1 of 1 branches'), findsOneWidget);
  });

  testWidgets('a branch that moved is shown again, not deleted', (
    tester,
  ) async {
    final write = _Write();
    final inspector = _OneBranch();
    await _openBatch(tester, write, inspector: inspector);
    inspector.sha = 'moved';
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(write.deletes, isEmpty);
    expect(find.textContaining('Nothing was deleted'), findsOneWidget);

    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(write.deletes, ['feature moved']);
  });

  testWidgets('closing it while the servers answer is quiet', (tester) async {
    final servers = Completer<void>();
    await _openBatch(
      tester,
      _Write(),
      inspector: _OneBranch()..servers = servers,
    );
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.byType(DeleteBranchesDialog), findsNothing);
    servers.complete();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  for (final key in [LogicalKeyboardKey.enter, LogicalKeyboardKey.escape]) {
    testWidgets('once it is done, ${key.keyLabel} closes it', (tester) async {
      final write = _Write()..pause = const Duration(seconds: 1);
      await _openBatch(tester, write);
      await tester.tap(find.text('Delete'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Close'), findsNothing);
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(find.text('Close'), findsOneWidget);
      await tester.sendKeyEvent(key);
      await tester.pumpAndSettle();
      expect(find.byType(DeleteBranchesDialog), findsNothing);
    });
  }

  testWidgets('a refresh failure leaves the dialog on its result', (
    tester,
  ) async {
    final write = _Write();
    await _openBatch(tester, write, failRefresh: true);
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(write.deletes, ['feature shown']);
    expect(find.text('Deleted 1 of 1 branches'), findsOneWidget);
    expect(
      find.text(refreshFailureMessage),
      findsNothing,
      reason: "the runner's toast is the only refresh-failure message",
    );
    final operations = ProviderScope.containerOf(
      tester.element(find.text('open')),
    ).read(operationsProvider);
    expect(
      operations.where((o) => o.errorMessage == refreshFailureMessage),
      hasLength(1),
    );
  });

  testWidgets('a remote with a slash in its name offers its branch', (
    tester,
  ) async {
    const tracking = Branch(
      name: 'feature',
      fullName: 'refs/heads/feature',
      isRemote: false,
      isCurrent: false,
      ahead: 0,
      behind: 0,
      upstreamFullName: 'refs/remotes/team/origin/feature',
    );
    await _openBatch(
      tester,
      _Write(),
      inspector: _SlashedRemote(),
      branches: [tracking],
    );
    expect(find.text('team/origin/feature'), findsOneWidget);
  });

  testWidgets('a branch git still needs says why and stays unselected', (
    tester,
  ) async {
    final write = _Write();
    await _openBatch(
      tester,
      write,
      inspector: _OneBranch()..inUse = 'Being rebased in the main worktree',
    );
    expect(
      find.text('Being rebased in the main worktree — skipped'),
      findsOneWidget,
    );
    await tester.tap(find.text('feature'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(write.deletes, isEmpty);
    expect(find.byType(DeleteBranchesDialog), findsOneWidget);
  });

  testWidgets('commits that exist only here need force', (
    tester,
  ) async {
    final write = _Write();
    await _openBatch(tester, write, inspector: _OneBranch(lost: 2));
    expect(find.textContaining('2 commits exist only here'), findsOneWidget);
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(write.deletes, isEmpty, reason: 'Delete waits for force');

    await tester.tap(find.text('Delete commits that exist only here'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    await holdToConfirm(tester, 'Force delete');
    await tester.pumpAndSettle();
    expect(write.deletes, ['feature shown']);
    expect(find.text('Deleted 1 of 1 branches'), findsOneWidget);
  });
}
