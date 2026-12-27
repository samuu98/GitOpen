import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/application/main_view_provider.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/working_copy/commit_chain.dart';

import '../../_helpers/changes_window.dart';
import '../../_helpers/git_sandbox.dart' show write;
import '../../_helpers/screenshot.dart' show loadAppFonts;

void main() {
  setUpAll(loadAppFonts);

  Future<ChangesWindow> open(WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 800));
    return ChangesWindow.open(tester);
  }

  Future<void> empty(ChangesWindow window, RepoLocation repo, String message) =>
      window.git(repo, ['commit', '-q', '--allow-empty', '-m', message]);

  Future<void> publish(ChangesWindow window, RepoLocation repo) async {
    final server = '${repo.path}/.git/server.git';
    await window.git(repo, ['init', '-q', '--bare', server]);
    await window.git(repo, ['remote', 'add', 'origin', server]);
    await window.git(repo, ['push', '-q', '-u', 'origin', 'main']);
  }

  testWidgets('says why there is nothing to push', (tester) async {
    final window = await open(tester);
    final repo = await throwawayRepo(tester, {'a.txt': 'a\n'});
    await window.show(repo);
    await window.untilShown(find.text('No remote to push to yet'));

    await publish(window, repo);
    await window.reload(repo);
    await window.untilShown(find.text('Everything is pushed'));

    await window.git(repo, ['checkout', '-q', '-b', 'fresh']);
    await empty(window, repo, 'Only here');
    await window.reload(repo);
    await window.untilShown(find.text('No upstream'));
    expect(find.text('Only here'), findsOneWidget);

    await window.git(repo, ['push', '-q', '-u', 'origin', 'fresh']);
    await window.git(repo, ['push', '-q', 'origin', '--delete', 'fresh']);
    await window.reload(repo);
    await window.untilShown(find.text('The upstream of this branch is gone'));
    expect(find.text('No upstream'), findsNothing);
    expect(find.text('Only here'), findsOneWidget);

    await window.git(repo, ['checkout', '-q', '--detach']);
    await window.reload(repo);
    await window.untilShown(find.textContaining('No branch is checked out'));

    await window.git(repo, ['checkout', '-q', '--orphan', 'new']);
    await window.reload(repo);
    await window.untilShown(find.text('This will be the first commit'));
    await window.close();
  });

  testWidgets('a published head without tracking is not waiting to go', (
    tester,
  ) async {
    final window = await open(tester);
    final repo = await throwawayRepo(tester, {'a.txt': 'a\n'});
    await publish(window, repo);
    await window.git(repo, ['switch', '-qc', 'feature/x']);
    await empty(window, repo, 'Shared change');
    await window.git(repo, ['push', '-q', 'origin', 'feature/x']);
    await window.show(repo);
    await window.until(
      () => window.container.read(unpushedProvider(repo)).value != null,
    );
    expect(find.textContaining('already on origin/feature/x'), findsOne);
    expect(find.byType(ChainStop), findsNothing);
    await window.close();
  });

  testWidgets('counts all the commits of a branch never pushed', (
    tester,
  ) async {
    final window = await open(tester);
    final repo = await throwawayRepo(tester, {'a.txt': 'a\n'});
    await publish(window, repo);
    await window.git(repo, ['checkout', '-q', '-b', 'fresh']);
    for (var i = 0; i < 32; i++) {
      await empty(window, repo, 'Step $i');
    }
    await window.show(repo);
    await window.untilShown(find.text('Step 31'));
    expect(find.text('+30 more'), findsOneWidget);
    await window.close();
  });

  testWidgets('holds the last commits, and opens the one clicked', (
    tester,
  ) async {
    final window = await open(tester);
    final repo = await throwawayRepo(tester, {'a.txt': 'a\n'});
    await publish(window, repo);
    for (final message in ['First', 'Second', 'Third', 'Fourth']) {
      await empty(window, repo, message);
    }
    write(repo.path, 'a.txt', 'a\nb\n');
    await window.show(repo);
    await window.untilShown(find.text('+2 more'));
    expect(find.byType(ChainStop), findsNWidgets(2));
    expect(find.text('Fourth'), findsOneWidget);
    expect(find.text('Second'), findsNothing);

    // The new stop comes in after a commit.
    await window.untilShown(find.text('b'));
    await tester.tap(find.text('b').first);
    await tester.enterText(window.messageField, 'Fifth');
    await window.untilShown(find.text('1 line taken'));
    await tester.tap(find.text('Commit'));
    await window.untilShown(find.text('+3 more'));
    expect(find.text('Fifth'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 600));

    await tester.tap(find.text('+3 more'));
    await window.untilShown(find.textContaining('Second'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.textContaining('Second'));
    await window.untilShown(find.text('Show in History'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('Show in History'));
    await tester.pump(const Duration(milliseconds: 400));
    final sha = (await window.git(repo, ['rev-parse', 'HEAD~3'])).trim();
    final container = window.container;
    expect(container.read(openedCommitProvider(repo.id))?.value, sha);
    expect(container.read(selectedCommitShaProvider)?.value, sha);
    expect(container.read(mainViewProvider), MainView.graph);
    await window.close();
  });

  testWidgets('the menu of an older commit opens when its button has gone', (
    tester,
  ) async {
    final window = await open(tester);
    final repo = await throwawayRepo(tester, {'a.txt': 'a\n'});
    await publish(window, repo);
    for (final message in ['First', 'Second', 'Third', 'Fourth']) {
      await empty(window, repo, message);
    }
    await window.show(repo);
    await window.untilShown(find.text('+2 more'));
    await tester.tap(find.text('+2 more'));
    await window.untilShown(find.textContaining('Second'));
    await tester.pump(const Duration(milliseconds: 400));

    await window.git(repo, ['push', '-q', 'origin', 'HEAD~1:main']);
    await window.reload(repo);
    for (var i = 0; i < 100; i++) {
      if (find.text('+2 more').evaluate().isEmpty) break;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.text('+2 more'), findsNothing);

    await tester.tap(find.textContaining('Second'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);
    expect(find.text('Show in History'), findsOneWidget);
    await tester.tap(find.text('Show in History'));
    await tester.pump(const Duration(milliseconds: 400));
    await window.close();
  });
}
