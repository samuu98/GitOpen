import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/branch_deletion_flow.dart';
import 'package:gitopen/application/git/branch_stack.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/settings/app_settings_notifier.dart';
import 'package:gitopen/application/settings/settings_store.dart';
import 'package:gitopen/domain/refs/branch.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/common/app_interactive_surface.dart';
import 'package:gitopen/ui/sidebar/sidebar.dart';
import 'package:gitopen/ui/sidebar/sidebar_shared.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

import '../../_helpers/restore_points.dart';

Branch _branch(String name, {bool isCurrent = false}) => Branch(
  name: name,
  fullName: 'refs/heads/$name',
  isRemote: false,
  isCurrent: isCurrent,
  ahead: 0,
  behind: 0,
);

final _branches = [
  _branch('main'),
  _branch('api'),
  _branch('api-page', isCurrent: true),
  _branch('fixes'),
  _branch('notes'),
];

class _Settings implements SettingsStore {
  @override
  Future<Map<String, dynamic>> readAll() async => const {};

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
  ) async => null;
}

class _Write implements GitWriteOperations {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

const _one = RepoLocation(RepoId('one'), 'unused', 'one');
const _two = RepoLocation(RepoId('two'), 'unused-too', 'two');

void main() {
  late FocusNode filterFocus;

  /// The drawer, with a stack (main, api, api-page) over fixes and notes.
  Future<void> show(WidgetTester tester, {RepoLocation repo = _one}) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          for (final repo in [_one, _two]) ...[
            sidebarDataProvider(repo).overrideWith(
              (ref) async => SidebarData(_branches, [], [], [], [], []),
            ),
            branchesProvider(repo).overrideWith((ref) async => _branches),
            branchParentsProvider(repo).overrideWith(
              (ref) async => BranchParents(
                const {
                  'api': RecordedParent('main'),
                  'api-page': RecordedParent('api'),
                },
                branches: {for (final branch in _branches) branch.name},
              ),
            ),
            behindParentProvider(repo).overrideWith((ref) async => const {}),
            branchDivergenceProvider(repo).overrideWith(
              (ref) async => const <String, ({int ahead, int behind})>{},
            ),
          ],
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
        child: MaterialApp(
          theme: ThemeData(extensions: [AppPalette.light()]),
          home: Scaffold(
            body: Sidebar(repo: repo, filterFocus: filterFocus),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  setUp(() => filterFocus = FocusNode());
  tearDown(() => filterFocus.dispose());

  Finder row(String name) => find
      .ancestor(
        of: find.text(name),
        matching: find.byType(AppInteractiveSurface),
      )
      .first;

  Set<String> selected(WidgetTester tester) => {
    for (final branch in _branches)
      if (tester.widget<AppInteractiveSurface>(row(branch.name)).selected)
        branch.name,
  };

  Future<void> clickWith(
    WidgetTester tester,
    LogicalKeyboardKey key,
    List<String> names,
  ) async {
    await tester.sendKeyDownEvent(key);
    for (final name in names) {
      await tester.tap(find.text(name));
    }
    await tester.sendKeyUpEvent(key);
    await tester.pumpAndSettle();
  }

  testWidgets('Delete takes what is selected in a stack and outside of it', (
    tester,
  ) async {
    await show(tester);
    await clickWith(tester, LogicalKeyboardKey.controlLeft, ['api', 'notes']);
    expect(selected(tester), {'api', 'notes'});

    await tester.sendKeyEvent(LogicalKeyboardKey.delete);
    await tester.pumpAndSettle();
    expect(find.text('Delete 2 branches?'), findsOneWidget);
  });

  testWidgets('the menu of a row counts the whole selection', (tester) async {
    await show(tester);
    await clickWith(tester, LogicalKeyboardKey.controlLeft, ['api', 'notes']);
    await tester.tap(find.text('api'), buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('More'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete 2 branches…'));
    await tester.pumpAndSettle();
    expect(find.text('Delete 2 branches?'), findsOneWidget);
  });

  testWidgets('a range runs from a stack to the branches below it', (
    tester,
  ) async {
    await show(tester);
    await tester.tap(find.text('api'));
    await clickWith(tester, LogicalKeyboardKey.shiftLeft, ['fixes']);
    expect(selected(tester), {'api', 'fixes'});
    await tester.tap(find.text('api-page'));
    await clickWith(tester, LogicalKeyboardKey.shiftLeft, ['fixes']);
    expect(selected(tester), {'api-page', 'api', 'fixes'});
  });

  testWidgets('a click or Esc in one group clears the other', (tester) async {
    await show(tester);
    await clickWith(tester, LogicalKeyboardKey.controlLeft, ['api', 'notes']);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(selected(tester), isEmpty);

    await clickWith(tester, LogicalKeyboardKey.controlLeft, ['api', 'fixes']);
    await tester.tap(find.text('notes'));
    await tester.pumpAndSettle();
    expect(selected(tester), isEmpty);
  });

  testWidgets('the selection does not follow to another repository', (
    tester,
  ) async {
    // Both are loaded already, so the sections stay on screen.
    await show(tester);
    await show(tester, repo: _two);
    await show(tester);
    await clickWith(tester, LogicalKeyboardKey.controlLeft, ['api', 'notes']);
    await show(tester, repo: _two);
    expect(selected(tester), isEmpty);
  });

  testWidgets('the current branch of a stack is named as such', (tester) async {
    final semantics = tester.ensureSemantics();
    await show(tester);
    expect(
      tester.getSemantics(find.text('api-page')).label,
      startsWith('Current branch\n'),
    );
    expect(
      tester.getSemantics(find.text('api')).label,
      isNot(contains('Current branch')),
    );
    semantics.dispose();
  });
}
