import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/branch_deletion_flow.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/git/restore_points.dart';
import 'package:gitopen/application/operations/action_record.dart';
import 'package:gitopen/application/operations/operations_notifier.dart';
import 'package:gitopen/application/operations/running_operation.dart';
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

  /// The branch git does not delete.
  String? refused;

  @override
  Future<GitResult<void>> deleteBranchAt(
    RepoLocation repo,
    String name,
    String sha, {
    String? worktree,
  }) async {
    deletes.add('$name $sha');
    if (pause > Duration.zero) await Future<void>.delayed(pause);
    if (name == refused) return const GitFailure(GitErrorKind.other, 'Held.');
    return const GitSuccess(null);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

/// Restore points that tell the action on record what they hold of it.
class _Recorded extends FakeRestorePoints {
  @override
  Future<GitResult<RestoreCapture>> capture(
    RepoLocation repo,
    String action,
    RestoreWriteSet writes, {
    List<String> acceptUncovered = const [],
  }) {
    ActionRecord.current?.action = action;
    return super.capture(
      repo,
      action,
      writes,
      acceptUncovered: acceptUncovered,
    );
  }

  @override
  Future<void> complete(RepoLocation repo, String id) {
    ActionRecord.current?.point = id;
    return super.complete(repo, id);
  }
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

/// `merged` is merged; `pushed` is not, but the server has it; `low` and `high`
/// stand one on the other and are only here.
class _Mixed with NoServers {
  int checks = 0;

  @override
  Future<RepositoryTips> readTips(RepoLocation repo) async =>
      const RepositoryTips(
        branches: {
          'merged': 'merged',
          'pushed': 'pushed',
          'low': 'low',
          'high': 'high',
        },
        servers: {
          'origin': {'pushed': 'pushed'},
        },
      );

  @override
  Future<ServerBranchStatus> inspectServer(
    RepoLocation repo,
    String remoteRef,
    RepositoryTips tips,
  ) async => const ServerBranchStatus(exists: true, sha: 'pushed');

  @override
  Future<BranchDeleteStatus> inspect(RepoLocation repo, String branch) async {
    checks++;
    return BranchDeleteStatus(exists: true, sha: branch);
  }

  @override
  Future<WorktreeDeleteStatus?> inspectWorktree(
    RepoLocation repo,
    String path,
  ) async => null;

  static const _commits = {
    'merged': <String>{},
    'pushed': {'p'},
    'low': {'a', 'b'},
    'high': {'a', 'b', 'c'},
    'main': <String>{},
  };

  @override
  Future<Set<String>> listCommits(
    RepoLocation repo,
    Set<String> from,
    Set<String> survivors,
  ) async {
    checks++;
    return {
      for (final tip in from) ..._commits[tip]!,
    }.difference({for (final tip in survivors) ..._commits[tip]!});
  }

  @override
  Future<int> countCommits(
    RepoLocation repo,
    Set<String> from,
    Set<String> survivors,
  ) async => (await listCommits(repo, from, survivors)).length;

  @override
  Future<Set<String>> tipsHolding(
    RepoLocation repo,
    String sha,
    Set<String> tips,
  ) async {
    checks++;
    return {
      for (final tip in tips)
        if (_commits[tip]!.containsAll(_commits[sha]!)) tip,
    };
  }
}

Branch _local(String name, {String? upstream}) => Branch(
  name: name,
  fullName: 'refs/heads/$name',
  isRemote: false,
  isCurrent: false,
  upstreamFullName: upstream,
  ahead: 0,
  behind: 0,
);

class _Elsewhere extends _OneBranch {
  @override
  Future<BranchDeleteStatus> inspect(RepoLocation repo, String branch) async =>
      BranchDeleteStatus(
        exists: true,
        sha: branch,
        worktree: branch == 'linked'
            ? const WorktreeDeleteStatus(
                path: 'D:/work/linked',
                branch: 'linked',
                isMain: false,
                dirty: false,
                locked: false,
              )
            : null,
      );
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
  BranchDeletionInspector? inspector,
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
            restorePoints: _Recorded(),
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
  if (inspector is! _OneBranch || inspector.servers == null) {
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
    expect(find.text('Delete 1 of 2 branches?'), findsOneWidget);
    expect(find.text('one'), findsWidgets);
    expect(find.text('two'), findsWidgets);
    expect(find.textContaining('/tmp/two'), findsOneWidget);
    expect(
      find.textContaining('Only here: 3 commits would go'),
      findsOneWidget,
    );
    expect(find.textContaining('build/, .env'), findsOneWidget);
  });

  testWidgets('each row says where its commits are, and only the merged come '
      'ticked', (tester) async {
    final write = _Write();
    await _openBatch(
      tester,
      write,
      inspector: _Mixed(),
      branches: [
        _local('merged'),
        _local('pushed', upstream: 'refs/remotes/origin/pushed'),
        _local('low'),
        _local('high'),
      ],
    );
    expect(find.text('Merged into main'), findsOneWidget);
    expect(
      find.text(
        'Not merged into main; the server has its commits (origin/pushed)',
      ),
      findsOneWidget,
    );
    expect(find.text('Not merged into main; high has its commits'), findsOne);
    expect(find.text('Only here: 1 commit would go'), findsOneWidget);
    expect(find.byIcon(Icons.check_box), findsOneWidget);
    expect(find.text('Delete 1 of 5 branches?'), findsOneWidget);
    await tester.tap(find.text('Delete 1 of 5 branches'));
    await tester.pumpAndSettle();
    expect(write.deletes, ['merged merged']);
  });

  testWidgets('a tick changes what the others lose without a new check', (
    tester,
  ) async {
    final inspector = _Mixed();
    await _openBatch(
      tester,
      _Write(),
      inspector: inspector,
      branches: [
        _local('merged'),
        _local('pushed', upstream: 'refs/remotes/origin/pushed'),
        _local('low'),
        _local('high'),
      ],
    );
    final before = inspector.checks;
    await tester.tap(find.text('high'));
    await tester.pump();
    expect(find.text('Only here: 2 commits would go'), findsOneWidget);
    await tester.tap(find.text('low'));
    await tester.pump();
    expect(find.text('Only here: 3 commits would go'), findsOneWidget);
    // Its copy on the server goes as well.
    await tester.tap(find.text('origin/pushed'));
    await tester.pump();
    expect(find.text('Only here: 1 commit would go'), findsOneWidget);
    expect(find.text('Delete 4 of 5 branches?'), findsOneWidget);
    expect(inspector.checks, before);
  });

  testWidgets('the default branch never comes ticked', (tester) async {
    await _openBatch(
      tester,
      _Write(),
      branches: [_local('main'), _local('done')],
    );
    expect(find.byIcon(Icons.check_box), findsOneWidget);
    expect(find.text('Delete 1 of 2 branches?'), findsOneWidget);
    expect(find.text('Merged into main'), findsOneWidget);
  });

  testWidgets('a merged branch in a worktree waits for its tick', (
    tester,
  ) async {
    await _openBatch(
      tester,
      _Write(),
      inspector: _Elsewhere(),
      branches: [_local('linked'), _local('done')],
    );
    expect(find.text('Delete 1 of 2 branches?'), findsOneWidget);
    expect(
      find.text('Merged into main. Checked out in D:/work/linked'),
      findsOneWidget,
    );
    expect(find.text('Also remove the worktree'), findsNothing);
    await tester.tap(find.text('linked'));
    await tester.pump();
    expect(find.text('Delete 2 branches?'), findsOneWidget);
    expect(find.text('Also remove the worktree'), findsOneWidget);
  });

  testWidgets('one branch picked alone comes ticked, merged or not', (
    tester,
  ) async {
    final write = _Write();
    await _openBatch(
      tester,
      write,
      inspector: _Mixed(),
      branches: [_local('pushed', upstream: 'refs/remotes/origin/pushed')],
    );
    expect(find.text('Delete branch?'), findsOneWidget);
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(write.deletes, ['pushed pushed']);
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
    expect(find.byType(DeleteBranchesDialog), findsNothing);
  });

  testWidgets('what was deleted and what was not is said when some are left', (
    tester,
  ) async {
    final write = _Write()..refused = 'kept';
    await _openBatch(
      tester,
      write,
      branches: [_local('one'), _local('kept'), _local('two'), _local('main')],
    );
    await tester.tap(find.text('Delete 3 of 4 branches'));
    await tester.pumpAndSettle();
    expect(find.text('Deleted 2 of 3 branches'), findsOneWidget);
    expect(find.text('Deleted: one, two'), findsOneWidget);
    expect(find.text('Not deleted: kept. Held.'), findsOneWidget);
    expect(find.textContaining('?'), findsNothing);
    expect(find.byIcon(Icons.check_box_outline_blank), findsNothing);
    expect(find.text('Close'), findsOneWidget);
  });

  for (final (refused, picked, status, title, message) in [
    ('none', 3, OperationStatus.success, 'Delete 3 branches', null),
    (
      'kept',
      3,
      OperationStatus.failed,
      'Delete 2 of 3 branches',
      '1 not deleted: kept. Held.',
    ),
  ]) {
    testWidgets('with $refused refused, the notice and Activity say what went '
        'and what did not', (tester) async {
      await _openBatch(
        tester,
        _Write()..refused = refused,
        branches: [
          _local('one'),
          _local('kept'),
          _local('two'),
          _local('main'),
        ],
      );
      final container = ProviderScope.containerOf(
        tester.element(find.byType(DeleteBranchesDialog)),
      );
      await tester.tap(find.text('Delete $picked of 4 branches'));
      await tester.pumpAndSettle();
      final operation = container.read(operationsProvider).single;
      expect(operation.status, status);
      expect(operation.title, title);
      expect(operation.errorMessage, message);
      expect(operation.quiet, isFalse);
      expect(operation.canUndo, isTrue);
    });
  }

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
    expect(find.text('Branch not deleted'), findsOneWidget);

    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(write.deletes, ['feature moved']);
    expect(find.byType(DeleteBranchesDialog), findsNothing);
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
    testWidgets('when it did not go, ${key.keyLabel} closes it', (
      tester,
    ) async {
      final write = _Write()
        ..pause = const Duration(seconds: 1)
        ..refused = 'feature';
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

  testWidgets('a refresh failure is told by its toast only', (
    tester,
  ) async {
    final write = _Write();
    await _openBatch(tester, write, failRefresh: true);
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(write.deletes, ['feature shown']);
    expect(find.byType(DeleteBranchesDialog), findsNothing);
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
    expect(find.text('Only here: 2 commits would go'), findsOneWidget);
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
    expect(find.byType(DeleteBranchesDialog), findsNothing);
  });
}
