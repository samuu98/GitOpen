import 'dart:async';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/github/github_api.dart';
import 'package:gitopen/application/github/github_models.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/common/diff_prefs.dart';
import 'package:gitopen/ui/github/github_providers.dart';
import 'package:gitopen/ui/github/pull_request_files_view.dart';
import 'package:gitopen/ui/github/review_diff.dart';
import 'package:gitopen/ui/github/review_thread_view.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

import '../../_helpers/fake_review_api.dart';

const _key = (slug: reviewSlug, token: reviewToken, number: reviewNumber);

Future<ProviderContainer> _pump(
  WidgetTester tester,
  FakeReviewApi api, {
  Size size = const Size(1100, 800),
  DiffViewMode mode = DiffViewMode.unified,
  double textScale = 1,
}) async {
  tester.view
    ..physicalSize = size
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final container = ProviderContainer(
    overrides: [
      gitHubApiProvider.overrideWithValue(api),
      diffViewModeProvider.overrideWith((_) => mode),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: ThemeData(extensions: [AppPalette.dark()]),
        builder: (context, child) => MediaQuery.withClampedTextScaling(
          minScaleFactor: textScale,
          maxScaleFactor: textScale,
          child: child!,
        ),
        home: const Scaffold(
          body: PullRequestFilesView(
            repo: RepoLocation(RepoId('r'), 'unused', 'repo'),
            slug: reviewSlug,
            token: reviewToken,
            number: reviewNumber,
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return container;
}

Finder _thread(String id) => find.byWidgetPredicate(
  (w) => w is ReviewThreadView && w.thread.id == id,
);

Finder _field(String label) => find.widgetWithText(TextField, label);

/// The numbers of the line that reads [text].
Offset _numbersOf(WidgetTester tester, String text) => Offset(
  tester.getRect(find.byType(ReviewDiff)).left + 10,
  tester.getCenter(find.textContaining(text)).dy,
);

Future<void> _press(
  WidgetTester tester,
  LogicalKeyboardKey key, {
  bool shift = false,
  bool control = false,
}) async {
  if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  if (control) await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await tester.sendKeyEvent(key);
  if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  if (control) await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await tester.pumpAndSettle();
}

/// A file that adds [count] lines.
PullRequestFile _long(int count) => PullRequestFile(
  filename: 'lib/log.dart',
  status: 'added',
  additions: count,
  deletions: 0,
  changes: count,
  patch: [
    '@@ -0,0 +1,$count @@',
    for (var i = 1; i <= count; i++) '+entry $i',
  ].join('\n'),
);

void main() {
  for (final mode in DiffViewMode.values) {
    testWidgets('a thread stands under its line, ${mode.name}', (tester) async {
      final api = FakeReviewApi()
        ..threads = [
          reviewThread(
            'new',
            anchor: const DiffAnchor(line: 14, side: 'RIGHT', startLine: 13),
          ),
          reviewThread('old', anchor: const DiffAnchor(line: 12, side: 'LEFT')),
        ];
      await _pump(tester, api, mode: mode);

      final diff = tester.getRect(find.byType(ReviewDiff));
      for (final (id, line) in [
        ('new', '_cosine(before'),
        ('old', 'readings.last'),
      ]) {
        final thread = tester.getRect(_thread(id));
        final row = tester.getRect(find.textContaining(line));
        expect(thread.top, greaterThanOrEqualTo(row.bottom), reason: id);
        if (mode == DiffViewMode.unified) {
          expect(thread.width, closeTo(diff.width, 1), reason: id);
          expect(thread.top, lessThan(row.bottom + 6), reason: id);
        } else {
          final isLeft = id == 'old';
          expect(thread.left, isLeft ? diff.left : closeTo(diff.center.dx, 2));
          expect(thread.right, isLeft ? closeTo(diff.center.dx, 2) : anything);
        }
      }
      // The lines after a thread go on under it.
      expect(
        tester.getRect(find.textContaining('get highest').last).top,
        greaterThan(tester.getRect(_thread('new')).bottom),
      );
    });
  }

  testWidgets('shows who wrote what, in order, and says it aloud', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    final api = FakeReviewApi()
      ..threads = [
        reviewThread(
          't1',
          comments: [
            reviewComment('a', 'Is this **right**?'),
            reviewComment('b', 'Yes', author: 'carla'),
          ],
        ),
      ];
    await _pump(tester, api);

    expect(find.text('bruno'), findsOneWidget);
    expect(find.text('Is this right?', findRichText: true), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('bruno')).dy,
      lessThan(tester.getTopLeft(find.text('carla')).dy),
    );
    final time = tester.widget<Tooltip>(
      find
          .ancestor(
            of: find.textContaining('ago').first,
            matching: find.byType(Tooltip),
          )
          .first,
    );
    expect(time.message, contains('June 2026'));
    expect(
      find.bySemanticsLabel('Thread by bruno on line 13, open, 2 comments'),
      findsOneWidget,
    );
    handle.dispose();
  });

  testWidgets('outdated and whole-file threads are at the top of the file', (
    tester,
  ) async {
    final api = FakeReviewApi()
      ..threads = [
        ReviewThread(
          id: 'outdated',
          path: 'lib/tide.dart',
          originalAnchor: const DiffAnchor(line: 3, side: 'RIGHT'),
          isOutdated: true,
          comments: [
            reviewComment(
              'a',
              'Too slow',
              diffHunk: '@@ -1,2 +1,3 @@\n one\n two\n+sleep(100);',
            ),
          ],
        ),
        ReviewThread(
          id: 'file',
          path: 'lib/tide.dart',
          isOnFile: true,
          comments: [reviewComment('b', 'Split this file')],
        ),
        reviewThread('gone', path: 'lib/removed.dart', anchor: null),
      ];
    await _pump(tester, api);

    final first = tester.getRect(find.textContaining('final Harbour'));
    for (final id in ['outdated', 'file']) {
      expect(tester.getRect(_thread(id)).bottom, lessThan(first.top));
    }
    expect(find.text('Outdated'), findsOneWidget);
    expect(find.text('Written on line 3'), findsOneWidget);
    expect(find.textContaining('sleep(100);'), findsOneWidget);
    expect(find.text('The whole file'), findsOneWidget);

    await tester.tap(find.text('removed.dart'));
    await tester.pumpAndSettle();
    expect(find.text('Words of gone', findRichText: true), findsOneWidget);
  });

  testWidgets('a suggestion reads as the change it would make', (tester) async {
    final api = FakeReviewApi()
      ..threads = [
        reviewThread(
          't1',
          comments: [
            reviewComment(
              'a',
              'Shorter:\n```suggestion\n    final pair = _around(time);\n```',
              diffHunk:
                  '@@ -12 +12,2 @@\n+  double heightAt(DateTime time) {\n'
                  '+    final (before, after) = _around(time);',
            ),
          ],
        ),
      ];
    await _pump(tester, api);
    expect(find.textContaining('final pair = _around(time);'), findsOneWidget);
    expect(
      find.textContaining('final (before, after) = _around(time);'),
      findsNWidgets(2),
      reason: 'in the diff, and as the line it takes away',
    );
  });

  testWidgets('an image stays a link: nothing loads by itself', (tester) async {
    final api = FakeReviewApi()
      ..threads = [
        reviewThread(
          't1',
          comments: [
            reviewComment(
              'a',
              '![chart](https://example.org/chart.png)\n'
                  '<img src="https://example.org/pixel.png">',
            ),
          ],
        ),
      ];
    await _pump(tester, api);
    expect(find.byType(Image), findsNothing);
    expect(find.textContaining('chart'), findsWidgets);
  });

  testWidgets('a reply shows on its way, fails, is tried again and lands', (
    tester,
  ) async {
    final api = FakeReviewApi()
      ..threads = [reviewThread('t1')]
      ..sendError = const GitHubApiException(
        GitHubApiErrorKind.validation,
        'GitHub is having a rest.',
      )
      ..gate = Completer<void>();
    await _pump(tester, api);

    await tester.tap(find.text('Reply'));
    await tester.pumpAndSettle();
    await tester.enterText(_field('Reply to bruno'), 'Done');
    await tester.pump();
    await tester.tap(find.text('Reply'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('Sending'), findsOneWidget);
    await _pressSend(tester);
    expect(api.sent, ['reply t1: Done']);

    api.gate!.complete();
    await tester.pumpAndSettle();
    expect(find.textContaining('GitHub is having a rest.'), findsOneWidget);
    expect(find.text('Done'), findsOneWidget);

    api.sendError = null;
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(_field('Reply to bruno'), findsNothing);
    expect(find.text('Done', findRichText: true), findsOneWidget);
    expect(find.text('ada'), findsOneWidget);
  });

  testWidgets('what is written stays in sight, with why it failed', (
    tester,
  ) async {
    final api = FakeReviewApi()
      ..files = [_long(60)]
      ..threads = [
        reviewThread(
          't1',
          path: 'lib/log.dart',
          anchor: const DiffAnchor(line: 18, side: 'RIGHT'),
        ),
      ]
      ..sendError = const GitHubApiException(
        GitHubApiErrorKind.network,
        'No network.',
      );
    await _pump(tester, api, size: const Size(1000, 480));
    final view = tester.getRect(find.byType(ReviewDiff));
    void isInSight(Finder what) {
      expect(tester.getRect(what).top, greaterThan(view.top));
      expect(tester.getRect(what).bottom, lessThan(view.bottom));
    }

    await tester.tap(find.byTooltip('Next open thread (F8)'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Reply'));
    await tester.pumpAndSettle();
    isInSight(find.text('Cancel'));
    tester.testTextInput.enterText('Done');
    await tester.pump();
    await _pressSend(tester);
    await tester.pumpAndSettle();
    isInSight(find.text('Retry'));
    isInSight(find.textContaining('No network.'));
  });

  testWidgets('resolves and reopens from the thread', (tester) async {
    final api = FakeReviewApi()..threads = [reviewThread('t1')];
    await _pump(tester, api);
    expect(find.text('2 files, 1 open'), findsOneWidget);

    await tester.tap(find.text('Resolve'));
    await tester.pumpAndSettle();
    expect(find.text('Resolved by ada'), findsOneWidget);
    expect(find.text('2 files'), findsOneWidget);
    expect(find.text('Reply'), findsNothing, reason: 'it closes');

    await tester.tap(find.byTooltip('Show this resolved thread'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Reopen'));
    await tester.pumpAndSettle();
    expect(api.sent, ['resolve t1', 'reopen t1']);
    expect(find.text('2 files, 1 open'), findsOneWidget);
  });

  testWidgets('what the account may not do is not offered, with the reason', (
    tester,
  ) async {
    final api = FakeReviewApi()
      ..closed = CommentsClosed.locked
      ..threads = [reviewThread('t1', canResolve: false)];
    await _pump(tester, api);
    expect(find.text('Reply'), findsNothing);
    expect(find.text('Resolve'), findsNothing);
    expect(find.byTooltip('Pick lines to comment on'), findsNothing);
    expect(find.textContaining('conversation is locked'), findsNWidgets(2));
    expect(find.textContaining('people with write access'), findsWidgets);
    await tester.tapAt(_numbersOf(tester, 'final Harbour'));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
  });

  testWidgets('the mouse picks a line, or more by drawing over the numbers', (
    tester,
  ) async {
    final api = FakeReviewApi();
    await _pump(tester, api);

    await tester.tapAt(_numbersOf(tester, 'readings.last'));
    await tester.pumpAndSettle();
    expect(_field('Comment on old line 12'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    final mouse = await tester.startGesture(
      _numbersOf(tester, 'Between two'),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    await mouse.moveTo(_numbersOf(tester, '_around(time)'));
    await tester.pump();
    await mouse.moveTo(_numbersOf(tester, '_cosine(before'));
    await tester.pump();
    await mouse.up();
    await tester.pumpAndSettle();
    await tester.enterText(_field('Comment on lines 11 to 14'), 'All of it');
    await tester.pump();
    await tester.tap(find.text('Comment'));
    await tester.pumpAndSettle();
    expect(
      api.sent.single,
      'comment lib/tide.dart '
      '{line: 14, side: RIGHT, start_line: 11, start_side: RIGHT} '
      'on head: All of it',
    );
    expect(find.text('All of it', findRichText: true), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
  });

  testWidgets('drawing over the numbers ends where the pointer is let go', (
    tester,
  ) async {
    final api = FakeReviewApi()..files = [_long(900)];
    await _pump(tester, api, size: const Size(1000, 480));
    Offset numbers(String line) => Offset(
      tester.getRect(find.byType(ReviewDiff)).left + 10,
      tester.getCenter(find.text(line)).dy,
    );
    final mouse = await tester.startGesture(
      numbers('entry 2'),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    await mouse.moveTo(numbers('entry 4'));
    await tester.pump();

    // The line it began on is not built any more.
    tester
        .stateList<ScrollableState>(
          find.descendant(
            of: find.byType(ReviewDiff),
            matching: find.byType(Scrollable),
          ),
        )
        .firstWhere((s) => s.position.axis == Axis.vertical)
        .position
        .jumpTo(6000);
    await tester.pumpAndSettle();
    expect(find.text('entry 2'), findsNothing);
    final last = tester
        .widgetList<Text>(find.textContaining(RegExp(r'^entry \d+$')))
        .map((text) => text.data ?? text.textSpan!.toPlainText())
        .firstWhere(
          (line) => tester.getCenter(find.text(line)).dy > 250,
        );
    await mouse.moveTo(numbers(last));
    await tester.pump();
    await mouse.up();
    await tester.pumpAndSettle();
    expect(
      _field('Comment on lines 2 to ${last.split(' ').last}'),
      findsOneWidget,
    );
  });

  testWidgets('a drag taken away by the system writes nothing', (tester) async {
    await _pump(tester, FakeReviewApi());
    final mouse = await tester.startGesture(
      _numbersOf(tester, 'Between two'),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    await mouse.moveTo(_numbersOf(tester, '_around(time)'));
    await tester.pump();
    await mouse.cancel();
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
  });

  testWidgets('a comment goes on the commit its lines were read for', (
    tester,
  ) async {
    final api = FakeReviewApi();
    // The author pushes after the pull request is read, before its files are.
    api.onFiles = () async => api.headSha = 'new';
    await _pump(tester, api);
    await tester.tapAt(_numbersOf(tester, '_cosine(before'));
    await tester.pumpAndSettle();
    await tester.enterText(_field('Comment on line 14'), 'Why?');
    await tester.pump();
    await tester.tap(find.text('Comment'));
    await tester.pumpAndSettle();
    expect(api.sent.single, endsWith('on new: Why?'));
  });

  testWidgets('a comment asks when a line only reads like its own', (
    tester,
  ) async {
    PullRequestFile file(List<String> lines) => PullRequestFile(
      filename: 'lib/close.dart',
      status: 'added',
      additions: lines.length,
      deletions: 0,
      changes: lines.length,
      patch: [
        '@@ -0,0 +1,${lines.length} @@',
        for (final line in lines) '+$line',
      ].join('\n'),
    );
    final api = FakeReviewApi()
      ..files = [
        file(['low() {', '  slow;', '}', 'high() {', '  fast;', '}']),
      ];
    final container = await _pump(tester, api);
    await tester.tapAt(
      Offset(
        tester.getRect(find.byType(ReviewDiff)).left + 10,
        tester.getCenter(find.text('}').first).dy,
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(_field('Comment on line 3'), 'Closes low');
    await tester.pump();

    api.files = [
      file(['high() {', '  fast;', '}']),
    ];
    container.invalidate(githubPullRequestFilesProvider(_key));
    await tester.pumpAndSettle();
    expect(find.text('Closes low'), findsOneWidget);
    expect(find.textContaining('have changed'), findsOneWidget);
  });

  testWidgets('the keyboard picks lines, writes and sends', (tester) async {
    final api = FakeReviewApi();
    await _pump(tester, api);
    await tester.tap(find.byTooltip('Pick lines to comment on'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Line 8.'), findsOneWidget);
    await _press(tester, LogicalKeyboardKey.arrowDown);
    await _press(tester, LogicalKeyboardKey.arrowDown, shift: true);
    expect(find.textContaining('Lines 9 to 10.'), findsOneWidget);
    await _press(tester, LogicalKeyboardKey.enter);
    // The focus is in the field: what is typed next goes there.
    tester.testTextInput.enterText('Order these');
    await tester.pump();
    await _pressSend(tester);
    expect(
      api.sent.single,
      'comment lib/tide.dart '
      '{line: 10, side: RIGHT, start_line: 9, start_side: RIGHT} '
      'on head: Order these',
    );
  });

  testWidgets('a comment on the whole file', (tester) async {
    final api = FakeReviewApi();
    await _pump(tester, api);
    await tester.tap(find.byTooltip('Comment on the whole file'));
    await tester.pumpAndSettle();
    await tester.enterText(_field('Comment on the whole file'), 'Split it');
    await tester.pump();
    await tester.tap(find.text('Comment'));
    await tester.pumpAndSettle();
    expect(api.sent.single, 'comment lib/tide.dart null on head: Split it');
  });

  testWidgets('one command goes over the open threads of all files', (
    tester,
  ) async {
    final api = FakeReviewApi()
      ..files = [_long(900), ...reviewFiles]
      ..threads = [
        reviewThread(
          'far',
          path: 'lib/log.dart',
          anchor: const DiffAnchor(line: 700, side: 'RIGHT'),
        ),
        reviewThread(
          'near',
          path: 'lib/log.dart',
          anchor: const DiffAnchor(line: 710, side: 'RIGHT'),
        ),
        reviewThread('done', isResolved: true),
        reviewThread(
          'wind',
          path: 'lib/forecast/wind.dart',
          anchor: const DiffAnchor(line: 2, side: 'RIGHT'),
        ),
      ];
    await _pump(tester, api);
    expect(_thread('far'), findsNothing, reason: 'far below, not built');

    bool isOn(String id) =>
        tester.widget<ReviewThreadView>(_thread(id)).focusNode.hasPrimaryFocus;

    await tester.tap(find.byTooltip('Next open thread (F8)'));
    await tester.pumpAndSettle();
    expect(isOn('far'), isTrue);
    final view = tester.getRect(find.byType(ReviewDiff));
    final thread = tester.getRect(_thread('far'));
    expect(thread.top, greaterThan(view.top));
    expect(thread.bottom, lessThanOrEqualTo(view.bottom));
    expect(
      tester.getRect(find.text('entry 700')).bottom,
      lessThanOrEqualTo(thread.top),
    );

    await _press(tester, LogicalKeyboardKey.f8);
    expect(isOn('near'), isTrue, reason: 'in the same file');
    await _press(tester, LogicalKeyboardKey.f8);
    expect(isOn('wind'), isTrue, reason: 'over the resolved one');
    await _press(tester, LogicalKeyboardKey.f8);
    expect(isOn('far'), isTrue, reason: 'around');
    await _press(tester, LogicalKeyboardKey.f8, shift: true);
    expect(isOn('wind'), isTrue);
  });

  testWidgets('a draft outlives another file, a reload and moved lines', (
    tester,
  ) async {
    final api = FakeReviewApi();
    final container = await _pump(tester, api);
    await tester.tapAt(_numbersOf(tester, '_cosine(before'));
    await tester.pumpAndSettle();
    await tester.enterText(_field('Comment on line 14'), 'Unfinished');
    await tester.pump();

    await tester.tap(find.text('wind.dart'));
    await tester.pumpAndSettle();
    expect(find.text('Unfinished'), findsNothing);
    await tester.tap(find.text('tide.dart'));
    await tester.pumpAndSettle();
    expect(find.text('Unfinished'), findsOneWidget);

    // Two lines came in over it.
    api.files = [
      PullRequestFile(
        filename: 'lib/tide.dart',
        status: 'modified',
        additions: 6,
        deletions: 2,
        changes: 8,
        patch: tidePatch
            .replaceFirst('+8,10', '+8,12')
            .replaceFirst('  final Harbour', '+// a\n+// b\n   final Harbour'),
      ),
    ];
    container.invalidate(githubPullRequestFilesProvider(_key));
    await tester.pumpAndSettle();
    expect(_field('Comment on line 16'), findsOneWidget);
    expect(find.text('Unfinished'), findsOneWidget);

    // And now its line is gone.
    api.files = [reviewFiles.last];
    container.invalidate(githubPullRequestFilesProvider(_key));
    await tester.pumpAndSettle();
    await tester.tap(find.text('tide.dart'));
    await tester.pumpAndSettle();
    expect(find.text('Unfinished'), findsOneWidget);
    expect(find.textContaining('have changed'), findsOneWidget);
  });

  testWidgets('says why comments are missing', (tester) async {
    final api = FakeReviewApi()
      ..readError = const GitHubApiException(
        GitHubApiErrorKind.network,
        'No network.',
      );
    await _pump(tester, api);
    expect(find.textContaining('final Harbour'), findsOneWidget);
    expect(find.textContaining('No network.'), findsOneWidget);
    expect(find.byTooltip('Pick lines to comment on'), findsNothing);

    api
      ..readError = null
      ..gap = ReviewThreadsGap.limited;
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.textContaining('some comments are missing'), findsOneWidget);

    api.gap = ReviewThreadsGap.tooMany;
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.textContaining('more comments than shown'), findsOneWidget);
  });

  testWidgets('300 files and a long file stay cheap to show', (tester) async {
    final api = FakeReviewApi()
      ..files = [
        _long(3000),
        for (var i = 0; i < 299; i++)
          PullRequestFile(
            filename: 'lib/part_$i.dart',
            status: 'modified',
            additions: 1,
            deletions: 0,
            changes: 1,
            patch: '@@ -1 +1,2 @@\n a\n+b',
          ),
      ]
      ..threads = [
        for (var i = 1; i <= 100; i++)
          reviewThread(
            't$i',
            path: 'lib/log.dart',
            anchor: DiffAnchor(line: i * 30, side: 'RIGHT'),
          ),
      ];
    await _pump(tester, api);
    expect(find.text('300 files, 100 open'), findsOneWidget);
    expect(
      find.byType(ReviewThreadView, skipOffstage: false).evaluate().length,
      lessThan(8),
    );
    expect(
      find.textContaining('part_', skipOffstage: false).evaluate().length,
      lessThan(40),
    );
  });

  for (final size in const [Size(520, 600), Size(700, 600)]) {
    for (final mode in DiffViewMode.values) {
      testWidgets('nothing is cut at ${size.width} and 130%, ${mode.name}', (
        tester,
      ) async {
        final api = FakeReviewApi()
          ..closed = CommentsClosed.locked
          ..threads = [
            reviewThread(
              't1',
              path: 'lib/log.dart',
              anchor: const DiffAnchor(line: 2, side: 'RIGHT'),
              canResolve: false,
            ),
          ]
          ..files = [_long(6), ...reviewFiles];
        final container = await _pump(
          tester,
          api,
          size: size,
          mode: mode,
          textScale: 1.3,
        );
        api
          ..closed = null
          ..threads = [
            reviewThread(
              't1',
              path: 'lib/log.dart',
              anchor: const DiffAnchor(line: 2, side: 'RIGHT'),
            ),
          ];
        container.invalidate(githubReviewThreadsProvider(_key));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('Reply'));
        await tester.tap(find.text('Reply'));
        await tester.pumpAndSettle();
        expect(_field('Reply to bruno'), findsOneWidget);
        // An overflow fails the test by itself.
        expect(tester.takeException(), isNull);
      });
    }
  }
}

Future<void> _pressSend(WidgetTester tester) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await tester.sendKeyEvent(LogicalKeyboardKey.enter);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await tester.pump(const Duration(milliseconds: 300));
}
