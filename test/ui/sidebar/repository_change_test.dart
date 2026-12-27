import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/application/git/branch_deletion_flow.dart';
import 'package:gitopen/application/git/branch_stack.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/git/repo_state_provider.dart';
import 'package:gitopen/application/git/stash_safety_operations.dart';
import 'package:gitopen/application/main_view_provider.dart';
import 'package:gitopen/application/operations/operations_notifier.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/settings/app_settings_notifier.dart';
import 'package:gitopen/application/settings/settings_store.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/refs/branch.dart';
import 'package:gitopen/domain/refs/remote.dart';
import 'package:gitopen/domain/refs/stash.dart';
import 'package:gitopen/domain/refs/submodule.dart';
import 'package:gitopen/domain/refs/tag.dart';
import 'package:gitopen/domain/refs/worktree.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/merge_preview/open_preview.dart';
import 'package:gitopen/ui/merge_preview/stack_update.dart';
import 'package:gitopen/ui/shell/branch_drawer.dart';
import 'package:gitopen/ui/sidebar/sidebar_shared.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

import '../../_helpers/operations.dart';
import '../../_helpers/restore_points.dart';

Branch _branch(String name, {bool isCurrent = false, bool isRemote = false}) =>
    Branch(
      name: name,
      fullName: isRemote ? 'refs/remotes/$name' : 'refs/heads/$name',
      isRemote: isRemote,
      isCurrent: isCurrent,
      ahead: 0,
      behind: 0,
      tipSha: CommitSha('a' * 40),
    );

/// Both repositories have the same names: only the folder tells them apart.
final _branches = [
  _branch('main', isCurrent: true),
  _branch('develop'),
  _branch('api'),
  _branch('origin/server', isRemote: true),
];

final _data = SidebarData(
  _branches,
  [
    Tag(
      name: 'v1',
      fullName: 'refs/tags/v1',
      targetSha: CommitSha('b' * 40),
      isAnnotated: false,
    ),
  ],
  [
    Remote(
      name: 'origin',
      url: 'https://example.com/shop.git',
      branches: [_branches.last],
    ),
  ],
  [
    Stash(
      index: 0,
      sha: CommitSha('c' * 40),
      message: 'half done',
      createdAt: DateTime.utc(2026),
    ),
  ],
  [
    Submodule(
      path: 'vendor/lib',
      sha: CommitSha('d' * 40),
      status: SubmoduleStatus.upToDate,
    ),
  ],
  const [Worktree(path: '/work/shop-fix', branch: 'api')],
);

class _Settings implements SettingsStore {
  @override
  Future<Map<String, dynamic>> readAll() async => const {
    'branch_drawer_pinned': true,
  };

  @override
  Future<void> put(String key, dynamic value) async {}
}

class _Inspector with NoServers {
  @override
  Future<BranchDeleteStatus> inspect(RepoLocation repo, String name) async =>
      const BranchDeleteStatus(exists: true, sha: 'tip');

  @override
  Future<WorktreeDeleteStatus?> inspectWorktree(
    RepoLocation repo,
    String path,
  ) async => WorktreeDeleteStatus(
    path: path,
    branch: 'api',
    isMain: false,
    dirty: false,
    locked: false,
    headSha: 'tip',
  );
}

class _Write implements GitWriteOperations {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

class _Safety implements StashSafetyOperations {
  @override
  Future<GitResult<List<String>>> overlap(
    RepoLocation repo,
    Stash stash,
  ) async => const GitSuccess([]);

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

class _Read implements GitReadOperations {
  @override
  Future<List<Branch>> getBranches(RepoLocation repo) async => _branches;

  @override
  Future<List<Branch>> getLocalBranches(RepoLocation repo) async => [
    for (final branch in _branches)
      if (!branch.isRemote) branch,
  ];

  @override
  Future<List<Branch>> getRemoteBranches(RepoLocation repo) async => [
    for (final branch in _branches)
      if (branch.isRemote) branch,
  ];

  @override
  Future<List<Stash>> getStashes(RepoLocation repo) async => _data.stashes;

  @override
  Future<bool> commitExists(RepoLocation repo, String ref) async => true;

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

const _shop = RepoLocation(RepoId('shop'), '/work/shop', 'shop');
const _till = RepoLocation(RepoId('till'), '/work/till', 'till');

void main() {
  late ProviderContainer container;

  /// The names of all that was started.
  late Set<String> started;

  /// The drawer beside the page, with the repository of the window.
  Future<void> show(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1200, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    container = ProviderContainer(
      overrides: [
        for (final repo in [_shop, _till]) ...[
          sidebarDataProvider(repo).overrideWith((ref) async => _data),
          branchParentsProvider(repo).overrideWith(
            (ref) async => BranchParents(
              const {'api': RecordedParent('develop')},
              branches: {for (final branch in _branches) branch.name},
            ),
          ),
          behindParentProvider(repo).overrideWith((ref) async => const {}),
          branchDivergenceProvider(repo).overrideWith(
            (ref) async => const <String, ({int ahead, int behind})>{},
          ),
        ],
        operationsProvider.overrideWith(
          (ref) => OperationsNotifier(InMemoryActivityLog()),
        ),
        gitReadOperationsProvider.overrideWithValue(_Read()),
        gitWriteOperationsProvider.overrideWithValue(_Write()),
        stashSafetyOperationsProvider.overrideWithValue(_Safety()),
        for (final repo in [_shop, _till])
          repoStateProvider(repo).overrideWith((_) async => InProgressOp.none),
        branchDeletionFlowProvider.overrideWithValue(
          BranchDeletionFlow(
            inspector: _Inspector(),
            write: _Write(),
            restorePoints: FakeRestorePoints(),
          ),
        ),
        appSettingsProvider.overrideWith(
          (ref) => AppSettingsNotifier(_Settings()),
        ),
      ],
    );
    addTearDown(container.dispose);
    started = {};
    container
      ..listen(busyProvider, (_, busy) {
        started.addAll(busy.actions.map((action) => action.key));
      })
      ..read(activeWorkspaceIdProvider.notifier).state = _shop.id;
    container.read(drawerToggledProvider.notifier).state = {
      for (final repo in [_shop, _till]) ...[
        for (final section in ['remotes', 'tags', 'stashes', 'submodules'])
          '${repo.id.value}/section/$section',
        '${repo.id.value}/section/worktrees',
      ],
    };
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: ThemeData(extensions: [AppPalette.light()]),
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) => BranchDrawer(
                repo: ref.watch(activeWorkspaceIdProvider) == _till.id
                    ? _till
                    : _shop,
                child: const SizedBox.expand(),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    // Both were on screen before: nothing of them has to load.
    for (final repo in [_till, _shop]) {
      container.read(activeWorkspaceIdProvider.notifier).state = repo.id;
      await tester.pumpAndSettle();
    }
  }

  Future<void> tillComesOnScreen(WidgetTester tester) async {
    container.read(activeWorkspaceIdProvider.notifier).state = _till.id;
    await tester.pumpAndSettle();
  }

  void expectNothingRan(WidgetTester tester) {
    expect(tester.takeException(), isNull);
    expect(started, isEmpty);
    for (final repo in [_shop, _till]) {
      expect(container.read(openPreviewProvider(repo.id)), isNull);
      expect(container.read(openStackProvider(repo.id)), isNull);
    }
    expect(find.byType(AppDialog), findsNothing);
  }

  const menus = {
    'develop': [
      'Checkout',
      'Merge or move…',
      'Merge into current',
      'Rebase current onto this',
      'Interactive rebase onto this…',
      'Compare with current…',
      'Compare with…',
      'Update the branches on it…',
      'Set parent…',
      'Rename…',
      'Set upstream…',
      'Delete…',
    ],
    'server': ['Checkout as local branch', 'Delete…'],
    'origin': ['Fetch', 'Edit URL…', 'Rename…', 'Remove'],
    'v1': ['Checkout', 'Push tag', 'Delete tag'],
    'half done — stash@{0}': ['Apply', 'Pop', 'Drop'],
    'vendor/lib': ['Open as workspace', 'Update'],
    'shop-fix': ['Remove worktree'],
  };
  for (final MapEntry(key: row, value: entries) in menus.entries) {
    for (final entry in entries) {
      testWidgets('"$entry" of $row does nothing once another repository is '
          'on screen', (tester) async {
        await show(tester);
        await tester.tap(find.text(row).first, buttons: kSecondaryButton);
        await tester.pumpAndSettle();
        if (row == 'develop' || row == 'server') {
          await tester.tap(find.text('More'));
          await tester.pumpAndSettle();
        }
        await tillComesOnScreen(tester);
        await tester.tap(find.text(entry).last);
        await tester.pumpAndSettle();
        expectNothingRan(tester);
        expect(container.read(operationsProvider), isEmpty);
      });
    }
  }

  testWidgets('the menu of a stack parent keeps to its repository', (
    tester,
  ) async {
    await show(tester);
    await tester.tap(find.text('api').first, buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('More'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Change parent (develop)…'));
    await tester.pumpAndSettle();
    await tillComesOnScreen(tester);
    await tester.tap(find.text('main').last);
    await tester.pump();
    await tester.tap(find.widgetWithText(AppButton, 'OK'));
    await tester.pumpAndSettle();
    expectNothingRan(tester);
  });

  /// Opens a dialog of the shop, then has the till come on screen under it.
  Future<void> openThenChange(
    WidgetTester tester,
    Future<void> Function() open,
  ) async {
    await show(tester);
    await open();
    await tester.pumpAndSettle();
    expect(find.byType(AppDialog), findsOneWidget);
    await tillComesOnScreen(tester);
  }

  Future<void> choose(WidgetTester tester, String row, String entry) async {
    await tester.tap(find.text(row).first, buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    if (row == 'develop') {
      await tester.tap(find.text('More'));
      await tester.pumpAndSettle();
    }
    await tester.tap(find.text(entry).last);
  }

  Finder button(String label) => find.descendant(
    of: find.byType(AppDialog),
    matching: find.widgetWithText(AppButton, label),
  );

  void expectSaid() => expect(
    [
      for (final operation in container.read(operationsProvider))
        operation.errorMessage,
    ],
    [contains('shop')],
  );

  for (final (name, row, entry, typed, confirm) in [
    ('Rename', 'develop', 'Rename…', 'dev', 'Rename'),
    ('Delete', 'develop', 'Delete…', null, 'Delete'),
    ('Remove worktree', 'shop-fix', 'Remove worktree', null, 'Remove worktree'),
  ]) {
    testWidgets('the $name dialog does not act under another repository', (
      tester,
    ) async {
      await openThenChange(tester, () => choose(tester, row, entry));
      if (typed != null) {
        await tester.enterText(find.byType(TextField).last, typed);
        await tester.pump();
      }
      await tester.tap(button(confirm));
      await tester.pumpAndSettle();
      expectNothingRan(tester);
      expectSaid();
    });
  }

  for (final (tooltip, typed, confirm) in [
    ('New branch from HEAD…', ['dev'], 'Create'),
    ('Create tag…', ['v2'], 'Create tag'),
    ('Add worktree…', ['/work/two', 'two'], 'Create'),
  ]) {
    testWidgets('"$tooltip" does not act under another repository', (
      tester,
    ) async {
      await openThenChange(
        tester,
        () => tester.tap(
          // With its keys after it, when it has some.
          find.byTooltip(RegExp('^${RegExp.escape(tooltip)}')),
        ),
      );
      for (final (i, text) in typed.indexed) {
        await tester.enterText(
          find
              .descendant(
                of: find.byType(AppDialog),
                matching: find.byType(TextField),
              )
              .at(i),
          text,
        );
      }
      await tester.pump();
      await tester.tap(button(confirm));
      await tester.pumpAndSettle();
      expectNothingRan(tester);
      expectSaid();
    });
  }

  testWidgets('the list of stashes does not act under another repository', (
    tester,
  ) async {
    await openThenChange(tester, () async {
      await tester.tap(find.byTooltip('Stash actions'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('View stashes'));
    });
    await tester.tap(button('Pop'));
    await tester.pumpAndSettle();
    expectNothingRan(tester);
    expectSaid();
  });

  testWidgets('a name typed for a remote of the repository that went is not '
      'used', (tester) async {
    await openThenChange(tester, () => choose(tester, 'origin', 'Rename…'));
    await tester.enterText(find.byType(TextField).last, 'server');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expectNothingRan(tester);
  });
}
