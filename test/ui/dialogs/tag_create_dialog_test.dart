import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/git_actions_service.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/refs/branch.dart';
import 'package:gitopen/domain/refs/tag.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/dialogs/tag_create_dialog.dart';
import 'package:gitopen/ui/git/git_actions_controller.dart';
import 'package:gitopen/ui/sidebar/sidebar_shared.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

const _repo = RepoLocation(RepoId('r'), '/r', 'r');

class _Actions implements GitActionsController {
  final made = <(String, String?, CommitSha?)>[];
  String? failure;

  @override
  Future<ActionResult> createTag(
    RepoLocation repo,
    String name, {
    CommitSha? at,
    String? message,
    bool Function()? shownByCaller,
  }) async {
    made.add((name, message, at));
    return failure == null
        ? const ActionResult(ActionOutcome.success)
        : ActionResult(ActionOutcome.failed, message: failure);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

void main() {
  final sha = CommitSha('a' * 40);
  late _Actions actions;

  Future<void> openDialog(WidgetTester tester, {CommitSha? at}) async {
    actions = _Actions();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          gitActionsControllerProvider.overrideWithValue(actions),
          localBranchesProvider(_repo).overrideWith(
            (ref) async => [
              for (final (name, tip) in [('main', 'b'), ('events', 'c')])
                Branch(
                  name: name,
                  fullName: 'refs/heads/$name',
                  isRemote: false,
                  isCurrent: name == 'main',
                  ahead: 0,
                  behind: 0,
                  tipSha: CommitSha(tip * 40),
                ),
            ],
          ),
          sidebarDataProvider(_repo).overrideWith(
            (ref) async => SidebarData(
              [],
              [
                Tag(
                  name: 'v0.9',
                  fullName: 'refs/tags/v0.9',
                  targetSha: sha,
                  isAnnotated: false,
                ),
              ],
              [],
              [],
              [],
              [],
            ),
          ),
        ],
        child: MaterialApp(
          theme: ThemeData(extensions: [AppPalette.dark()]),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => TagCreateDialog.show(context, _repo, at: at),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  testWidgets('says on which commit the tag goes', (tester) async {
    await openDialog(tester, at: sha);
    expect(find.text('On aaaaaaa'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    await openDialog(tester, at: CommitSha('c' * 40));
    expect(find.text('On ccccccc, the tip of events'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    await openDialog(tester);
    expect(find.text('On bbbbbbb, the tip of main'), findsOneWidget);
  });

  testWidgets('makes an annotated tag from name + message', (tester) async {
    await openDialog(tester, at: sha);
    await tester.enterText(find.byType(TextField).first, ' v1.0 ');
    await tester.enterText(find.byType(TextField).last, ' first release ');
    await tester.pump();
    await tester.tap(find.text('Create tag'));
    await tester.pumpAndSettle();
    expect(actions.made, [('v1.0', 'first release', sha)]);
    expect(find.byType(TagCreateDialog), findsNothing);
  });

  testWidgets('an empty message makes a lightweight tag', (tester) async {
    await openDialog(tester);
    await tester.enterText(find.byType(TextField).first, 'v1.1');
    await tester.pump();
    await tester.tap(find.text('Create tag'));
    await tester.pumpAndSettle();
    expect(actions.made, [('v1.1', null, null)]);
  });

  testWidgets('an empty name makes nothing', (tester) async {
    await openDialog(tester);
    await tester.tap(find.text('Create tag'));
    await tester.pumpAndSettle();
    expect(actions.made, isEmpty);
  });

  testWidgets('a refused name is told, a failure keeps what was typed', (
    tester,
  ) async {
    await openDialog(tester);
    final name = find.byType(TextField).first;
    await tester.enterText(name, 'v0.9');
    await tester.pump();
    expect(find.text('"v0.9" is already there.'), findsOneWidget);
    await tester.enterText(name, 'v 1');
    await tester.pump();
    await tester.tap(find.text('Use v-1'));
    await tester.enterText(find.byType(TextField).last, 'Notes');
    await tester.pump();
    actions.failure = 'fatal: could not sign';
    await tester.tap(find.text('Create tag'));
    await tester.pumpAndSettle();
    expect(find.textContaining('could not sign'), findsOneWidget);
    expect(find.text('v-1'), findsOneWidget);
    expect(find.text('Notes'), findsOneWidget);
  });
}
