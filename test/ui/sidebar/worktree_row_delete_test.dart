import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/application/git/branch_deletion_flow.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/workspaces/repository_registry.dart';
import 'package:gitopen/application/workspaces/repository_validator.dart';
import 'package:gitopen/application/workspaces/workspace_manager.dart';
import 'package:gitopen/domain/refs/worktree.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/common/app_mark.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/sidebar/worktree_row.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

import '../../_helpers/restore_points.dart';

class _Inspector with NoServers {
  _Inspector({this.dirty = true});
  final bool dirty;

  @override
  Future<BranchDeleteStatus> inspect(RepoLocation repo, String branch) async =>
      const BranchDeleteStatus(exists: true, sha: 'tip');

  @override
  Future<WorktreeDeleteStatus?> inspectWorktree(
    RepoLocation repo,
    String path,
  ) async => WorktreeDeleteStatus(
    path: path,
    branch: 'feature',
    isMain: false,
    dirty: dirty,
    locked: false,
  );
}

class _Write implements GitWriteOperations {
  final pending = Completer<GitResult<void>>();

  @override
  Future<GitResult<void>> removeWorktree(
    RepoLocation repo,
    String path, {
    bool force = false,
  }) => pending.future;

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

/// A folder that is not there, or a share that does not answer.
class _Unreachable implements RepositoryValidator {
  @override
  Future<String> validate(String path) async =>
      throw RepositoryValidationException(
        RepositoryValidationError.slow,
        '$path does not answer.',
      );
}

class _Registry implements RepositoryRegistry {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

void main() {
  testWidgets('a worktree that does not open says why', (tester) async {
    final container = ProviderContainer(
      overrides: [
        workspaceManagerProvider.overrideWith(
          (ref) => WorkspaceManager(_Registry(), _Unreachable()),
        ),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: ThemeData(extensions: [AppPalette.dark()]),
          home: const Scaffold(
            body: WorktreeRow(
              worktree: Worktree(path: 'C:/feature', branch: 'feature'),
              repo: RepoLocation(RepoId('test'), 'C:/main', 'test'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byType(WorktreeRow));
    await tester.pumpAndSettle();
    expect(
      container.read(operationsProvider).single.errorMessage,
      'C:/feature does not answer.',
    );
    expect(container.read(activeWorkspaceIdProvider), isNull);
  });

  testWidgets('remove menu opens worktree dialog with dirty warning', (
    tester,
  ) async {
    const repo = RepoLocation(RepoId('test'), 'C:/main', 'test');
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
          home: const Scaffold(
            body: WorktreeRow(
              worktree: Worktree(path: 'C:/feature', branch: 'feature'),
              repo: repo,
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('feature').first, buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove worktree'));
    await tester.pumpAndSettle();
    expect(find.text('Remove worktree?'), findsOneWidget);
    expect(find.textContaining('C:/feature'), findsWidgets);
    expect(find.textContaining('Uncommitted or untracked'), findsOneWidget);
    expect(find.text('Also delete the branch'), findsOneWidget);
  });

  testWidgets('the row of this checkout opens its menu from the keyboard', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: ThemeData(extensions: [AppPalette.dark()]),
          home: const Scaffold(
            body: WorktreeRow(
              worktree: Worktree(path: 'C:/main', branch: 'main'),
              repo: RepoLocation(RepoId('test'), 'C:/main', 'test'),
            ),
          ),
        ),
      ),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.f10);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pumpAndSettle();
    expect(find.text('Open as workspace'), findsOneWidget);
  });

  testWidgets('remove dialog opens after sidebar row is replaced', (
    tester,
  ) async {
    const repo = RepoLocation(RepoId('test'), 'C:/main', 'test');
    final showRow = ValueNotifier(true);
    addTearDown(showRow.dispose);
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
          home: Scaffold(
            body: ValueListenableBuilder<bool>(
              valueListenable: showRow,
              builder: (context, visible, child) => visible
                  ? const WorktreeRow(
                      worktree: Worktree(
                        path: 'C:/feature',
                        branch: 'feature',
                      ),
                      repo: repo,
                    )
                  : const SizedBox.shrink(),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('feature').first, buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    showRow.value = false;
    await tester.pump();
    await tester.tap(find.text('Remove worktree'));
    await tester.pumpAndSettle();
    expect(find.text('Remove worktree?'), findsOneWidget);
  });

  testWidgets('removal stays busy until the action completes', (
    tester,
  ) async {
    const repo = RepoLocation(RepoId('test'), 'C:/main', 'test');
    final write = _Write();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          branchDeletionFlowProvider.overrideWithValue(
            BranchDeletionFlow(
              inspector: _Inspector(dirty: false),
              write: write,
              restorePoints: FakeRestorePoints(),
            ),
          ),
        ],
        child: MaterialApp(
          theme: ThemeData(extensions: [AppPalette.dark()]),
          home: const Scaffold(
            body: WorktreeRow(
              worktree: Worktree(path: 'C:/feature', branch: 'feature'),
              repo: repo,
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('feature').first, buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove worktree'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove worktree').last);
    await tester.pump();
    expect(
      find.byWidgetPredicate((w) => w is AppMark && w.working),
      findsOneWidget,
    );
    final removeButton = tester.widget<AppButton>(
      find.byWidgetPredicate(
        (widget) => widget is AppButton && widget.label == 'Remove worktree',
      ),
    );
    expect(removeButton.onPressed, isNull);
    write.pending.complete(
      const GitFailure(GitErrorKind.other, 'removal failed'),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('removal failed'), findsOneWidget);
  });
}
