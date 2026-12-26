@Timeout(Duration(minutes: 4))
library;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/application/commit_graph/commit_node.dart';
import 'package:gitopen/application/commit_search_provider.dart';
import 'package:gitopen/application/main_view_provider.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/settings/app_settings.dart';
import 'package:gitopen/ui/bottom_panel/opened_commit.dart';
import 'package:gitopen/ui/commit_graph/commit_graph_providers.dart';
import 'package:gitopen/ui/commit_graph/commit_row.dart';
import 'package:gitopen/ui/commit_graph/conflict_in_line.dart';
import 'package:gitopen/ui/commit_graph/graph_lines_painter.dart';
import 'package:gitopen/ui/commit_graph/graph_map.dart';
import 'package:gitopen/ui/commit_graph/ref_sign.dart';
import 'package:gitopen/ui/commit_graph/stopped_graph.dart';
import 'package:gitopen/ui/conflicts/conflict_resolution_panel.dart';
import 'package:gitopen/ui/conflicts/conflict_side_card.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/merge_preview/open_preview.dart';

import '../../_helpers/app_window.dart';
import '../../_helpers/demo_repo.dart';
import '../../_helpers/screenshot.dart';

/// The whole window over a throwaway repository, with the real git.
void main() {
  late DemoRepo repo;
  late AppWindow app;

  setUpAll(loadAppFonts);

  final view = find.byType(ConflictInLine);
  final cards = find.byType(ConflictSideCard);
  final result = find.byWidgetPredicate(
    (w) => w is TextField && w.focusNode?.debugLabel == 'result',
  );
  final stopRow = find.byWidgetPredicate((w) => w is CommitRow && w.isStop);
  Finder message(String text) =>
      find.descendant(of: find.byType(CommitRow), matching: find.text(text));
  Finder keep(int side) =>
      find.descendant(of: cards.at(side), matching: find.byType(AppButton));

  Future<void> open(
    WidgetTester tester, {
    String by = 'merge',
    Size size = const Size(1440, 900),
    double textScale = 1,
    List<List<String>> after = const [],
  }) async {
    repo = DemoRepo.inConflict(by: by);
    addTearDown(repo.dispose);
    after.forEach(repo.git);
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    app = await AppWindow.open(
      tester,
      size: size,
      theme: AppTheme.light,
      repoPath: repo.path,
    );
    await app.waitFor(cards);
  }

  GraphLinesPainter painter(WidgetTester tester) => tester
      .widgetList<CustomPaint>(find.byType(CustomPaint))
      .map((widget) => widget.painter)
      .whereType<GraphLinesPainter>()
      .single;

  ScrollController list(WidgetTester tester) =>
      tester.widget<GraphMap>(find.byType(GraphMap)).controller;

  /// Reads the repository again, as after a change from outside.
  void refresh() => app.container.invalidate(gitReadOperationsProvider);

  String shaOf(String ref) => repo.git(['rev-parse', ref]).trim();

  for (final (by, words, author, parents) in [
    ('merge', 'Merge main into feature/wind-rose', 'Nora', ['HEAD', 'main']),
    (
      'octopus',
      'Merge docs/units and 1 more into feature/wind-rose',
      'Nora',
      ['HEAD', 'docs/units', 'main'],
    ),
    ('rebase', 'Draw the wind rose in knots', 'Nora', ['HEAD']),
    ('cherry-pick', 'Show the speed in km/h', 'Tomas', ['HEAD']),
    ('revert', 'Revert "Show the speed in km/h"', 'Nora', ['HEAD']),
    ('stash', '1 file is in conflict', 'Nora', ['HEAD']),
  ]) {
    testWidgets('a $by stops on top of HEAD, in its own words', (tester) async {
      await open(tester, by: by);
      final row = tester.widget<CommitRow>(stopRow);
      expect(row.node.commit.summary, words);
      expect(row.isSelected, isTrue);
      expect(
        find.descendant(of: stopRow, matching: find.text('now')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: stopRow, matching: find.text(author)),
        findsOneWidget,
      );
      expect(
        [for (final sha in row.node.commit.parentShas) sha.value],
        [for (final ref in parents) shaOf(ref)],
      );
      final map = painter(tester);
      final head = map.nodes.firstWhere(
        (n) => n.commit.sha.value == shaOf('HEAD'),
      );
      expect((row.node.lane, row.node.color), (head.lane, head.color));
      expect(map.ghosts!.commits, {stopSha});
      // Two rows of history under the view, which starts under its stop.
      final place = tester.getRect(view);
      expect(place.top, closeTo(tester.getRect(stopRow).bottom, 0.5));
      final below = tester
          .widgetList<CommitRow>(find.byType(CommitRow))
          .where((r) => !r.isStop)
          .map((r) => tester.getRect(find.byWidget(r)))
          .where((r) => r.top >= place.bottom - 0.5 && r.bottom <= 900 - 26);
      expect(below.length, greaterThanOrEqualTo(2));
      await app.close();
    });
  }

  for (final (name, by, after, ours, theirs) in [
    ('a merge', 'merge', <List<String>>[], 'HEAD', 'main'),
    (
      'a merge into main',
      'merge',
      [
        ['merge', '--abort'],
        ['switch', '-q', 'main'],
        ['merge', 'feature/wind-rose'],
      ],
      'main',
      'feature/wind-rose',
    ),
    ('a rebase', 'rebase', <List<String>>[], 'main', 'REBASE_HEAD'),
    ('a cherry-pick', 'cherry-pick', <List<String>>[], 'HEAD', 'main'),
  ]) {
    testWidgets('each side of $name has the colour of its line', (
      tester,
    ) async {
      await open(tester, by: by, after: after);
      void expectColors(List<CommitNode> nodes) {
        int colorOf(String ref) =>
            nodes.firstWhere((n) => n.commit.sha.value == shaOf(ref)).color;
        final looks = tester.widgetList<ConflictSideCard>(cards).toList();
        expect(looks[0].look.lane, colorOf(ours));
        expect(looks[1].look.lane, colorOf(theirs));
        expect(looks[0].look.lane, isNot(looks[1].look.lane));
      }

      final nodes = painter(tester).nodes;
      expectColors(nodes);
      if (by == 'merge') {
        expect(
          [for (final line in nodes.first.bottomSegments) line.color],
          [
            for (final card in tester.widgetList<ConflictSideCard>(cards))
              card.look.lane,
          ],
        );
      }
      // In Changes, without the graph, they stay the same.
      app.container.read(mainViewProvider.notifier).state = MainView.changes;
      await app.settle();
      await app.waitFor(cards);
      expect(find.byType(GraphMap), findsNothing);
      expectColors(nodes);
      // Also when the graph was never there.
      app.container.read(mainViewProvider.notifier).state = MainView.activity;
      await app.settle();
      expect(cards, findsNothing);
      app.container.read(mainViewProvider.notifier).state = MainView.changes;
      await app.waitFor(cards);
      await app.settle();
      expectColors(nodes);
      final panel = tester.widget<ConflictResolutionPanel>(
        find.byType(ConflictResolutionPanel),
      );
      expect(
        app.container.exists(commitGraphDataProvider(panel.repo)),
        isFalse,
      );
      await app.close();
    });
  }

  for (final (size, scale) in [
    (const Size(1000, 700), 1.0),
    (const Size(1440, 900), 1.3),
  ]) {
    testWidgets('the view comes first at ${size.width} px, text x$scale', (
      tester,
    ) async {
      await open(tester, size: size, textScale: scale);
      final map = tester.getRect(find.byType(GraphMap));
      expect(tester.getRect(view).bottom, closeTo(map.bottom, 0.5));
      list(tester).jumpTo(300);
      await tester.pump();
      expect(message('Release 2.4.0'), findsOneWidget);
      await app.close();
    });
  }

  testWidgets('what is typed and the caret outlive the rest of History', (
    tester,
  ) async {
    await open(tester);
    await app.tap(find.text('Edit'));
    await tester.enterText(result, 'typed here');
    await tester.pump();
    bool isTyping() =>
        FocusManager.instance.primaryFocus?.debugLabel == 'result';
    expect(isTyping(), isTrue);

    list(tester).jumpTo(list(tester).position.maxScrollExtent);
    await app.settle();
    expect(isTyping(), isTrue);
    repo.git(['branch', 'elsewhere', 'main~1']);
    refresh();
    await app.waitFor(find.text('elsewhere'));
    expect(isTyping(), isTrue);
    expect(result, findsOneWidget);

    // A commit opens beside it, and closes again.
    await app.tap(message('Release 2.4.0'));
    expect(find.byType(OpenedCommit), findsOneWidget);
    expect(view, findsOneWidget);
    await app.press(LogicalKeyboardKey.escape);
    expect(find.byType(OpenedCommit), findsNothing);
    expect(tester.widget<TextField>(result).controller!.text, 'typed here');

    final search = app.container.read(
      commitSearchTextProvider(
        app.container.read(activeWorkspaceIdProvider)!,
      ).notifier,
    )..state = 'Release';
    await app.waitFor(message('Release 2.4.0'));
    expect(stopRow, findsNothing);
    search.state = '';
    await app.waitFor(cards);
    expect(find.textContaining('typed here'), findsWidgets);

    app.container.read(mainViewProvider.notifier).state = MainView.activity;
    await app.settle();
    expect(view, findsNothing);
    app.container.read(mainViewProvider.notifier).state = MainView.graph;
    await app.waitFor(cards);
    expect(find.textContaining('typed here'), findsWidgets);
    await app.close();
  });

  testWidgets('the foot brings the stop back, from anywhere', (tester) async {
    await open(tester);
    list(tester).jumpTo(list(tester).position.maxScrollExtent);
    await app.settle();
    expect(list(tester).offset, greaterThan(100));
    final foot = find.byTooltip('Show the conflict in History');
    await app.tap(foot);
    await app.settle();
    expect(list(tester).offset, 0);

    app.container
            .read(
              commitSearchTextProvider(
                app.container.read(activeWorkspaceIdProvider)!,
              ).notifier,
            )
            .state =
        'Release';
    await app.settle();
    app.container.read(mainViewProvider.notifier).state = MainView.changes;
    await app.waitFor(find.byType(ConflictResolutionPanel));
    expect(view, findsNothing);
    await app.tap(foot);
    await app.waitFor(cards);
    expect(view, findsOneWidget);
    await app.close();
  });

  testWidgets('nothing is previewed over a conflict', (tester) async {
    await open(tester);
    Finder sign(String name) => find.byWidgetPredicate(
      (w) => w is RefSign && w.decoration.name == name,
    );
    final mouse = await tester.startGesture(
      tester.getCenter(sign('main').last),
      kind: PointerDeviceKind.mouse,
    );
    await mouse.moveBy(const Offset(6, 6));
    await tester.pump(const Duration(milliseconds: 20));
    await mouse.moveTo(tester.getCenter(sign('feature/wind-rose').last));
    await tester.pump(const Duration(milliseconds: 20));
    await mouse.up();
    await app.settle();
    expect(find.text('Solve the files in conflict first.'), findsOneWidget);
    expect(
      app.container.read(
        openPreviewProvider(app.container.read(activeWorkspaceIdProvider)!),
      ),
      isNull,
    );
    expect(view, findsOneWidget);
    await app.close();
  });

  testWidgets('the wheel scrolls the result, then the graph', (tester) async {
    await open(tester, size: const Size(1000, 700));
    final code = tester
        .stateList<ScrollableState>(
          find.descendant(of: view, matching: find.byType(Scrollable)),
        )
        .where(
          (s) =>
              s.position.axis == Axis.vertical &&
              s.position.maxScrollExtent > 0,
        )
        .last;
    code.position.jumpTo(0);
    await tester.pump();
    final at = tester.getCenter(find.byWidget(code.widget));
    Future<void> wheel(double by) async {
      await tester.sendEventToBinding(
        PointerScrollEvent(position: at, scrollDelta: Offset(0, by)),
      );
      await app.settle();
    }

    await wheel(20);
    expect(code.position.pixels, greaterThan(0));
    expect(list(tester).offset, 0);
    code.position.jumpTo(code.position.maxScrollExtent);
    await wheel(40);
    expect(list(tester).offset, greaterThan(0));
    await app.close();
  });

  testWidgets('the keys go from the stop into its conflict', (tester) async {
    await open(tester);
    await app.tap(message('Show the speed in km/h'));
    expect(find.byType(OpenedCommit), findsOneWidget);
    await app.press(LogicalKeyboardKey.home);
    expect(tester.widget<CommitRow>(stopRow).focused, isTrue);
    expect(find.byType(OpenedCommit), findsNothing);
    expect(app.container.read(selectedCommitShaProvider), isNull);
    await app.press(LogicalKeyboardKey.enter);
    expect(
      FocusManager.instance.primaryFocus!.context!
          .findAncestorWidgetOfExactType<ConflictInLine>(),
      isNotNull,
    );
    // The arrows are for the conflict now.
    await app.press(LogicalKeyboardKey.arrowDown);
    expect(app.container.read(selectedCommitShaProvider), isNull);
    await app.close();
  });

  testWidgets('solved, the stop becomes the commit', (tester) async {
    await open(tester);
    await app.tap(keep(0));
    // Two conflicts in the first file, and one in the second.
    for (var i = 0; i < 2; i++) {
      await app.tap(find.widgetWithText(AppButton, 'Next conflict'));
      await app.waitFor(cards);
      await app.tap(keep(0));
    }
    final top = tester.getTopLeft(stopRow).dy;
    await tester.tap(find.widgetWithText(AppButton, 'Continue'));
    var landings = 0;
    for (var i = 0; i < 400 && shaOf('MERGE_HEAD').length == 40; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await tester.pump(const Duration(milliseconds: 20));
      expect(tester.getTopLeft(stopRow).dy, top);
    }
    for (var i = 0; i < 400 && stopRow.evaluate().isNotEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await tester.pump(const Duration(milliseconds: 20));
      if (painter(tester).ghosts?.landed ?? false) landings++;
    }
    expect(landings, greaterThan(0), reason: 'the dashes close');
    final made = message("Merge branch 'main' into feature/wind-rose");
    await app.waitFor(made);
    expect(tester.getTopLeft(made).dy, closeTo(top + 11, 12));
    expect(view, findsNothing);
    expect(
      app.container.read(selectedCommitShaProvider)!.value,
      shaOf('HEAD'),
    );
    await app.close();
  });

  testWidgets('a conflict that comes takes the keys, and shows itself', (
    tester,
  ) async {
    repo = DemoRepo.inConflict(by: 'nothing');
    addTearDown(repo.dispose);
    app = await AppWindow.open(
      tester,
      size: const Size(1000, 440),
      theme: AppTheme.light,
      repoPath: repo.path,
    );
    await app.tap(message('Release 2.4.0'));
    await app.press(LogicalKeyboardKey.escape);
    list(tester).jumpTo(list(tester).position.maxScrollExtent);
    await tester.pump();
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'commits');
    repo.git(['merge', 'main']);
    refresh();
    await app.waitFor(cards);
    expect(list(tester).offset, 0);
    // In one column, as there is no room for two.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.digit1);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
    await app.settle();
    expect(find.text('Kept'), findsOneWidget);
    await app.close();
  });

  testWidgets('with reduced motion it is gone at once', (tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(
      tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
    );
    await open(tester);
    repo.git(['merge', '--abort']);
    refresh();
    final tops = <double>{};
    final first = message('Show the speed in km/h');
    for (var i = 0; i < 400 && stopRow.evaluate().isNotEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await tester.pump(const Duration(milliseconds: 20));
      tops.add(
        tester.getTopLeft(first).dy -
            tester.getTopLeft(find.byType(GraphMap)).dy,
      );
      expect(painter(tester).positions.isMoving, isFalse);
    }
    // Open, closed under a stop that is not seen any more, and without it.
    expect(tops.length, lessThanOrEqualTo(3));
    await app.close();
  });

  testWidgets('given up, the stop fades and the rows close', (tester) async {
    await open(tester);
    repo.git(['merge', '--abort']);
    refresh();
    var fading = 0;
    for (var i = 0; i < 400 && stopRow.evaluate().isNotEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await tester.pump(const Duration(milliseconds: 20));
      if (painter(tester).ghosts?.leaving ?? false) fading++;
    }
    expect(fading, greaterThan(1));
    await app.settle();
    expect(view, findsNothing);
    final first = tester.getRect(find.byType(CommitRow).first);
    expect(first.top, closeTo(tester.getRect(find.byType(GraphMap)).top, 9));
    await app.close();
  });

  testWidgets('Changes keeps the whole page for it', (tester) async {
    await open(tester);
    app.container.read(mainViewProvider.notifier).state = MainView.changes;
    await app.waitFor(cards);
    expect(find.byType(GraphMap), findsNothing);
    expect(tester.getSize(find.byType(ConflictResolutionPanel)).height, 834);
    await app.close();
  });
}
