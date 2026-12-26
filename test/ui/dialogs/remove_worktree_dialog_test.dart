import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/branch_deletion_flow.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/operations/operations_notifier.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/refs/worktree.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/dialogs/remove_worktree_dialog.dart';
import 'package:gitopen/ui/git/action_runner.dart';
import 'package:gitopen/ui/sidebar/sidebar_shared.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

import '../../_helpers/hold_button.dart';
import '../../_helpers/operations.dart';
import '../../_helpers/restore_points.dart';

const _repo = RepoLocation(RepoId('test'), 'C:/main', 'test');
const _worktree = Worktree(path: 'C:/feature', branch: 'feature');

/// Clean worktree whose branch loses [lost] commits.
class _Inspector with NoServers {
  _Inspector({required this.lost});

  @override
  final int lost;

  @override
  Future<BranchDeleteStatus> inspect(RepoLocation repo, String branch) async =>
      BranchDeleteStatus(
        exists: true,
        sha: 'tip',
        worktree: await inspectWorktree(repo, _worktree.path),
      );

  @override
  Future<WorktreeDeleteStatus?> inspectWorktree(
    RepoLocation repo,
    String path,
  ) async => WorktreeDeleteStatus(
    path: path,
    branch: 'feature',
    headSha: 'tip',
    ignored: const ['build/'],
    isMain: false,
    dirty: false,
    locked: false,
  );
}

class _Write implements GitWriteOperations {
  int removals = 0;
  final List<String> deletes = [];

  @override
  Future<GitResult<void>> removeWorktree(
    RepoLocation repo,
    String path, {
    bool force = false,
  }) async {
    removals++;
    return const GitSuccess(null);
  }

  @override
  Future<GitResult<void>> deleteBranchAt(
    RepoLocation repo,
    String name,
    String sha, {
    String? worktree,
  }) async {
    deletes.add('$name $sha');
    return const GitSuccess(null);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

Future<void> _open(
  WidgetTester tester,
  _Write write, {
  bool failRefresh = false,
  int lost = 0,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        branchDeletionFlowProvider.overrideWithValue(
          BranchDeletionFlow(
            inspector: _Inspector(lost: lost),
            write: write,
            restorePoints: FakeRestorePoints(),
          ),
        ),
        operationsProvider.overrideWith(
          (ref) => OperationsNotifier(InMemoryActivityLog()),
        ),
        if (failRefresh)
          sidebarDataProvider(_repo).overrideWith(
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
                      '${ref.watch(sidebarDataProvider(_repo)).hasError}',
                    ),
                  ),
                ElevatedButton(
                  onPressed: () => RemoveWorktreeDialog.show(
                    context,
                    repo: _repo,
                    worktree: _worktree,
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
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('lists ignored files and keeps the branch by default', (
    tester,
  ) async {
    final write = _Write();
    await _open(tester, write, lost: 2);
    expect(find.textContaining('build/'), findsOneWidget);
    expect(find.textContaining('exist only here.'), findsNothing);
    await tester.tap(find.text('Remove worktree'));
    await tester.pumpAndSettle();
    expect(write.removals, 1);
    expect(write.deletes, isEmpty);
  });

  testWidgets('a refresh failure closes the dialog with no message', (
    tester,
  ) async {
    final write = _Write();
    await _open(tester, write, failRefresh: true);
    await tester.tap(find.text('Remove worktree'));
    await tester.pumpAndSettle();

    expect(write.removals, 1);
    expect(find.text('Remove worktree?'), findsNothing);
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

  testWidgets('a branch with commits of its own needs force', (tester) async {
    final write = _Write();
    await _open(tester, write, lost: 2);
    await tester.tap(find.text('Also delete the branch'));
    await tester.pumpAndSettle();
    expect(find.text('2 commits exist only here.'), findsOneWidget);
    await tester.tap(find.text('Remove worktree'));
    await tester.pumpAndSettle();
    expect(write.removals, 0, reason: 'nothing is removed without force');
    expect(write.deletes, isEmpty);

    await tester.tap(find.text('Delete commits that exist only here'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove worktree'));
    await tester.pumpAndSettle();
    await holdToConfirm(tester, 'Force delete');
    await tester.pumpAndSettle();

    expect(write.removals, 1);
    expect(write.deletes, ['feature tip']);
    expect(find.text('Remove worktree?'), findsNothing);
  });
}
