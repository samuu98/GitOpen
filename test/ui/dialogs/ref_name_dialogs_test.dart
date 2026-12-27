import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/git_actions_service.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/refs/branch.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/dialogs/add_worktree_dialog.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/dialogs/branch_create_dialog.dart';
import 'package:gitopen/ui/dialogs/branch_rename_dialog.dart';
import 'package:gitopen/ui/dialogs/tag_create_dialog.dart';
import 'package:gitopen/ui/git/git_actions_controller.dart';
import 'package:gitopen/ui/sidebar/sidebar_shared.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

import '../../_helpers/screenshot.dart';

const _repo = RepoLocation(RepoId('r'), '/r', 'r');

/// Records the names it was asked for; [failure] is what git answers.
class _Actions implements GitActionsController {
  final asked = <String>[];
  Completer<void>? creating;
  String? failure;

  ActionResult _answer(String name, bool Function()? shownByCaller) {
    asked.add(name);
    if (failure == null) return const ActionResult(ActionOutcome.success);
    // Or the same words would be in a toast too.
    expect(shownByCaller!(), isTrue);
    return ActionResult(
      ActionOutcome.failed,
      message: failure,
      severity: MessageSeverity.error,
    );
  }

  @override
  Future<ActionResult> createBranch(
    RepoLocation repo,
    String name, {
    CommitSha? at,
    bool checkout = false,
    String? parent,
    bool Function()? shownByCaller,
  }) async {
    final result = _answer(name, shownByCaller);
    await creating?.future;
    return result;
  }

  @override
  Future<ActionResult> renameBranch(
    RepoLocation repo,
    String oldName,
    String newName, {
    bool Function()? shownByCaller,
  }) async => _answer('$oldName>$newName', shownByCaller);

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

class _Worktrees implements GitWriteOperations {
  final asked = <String?>[];

  @override
  Future<GitResult<void>> addWorktree(
    RepoLocation repo,
    String path, {
    String? newBranch,
    String? ref,
  }) async {
    asked.add(newBranch);
    return const GitSuccess(null);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

void main() {
  late _Actions actions;
  late _Worktrees worktrees;

  // How many lines a message takes depends on the letters.
  setUpAll(loadAppFonts);

  Future<void> open(
    WidgetTester tester,
    Future<void> Function(BuildContext) show,
  ) async {
    actions = _Actions();
    worktrees = _Worktrees();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          gitActionsControllerProvider.overrideWithValue(actions),
          gitWriteOperationsProvider.overrideWithValue(worktrees),
          sidebarDataProvider.overrideWith(
            (ref, repo) async => SidebarData([], [], [], [], [], []),
          ),
          localBranchesProvider(_repo).overrideWith(
            (ref) async => [
              for (final name in ['main', 'events', ...actions.asked])
                Branch(
                  name: name,
                  fullName: 'refs/heads/$name',
                  isRemote: false,
                  isCurrent: name == 'main',
                  ahead: 0,
                  behind: 0,
                ),
            ],
          ),
        ],
        child: MaterialApp(
          theme: ThemeData(extensions: [AppPalette.dark()]),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => show(context),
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

  Future<void> type(WidgetTester tester, String name) async {
    await tester.enterText(find.byType(TextField), name);
    await tester.pump();
  }

  testWidgets('a new branch is told what is wrong while it is typed', (
    tester,
  ) async {
    await open(tester, (c) => BranchCreateDialog.show(c, _repo));
    await type(tester, 'main');
    expect(find.text('"main" is already there.'), findsOneWidget);
    await type(tester, 'events page');
    expect(find.text('A name cannot have spaces.'), findsOneWidget);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.tap(find.text('Create'));
    await tester.pumpAndSettle();
    expect(actions.asked, isEmpty);

    await tester.tap(find.text('Use events-page'));
    await tester.pump();
    expect(find.text('A name cannot have spaces.'), findsNothing);
    await tester.tap(find.text('Create'));
    await tester.pumpAndSettle();
    expect(actions.asked, ['events-page']);
    expect(find.byType(AppDialog), findsNothing);
  });

  testWidgets('a refresh during creation does not reject the new branch', (
    tester,
  ) async {
    await open(tester, (c) => BranchCreateDialog.show(c, _repo));
    final creating = actions.creating = Completer<void>();
    await type(tester, 'topic');
    await tester.tap(find.text('Create'));
    await tester.pump();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(BranchCreateDialog)),
    )..invalidate(localBranchesProvider(_repo));
    await tester.pumpAndSettle();
    expect(
      container.read(localBranchesProvider(_repo)).requireValue.last.name,
      'topic',
    );
    expect(find.textContaining('already there'), findsNothing);
    creating.complete();
    await tester.pumpAndSettle();
    expect(find.byType(BranchCreateDialog), findsNothing);
  });

  testWidgets('a failure keeps the dialog and what was typed', (tester) async {
    await open(tester, (c) => BranchCreateDialog.show(c, _repo));
    actions.failure = 'fatal: cannot lock ref';
    await type(tester, 'events/page');
    await tester.tap(find.text('Create'));
    await tester.pumpAndSettle();
    expect(find.textContaining('cannot lock ref'), findsOneWidget);
    expect(find.text('events/page'), findsOneWidget);
    actions.failure = null;
    await tester.tap(find.text('Create'));
    await tester.pumpAndSettle();
    expect(find.byType(AppDialog), findsNothing);
  });

  for (final (what, show) in <(String, Future<void> Function(BuildContext))>[
    ('new branch', (c) => BranchCreateDialog.show(c, _repo)),
    ('rename', (c) => BranchRenameDialog.show(c, _repo, 'events')),
    ('tag', (c) => TagCreateDialog.show(c, _repo)),
  ]) {
    for (final scale in [1.0, 1.3]) {
      testWidgets('$what at $scale: the buttons stay where they are', (
        tester,
      ) async {
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await open(tester, show);
        final at = tester.getRect(find.text('Cancel'));
        for (final name in ['main', 'summer menu', 'a..b', 'summer/']) {
          await tester.enterText(find.byType(TextField).first, name);
          await tester.pump();
          expect(tester.getRect(find.text('Cancel')), at, reason: name);
        }
        await tester.enterText(
          find.byType(TextField).first,
          'summer menu ${'of the bakery ' * 6}',
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(tester.getRect(find.text('Cancel')), at);
        await tester.tap(find.textContaining('Use summer-menu'));
        await tester.pump();
        expect(tester.getRect(find.text('Cancel')), at);
      });
    }

    testWidgets('$what: a click outside keeps what was typed', (tester) async {
      await open(tester, show);
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();
      expect(find.byType(AppDialog), findsNothing);

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, 'summer-menu');
      await tester.pump();
      await tester.tapAt(const Offset(5, 5), kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      expect(find.text('summer-menu'), findsOneWidget);

      // The keys still leave, also after that click.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(AppDialog), findsNothing);
    });
  }

  testWidgets('a rename follows the same rule', (tester) async {
    await open(tester, (c) => BranchRenameDialog.show(c, _repo, 'events'));
    // Its own name is not one in use.
    expect(find.textContaining('already there'), findsNothing);
    await type(tester, 'main');
    expect(find.text('"main" is already there.'), findsOneWidget);
    await type(tester, 'events page');
    await tester.tap(find.text('Use events-page'));
    await tester.pump();
    actions.failure = 'fatal: no';
    await tester.tap(find.text('Rename'));
    await tester.pumpAndSettle();
    expect(find.textContaining('no'), findsWidgets);
    expect(find.text('events-page'), findsOneWidget);
    actions.failure = null;
    await tester.tap(find.text('Rename'));
    await tester.pumpAndSettle();
    expect(actions.asked, ['events>events-page', 'events>events-page']);
    expect(find.byType(AppDialog), findsNothing);
  });

  testWidgets('the branch of a worktree follows it, and can be left empty', (
    tester,
  ) async {
    Finder field(int at) => find.byType(TextField).at(at);
    Future<void> openIt() async {
      await open(tester, (c) => AddWorktreeDialog.show(c, _repo));
      // The folder comes first.
      expect(
        tester.widget<EditableText>(find.byType(EditableText).first).focusNode,
        FocusManager.instance.primaryFocus,
      );
      await tester.enterText(field(0), 'C:/work/r-events');
    }

    await openIt();
    await tester.enterText(field(1), 'main');
    await tester.pump();
    expect(find.text('"main" is already there.'), findsOneWidget);
    await tester.enterText(field(1), 'events page');
    await tester.pump();
    expect(find.text('A name cannot have spaces.'), findsOneWidget);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.tap(find.text('Create'));
    await tester.pumpAndSettle();
    expect(worktrees.asked, isEmpty);
    await tester.tap(find.text('Use events-page'));
    await tester.pump();
    await tester.tap(find.text('Create'));
    await tester.pumpAndSettle();
    expect(worktrees.asked, ['events-page']);
    expect(find.byType(AppDialog), findsNothing);

    await openIt();
    await tester.enterText(field(2), 'events');
    await tester.tap(find.text('Create'));
    await tester.pumpAndSettle();
    expect(worktrees.asked, [null]);
  });
}
