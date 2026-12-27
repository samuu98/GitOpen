import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/scroll_request_provider.dart';
import 'package:gitopen/ui/bottom_panel/changed_files.dart';
import 'package:gitopen/ui/bottom_panel/diff_view.dart';
import 'package:gitopen/ui/bottom_panel/opened_commit.dart';
import 'package:gitopen/ui/commit_graph/commit_graph_providers.dart'
    show GraphData;
import 'package:gitopen/ui/commit_graph/commit_row.dart';
import 'package:gitopen/ui/commit_graph/graph_skeleton.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';

import '../../_helpers/history.dart';
import '../../_helpers/screenshot.dart';

const _row = 42.0;

void main() {
  setUpAll(loadAppFonts);

  test('the rows of the tests are the comfortable ones', () {
    expect(GraphMetrics.comfortable.rowHeight, _row);
  });

  group('opening and closing', () {
    testWidgets('with the pointer', (tester) async {
      final history = await HistoryPanel.pump(tester);
      expect(history.panel, findsNothing);
      await history.click(3);
      await tester.pumpAndSettle();
      expect(history.opened, 3);
      final panel = tester.getRect(history.panel);
      expect(panel.top, history.topOf(3) + _row);
      expect(panel.height, 240);
      expect(history.topOf(4), panel.bottom);
      expect(panel.left, greaterThan(40), reason: 'the map stays in sight');

      await history.click(3);
      await tester.pumpAndSettle();
      expect(history.opened, isNull);
      expect(history.panel, findsNothing);
      expect(history.topOf(4), history.topOf(3) + _row);
    });

    testWidgets('with Enter and Esc, also from inside', (tester) async {
      final history = await HistoryPanel.pump(tester);
      await _tab(tester, times: 2);
      await _press(tester, LogicalKeyboardKey.enter);
      expect(history.opened, 0);
      await _press(tester, LogicalKeyboardKey.enter);
      expect(history.opened, isNull);
      await _press(tester, LogicalKeyboardKey.enter);
      await _press(tester, LogicalKeyboardKey.escape);
      expect(history.opened, isNull);

      await _press(tester, LogicalKeyboardKey.enter);
      await _tab(tester);
      expect(_focusIsIn<OpenedCommit>(), isTrue);
      await _press(tester, LogicalKeyboardKey.escape);
      expect(history.opened, isNull);
      expect(FocusManager.instance.primaryFocus!.debugLabel, 'commits');
    });

    testWidgets('arrows, Home, End and pages keep a commit open', (
      tester,
    ) async {
      final history = await HistoryPanel.pump(tester);
      await _tab(tester, times: 2);
      await _press(tester, LogicalKeyboardKey.arrowDown);
      expect((history.selected, history.opened), (1, null));
      await _press(tester, LogicalKeyboardKey.enter);
      for (final (key, to) in [
        (LogicalKeyboardKey.arrowDown, 2),
        (LogicalKeyboardKey.arrowDown, 3),
        (LogicalKeyboardKey.arrowUp, 2),
        (LogicalKeyboardKey.end, 59),
        (LogicalKeyboardKey.arrowDown, 59),
        (LogicalKeyboardKey.home, 0),
        (LogicalKeyboardKey.arrowUp, 0),
      ]) {
        await tester.sendKeyEvent(key);
        await tester.pump();
        expect((history.selected, history.opened), (to, to));
        expect(
          find.byWidgetPredicate(
            (w) => w is OpenedCommit && w.commit.summary == 'Commit $to',
          ),
          findsOneWidget,
        );
        _expectInView(tester, history, to);
      }
      await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
      await tester.pump();
      final page = history.opened!;
      expect(page, inInclusiveRange(8, 14));
      _expectInView(tester, history, page);
      await tester.sendKeyEvent(LogicalKeyboardKey.pageUp);
      await tester.pump();
      expect(history.opened, 0);
    });

    testWidgets('the list is one stop of the Tab key', (tester) async {
      final history = await HistoryPanel.pump(tester);
      await _tab(tester);
      expect(_focusIsIn<EditableText>(), isTrue);
      await _tab(tester);
      expect(FocusManager.instance.primaryFocus!.debugLabel, 'commits');
      await _tab(tester);
      expect(_focusIsIn<TextButton>(), isTrue);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await _tab(tester);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      expect(FocusManager.instance.primaryFocus!.debugLabel, 'commits');

      await _press(tester, LogicalKeyboardKey.enter);
      await _tab(tester);
      expect(_focusIsIn<OpenedCommit>(), isTrue);
      expect(history.opened, 0);
    });

    testWidgets('keys do nothing while the caret is in a field', (
      tester,
    ) async {
      final history = await HistoryPanel.pump(tester);
      await history.click(2);
      await tester.pumpAndSettle();
      await tester.tap(find.byType(TextField));
      for (final key in [
        LogicalKeyboardKey.arrowDown,
        LogicalKeyboardKey.end,
        LogicalKeyboardKey.enter,
        LogicalKeyboardKey.escape,
      ]) {
        await _press(tester, key);
        expect(history.opened, 2);
      }
    });

    testWidgets('a key held down reads no commit until it is let go', (
      tester,
    ) async {
      final history = await HistoryPanel.pump(tester);
      await history.click(0);
      await tester.pumpAndSettle();
      history.git.asked.clear();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      for (var i = 0; i < 9; i++) {
        await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump(const Duration(milliseconds: 30));
      }
      expect(history.opened, 10);
      expect(
        find.byWidgetPredicate(
          (w) => w is OpenedCommit && w.commit.summary == 'Commit 10',
        ),
        findsOneWidget,
      );
      expect(find.text('Unsigned'), findsNothing);
      expect(history.git.asked.where((read) => read.startsWith('diff')), [
        'diff 1',
      ]);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      expect(history.git.asked.where((read) => read.startsWith('diff')), [
        'diff 1',
        'diff 10',
      ]);
      expect(history.git.stopped, contains('diff 1'));
    });
  });

  group('the clicked row stays under the pointer', () {
    for (final (name, open, click, from) in [
      ('below the open one', 4, 6, 0.0),
      ('above the open one', 6, 4, 0.0),
      ('the first', 3, 0, 0.0),
      ('from the first', 0, 2, 0.0),
      ('the last', 57, 59, double.infinity),
      ('above, at the end', 59, 57, double.infinity),
    ]) {
      testWidgets(name, (tester) async {
        final history = await HistoryPanel.pump(tester, height: 900);
        history.scroll.jumpTo(
          from.clamp(0, history.scroll.maxScrollExtent),
        );
        await tester.pump();
        await history.click(open);
        await tester.pumpAndSettle();
        if (name == 'the last') {
          history.scroll.jumpTo(history.scroll.maxScrollExtent);
          await tester.pump();
        }
        final row = history.topOf(click);
        final fits = row + _row + 240 <= history.list.bottom;
        await history.click(click);
        for (var i = 0; i < 12; i++) {
          if (fits) {
            expect(history.topOf(click), moreOrLessEquals(row, epsilon: 0.01));
          }
          await tester.pump(const Duration(milliseconds: 20));
        }
        await tester.pumpAndSettle();
        expect(history.opened, click);
        expect(fits, name != 'the last');
        _expectInView(tester, history, click);
      });
    }

    testWidgets('unless what opens would not fit below it', (tester) async {
      final history = await HistoryPanel.pump(tester);
      final low = (history.list.height ~/ _row) - 1;
      await history.click(low);
      await tester.pumpAndSettle();
      _expectInView(tester, history, low);
      expect(
        tester.getRect(history.panel).bottom,
        moreOrLessEquals(history.list.bottom),
      );
    });

    testWidgets('on the last row of a page still loading', (tester) async {
      final pageTwo = Completer<GraphData>();
      List<int> upTo(int end) => [for (var i = 0; i < end; i++) i];
      final history = await HistoryPanel.pump(
        tester,
        height: 900,
        data: Future.value(
          historyOf([
            for (final i in upTo(60)) historyCommit(i, count: 300),
          ], hasMore: true),
        ),
      );
      history.scroll.jumpTo(history.scroll.maxScrollExtent);
      await tester.pump();
      history.container.read(history.data.notifier).state = pageTwo.future;
      await tester.pump();
      await history.click(59);
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      _expectInView(tester, history, 59);
      final row = history.topOf(59);
      pageTwo.complete(
        historyOf([for (final i in upTo(300)) historyCommit(i, count: 300)]),
      );
      await tester.pumpAndSettle();
      expect(history.topOf(59), moreOrLessEquals(row));
      expect(history.opened, 59);
      history.scroll.jumpTo(history.scroll.pixels + 100);
      await tester.pump();
      expect(
        history.topOf(60) - history.topOf(59),
        moreOrLessEquals(_row + 240),
      );
    });
  });

  group('the movement', () {
    testWidgets('takes 200 ms and the lines cross the gap', (tester) async {
      final history = await HistoryPanel.pump(tester);
      final below = history.topOf(6);
      await history.click(5);
      var last = below;
      for (var ms = 0; ms < 200; ms += 25) {
        expect(history.topOf(6), greaterThanOrEqualTo(last));
        last = history.topOf(6);
        // The next stop is where its row is, so the line spans the gap.
        final positions = history.painter.positions;
        final lane = history.painter.nodes[6].lane;
        expect(
          positions.at(6, lane).dy - positions.at(5, lane).dy,
          moreOrLessEquals(history.topOf(6) - history.topOf(5)),
        );
        await tester.pump(const Duration(milliseconds: 25));
      }
      expect(last, inExclusiveRange(below, below + 240));
      expect(history.topOf(6), below + 240);
    });

    testWidgets('goes on from where it is when interrupted', (tester) async {
      final history = await HistoryPanel.pump(tester, height: 900);
      await history.click(3);
      await tester.pump(const Duration(milliseconds: 80));
      final open = history.topOf(4) - history.topOf(3) - _row;
      expect(open, inExclusiveRange(0, 240));
      await history.click(3);
      expect(
        history.topOf(4) - history.topOf(3) - _row,
        moreOrLessEquals(open, epsilon: 0.01),
      );
      await tester.pump(const Duration(milliseconds: 40));
      final closing = history.topOf(4) - history.topOf(3) - _row;
      expect(closing, inExclusiveRange(0, open));
      await history.click(3);
      expect(history.topOf(4) - history.topOf(3) - _row, closeTo(closing, .01));
      await tester.pump(const Duration(milliseconds: 40));
      expect(history.topOf(4) - history.topOf(3) - _row, greaterThan(closing));
      await history.click(6);
      expect(history.topOf(4) - history.topOf(3), _row);
      expect(history.topOf(7) - history.topOf(6), _row + 240);
    });

    testWidgets('is not there with reduced motion', (tester) async {
      final history = await HistoryPanel.pump(tester, reduceMotion: true);
      final below = history.topOf(4);
      await history.click(3);
      await tester.pump();
      expect(history.topOf(4), below + 240);
      await history.click(3);
      await tester.pump();
      expect(history.topOf(4), below);
    });

    testWidgets('lays out what opens once', (tester) async {
      final history = await HistoryPanel.pump(tester);
      await history.click(3);
      await tester.pump(const Duration(milliseconds: 10));
      final box = tester.renderObject<RenderBox>(history.panel);
      expect(box.size.height, 240);
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 30));
        expect(box.size.height, 240);
      }
    });
  });

  group('what is open', () {
    testWidgets('follows its commit, and closes when it is gone', (
      tester,
    ) async {
      final history = await HistoryPanel.pump(tester);
      await history.click(4);
      await tester.pumpAndSettle();
      Future<void> show(List<int> commits) async {
        history.container.read(history.data.notifier).state = Future.value(
          historyOf([for (final i in commits) historyCommit(i)]),
        );
        await tester.pumpAndSettle();
      }

      await show([70, for (var i = 0; i < 60; i++) i]);
      expect(history.opened, 4);
      expect(history.topOf(5) - history.topOf(4), _row + 240);
      await show([for (var i = 5; i < 60; i++) i]);
      expect(history.opened, isNull);
      expect(history.panel, findsNothing);
      expect(history.topOf(6) - history.topOf(5), _row);
    });

    testWidgets('a reveal request shows, and moves only what is open', (
      tester,
    ) async {
      final history = await HistoryPanel.pump(tester);
      Future<void> reveal(int i) async {
        history.container.read(selectedCommitShaProvider.notifier).state =
            shaOf(i);
        history.container
            .read(scrollRequestProvider.notifier)
            .show(historyRepo.id, shaOf(i));
        await tester.pump();
      }

      await reveal(40);
      expect((history.selected, history.opened), (40, null));
      expect(history.list.contains(tester.getCenter(history.row(40))), isTrue);
      await history.click(40);
      await tester.pump(const Duration(milliseconds: 40));
      await reveal(40);
      _expectInView(tester, history, 40);
      final gap = history.topOf(41) - history.topOf(40);
      await reveal(10);
      expect((history.selected, history.opened), (10, 10));
      _expectInView(tester, history, 10);
      expect(history.topOf(11) - history.topOf(10), closeTo(gap, .01));
    });

    testWidgets('stops the git process of the commit it leaves', (
      tester,
    ) async {
      final git = HistoryGit()..gate = Completer();
      final history = await HistoryPanel.pump(tester, git: git);
      await history.click(2);
      await tester.pump(const Duration(milliseconds: 300));
      expect(git.stopped, isEmpty);
      await history.click(3);
      await tester.pump(const Duration(milliseconds: 300));
      expect(git.stopped, unorderedEquals(['files 2', 'diff 2']));
      expect(git.asked, containsAll(['files 3', 'diff 3']));
      git.gate!.complete();
      await tester.pumpAndSettle();
    });

    testWidgets('comes back with its repository', (tester) async {
      final history = await HistoryPanel.pump(tester);
      await history.click(3);
      await tester.pumpAndSettle();
      history.container.read(selectedCommitShaProvider.notifier).state = null;
      expect(
        history.container.read(openedCommitProvider(historyRepo.id)),
        shaOf(3),
      );
    });
  });

  testWidgets('the wheel stays in the diff until a new scroll', (
    tester,
  ) async {
    final history = await HistoryPanel.pump(tester);
    await history.click(2);
    await tester.pumpAndSettle();
    final diff = tester
        .state<ScrollableState>(
          find
              .descendant(
                of: find.byType(DiffView),
                matching: find.byType(Scrollable),
              )
              .first,
        )
        .position;
    final graph = history.scroll.pixels;
    final mouse = TestPointer(1, PointerDeviceKind.mouse);
    final at = tester.getCenter(find.byType(DiffView));
    mouse.hover(at);
    var time = Duration.zero;
    Future<void> wheel(Duration after) async {
      time += after;
      await tester.sendEventToBinding(
        mouse.scroll(const Offset(0, 400), timeStamp: time),
      );
      await tester.pump();
    }

    while (diff.pixels < diff.maxScrollExtent) {
      await wheel(const Duration(milliseconds: 30));
      expect(history.scroll.pixels, graph);
    }
    await wheel(const Duration(milliseconds: 30));
    await wheel(const Duration(milliseconds: 30));
    expect(history.scroll.pixels, graph, reason: 'still the same scroll');
    await wheel(const Duration(milliseconds: 400));
    expect(history.scroll.pixels, greaterThan(graph));
  });

  testWidgets('the lower edge sets the height, which is remembered', (
    tester,
  ) async {
    final history = await HistoryPanel.pump(tester);
    await history.click(1);
    await tester.pumpAndSettle();
    double saved() =>
        history.container.read(appSettingsProvider).openedCommitHeight;
    double shown() => tester.getSize(history.panel).height;
    final edge = find.bySemanticsLabel('Height of the opened commit');

    final drag = await tester.startGesture(
      tester.getCenter(edge),
      kind: PointerDeviceKind.mouse,
    );
    await drag.moveBy(const Offset(0, 30));
    await drag.moveBy(const Offset(0, 50));
    await tester.pump();
    expect(shown(), greaterThan(280));
    expect(
      tester.getCenter(edge).dy,
      moreOrLessEquals(
        shown() - 240 + history.topOf(1) + _row + 240 - 6,
        epsilon: 1,
      ),
    );
    expect(saved(), 240, reason: 'saved once let go');
    await drag.up();
    await tester.pumpAndSettle();
    expect(saved(), shown());

    Focus.of(
      tester.element(
        find
            .descendant(
              of: edge,
              matching: find.byType(MouseRegion),
            )
            .first,
      ),
    ).requestFocus();
    await tester.pump();
    final before = saved();
    await _press(tester, LogicalKeyboardKey.arrowDown);
    expect(saved(), before + 24);
    await _press(tester, LogicalKeyboardKey.arrowUp);
    await _press(tester, LogicalKeyboardKey.arrowUp);
    expect((saved(), shown()), (before - 24, before - 24));
    expect(history.opened, 1);

    // Never too low to use, nor taller than the window.
    for (var i = 0; i < 20; i++) {
      await _press(tester, LogicalKeyboardKey.arrowUp);
    }
    expect(shown(), OpenedCommit.minHeight);
    for (var i = 0; i < 40; i++) {
      await _press(tester, LogicalKeyboardKey.arrowDown);
    }
    expect(shown(), history.list.height - _row);
    _expectInView(tester, history, 1);
  });

  testWidgets('50,000 commits with one open build the rows in view only', (
    tester,
  ) async {
    const count = 50000;
    final history = await HistoryPanel.pump(
      tester,
      data: Future.value(
        historyOf([
          for (var i = 0; i < count; i++) historyCommit(i, count: count),
        ]),
      ),
    );
    int rows() => find.byType(CommitRow, skipOffstage: false).evaluate().length;
    final closed = rows();
    expect(closed, lessThan(40));
    history.scroll.jumpTo(25000 * _row);
    await tester.pump();
    await history.click(25005);
    await tester.pumpAndSettle();
    expect(history.opened, 25005);
    expect(rows(), lessThan(40));
    await tester.sendKeyEvent(LogicalKeyboardKey.end);
    await tester.pumpAndSettle();
    expect(history.opened, count - 1);
    expect(rows(), lessThan(40));
  });

  testWidgets('History waits 150 ms before it shows a skeleton', (
    tester,
  ) async {
    final data = Completer<GraphData>();
    final history = await HistoryPanel.pump(
      tester,
      data: data.future,
      settle: false,
    );
    await tester.pump(const Duration(milliseconds: 149));
    expect(find.byType(GraphSkeleton), findsNothing);
    await tester.pump(const Duration(milliseconds: 1));
    expect(find.byType(GraphSkeleton), findsOneWidget);
    data.complete(historyOf([for (var i = 0; i < 60; i++) historyCommit(i)]));
    await tester.pump();
    await tester.pump();
    final row = history.topOf(0);
    expect(find.byType(CommitRow), findsWidgets);
    await tester.pumpAndSettle();
    expect(find.byType(GraphSkeleton), findsNothing);
    expect(history.topOf(0), row);
  });

  testWidgets('the list of files keeps the keys for itself', (tester) async {
    final history = await HistoryPanel.pump(tester);
    await history.click(2);
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(ChangedFiles),
        matching: find.textContaining('units.dart'),
      ),
    );
    await tester.pumpAndSettle();
    await _press(tester, LogicalKeyboardKey.arrowDown);
    expect(history.opened, 2);
    await _press(tester, LogicalKeyboardKey.end);
    expect(history.opened, 2);
  });
}

bool _focusIsIn<T extends Widget>() =>
    FocusManager.instance.primaryFocus!.context!
        .findAncestorWidgetOfExactType<T>() !=
    null;

Future<void> _tab(WidgetTester tester, {int times = 1}) async {
  for (var i = 0; i < times; i++) {
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
  }
}

Future<void> _press(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await tester.pumpAndSettle();
}

/// The row and all of what is open under it are in the window.
void _expectInView(WidgetTester tester, HistoryPanel history, int row) {
  expect(history.topOf(row), greaterThanOrEqualTo(history.list.top - 0.01));
  final panel = tester.getRect(history.panel);
  expect(panel.top, moreOrLessEquals(history.topOf(row) + _row));
  expect(panel.bottom, lessThanOrEqualTo(history.list.bottom + 0.01));
}
