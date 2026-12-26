// The real window over two real repositories: what one says while the other is
// on screen.
@Timeout(Duration(minutes: 4))
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/application/git/merge_outcome.dart';
import 'package:gitopen/application/main_view_provider.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/ui/conflicts/conflict_resolution_panel.dart';
import 'package:gitopen/ui/git/git_actions_controller.dart';
import 'package:gitopen/ui/working_copy/sheet_file.dart';
import 'package:path/path.dart' as p;

import '../../_helpers/graph_repo.dart';
import '../../_helpers/screenshot.dart';
import '../../_helpers/two_repos.dart';

void main() {
  setUpAll(loadAppFonts);

  Future<void> write(GraphRepo repo, String text) => File(
    p.join(repo.path, 'f1.txt'),
  ).writeAsString(text);

  /// "clash" and main change the same line.
  Future<void> clash(GraphRepo one, GraphRepo two) async {
    await one.git(['switch', '-q', '-c', 'clash']);
    await write(one, 'theirs\n');
    await one.git(['commit', '-qam', 'Theirs']);
    await one.git(['switch', '-q', 'main']);
    await write(one, 'ours\n');
    await one.git(['commit', '-qam', 'c60']);
  }

  testWidgets('a merge that stops in a conflict off screen is told, and its '
      'notice opens the repository', (tester) async {
    final repos = await TwoRepos.open(tester, prepare: clash);
    final TwoRepos(:app, :a) = repos;
    app.container.read(mainViewProvider.notifier).state = MainView.repositories;
    final merge = app.container
        .read(gitActionsControllerProvider)
        .merge(a, 'clash', MergeStrategy.noFF);
    repos.show(repos.b);
    await repos.ended(merge);
    await app.waitFor(find.text('Open ${a.displayName}'), brief: true);
    expect(find.textContaining(RegExp('[Cc]onflict')), findsWidgets);
    await tester.pump();
    await tester.tap(find.text('Open ${a.displayName}'));
    await tester.pump();
    expect(app.container.read(activeWorkspaceIdProvider), a.id);
    expect(app.container.read(mainViewProvider), MainView.graph);
    await app.waitFor(find.byType(ConflictResolutionPanel));
    // The rail also starts a second Git process after reading the LFS version.
    await repos.ended(app.container.read(gitLfsStatusProvider(a).future));
    await repos.close();
  });

  testWidgets('a failure off screen names its repository, a success stays '
      'quiet', (tester) async {
    final repos = await TwoRepos.open(tester);
    final TwoRepos(:app, :a) = repos;
    final actions = app.container.read(gitActionsControllerProvider);
    final open = find.text('Open ${a.displayName}');

    final tag = actions.createTag(a, 'v1');
    repos.show(repos.b);
    await repos.ended(tag);
    await app.waitFor(find.text('c3'));
    expect(open, findsNothing);

    repos.show(a);
    await app.waitFor(find.text('c60'));
    final again = actions.createTag(a, 'v1');
    repos.show(repos.b);
    await repos.ended(again);
    await app.waitFor(open, brief: true);
    expect(find.textContaining('already exists'), findsOneWidget);
    await repos.close();
  });

  testWidgets('the file selected in one repository is not offered in another', (
    tester,
  ) async {
    final repos = await TwoRepos.open(
      tester,
      prepare: (one, two) async {
        await write(one, 'changed here\n');
        await write(two, 'changed there\n');
      },
    );
    final TwoRepos(:app) = repos;
    Finder file(String name) => find.byWidgetPredicate(
      (w) => w is SheetFileHeader && w.file.path == name,
    );

    Future<void> palette(String typed) async {
      await app.press(LogicalKeyboardKey.keyP, control: true);
      await tester.enterText(find.byType(TextField).last, typed);
      await tester.pump();
    }

    app.container.read(mainViewProvider.notifier).state = MainView.changes;
    await app.waitFor(file('f1.txt'));
    await app.press(LogicalKeyboardKey.arrowDown);
    app.container.read(mainViewProvider.notifier).state = MainView.graph;
    await app.waitFor(find.text('c60'));
    await palette('f1.txt');
    expect(find.textContaining('Stash selected file'), findsOneWidget);
    expect(find.text('File history of f1.txt'), findsOneWidget);
    await app.press(LogicalKeyboardKey.escape);

    await repos.leave();
    await palette('file');
    expect(find.textContaining('Stash selected file'), findsNothing);
    expect(find.textContaining('File history of'), findsNothing);
    await app.press(LogicalKeyboardKey.escape);

    // Gone from the changes, it is not offered in its own repository either.
    await tester.runAsync(() => repos.one.git(['checkout', '-q', 'f1.txt']));
    repos.show(repos.a);
    await app.waitFor(find.text('c60'));
    await palette('file');
    expect(find.textContaining('Stash selected file'), findsNothing);
    expect(find.textContaining('File history of'), findsNothing);
    await repos.close();
  });
}
