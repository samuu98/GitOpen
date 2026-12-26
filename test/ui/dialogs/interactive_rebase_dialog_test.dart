import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/commits/commit_info.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/commits/commit_signature.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/dialogs/interactive_rebase_dialog.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

CommitInfo _commit(String shaChar, String summary, {int parents = 1}) {
  final sig = CommitSignature('Ada', 'a@x.io', DateTime.utc(2026, 6));
  return CommitInfo(
    sha: CommitSha(shaChar * 40),
    parentShas: [for (var i = 0; i < parents; i++) CommitSha('$i' * 40)],
    author: sig,
    committer: sig,
    summary: summary,
    message: '$summary\n\nbody of $summary',
  );
}

final _history = HistoryState(
  worktree: 'unused',
  branch: 'refs/heads/main',
  head: CommitSha('b' * 40),
);

final class _FakeReadOps implements GitReadOperations {
  // Newest-first, like `git log`.
  final List<CommitInfo> commits = [
    _commit('b', 'second'),
    _commit('a', 'first'),
  ];

  @override
  Stream<CommitInfo> getCommits(RepoLocation repo, CommitQuery query) =>
      Stream.fromIterable(commits);

  /// Completes the original messages when set, instead of at once.
  Completer<String>? message;
  Completer<String?>? publication;
  ({String upstream, int commits})? published;

  @override
  Future<String?> publishedOn(RepoLocation repo, CommitSha sha) async =>
      publication == null ? published?.upstream : await publication!.future;

  @override
  Future<String?> getCommitFullMessage(
    RepoLocation repo,
    CommitSha sha,
  ) async => await message?.future ?? 'original message of ${sha.short()}';

  @override
  Future<HistoryState> getHistory(RepoLocation repo) async => _history;

  @override
  Future<({String upstream, int commits})?> countPublished(
    RepoLocation repo,
    CommitSha onto,
    HistoryState history,
  ) async => published;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

void main() {
  ConfirmedRebase? confirmed;

  Future<void> pump(WidgetTester tester, [_FakeReadOps? reads]) async {
    confirmed = null;
    final repo = RepoLocation(RepoId.newId(), 'unused', 'repo');
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          remoteBranchesProvider.overrideWith((ref, repo) => const []),
          gitReadOperationsProvider.overrideWithValue(reads ?? _FakeReadOps()),
        ],
        child: MaterialApp(
          theme: ThemeData(extensions: [AppPalette.dark()]),
          home: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: ElevatedButton(
                  onPressed: () async {
                    confirmed = await InteractiveRebaseDialog.show(
                      context,
                      repo: repo,
                      onto: CommitSha('0' * 40),
                    );
                  },
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  /// Opens the action dropdown on the row showing [commitSummary] and picks
  /// [action] from the menu.
  Future<void> selectAction(
    WidgetTester tester,
    String commitSummary,
    String action,
  ) async {
    final row = find.ancestor(
      of: find.text(commitSummary),
      matching: find.byType(Row),
    );
    await tester.tap(
      find.descendant(of: row.first, matching: find.text('pick')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(action).last);
    await tester.pumpAndSettle();
  }

  for (final how in ['Cancel', 'Escape', 'outside']) {
    testWidgets('$how asks before losing an edited plan only', (tester) async {
      Future<void> dismiss() async {
        switch (how) {
          case 'Cancel':
            await tester.tap(find.text('Cancel'));
          case 'Escape':
            await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          default:
            await tester.tapAt(const Offset(2, 2));
        }
        await tester.pumpAndSettle();
      }

      await pump(tester);
      await dismiss();
      expect(find.byType(AppDialog), findsNothing);
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await selectAction(tester, 'second', 'reword');
      await tester.enterText(find.byType(TextField), 'new message');
      await dismiss();
      expect(find.text('Discard'), findsOneWidget);
      await tester.tap(find.text('Cancel').last);
      await tester.pumpAndSettle();
      expect(find.text('new message'), findsOneWidget);
      await dismiss();
      await tester.tap(find.text('Discard'));
      await tester.pumpAndSettle();
      expect(find.byType(AppDialog), findsNothing);
      expect(confirmed, isNull);
    });
  }

  testWidgets('reword shows a prefilled message editor and returns it', (
    tester,
  ) async {
    await pump(tester);
    await selectAction(tester, 'second', 'reword');

    final field = find.byType(TextField);
    expect(field, findsOneWidget);
    expect(
      tester.widget<TextField>(field).controller!.text,
      contains('original message'),
    );

    await tester.enterText(field, 'second, reworded');
    await tester.tap(find.text('Start rebase'));
    await tester.pumpAndSettle();

    final result = confirmed?.entries;
    expect(confirmed?.start.history, _history);
    expect(
      [for (final c in confirmed!.start.commits) c.value[0]],
      ['a', 'b'],
    );
    // Returned oldest-first: [first(pick), second(reword + message)].
    expect(result, isNotNull);
    expect(result!.length, 2);
    expect(result[0].action, RebaseTodoAction.pick);
    expect(result[1].action, RebaseTodoAction.reword);
    expect(result[1].message, 'second, reworded');
  });

  testWidgets('a fold-first plan blocks Start with a validation message', (
    tester,
  ) async {
    await pump(tester);
    // 'first' is the OLDEST commit (bottom row) — folding it is invalid.
    await selectAction(tester, 'first', 'squash');

    expect(find.textContaining('cannot fold'), findsOneWidget);
    final button = tester.widget<AppButton>(
      find.widgetWithText(AppButton, 'Start rebase'),
    );
    expect(button.onPressed, isNull);
  });

  AppButton startButton(WidgetTester tester) => tester.widget<AppButton>(
    find.widgetWithText(AppButton, 'Start rebase'),
  );

  testWidgets('an untouched original message never becomes the combined one', (
    tester,
  ) async {
    await pump(tester);
    await selectAction(tester, 'second', 'reword');
    await tester.tap(find.text('reword'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('squash').last);
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      isEmpty,
    );

    await tester.tap(find.text('Start rebase'));
    await tester.pumpAndSettle();
    expect(confirmed!.entries.last.action, RebaseTodoAction.squash);
    expect(confirmed!.entries.last.message, isNull);
  });

  testWidgets('text typed before the original loads is kept', (tester) async {
    final reads = _FakeReadOps()..message = Completer();
    await pump(tester, reads);
    await selectAction(tester, 'second', 'reword');
    await tester.enterText(find.byType(TextField), 'typed early');
    reads.message!.complete('original');
    await tester.pumpAndSettle();

    await tester.tap(find.text('Start rebase'));
    await tester.pumpAndSettle();
    expect(confirmed!.entries.last.message, 'typed early');
  });

  testWidgets('two different messages in one fold group block Start', (
    tester,
  ) async {
    await pump(tester);
    await selectAction(tester, 'first', 'reword');
    await tester.enterText(find.byType(TextField), 'one');
    await selectAction(tester, 'second', 'squash');
    await tester.enterText(find.byType(TextField).first, 'two');
    await tester.pumpAndSettle();
    expect(find.textContaining('only one message'), findsOneWidget);
    expect(startButton(tester).onPressed, isNull);

    await tester.enterText(find.byType(TextField).first, '');
    await tester.pumpAndSettle();
    expect(startButton(tester).onPressed, isNotNull);
  });

  testWidgets('a merge in the range cannot start', (tester) async {
    final reads = _FakeReadOps();
    reads.commits[0] = _commit('b', 'second', parents: 2);
    await pump(tester, reads);
    expect(find.textContaining('include a merge'), findsOneWidget);
    expect(startButton(tester).onPressed, isNull);
  });

  testWidgets('says how many commits the upstream already has', (tester) async {
    // The smallest window, with larger text.
    await tester.binding.setSurfaceSize(const Size(800, 500));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    tester.platformDispatcher.textScaleFactorTestValue = 1.3;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final reads = _FakeReadOps()
      ..published = (upstream: 'origin/main', commits: 1);
    reads.commits.insertAll(0, [
      for (final c in '3456789cdef'.split('')) _commit(c, 'commit $c'),
    ]);
    await pump(tester, reads);
    expect(
      find.text('1 of 13 commits already on origin/main.'),
      findsOneWidget,
    );
  });

  testWidgets('says nothing about the upstream without one', (tester) async {
    await pump(tester);
    expect(find.textContaining('already on'), findsNothing);
  });

  testWidgets('reordering and putting the plan back leaves no edits', (
    tester,
  ) async {
    await pump(tester);
    await tester.tap(find.byTooltip('Move down').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('Discard'), findsOneWidget);
    await tester.tap(find.text('Cancel').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Move down').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.byType(AppDialog), findsNothing);
  });

  testWidgets('reword waits for the server branch lookup', (tester) async {
    final publication = Completer<String?>();
    await pump(tester, _FakeReadOps()..publication = publication);
    await selectAction(tester, 'second', 'reword');
    expect(startButton(tester).onPressed, isNull);
    publication.complete('origin/main');
    await tester.pumpAndSettle();
    expect(find.textContaining('force push'), findsOneWidget);
    expect(startButton(tester).onPressed, isNotNull);
  });

  testWidgets('reword warns before replacing a published commit', (
    tester,
  ) async {
    await pump(
      tester,
      _FakeReadOps()..published = (upstream: 'origin/main', commits: 2),
    );
    await selectAction(tester, 'second', 'reword');
    expect(find.textContaining('origin/main'), findsWidgets);
    expect(find.textContaining('force push'), findsOneWidget);
  });

  testWidgets('drag handles render one per row', (tester) async {
    await pump(tester);
    expect(find.byIcon(Icons.drag_indicator), findsNWidgets(2));
  });
}
