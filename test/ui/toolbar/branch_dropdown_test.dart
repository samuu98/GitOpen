import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/branch_deletion_flow.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/operations/operations_notifier.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/settings/app_settings_notifier.dart';
import 'package:gitopen/domain/refs/branch.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/common/app_check_row.dart';
import 'package:gitopen/ui/dialogs/delete_branch_dialog.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:gitopen/ui/toolbar/branch_dropdown.dart';

import '../../_helpers/fake_settings_store.dart';
import '../../_helpers/operations.dart';
import '../../_helpers/restore_points.dart';

const _repo = RepoLocation(RepoId('test'), 'unused', 'test');

class _Read implements GitReadOperations {
  _Read([this.pending]);
  final Future<List<Branch>>? pending;

  @override
  Future<List<Branch>> getLocalBranches(RepoLocation repo) => getBranches(repo);

  @override
  Future<List<Branch>> getBranches(RepoLocation repo) async =>
      pending ??
      [
        for (final name in ['main', 'here', 'pinned', 'done', 'open'])
          Branch(
            name: name,
            fullName: 'refs/heads/$name',
            isRemote: false,
            isCurrent: name == 'here',
            ahead: 0,
            behind: 0,
          ),
      ];

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

class _Write implements GitWriteOperations {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

class _Inspector with NoServers {
  _Inspector(this.merged);
  final Set<String> merged;

  @override
  Future<Set<String>> mergedBranches(
    RepoLocation repo,
    MainBranch main,
  ) async => merged;

  @override
  Future<BranchDeleteStatus> inspect(RepoLocation repo, String name) async =>
      BranchDeleteStatus(exists: true, sha: name);

  @override
  Future<WorktreeDeleteStatus?> inspectWorktree(
    RepoLocation repo,
    String path,
  ) async => null;
}

void main() {
  Future<void> openMenu(
    WidgetTester tester, {
    Set<String> merged = const {},
    Future<List<Branch>>? pending,
  }) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          gitReadOperationsProvider.overrideWithValue(_Read(pending)),
          appSettingsProvider.overrideWith(
            (ref) => AppSettingsNotifier(
              FakeSettingsStore({
                'pinned_branches': {
                  'test': ['refs/heads/pinned'],
                },
              }),
            ),
          ),
          operationsProvider.overrideWith(
            (ref) => OperationsNotifier(InMemoryActivityLog()),
          ),
          branchDeletionFlowProvider.overrideWithValue(
            BranchDeletionFlow(
              inspector: _Inspector(merged),
              write: _Write(),
              restorePoints: FakeRestorePoints(),
            ),
          ),
        ],
        child: MaterialApp(
          theme: ThemeData(extensions: [AppPalette.dark()]),
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) {
                ref.watch(appSettingsProvider);
                return const BranchDropdown(repo: _repo);
              },
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byType(BranchDropdown));
    await tester.pumpAndSettle();
  }

  Future<void> deleteMerged(WidgetTester tester, Set<String> merged) async {
    await openMenu(tester, merged: merged);
    await tester.tap(find.text('Delete merged branches…'));
    await tester.pumpAndSettle();
  }

  testWidgets('Escape closes Rename and the menu opens again', (tester) async {
    await openMenu(tester);
    await tester.tap(find.text('Rename current branch…'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'new');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    await tester.tap(find.byType(BranchDropdown));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Switch branch…'), findsOneWidget);
  });

  testWidgets('switch accepts a filter before branches arrive', (tester) async {
    final pending = Completer<List<Branch>>();
    await openMenu(tester, pending: pending.future);
    await tester.tap(find.text('Switch branch…'));
    await tester.pump();
    final filter = find.byType(TextField);
    expect(filter, findsOneWidget);
    expect(
      ModalRoute.of(tester.element(filter))!.animation!.isCompleted,
      isTrue,
    );
    await tester.enterText(filter, 'pin');
    pending.complete(await _Read().getBranches(_repo));
    await tester.pumpAndSettle();
    expect(find.text('pinned'), findsOneWidget);
    expect(find.text('main'), findsNothing);
  });

  testWidgets('offers the merged ones, but not the current, the default or a '
      'pinned one', (tester) async {
    await deleteMerged(tester, {'main', 'here', 'pinned', 'done'});
    expect(find.byType(DeleteBranchesDialog), findsOneWidget);
    expect(
      tester
          .widgetList<AppCheckRow>(find.byType(AppCheckRow))
          .map(
            (row) => (row.label, row.value),
          ),
      [('done', true)],
    );
  });

  testWidgets('says so when there is none', (tester) async {
    await deleteMerged(tester, {'main', 'here', 'pinned'});
    expect(find.byType(DeleteBranchesDialog), findsNothing);
    final operations = ProviderScope.containerOf(
      tester.element(find.byType(BranchDropdown)),
    ).read(operationsProvider);
    expect(operations.single.errorMessage, contains('No merged branch'));
  });
}
