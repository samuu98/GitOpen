// The real window over two real repositories: what one shows when it comes back
// after it changed while the other was on screen.
@Timeout(Duration(minutes: 4))
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/ui/commit_graph/graph_map.dart';
import 'package:gitopen/ui/git/action_runner.dart';
import 'package:gitopen/ui/repositories/fetch_all.dart';
import 'package:gitopen/ui/sidebar/sidebar_shared.dart';
import 'package:path/path.dart' as p;

import '../../_helpers/app_window.dart';
import '../../_helpers/screenshot.dart';
import '../../_helpers/two_repos.dart';

void main() {
  setUpAll(loadAppFonts);

  double offset(WidgetTester tester) =>
      tester.widget<GraphMap>(find.byType(GraphMap)).controller.offset;

  testWidgets('a repository changed in a terminal comes back as it is now', (
    tester,
  ) async {
    final repos = await TwoRepos.open(tester);
    final TwoRepos(:app, :a, one: first) = repos;
    await repos.leave();
    await tester.runAsync(() async {
      File(p.join(first.path, 'f1.txt')).writeAsStringSync('put away\n');
      await first.git(['stash', 'push', '-m', 'half done']);
      await first.commit('From the terminal');
      await first.git(['branch', 'spring']);
      File(p.join(first.path, 'f2.txt')).writeAsStringSync('changed\n');
    });

    repos.show(a);
    await tester.pump();
    expect(find.text('c60'), findsOneWidget, reason: 'no empty flash');
    await app.waitFor(find.text('From the terminal'));
    // The sidebar keeps the old list on screen while it reads the new one.
    await app.waitFor(find.bySemanticsLabel(RegExp('Stashes.*1 saved')));
    final sidebar = app.container.read(sidebarDataProvider(a)).value!;
    expect(sidebar.branches.map((b) => b.name), contains('spring'));
    expect(sidebar.stashes.single.message, contains('half done'));
    expect(find.bySemanticsLabel(RegExp('1 file changed')), findsWidgets);
    await repos.close();
  });

  testWidgets('an action that ended off screen shows when it comes back', (
    tester,
  ) async {
    final repos = await TwoRepos.open(tester);
    final TwoRepos(:app, :a, one: first) = repos;
    final git = Completer<void>();
    final run = app.container
        .read(actionRunnerProvider)
        .runAndRefresh<void>(
          key: 'commit',
          repo: a,
          scopes: const {RefreshScope.branches, RefreshScope.graph},
          action: () => git.future,
        );
    // Not leave(): what still runs counts as loading.
    repos.show(repos.b);
    await app.waitFor(find.text('c3'), brief: true);
    await tester.runAsync(() => first.commit('Made meanwhile'));
    git.complete();
    await tester.pump();
    await run;

    repos.show(a);
    await app.waitFor(find.text('Made meanwhile'));
    await repos.close();
  });

  testWidgets('what Fetch all brought shows when a repository comes back', (
    tester,
  ) async {
    final repos = await TwoRepos.open(tester);
    final TwoRepos(:app, :a, one: first) = repos;
    late Directory server;
    await tester.runAsync(() async {
      server = await Directory.systemTemp.createTemp('graph_server_');
      await first.git(['clone', '-q', '--bare', first.path, server.path]);
      await first.git(['remote', 'add', 'origin', server.path]);
      await first.git(['fetch', '-q', 'origin']);
      await first.git(['branch', '-q', '-u', 'origin/main', 'main']);
    });
    await repos.leave();
    repos.show(a);
    await app.waitFor(find.text('c60'));
    await repos.leave();
    await tester.runAsync(() async {
      // A colleague pushes.
      await repos.two.git(['fetch', '-q', server.path, 'main']);
      await repos.two.git(['switch', '-q', '--detach', 'FETCH_HEAD']);
      await repos.two.commit('From a colleague');
      await repos.two.git(['push', '-q', server.path, 'HEAD:refs/heads/main']);
      final fetch = app.container.read(fetchAllProvider.notifier)..fetch([a]);
      while (app.container.read(fetchAllProvider).isRunning) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(app.container.read(fetchAllProvider).succeeded, isTrue);
      fetch.stop();
    });

    repos.show(a);
    await app.waitFor(find.text('From a colleague'));
    expect(
      app.container.read(repoStatusProvider(a)).value!.behind,
      1,
    );
    await repos.close();
    await tester.runAsync(() => deleteWhenFree(server));
  });

  testWidgets('it comes back where it was, with the commit selected', (
    tester,
  ) async {
    final repos = await TwoRepos.open(tester, commits: 200);
    final TwoRepos(:app, :a, one: first) = repos;
    tester.widget<GraphMap>(find.byType(GraphMap)).controller.jumpTo(1500);
    await tester.pump();
    final at = offset(tester);
    final tip = CommitSha(
      (await tester.runAsync(
        () => first.git(['rev-parse', 'HEAD~2']),
      ))!,
    );
    app.container.read(selectedCommitShaProvider.notifier).state = tip;
    await repos.leave();
    expect(app.container.read(selectedCommitShaProvider), isNull);

    repos.show(a);
    await tester.pump();
    expect(offset(tester), at);
    expect(app.container.read(selectedCommitShaProvider), tip);
    await app.waitFor(find.byType(GraphMap));
    expect(offset(tester), at);
    await repos.close();
  });

  testWidgets('one that did not change is not read whole again', (
    tester,
  ) async {
    final git = CountingRunner();
    final repos = await TwoRepos.open(
      tester,
      overrides: [gitProcessRunnerProvider.overrideWithValue(git)],
    );
    await repos.leave();
    git.asked.clear();
    repos.show(repos.a);
    await tester.pump();
    await repos.app.waitFor(find.text('c60'));
    expect(git.count('for-each-ref'), greaterThan(0));
    expect(git.asked.where((line) => line.contains('--topo-order')), isEmpty);
    await repos.close();
  });
}
