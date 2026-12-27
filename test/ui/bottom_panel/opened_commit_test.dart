import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/domain/commits/commit_info.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/commits/commit_signature.dart';
import 'package:gitopen/domain/commits/gpg_signature_status.dart';
import 'package:gitopen/domain/diff/file_diff.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/bottom_panel/changed_files.dart';
import 'package:gitopen/ui/bottom_panel/commit_details_view.dart';
import 'package:gitopen/ui/bottom_panel/diff_view.dart';
import 'package:gitopen/ui/bottom_panel/file_tree_view.dart';
import 'package:gitopen/ui/common/diff_prefs.dart';
import 'package:gitopen/ui/common/file_kind_badge.dart';
import 'package:gitopen/ui/common/skeleton.dart';

import '../../_helpers/diff_view_harness.dart';
import '../../_helpers/history.dart';
import '../../_helpers/screenshot.dart';

/// The file marked in the list.
String _marked(WidgetTester tester) =>
    tester.widget<ChangedFiles>(find.byType(ChangedFiles)).current.value!;

Finder _inFiles(String name) => find.descendant(
  of: find.byType(ChangedFiles),
  matching: find.textContaining(name),
);

ScrollPosition _diff(WidgetTester tester) => tester
    .stateList<ScrollableState>(
      find.descendant(
        of: find.byType(DiffView),
        matching: find.byType(Scrollable),
      ),
    )
    .firstWhere((state) => state.position.axis == Axis.vertical)
    .position;

void main() {
  setUpAll(loadAppFonts);

  Future<HistoryPanel> open(
    WidgetTester tester, {
    HistoryGit? git,
    double width = 1000,
    double textScale = 1,
    double openHeight = 340,
  }) async {
    final history = await HistoryPanel.pump(
      tester,
      git: git,
      width: width,
      textScale: textScale,
      openHeight: openHeight,
    );
    await history.click(1);
    await tester.pump(const Duration(milliseconds: 300));
    if (git?.gate == null) await tester.pumpAndSettle();
    return history;
  }

  testWidgets('a small patch fits its card without repeating file or title', (
    tester,
  ) async {
    final history = await open(
      tester,
      git: HistoryGit(files: [fileDiffFixture('wind.dart')]),
    );
    expect(find.byType(ChangedFiles), findsNothing);
    expect(find.textContaining('wind.dart'), findsOneWidget);
    expect(find.text('Commit 1'), findsOneWidget);
    expect(tester.getSize(history.panel).height, lessThan(240));
    expect(_diff(tester).maxScrollExtent, 0);
    expect(history.topOf(2), tester.getBottomLeft(history.panel).dy);
  });

  testWidgets('the title returns when the row cuts it', (tester) async {
    final first = historyCommit(1);
    final title = 'Read the direction of the wind ' * 8;
    final commit = CommitInfo(
      sha: first.sha,
      parentShas: first.parentShas,
      author: first.author,
      committer: first.committer,
      summary: title.trim(),
      message: title.trim(),
    );
    final history = await HistoryPanel.pump(
      tester,
      data: Future.value(historyOf([commit])),
      git: HistoryGit(commit: commit),
    );
    await tester.tap(find.text(commit.summary));
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: history.panel, matching: find.text(commit.summary)),
      findsOneWidget,
    );
  });

  testWidgets('starts on the changed files, with nothing asked of the diff', (
    tester,
  ) async {
    final history = await open(tester);
    expect(find.byType(CommitDetailsView), findsOneWidget);
    expect(find.byType(ChangedFiles), findsOneWidget);
    expect(find.byType(DiffView), findsOneWidget);
    expect(find.byType(FileTreeViewWidget), findsNothing);
    expect(history.container.read(revealFilePathProvider), isNull);
    expect(find.text('3 files changed'), findsOneWidget);
    expect(_inFiles('rose.dart  lib/wind'), findsOneWidget);
    expect(_marked(tester), 'lib/wind/rose.dart');
  });

  testWidgets('a file asked of the commit before is forgotten', (tester) async {
    final history = await HistoryPanel.pump(tester);
    history.container.read(revealFilePathProvider.notifier).state = 'README.md';
    await history.click(1);
    await tester.pumpAndSettle();
    expect(history.container.read(revealFilePathProvider), isNull);
    expect(_diff(tester).pixels, 0);
  });

  testWidgets('a click on a file shows it, and the diff marks its file', (
    tester,
  ) async {
    await open(tester);
    await tester.tap(_inFiles('units.dart'));
    await tester.pump();
    expect(_marked(tester), 'lib/units.dart');
    final header = find.byKey(const ValueKey('collapse-lib/units.dart'));
    expect(
      tester.getTopLeft(header).dy,
      closeTo(tester.getTopLeft(find.byType(SelectionArea).last).dy, 30),
    );

    _diff(tester).jumpTo(0);
    await tester.pump();
    expect(_marked(tester), 'lib/wind/rose.dart');
    _diff(tester).jumpTo(_diff(tester).maxScrollExtent);
    await tester.pump();
    expect(_marked(tester), 'README.md');
  });

  testWidgets('the arrows go through the files', (tester) async {
    await open(tester);
    await tester.tap(_inFiles('rose.dart'));
    await tester.pumpAndSettle();
    for (final (key, file) in [
      (LogicalKeyboardKey.arrowDown, 'lib/units.dart'),
      (LogicalKeyboardKey.end, 'README.md'),
      (LogicalKeyboardKey.arrowUp, 'lib/units.dart'),
      (LogicalKeyboardKey.home, 'lib/wind/rose.dart'),
    ]) {
      await tester.sendKeyEvent(key);
      await tester.pumpAndSettle();
      expect(_marked(tester), file);
    }
  });

  testWidgets('arrows pressed faster than the diff scrolls do not go back', (
    tester,
  ) async {
    await open(tester);
    await tester.tap(_inFiles('rose.dart'));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 10));
      expect(_marked(tester), 'README.md');
    }
  });

  testWidgets('a failed list says so and can be read again', (tester) async {
    final git = _FailingFiles();
    await open(tester, git: git);
    expect(find.textContaining('no such object'), findsOneWidget);
    git.fails = false;
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.text('3 files changed'), findsOneWidget);
    expect(find.byType(ChangedFiles), findsOneWidget);
  });

  testWidgets('a commit that changes no file says so', (tester) async {
    await open(tester, git: HistoryGit(files: const []));
    expect(find.text('No files changed'), findsOneWidget);
    expect(find.text('No changes in this commit'), findsOneWidget);
    expect(find.byType(ChangedFiles), findsNothing);
  });

  testWidgets('a commit of many files builds the rows in view only', (
    tester,
  ) async {
    await open(
      tester,
      git: HistoryGit(
        files: [
          for (var i = 0; i < 5000; i++) fileDiffFixture('lib/f$i.dart'),
        ],
      ),
    );
    expect(find.text('5000 files changed'), findsOneWidget);
    final badges = find.descendant(
      of: find.byType(ChangedFiles),
      matching: find.byType(FileKindBadge),
    );
    expect(badges.evaluate().length, lessThan(40));
    await tester.tap(_inFiles('f0.dart'));
    await tester.sendKeyEvent(LogicalKeyboardKey.end);
    await tester.pumpAndSettle();
    expect(_marked(tester), 'lib/f4999.dart');
    expect(_inFiles('f4999.dart').hitTestable(), findsOneWidget);
  });

  testWidgets('message, people, parents, signature and sha are all there', (
    tester,
  ) async {
    final copied = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add((call.arguments as Map)['text'] as String);
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    final lines = [for (var i = 0; i < 30; i++) 'Body line $i.'];
    final history = await open(
      tester,
      git: HistoryGit(
        message: 'Commit 1\n\n${lines.join('\n')}',
        commit: CommitInfo(
          sha: shaOf(1),
          parentShas: [shaOf(8), shaOf(20)],
          author: CommitSignature('Ada', 'ada@x.io', DateTime(2026)),
          committer: CommitSignature('Sam', 'sam@x.io', DateTime(2026, 2)),
          summary: 'Commit 1',
          message: 'Commit 1',
          signatureStatus: GpgSignatureStatus.good,
        ),
      ),
    );
    Finder text(String text) => find.textContaining(text, findRichText: true);
    expect(text('Ada  ada@x.io  2026-01-01 00:00'), findsOneWidget);
    expect(text('Committed by Sam  sam@x.io  2026-02-01'), findsOneWidget);
    expect(find.text(GpgSignatureStatus.good.label), findsOneWidget);

    expect(find.text('Commit 1'), findsNWidgets(2));
    // The whole message can be read.
    final body = tester.widget<Text>(find.textContaining('Body line 29.'));
    expect(body.maxLines, isNull);
    final head = tester
        .state<ScrollableState>(
          find
              .descendant(
                of: find.byType(CommitDetailsView),
                matching: find.byType(Scrollable),
              )
              .first,
        )
        .position;
    expect(head.maxScrollExtent, greaterThan(0));

    await tester.tap(find.byTooltip('Copy full SHA'));
    await tester.pump();
    expect(copied, [shaOf(1).value]);
    await tester.pump(const Duration(seconds: 1));

    // The made-up commits all start with the same digits.
    await tester.tap(
      find.byTooltip('Show parent ${shaOf(20).short()} in graph').last,
    );
    await tester.pumpAndSettle();
    expect(history.opened, 20);
  });

  testWidgets('one person is not named twice', (tester) async {
    await open(tester);
    expect(
      find.textContaining('Committed by', findRichText: true),
      findsNothing,
    );
  });

  testWidgets('every file of the commit, and how the diff is drawn', (
    tester,
  ) async {
    final history = await open(tester);
    await tester.tap(find.byTooltip('All files'));
    await tester.pumpAndSettle();
    expect(find.byType(FileTreeViewWidget), findsOneWidget);
    expect(history.git.asked, contains('tree 1'));
    await tester.tap(find.byTooltip('Changed files'));
    await tester.pumpAndSettle();
    expect(find.byType(ChangedFiles), findsOneWidget);
    for (final toggle in [
      find.byType(SplitDiffToggle),
      find.byType(WordDiffToggle),
      find.byType(IgnoreWhitespaceToggle),
    ]) {
      expect(toggle.hitTestable(), findsOneWidget);
    }
    final units = find.byKey(const ValueKey('collapse-lib/wind/rose.dart'));
    final before = _diff(tester).maxScrollExtent;
    await tester.tap(units);
    await tester.pumpAndSettle();
    expect(_diff(tester).maxScrollExtent, lessThan(before));
  });

  testWidgets('shows skeletons after 150 ms, where the content will be', (
    tester,
  ) async {
    final git = HistoryGit()..gate = Completer();
    final history = await HistoryPanel.pump(tester, git: git);
    await history.click(1);
    await tester.pump(const Duration(milliseconds: 149));
    expect(find.byType(SkeletonBar), findsNothing);
    await tester.pump(const Duration(milliseconds: 1));
    expect(find.byType(SkeletonBar), findsWidgets);
    await tester.pump(const Duration(milliseconds: 100));
    Offset at(Finder finder) => tester.getTopLeft(finder);
    final left = find.byType(SkeletonList).first;
    final (files, diff) = (at(left), at(find.byType(DiffView)));
    git.gate!.complete();
    await tester.pump();
    await tester.pump();
    await tester.pumpAndSettle();
    expect(find.byType(SkeletonBar), findsNothing);
    expect(at(find.byType(ChangedFiles)), files);
    expect(at(find.byType(DiffView)), diff);
  });

  for (final (width, scale) in [
    (1000.0, 1.0),
    (800.0, 1.3),
    (2200.0, 1.0),
  ]) {
    testWidgets('fits at $width px and ${scale}x text', (tester) async {
      final history = await open(
        tester,
        width: width,
        textScale: scale,
        openHeight: 180,
        git: HistoryGit(
          message: 'Commit 1\n\nA body that says why, on a line long enough.',
        ),
      );
      expect(tester.takeException(), isNull);
      expect(tester.getSize(find.byType(ChangedFiles)).width, greaterThan(200));
      expect(
        tester.getRect(history.panel).right,
        lessThanOrEqualTo(width),
      );
      history.container.read(diffViewModeProvider.notifier).state =
          DiffViewMode.sideBySide;
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  }
}

class _FailingFiles extends HistoryGit {
  bool fails = true;

  @override
  Future<List<FileDiff>> getCommitFiles(
    RepoLocation repo,
    CommitSha sha, {
    Future<void>? cancel,
  }) => fails
      ? Future.error(StateError('no such object'))
      : super.getCommitFiles(repo, sha, cancel: cancel);
}
