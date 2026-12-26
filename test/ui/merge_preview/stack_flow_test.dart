import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/settings/app_settings.dart';
import 'package:gitopen/ui/commit_graph/ref_sign.dart';
import 'package:gitopen/ui/commit_graph/stack_mark.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/merge_preview/stack_card.dart';
import 'package:path/path.dart' as p;

import '../../_helpers/app_window.dart';
import '../../_helpers/hold_button.dart';
import '../../_helpers/preview_repo.dart';
import '../../_helpers/screenshot.dart';
import '../../_helpers/stack_repo.dart';

/// Stacked branches in the whole window over a throwaway repository, with the
/// real git and a server in the next folder.
void main() {
  late PreviewRepo repo;
  late AppWindow app;

  setUpAll(loadAppFonts);

  Finder sign(String name) =>
      find.byWidgetPredicate((w) => w is RefSign && w.decoration.name == name);
  final card = find.byType(StackCard);
  Finder inCard(String text) =>
      find.descendant(of: card, matching: find.textContaining(text));

  Future<void> open(WidgetTester tester, {bool clash = false}) async {
    repo = StackRepo.create(clash: clash);
    addTearDown(repo.delete);
    app = await AppWindow.open(
      tester,
      size: const Size(1440, 900),
      theme: AppTheme.light,
      repoPath: repo.path,
    );
    await app.waitFor(sign('feature/export'));
  }

  Future<void> command(WidgetTester tester, String words) async {
    await app.press(LogicalKeyboardKey.keyP, control: true);
    await tester.enterText(find.byType(TextField).last, words);
    await app.settle();
    await app.press(LogicalKeyboardKey.enter);
  }

  Future<void> until(WidgetTester tester, bool Function() done) async {
    for (var i = 0; i < 400 && !done(); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(done(), isTrue);
  }

  /// An action that still runs would outlive the window.
  Future<void> close(WidgetTester tester) async {
    await until(
      tester,
      () => app.container.read(busyProvider).actions.isEmpty,
    );
    await app.close();
  }

  testWidgets('the list and the graph tell the order and who is behind', (
    tester,
  ) async {
    await open(tester);
    await app.waitFor(
      find.descendant(
        of: sign(PreviewRepo.wind),
        matching: find.textContaining('↓2'),
      ),
    );
    for (final (i, name) in StackRepo.names.indexed) {
      expect(
        find.descendant(of: sign(name), matching: find.text('${i + 1}')),
        findsWidgets,
        reason: name,
      );
    }

    await app.press(LogicalKeyboardKey.keyB, control: true);
    await app.waitFor(find.text('Stack on main'));
    final tops = [
      for (final i in const [1, 2, 3])
        tester.getTopLeft(find.byTooltip(RegExp('^Number $i of its')).last).dy,
    ];
    expect(tops, [...tops]..sort());
    expect(find.byType(StackSegment), findsNWidgets(3));
    expect(find.text('2 behind'), findsOneWidget);
    await close(tester);
  });

  testWidgets('the update is shown first, done in one step and undone in one', (
    tester,
  ) async {
    await open(tester);
    final before = {for (final name in StackRepo.names) name: repo.sha(name)};
    await command(tester, 'update the stack');
    await app.waitFor(inCard('No conflicts expected'));
    expect(inCard('Update the stack on main'), findsOneWidget);
    expect(
      inCard('Moves 3 branches, rewrites 5 commits, 5 already pushed'),
      findsOneWidget,
    );
    expect(inCard('1. feature/wind-rose'), findsOneWidget);
    expect(inCard('3. feature/export'), findsOneWidget);
    expect(repo.sha(PreviewRepo.wind), before[PreviewRepo.wind]);

    await app.tap(
      find.descendant(
        of: card,
        matching: find.widgetWithText(AppButton, 'Update'),
      ),
    );
    // The toast goes by itself: nothing here waits for the loading to end.
    await app.waitFor(
      find.textContaining('Moved feature/wind-rose, '),
      brief: true,
    );
    expect(repo.subjects('main..feature/export'), hasLength(5));
    expect(repo.subjects('feature/alerts..feature/export'), [
      'Export the readings as a table',
    ]);
    expect(repo.git(['branch', '--show-current']), 'feature/alerts');
    // Nothing went to the server by itself.
    for (final name in StackRepo.names) {
      expect(repo.onServer(name), before[name]);
    }
    await app.waitFor(
      find.textContaining(
        'The server does not have the updated feature/wind-rose, '
        'feature/alerts and feature/export yet.',
      ),
      brief: true,
    );

    await tester.tap(find.text('Undo'));
    await until(
      tester,
      () => before.entries.every((e) => repo.sha(e.key) == e.value),
    );
    await until(
      tester,
      () => find.textContaining('The server does not have').evaluate().isEmpty,
    );
    await close(tester);
  });

  testWidgets('the moved branches are pushed after a hold', (tester) async {
    await open(tester);
    await command(tester, 'update the stack');
    await app.waitFor(inCard('No conflicts expected'));
    await app.tap(
      find.descendant(
        of: card,
        matching: find.widgetWithText(AppButton, 'Update'),
      ),
    );
    await app.tap(find.text('Push 3 branches…'));
    for (final name in StackRepo.names) {
      expect(find.textContaining('"$name" on "origin"'), findsOneWidget);
    }
    await holdToConfirm(tester, 'Force push');
    await until(
      tester,
      () => StackRepo.names.every((n) => repo.onServer(n) == repo.sha(n)),
    );
    await until(
      tester,
      () => find.textContaining('The server does not have').evaluate().isEmpty,
    );
    await close(tester);
  });

  testWidgets('a conflict stops at its branch, and abort puts all back', (
    tester,
  ) async {
    await open(tester, clash: true);
    final before = {for (final name in StackRepo.names) name: repo.sha(name)};
    await command(tester, 'update the stack');
    await app.waitFor(inCard('1 conflict expected in src/sunrise.ts'));
    expect(inCard('The update waits at feature/alerts'), findsOneWidget);
    await app.tap(
      find.descendant(
        of: card,
        matching: find.widgetWithText(AppButton, 'Update'),
      ),
    );
    await app.waitFor(find.textContaining('The update stopped at'));
    expect(repo.sha(PreviewRepo.wind), isNot(before[PreviewRepo.wind]));
    expect(repo.sha('feature/export'), before['feature/export']);

    await app.waitFor(find.textContaining('A safety copy of every branch'));
    expect(
      find.textContaining('Abort puts every branch of the stack back'),
      findsOneWidget,
    );
    final abort = find.textContaining('Abort stack update');
    await app.tap(abort);
    if (find.byType(AppDialog).evaluate().isNotEmpty) {
      await app.tap(
        find.descendant(of: find.byType(AppDialog), matching: abort).last,
      );
    }
    await until(
      tester,
      () =>
          before.entries.every((e) => repo.sha(e.key) == e.value) &&
          app.container.read(busyProvider).actions.isEmpty,
    );
    expect(repo.git(['branch', '--show-current']), 'feature/alerts');
    await close(tester);
  });

  testWidgets('a new branch says and remembers what it stands on', (
    tester,
  ) async {
    await open(tester);
    await command(tester, 'new branch');
    await app.waitFor(find.text('On top of feature/alerts'));
    await tester.enterText(find.byType(TextField).last, 'feature/sounds');
    await app.tap(find.text('Create'));
    await until(
      tester,
      () => repo
          .git(['config', '--get-regexp', 'gitopen-parent'])
          .contains(
            'branch.feature/sounds.gitopen-parent feature/alerts',
          ),
    );
    await close(tester);
  });

  testWidgets('the menu of a sign sets and removes the parent', (tester) async {
    await open(tester);
    await app.rightClick(sign('feature/export'));
    await app.tap(find.text('More'));
    await app.waitFor(find.text('Change parent (feature/alerts)…'));
    await app.tap(find.text('Remove parent'));
    String parents() => repo.git(['config', '--get-regexp', 'gitopen-parent']);
    await until(tester, () => !parents().contains('feature/export'));

    await app.settle();
    await app.rightClick(sign('feature/export'));
    await app.tap(find.text('More'));
    await app.tap(find.text('Set parent…'));
    final picker = find.byType(AppDialog);
    await app.tap(find.descendant(of: picker, matching: find.text('main')));
    await app.tap(
      find.descendant(of: picker, matching: find.byType(AppButton)).last,
    );
    await until(
      tester,
      () => parents().contains('branch.feature/export.gitopen-parent main'),
    );
    await close(tester);
  });

  testWidgets('commits of somebody else on the server are named, not pushed '
      'over', (tester) async {
    await open(tester);
    // A colleague added one to the last branch; it was fetched since.
    final theirs = repo.git([
      'commit-tree',
      'feature/export^{tree}',
      '-p',
      'feature/export',
      '-m',
      'Round the export',
    ]);
    final server = p.join(p.dirname(repo.path), 'server.git');
    repo
      ..git(['push', '-q', server, '$theirs:refs/heads/feature/export'])
      ..git(['fetch', '-q', 'origin']);
    await command(tester, 'update the stack');
    await app.waitFor(inCard('No conflicts expected'));
    await app.tap(
      find.descendant(
        of: card,
        matching: find.widgetWithText(AppButton, 'Update'),
      ),
    );
    await app.waitFor(
      find.textContaining(
        'The server does not have the updated feature/wind-rose and '
        'feature/alerts yet. feature/export has 1 commit on the server that '
        'yours does not know: ',
      ),
      brief: true,
    );
    expect(find.textContaining('Round the export.'), findsOneWidget);
    expect(find.text('Push 2 branches…'), findsOneWidget);
    await close(tester);
  });

  testWidgets('an update that cannot start says why', (tester) async {
    await open(tester);
    repo.git(['worktree', 'add', '-q', '../other', 'feature/export']);
    await command(tester, 'update the stack');
    await app.waitFor(inCard('"feature/export" is checked out in'));
    expect(
      tester
          .widget<AppButton>(
            find.descendant(
              of: card,
              matching: find.widgetWithText(AppButton, 'Update'),
            ),
          )
          .onPressed,
      isNull,
    );
    await app.press(LogicalKeyboardKey.escape);
    expect(card, findsNothing);
    await close(tester);
  });
}
