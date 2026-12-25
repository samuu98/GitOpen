import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/git_actions_service.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/refs/branch.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/dialogs/branch_create_dialog.dart';
import 'package:gitopen/ui/dialogs/branch_rename_dialog.dart';
import 'package:gitopen/ui/git/git_actions_controller.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

const _repo = RepoLocation(RepoId('r'), '/r', 'r');

/// Records the names it was asked for; [failure] is what git answers.
class _Actions implements GitActionsController {
  final asked = <String>[];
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
  }) async => _answer(name, shownByCaller);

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

void main() {
  late _Actions actions;

  Future<void> open(
    WidgetTester tester,
    Future<void> Function(BuildContext) show,
  ) async {
    actions = _Actions();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          gitActionsControllerProvider.overrideWithValue(actions),
          localBranchesProvider(_repo).overrideWith(
            (ref) async => [
              for (final name in ['main', 'events'])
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
}
