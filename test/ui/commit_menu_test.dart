import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show Row;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/settings/app_settings.dart';
import 'package:gitopen/application/watch/repo_change.dart';
import 'package:gitopen/application/watch/repo_watcher.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/commit_graph/commit_graph_providers.dart';
import 'package:gitopen/ui/commit_graph/commit_row.dart';
import 'package:gitopen/ui/common/app_context_menu.dart';
import 'package:gitopen/ui/dialogs/compare_refs_dialog.dart';
import 'package:gitopen/ui/dialogs/confirm_dialog.dart';
import 'package:gitopen/ui/dialogs/interactive_rebase_dialog.dart';
import 'package:gitopen/ui/merge_preview/preview_card.dart';
import 'package:gitopen/ui/status_bar/status_bar.dart';

import '../_helpers/app_window.dart';
import '../_helpers/changes_window.dart' show throwawayRepo;
import '../_helpers/git_sandbox.dart' as sandbox;

Finder _row(String summary) => find.byWidgetPredicate(
  (w) => w is CommitRow && w.node.commit.summary == summary,
);

Finder _entry(String label, {required bool enabled}) => find.byWidgetPredicate(
  (w) => w is AppContextMenuRow && w.label == label && w.enabled == enabled,
);

class _NoWatcher implements RepoWatcher {
  @override
  Stream<RepoChange> changes(RepoLocation repo) => const Stream.empty();
}

/// The menu of a commit in the real window, over a real repository.
void main() {
  setUpAll(loadWindowFonts);

  /// Three commits nobody else has: Start, Add milk, Add tea.
  Future<(AppWindow, String)> open(WidgetTester tester) async {
    final repo = await throwawayRepo(tester, {'menu.txt': 'Bread\n'});
    await tester.runAsync(() async {
      await sandbox.commit(repo.path, {'milk.txt': 'Milk\n'}, 'Add milk');
      await sandbox.commit(repo.path, {'tea.txt': 'Tea\n'}, 'Add tea');
    });
    final app = await AppWindow.open(
      tester,
      size: const Size(1280, 900),
      theme: AppTheme.light,
      repoPath: repo.path,
    );
    await app.waitFor(_row('Start'));
    return (app, repo.path);
  }

  /// Opens the menu, and waits for what git says of the commit.
  Future<void> menuOf(AppWindow app, String summary) async {
    await app.tester.tap(_row(summary), buttons: kSecondaryButton);
    await app.waitFor(find.text('More'));
    await app.tap(find.text('More'));
    await app.waitFor(_entry('Reset (soft)', enabled: true));
  }

  Future<void> leaveMenu(AppWindow app) => app.press(LogicalKeyboardKey.escape);

  testWidgets('opens at once and once, and no entry moves when git answers', (
    tester,
  ) async {
    final (app, _) = await open(tester);
    final row = _row('Add tea');
    await tester.tap(row, buttons: kSecondaryButton);
    await tester.tap(row, buttons: kSecondaryButton);
    // Git has no time to answer here.
    await app.settle();
    expect(find.text('Copy SHA'), findsOneWidget);
    expect(tester.widget<CommitRow>(row).showFocus, isTrue);
    expect(find.byType(AppContextMenuRow), findsNWidgets(5));
    expect(find.text('Reset (hard)'), findsNothing);
    await tester.tap(find.text('More'));
    await app.settle();
    const undo = 'Undo last commit (soft reset)';
    for (final label in ['Reset (hard)', 'Reword message…', undo]) {
      expect(_entry(label, enabled: false), findsOneWidget);
    }
    List<double> places() => [
      for (final entry in find.byType(AppContextMenuRow).evaluate())
        tester.getTopLeft(find.byWidget(entry.widget)).dy,
    ];
    final before = places();
    for (final label in ['Reset (hard)', 'Reword message…', undo]) {
      await app.waitFor(_entry(label, enabled: true));
    }
    expect(places(), before);
    await app.tap(find.text(undo));
    expect(find.byType(ConfirmDialog), findsOneWidget);
    await app.close();
  });

  testWidgets('a double click on a branch loads the graph once', (
    tester,
  ) async {
    final repo = await throwawayRepo(tester, {'menu.txt': 'Bread\n'});
    await tester.runAsync(() => sandbox.git(repo.path, ['branch', 'side']));
    final app = await AppWindow.open(
      tester,
      size: const Size(1280, 900),
      theme: AppTheme.light,
      repoPath: repo.path,
      overrides: [repoWatcherProvider.overrideWithValue(_NoWatcher())],
    );
    await app.waitFor(_row('Start'));
    final open = app.container.read(workspaceManagerProvider).single.location;
    var loads = 0;
    app.container.listen(commitGraphDataProvider(open), (_, now) {
      if (now.hasValue && !now.isLoading) loads++;
    });
    final side = find.descendant(
      of: _row('Start'),
      matching: find.text('side'),
    );
    await tester.tap(side);
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tap(side);
    await app.waitFor(
      find.descendant(
        of: find.byType(StatusBar),
        matching: find.text('side'),
      ),
    );
    await app.waitFor(_row('Start'));
    expect(loads, 1);
    await app.close();
  });

  testWidgets('compares the whole project between a commit and now', (
    tester,
  ) async {
    final (app, _) = await open(tester);
    await menuOf(app, 'Add tea');
    await app.tap(find.text('Compare with now…'));
    expect(find.byType(CompareRefsDialog), findsNothing, reason: 'it is now');
    await leaveMenu(app);

    await menuOf(app, 'Start');
    await app.tap(find.text('Compare with now…'));
    await app.waitFor(find.text('Only on main (2)'));
    expect(find.textContaining('from “Start” to'), findsOneWidget);
    expect(find.text('milk.txt'), findsOneWidget);
    expect(find.text('tea.txt'), findsOneWidget);
    await app.close();
  });

  testWidgets('an interactive rebase takes the commit clicked along, and is '
      'not offered on the first one', (tester) async {
    final (app, _) = await open(tester);
    const entry = 'Interactive rebase from here…';
    await menuOf(app, 'Start');
    expect(find.text(entry), findsNothing);
    await leaveMenu(app);

    await menuOf(app, 'Add milk');
    await app.tap(find.text(entry));
    Finder inDialog(String words) => find.descendant(
      of: find.byType(InteractiveRebaseDialog),
      matching: find.textContaining(words),
    );
    await app.waitFor(inDialog('Add milk'));
    expect(inDialog('Add tea'), findsOneWidget);
    expect(inDialog('goes on top of “Start”'), findsOneWidget);
    await app.close();
  });

  testWidgets('rewording a commit that is on a server says so', (
    tester,
  ) async {
    final (app, path) = await open(tester);
    await tester.runAsync(
      () => sandbox.git(path, [
        'update-ref',
        'refs/remotes/origin/main',
        'HEAD~1',
      ]),
    );
    await menuOf(app, 'Add milk');
    await app.waitFor(_entry('Reword message…', enabled: true));
    await app.tap(find.text('Reword message…'));
    await app.waitFor(find.textContaining('is on origin/main'));
    await app.tap(find.text('Cancel'));
    await menuOf(app, 'Add tea');
    await app.tap(find.text('Reword message…'));
    await app.waitFor(find.text('Commit message'));
    await app.settle();
    expect(find.textContaining('force push'), findsNothing);
    await app.close();
  });

  testWidgets('a finished interactive rebase offers Undo next to its count', (
    tester,
  ) async {
    final (app, _) = await open(tester);
    await menuOf(app, 'Add milk');
    await app.tap(find.text('Interactive rebase from here…'));
    await app.tap(find.byTooltip('Move down'));
    await app.tap(find.text('Start rebase'));
    final count = find.text('2 commits rewritten.');
    await app.waitFor(count, brief: true);
    final row = find.ancestor(of: count, matching: find.byType(Row)).first;
    expect(
      find.descendant(of: row, matching: find.text('Undo')),
      findsOneWidget,
    );
    await app.close();
  });

  testWidgets('from another branch, the rebase goes on top of the commit '
      'clicked', (tester) async {
    final (app, path) = await open(tester);
    await tester.runAsync(() async {
      await sandbox.git(path, ['checkout', '-q', '-b', 'side', 'HEAD^']);
      await sandbox.commit(path, {'cake.txt': 'Cake\n'}, 'Add cake');
    });
    app.container.invalidate(gitReadOperationsProvider);
    await app.waitFor(_row('Add cake'));
    await menuOf(app, 'Add tea');
    await app.tap(find.text('Interactive rebase from here…'));
    await app.waitFor(find.textContaining('goes on top of “Add tea”'));
    await app.close();
  });

  testWidgets('adds what is taken to an earlier commit, or says why not', (
    tester,
  ) async {
    final (app, path) = await open(tester);
    await menuOf(app, 'Add milk');
    expect(
      find.text('Add to this commit (nothing is taken yet)'),
      findsOneWidget,
    );
    await leaveMenu(app);

    await tester.runAsync(() async {
      sandbox.write(path, 'milk.txt', 'Milk\nOat milk\n');
      await sandbox.git(path, ['add', '.']);
      // Somebody else has the first commit already.
      await sandbox.git(path, ['remote', 'add', 'origin', path]);
      await sandbox.git(path, [
        'update-ref',
        'refs/remotes/origin/main',
        'HEAD~2',
      ]);
    });
    app.container.invalidate(gitReadOperationsProvider);
    await app.waitFor(_row('Start'));
    await menuOf(app, 'Start');
    expect(
      find.textContaining('(pushed, or of another branch)'),
      findsOneWidget,
    );
    await leaveMenu(app);

    await menuOf(app, 'Add milk');
    await app.tap(
      _entry('Add what is taken to this commit…', enabled: true),
    );
    await app.waitFor(
      find.descendant(
        of: find.byType(PreviewCard),
        matching: find.textContaining('Add to “Add milk”'),
      ),
    );
    await app.close();
  });

  testWidgets('the questions say what goes and what stays', (tester) async {
    final (app, _) = await open(tester);
    String question() =>
        tester.widget<ConfirmDialog>(find.byType(ConfirmDialog)).body;
    await menuOf(app, 'Add tea');
    await app.tap(find.text('Undo last commit (soft reset)'));
    expect(
      question(),
      '“Add tea” goes away. Its changes stay in the files, ready to commit '
      'again.',
    );
    await app.press(LogicalKeyboardKey.escape);

    await menuOf(app, 'Start');
    await app.tap(find.text('Reset (hard)'));
    expect(question(), startsWith('The branch leaves the commits after this'));
    expect(question(), contains('Every change that is not in a commit'));
    await app.close();
  });
}
