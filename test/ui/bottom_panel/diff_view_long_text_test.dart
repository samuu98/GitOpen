import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/diff/diff_line.dart';
import 'package:gitopen/domain/diff/file_diff.dart';
import 'package:gitopen/ui/bottom_panel/diff_view.dart';
import 'package:gitopen/ui/common/diff_line_row.dart';
import 'package:gitopen/ui/common/diff_prefs.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

import '../../_helpers/diff_view_harness.dart';

DiffLine _added(String content, int number) => DiffLine(
  kind: DiffLineKind.addition,
  content: content,
  newLine: number,
);

FileDiff _file(String path, List<String> lines) => fileDiffFixture(
  path,
  linesAdded: lines.length,
  lines: [for (final (i, line) in lines.indexed) _added(line, i + 1)],
);

/// A megabyte on one line, as a minified file has.
String _megabyte(String start, String end) {
  final body = 'if(a!==b){return "x"}' * 50000;
  return '$start${body.substring(0, 1024 * 1024 - start.length - end.length)}'
      '$end';
}

class _Diff {
  _Diff(this.tester, List<FileDiff> files) {
    container = ProviderContainer(
      overrides: [
        gitReadOperationsProvider.overrideWithValue(
          FakeDiffReadOps(diffOf(files)),
        ),
      ],
    );
    addTearDown(container.dispose);
  }
  final WidgetTester tester;
  late final ProviderContainer container;
  String? clipboard;
  Duration slowest = Duration.zero;

  Future<void> show({Size size = const Size(780, 580), double scale = 1}) =>
      frames(() async {
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: ThemeData(extensions: [AppPalette.dark()]),
              home: MediaQuery(
                data: MediaQueryData(textScaler: TextScaler.linear(scale)),
                child: Scaffold(
                  body: Align(
                    alignment: Alignment.topLeft,
                    child: SizedBox.fromSize(
                      size: size,
                      child: DiffView(repo: _repo, sha: CommitSha('a' * 40)),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      });
  final _repo = testRepo();

  /// Runs [step] and the frames after it, noting the slowest one.
  Future<void> frames(Future<void> Function() step) async {
    slowest = Duration.zero;
    final watch = Stopwatch()..start();
    await step();
    slowest = watch.elapsed;
    for (var i = 0; i < 20; i++) {
      watch.reset();
      await tester.pump(const Duration(milliseconds: 50));
      if (watch.elapsed > slowest) slowest = watch.elapsed;
    }
  }

  ScrollPosition get position => tester
      .stateList<ScrollableState>(
        find.descendant(
          of: find.byType(DiffView),
          matching: find.byType(Scrollable),
        ),
      )
      .firstWhere((s) => s.position.axis == Axis.vertical)
      .position;

  int get longestText => tester
      .widgetList<RichText>(find.byType(RichText))
      .map((t) => t.text.toPlainText().length)
      .reduce(math.max);

  Future<String?> copy() async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          clipboard = (call.arguments as Map)['text'] as String?;
        }
        return null;
      },
    );
    await _control(LogicalKeyboardKey.keyC);
    return clipboard;
  }

  Future<void> _control(LogicalKeyboardKey key) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(key);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
  }

  Future<void> selectAll() => _control(LogicalKeyboardKey.keyA);

  Future<void> drag(Offset from, Offset to) async {
    final mouse = await tester.startGesture(
      from,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump(const Duration(milliseconds: 50));
    await mouse.moveTo(Offset.lerp(from, to, 0.5)!);
    await tester.pump(const Duration(milliseconds: 50));
    await mouse.moveTo(to);
    await tester.pump(const Duration(milliseconds: 50));
    await mouse.up();
    await tester.pump(const Duration(milliseconds: 500));
  }

  /// The left end of the code of a line.
  Offset startOf(String text) =>
      tester.getRect(find.textContaining(text)).centerLeft + const Offset(1, 0);
}

/// A diff opened when the first one, which loads fonts and code, is past.
Future<_Diff> _warm(WidgetTester tester, List<FileDiff> files) async {
  final first = _Diff(tester, [
    _file('lib/a.dart', [
      for (var i = 0; i < 2500; i++) 'final x$i = "${'word ' * (i % 9)}";',
      _megabyte('', '').substring(0, 5000),
    ]),
  ]);
  await first.show();
  for (final at in [4000.0, 20000.0, 40000.0, 8000.0]) {
    first.position.jumpTo(at);
    await tester.pump();
  }
  await tester.pumpWidget(const SizedBox());
  return _Diff(tester, files);
}

void main() {
  testWidgets('the split scrollbar sits below the last line', (tester) async {
    final diff = _Diff(tester, [
      _file('lib/tides.dart', ['reading ' * 60, 'last reading']),
    ]);
    diff.container.read(diffViewModeProvider.notifier).state =
        DiffViewMode.sideBySide;
    await diff.show(scale: 1.3);
    final hunk = tester.getRect(find.byType(HunkLines));
    final last = tester.getRect(find.textContaining('last reading'));
    expect(hunk.bottom - last.bottom, greaterThanOrEqualTo(8));
  });

  testWidgets('a line of one megabyte is clipped until asked for', (
    tester,
  ) async {
    final diff = await _warm(tester, [
      _file('dist/app.js', ['first', _megabyte('START', 'THE_END'), 'last']),
    ]);
    await diff.show();
    debugPrint('1 MB line, open: ${diff.slowest.inMilliseconds} ms');
    expect(diff.longestText, lessThanOrEqualTo(2000));
    expect(find.textContaining('START'), findsOneWidget);
    expect(find.text('last'), findsOneWidget);

    await diff.frames(
      () => tester.tap(find.text('Show full line (1,048,576 characters)')),
    );
    debugPrint('1 MB line, in full: ${diff.slowest.inMilliseconds} ms');
    expect(find.textContaining('Show full line'), findsNothing);
    expect(diff.longestText, lessThanOrEqualTo(2000));
    diff.position.jumpTo(diff.position.maxScrollExtent);
    await tester.pump();
    expect(find.textContaining('THE_END'), findsOneWidget);
    expect(find.text('last'), findsOneWidget);
  });

  testWidgets('a pair of changed megabyte lines, word by word and side by '
      'side', (tester) async {
    final diff = await _warm(tester, [
      fileDiffFixture(
        'dist/app.js',
        lines: [
          DiffLine(
            kind: DiffLineKind.deletion,
            content: _megabyte('old', 'x'),
            oldLine: 1,
          ),
          _added(_megabyte('new', 'y'), 1),
        ],
      ),
    ]);
    diff.container.read(wordDiffEnabledProvider.notifier).state = true;
    await diff.show();
    debugPrint('two 1 MB lines, words: ${diff.slowest.inMilliseconds} ms');
    expect(diff.longestText, lessThanOrEqualTo(2000));
    await diff.frames(
      () async => diff.container.read(diffViewModeProvider.notifier).state =
          DiffViewMode.sideBySide,
    );
    debugPrint('two 1 MB lines, split: ${diff.slowest.inMilliseconds} ms');
    expect(diff.longestText, lessThanOrEqualTo(2000));
    expect(find.textContaining('Show full line'), findsOneWidget);
  });

  testWidgets('a diff of 20,000 lines builds the lines in view', (
    tester,
  ) async {
    final diff = await _warm(tester, [
      _file('lib/long.dart', [
        for (var i = 0; i < 20000; i++) 'final value$i = compute($i);',
      ]),
      _file('lib/next.dart', ['after']),
    ]);
    await diff.show();
    debugPrint('20,000 lines, open: ${diff.slowest.inMilliseconds} ms');
    expect(find.byType(DiffLineRow).evaluate().length, lessThan(200));

    for (final at in [50000.0, 100000.0, 150000.0, 200000.0]) {
      await diff.frames(() async => diff.position.jumpTo(at));
      debugPrint('20,000 lines, jump: ${diff.slowest.inMilliseconds} ms');
    }
    expect(find.byType(DiffLineRow).evaluate().length, lessThan(200));
    expect(find.byType(DiffLineRow), findsWidgets);

    // A file far below, never built so far.
    expect(find.text('lib/next.dart'), findsNothing);
    diff.container.read(revealFilePathProvider.notifier).state =
        'lib/next.dart';
    await tester.pumpAndSettle();
    expect(find.text('lib/next.dart').hitTestable(), findsOneWidget);
    expect(find.textContaining('value19999 '), findsOneWidget);
  });

  testWidgets('a copy gives the text of the lines in full', (tester) async {
    final long = _megabyte('LONG', 'TAIL');
    final diff = _Diff(tester, [
      _file('a.txt', ['one', '', long, 'three', 'four']),
    ]);
    await diff.show();
    await diff.drag(diff.startOf('one'), diff.startOf('four'));
    // Compared as a whole: a failure would print the megabyte.
    expect(await diff.copy() == 'one\n\n$long\nthree', isTrue);
  });

  testWidgets('a copy keeps the lines that went out of view', (tester) async {
    final lines = [for (var i = 0; i < 3000; i++) 'text $i.'];
    final diff = _Diff(tester, [
      _file('a.txt', lines),
      _file('b.txt', ['in another file']),
    ]);
    await diff.show();
    await diff.drag(diff.startOf('text 0.'), diff.startOf('text 5.'));
    diff.position.jumpTo(diff.position.maxScrollExtent / 2);
    await tester.pump();
    expect(find.text('text 0.').hitTestable(), findsNothing);
    expect(await diff.copy(), lines.take(5).join('\n'));

    await diff.selectAll();
    // The second file starts closed: its lines are not on show.
    expect(await diff.copy(), lines.join('\n'));
  });

  for (final (scale, width) in [(1.0, 780.0), (1.3, 420.0)]) {
    testWidgets('the room left for a file is the height it has, text at '
        '$scale', (tester) async {
      final diff = _Diff(tester, [
        for (var f = 0; f < 24; f++)
          FileDiff(
            path: 'lib/some/folder/file_$f.dart',
            changeKind: FileChangeKind.values[f % 3],
            isBinary: f == 4,
            linesAdded: 3,
            linesDeleted: 0,
            truncated: f == 7,
            hunks: f == 4
                ? const []
                : [
                    for (var h = 0; h < 1 + f % 3; h++)
                      ...fileDiffFixture(
                        '',
                        header: '@@ -1,1 +1,2 @@ ${'void name ' * 12}',
                        lines: [
                          _added('final 変数 = "→ 🙂";', 1),
                          _added('$f.$h ${'x' * 2100}', 2),
                          _added('', 3),
                        ],
                      ).hunks,
                  ],
          ),
      ]);
      await diff.show(size: Size(width, 560), scale: scale);
      expect(tester.takeException(), isNull);

      final places = <int, Set<double>>{};
      void note() {
        for (var f = 0; f < 24; f++) {
          final header = find.byKey(
            ValueKey('collapse-lib/some/folder/file_$f.dart'),
          );
          if (header.evaluate().isEmpty) continue;
          (places[f] ??= {}).add(
            (tester.getTopLeft(header).dy + diff.position.pixels)
                .roundToDouble(),
          );
        }
      }

      // Down to measure what is not text, then up over measured files.
      while (diff.position.pixels < diff.position.maxScrollExtent) {
        diff.position.jumpTo(
          math.min(diff.position.pixels + 150, diff.position.maxScrollExtent),
        );
        await tester.pump();
      }
      while (diff.position.pixels > 0) {
        diff.position.jumpTo(math.max(diff.position.pixels - 150, 0));
        await tester.pump();
        note();
      }
      expect(tester.takeException(), isNull);
      expect(places.keys, hasLength(24));
      expect(places.values.where((p) => p.length > 1), isEmpty);
    });
  }
}
