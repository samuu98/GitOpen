import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/commit_graph/commit_node.dart';
import 'package:gitopen/application/commit_graph/lane_segment.dart';
import 'package:gitopen/domain/commits/commit_info.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/commits/commit_signature.dart';
import 'package:gitopen/ui/commit_graph/commit_row.dart';
import 'package:gitopen/ui/commit_graph/future_graph.dart';
import 'package:gitopen/ui/commit_graph/graph_lines_painter.dart';
import 'package:gitopen/ui/commit_graph/graph_map.dart';
import 'package:gitopen/ui/commit_graph/ref_decoration.dart';
import 'package:gitopen/ui/commit_graph/ref_sign.dart';
import 'package:gitopen/ui/commit_graph/signs_and_message.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

import '../../_helpers/screenshot.dart';

final _now = DateTime(2026, 6, 13, 12);

CommitNode _node(
  String letter, {
  required int lane,
  String? parent,
  List<LaneSegment> below = const [],
  String? summary,
}) {
  final author = CommitSignature('Ada Ferreira', 'ada@x.io', DateTime(2026, 6));
  return CommitNode(
    commit: CommitInfo(
      sha: CommitSha(letter * 40),
      parentShas: [if (parent != null) CommitSha(parent * 40)],
      author: author,
      committer: author,
      summary: summary ?? 'Commit $letter',
      message: 'Commit $letter',
    ),
    lane: lane,
    color: lane,
    topSegments: const [],
    bottomSegments: below,
  );
}

/// `a` on line [lane], going down to `b` on line 0.
List<CommitNode> _pair({required int lane, bool swapped = false}) => swapped
    ? [
        _node(
          'b',
          lane: 0,
          parent: 'a',
          below: [LaneSegment(0, lane, 0)],
        ),
        _node('a', lane: lane),
      ]
    : [
        _node(
          'a',
          lane: lane,
          parent: 'b',
          below: [LaneSegment(lane, 0, lane)],
        ),
        _node('b', lane: 0),
      ];

Widget _app(
  List<CommitNode> nodes, {
  int maxLane = 1,
  bool reduceMotion = false,
  double textScale = 1,
  ScrollController? controller,
  ValueListenable<DateTime>? now,
  List<RefDecoration> refs = const [],
  void Function(RefDecoration)? onRefDoubleTap,
  GraphGhosts? ghosts,
  Map<CommitSha, CommitSha> origins = const {},
}) => MaterialApp(
  theme: ThemeData(
    fontFamily: AppTypography.family,
    textTheme: AppTypography.spacing,
    extensions: [
      AppPalette.light(),
      const AppSpacing.desktop(),
      const AppRadii.desktop(),
      const AppTypography.desktop(),
      const AppMotion.standard(),
    ],
  ),
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(context).copyWith(
      disableAnimations: reduceMotion,
      textScaler: TextScaler.linear(textScale),
    ),
    child: child!,
  ),
  home: Scaffold(
    body: GraphMap(
      controller: controller ?? ScrollController(),
      nodes: nodes,
      maxLane: maxLane,
      headSha: nodes.first.commit.sha,
      hasMore: false,
      ghosts: ghosts,
      origins: origins,
      rowBuilder: (context, i, layout) => CommitRow(
        node: nodes[i],
        layout: layout,
        now: now ?? ValueNotifier(_now),
        refs: i == 0 ? refs : const [],
        isSelected: false,
        onTap: () {},
        onRefDoubleTap: onRefDoubleTap,
      ),
    ),
  ),
);

GraphLinesPainter _painter(WidgetTester tester) => tester
    .widgetList<CustomPaint>(find.byType(CustomPaint))
    .map((w) => w.painter)
    .whereType<GraphLinesPainter>()
    .single;

void main() {
  setUpAll(loadAppFonts);

  group('a new layout', () {
    const metrics = GraphMetrics.comfortable;
    Offset place(int row, int lane) => Offset(
      metrics.lanePad + lane * metrics.laneGap,
      (row + 0.5) * metrics.rowHeight,
    );

    testWidgets('moves stops, line and rows in 460 ms', (tester) async {
      await tester.pumpWidget(_app(_pair(lane: 1)));
      await tester.pumpAndSettle();
      final positions = _painter(tester).positions;
      expect(positions.at(0, 1), place(0, 1));
      final rowOfA = tester.getTopLeft(find.text('Commit a')).dy;

      // The two commits trade rows: `a` goes down one row, `b` up one.
      await tester.pumpWidget(_app(_pair(lane: 1, swapped: true)));
      expect(positions.at(1, 1), place(0, 1), reason: 'starts where it was');
      expect(positions.at(0, 0), place(1, 0));
      expect(tester.getTopLeft(find.text('Commit a')).dy, rowOfA);

      await tester.pump(const Duration(milliseconds: 230));
      final halfway = positions.at(1, 1);
      expect(halfway.dy, inExclusiveRange(place(0, 1).dy, place(1, 1).dy));

      await tester.pump(const Duration(milliseconds: 229));
      expect(positions.isMoving, isTrue);
      await tester.pump(const Duration(milliseconds: 1));
      expect(positions.isMoving, isFalse);
      expect(positions.at(1, 1), place(1, 1));
      expect(positions.at(0, 0), place(0, 0));
      expect(
        tester.getTopLeft(find.text('Commit a')).dy,
        rowOfA + metrics.rowHeight,
      );
    });

    testWidgets('interrupted halfway, starts from where things are', (
      tester,
    ) async {
      await tester.pumpWidget(_app(_pair(lane: 1), maxLane: 2));
      await tester.pumpAndSettle();
      final positions = _painter(tester).positions;
      await tester.pumpWidget(_app(_pair(lane: 1, swapped: true), maxLane: 2));
      await tester.pump(const Duration(milliseconds: 60));
      final (a, b) = (positions.at(1, 1), positions.at(0, 0));
      final textOfA = tester.getTopLeft(find.text('Commit a')).dy;

      await tester.pumpWidget(_app(_pair(lane: 2), maxLane: 2));
      expect(positions.at(0, 2), offsetMoreOrLessEquals(a));
      expect(positions.at(1, 0), offsetMoreOrLessEquals(b));
      expect(
        tester.getTopLeft(find.text('Commit a')).dy,
        moreOrLessEquals(textOfA),
      );
      await tester.pump(const Duration(milliseconds: 460));
      expect(positions.at(0, 2), place(0, 2));
      expect(positions.at(1, 0), place(1, 0));
    });

    testWidgets('a preview comes from its commit, and closes its dashes', (
      tester,
    ) async {
      CommitSha sha(String letter) => CommitSha(letter * 40);
      final now = [_node('a', lane: 0), _node('b', lane: 0)];
      await tester.pumpWidget(_app(now));
      await tester.pumpAndSettle();
      final positions = _painter(tester).positions;

      // `c` is made from `b`, `d` from nothing.
      final then = [
        _node('d', lane: 0),
        _node('c', lane: 0),
        _node('a', lane: 0),
      ];
      final ghosts = GraphGhosts(then, {sha('c'), sha('d')});
      final origins = {sha('c'): sha('b')};
      await tester.pumpWidget(_app(then, ghosts: ghosts, origins: origins));
      expect(positions.at(1, 0), place(1, 0), reason: 'where `b` was');
      expect(positions.at(0, 0), place(-1, 0), reason: 'in from above');
      expect(positions.presenceOf(0), 0);
      expect(positions.presenceOf(1), 1);
      await tester.pumpAndSettle();
      expect(positions.presenceOf(0), 1);
      expect(_painter(tester).landing.value, 1);

      // They are real, under other names.
      final real = [
        _node('f', lane: 0),
        _node('e', lane: 0),
        _node('a', lane: 0),
      ];
      final names = {sha('f'): sha('d'), sha('e'): sha('c')};
      await tester.pumpWidget(
        _app(
          real,
          ghosts: GraphGhosts(real, names.keys.toSet(), landed: true),
          origins: names,
        ),
      );
      expect(positions.at(0, 0), place(0, 0), reason: 'nothing jumps');
      expect(_painter(tester).landing.value, 0);
      await tester.pump(const Duration(milliseconds: 340));
      expect(_painter(tester).landing.value, 0);
      await tester.pump(const Duration(milliseconds: 60));
      expect(_painter(tester).landing.value, inExclusiveRange(0, 1));
      await tester.pump(const Duration(milliseconds: 60));
      expect(_painter(tester).landing.value, 1);
    });

    testWidgets('enabling reduced motion finishes a landing immediately', (
      tester,
    ) async {
      final nodes = _pair(lane: 1);
      final commits = {nodes.first.commit.sha};
      final landed = GraphGhosts(nodes, commits, landed: true);
      await tester.pumpWidget(_app(nodes, ghosts: GraphGhosts(nodes, commits)));
      await tester.pumpWidget(_app(nodes, ghosts: landed));
      await tester.pump(const Duration(milliseconds: 120));
      expect(_painter(tester).landing.value, 0);
      await tester.pumpWidget(_app(nodes, ghosts: landed, reduceMotion: true));
      expect(_painter(tester).landing.value, 1);
    });

    testWidgets('is there at once with animations disabled', (tester) async {
      await tester.pumpWidget(_app(_pair(lane: 1), reduceMotion: true));
      await tester.pumpWidget(
        _app(_pair(lane: 1, swapped: true), reduceMotion: true),
      );
      final positions = _painter(tester).positions;
      expect(positions.isMoving, isFalse);
      expect(positions.at(1, 1), place(1, 1));
      expect(positions.at(0, 0), place(0, 0));
    });
  });

  for (final width in [1000.0, 1440.0]) {
    testWidgets('60 lines leave room for the message at $width px', (
      tester,
    ) async {
      tester.view.physicalSize = Size(width, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final nodes = [
        _node(
          'a',
          lane: 0,
          parent: 'b',
          summary: 'Keep the reading position when the list reloads',
          below: [
            for (var lane = 1; lane < 60; lane++) LaneSegment(lane, lane, lane),
            const LaneSegment(0, 59, 0),
          ],
        ),
        _node('b', lane: 59),
      ];
      await tester.pumpWidget(_app(nodes, maxLane: 59));
      final painter = _painter(tester);
      expect(painter.layout.graphWidth, lessThan(width / 2));
      // The hint: the last line fades, a stop beyond it is an arrow there.
      expect(painter.layout.hiddenFromLane, isNotNull);
      final message = tester.renderObject<RenderBox>(
        find.textContaining('Keep the reading'),
      );
      expect(
        message.size.width,
        message.getMaxIntrinsicWidth(double.infinity),
        reason: 'the whole message fits',
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a long subject leaves room for both names', (tester) async {
    tester.view.physicalSize = const Size(1920, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const name = 'feature/keep-the-end';
    await tester.pumpWidget(
      _app(
        [_node('a', lane: 0, summary: 'A very long subject ' * 30)],
        refs: const [
          RefDecoration(
            name: name,
            syncedRemotes: ['origin/$name'],
            isRemote: false,
            isTag: false,
            isCurrent: false,
          ),
        ],
      ),
    );
    for (final label in [name, 'origin/$name']) {
      final text = tester.renderObject<RenderBox>(find.text(label));
      expect(text.size.width, text.getMaxIntrinsicWidth(double.infinity));
    }
  });

  testWidgets('a pinned drawer leaves the message and a whole count', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(440, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const subject = 'Keep the reading position when the list reloads';
    await tester.pumpWidget(
      _app(
        [_node('a', lane: 0, summary: subject)],
        textScale: 1.3,
        refs: [
          for (var i = 0; i < 13; i++)
            RefDecoration(
              name: 'feature/alerts-$i',
              isRemote: false,
              isTag: false,
              isCurrent: i == 0,
            ),
        ],
      ),
    );
    final room = tester.getSize(find.byType(SignsAndMessage)).width;
    expect(
      tester.getSize(find.text(subject)).width,
      greaterThanOrEqualTo(room * .4),
    );
    final left = 13 - find.byType(RefSign).evaluate().length;
    final count = tester.renderObject<RenderBox>(find.text('+$left'));
    expect(count.size.width, count.getMaxIntrinsicWidth(double.infinity));
    await tester.tap(find.text('+$left'));
    await tester.pumpAndSettle();
    expect(find.textContaining('feature/alerts-2'), findsWidgets);
  });

  testWidgets('long signs share 45% and keep the ends', (tester) async {
    tester.view.physicalSize = const Size(1000, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const name = 'feature/a-very-long-name-somebody-gave-to-this-branch';
    await tester.pumpWidget(
      _app(
        [
          _node(
            'a',
            lane: 0,
            summary: 'Keep the reading position when the list reloads',
          ),
        ],
        textScale: 1.3,
        refs: const [
          RefDecoration(
            name: name,
            syncedRemotes: ['origin/$name'],
            isRemote: false,
            isTag: false,
            isCurrent: false,
          ),
        ],
      ),
    );
    final message = tester.renderObject<RenderBox>(
      find.textContaining('Keep the reading'),
    );
    final room = tester.getSize(find.byType(SignsAndMessage)).width;
    expect(message.size.width, closeTo(room * .55, 20));
    final signs = find.byType(RefSign);
    expect(signs, findsNWidgets(2));
    final shortened = find.textContaining(RegExp(r'….*branch$'));
    expect(shortened, findsNWidgets(2));
    for (final text in tester.renderObjectList<RenderBox>(shortened)) {
      expect(text.size.width, text.getMaxIntrinsicWidth(double.infinity));
    }
    for (final sign in signs.evaluate()) {
      expect(sign.size!.width, greaterThanOrEqualTo(56));
    }
    expect(tester.takeException(), isNull);
  });

  for (final tick in [true, false]) {
    testWidgets('at 800 px with large text the current branch keeps its name'
        '${tick ? ' beside its tick' : ''}', (tester) async {
      // What the rail leaves of the window.
      tester.view.physicalSize = const Size(740, 500);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        _app(
          [
            _node(
              'a',
              lane: 3,
              summary: 'Keep the reading position when the list reloads again',
            ),
          ],
          maxLane: 5,
          textScale: 1.3,
          refs: [
            const RefDecoration(
              name: 'main',
              syncedRemotes: ['origin/main'],
              isRemote: false,
              isTag: false,
              isCurrent: true,
            ),
            if (tick)
              const RefDecoration(
                name: 'fix/drift',
                isRemote: false,
                isTag: false,
                isCurrent: false,
              ),
          ],
        ),
      );
      expect(find.byIcon(Icons.check), tick ? findsOneWidget : findsNothing);
      if (tick) {
        expect(find.text('+2'), findsOneWidget);
      } else {
        expect(find.textContaining(RegExp(r'^o.*in$')), findsOne);
      }
      final name = tester.renderObject<RenderBox>(find.text('main'));
      expect(
        name.size.width,
        greaterThanOrEqualTo(name.getMaxIntrinsicWidth(double.infinity)),
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('more than two signs collapse into a list', (tester) async {
    RefDecoration? opened;
    const branch = RefDecoration(
      name: 'fix/drift',
      isRemote: false,
      isTag: false,
      isCurrent: false,
    );
    await tester.pumpWidget(
      _app(
        [_node('a', lane: 0)],
        onRefDoubleTap: (ref) => opened = ref,
        refs: const [
          RefDecoration(
            name: 'main',
            syncedRemotes: ['origin/main'],
            isRemote: false,
            isTag: false,
            isCurrent: true,
          ),
          branch,
          RefDecoration(
            name: 'v2.4.0',
            isRemote: false,
            isTag: true,
            isCurrent: false,
          ),
          RefDecoration(
            name: 'origin/release',
            isRemote: true,
            isTag: false,
            isCurrent: false,
          ),
        ],
      ),
    );
    expect(find.byType(RefSign), findsNWidgets(2));
    expect(find.text('+3'), findsOneWidget);
    await tester.tap(find.text('+3'));
    await tester.pumpAndSettle();
    expect(
      find.text('main, level with origin/main (current)'),
      findsOneWidget,
    );
    expect(find.text('Check out v2.4.0'), findsOneWidget);
    expect(find.text('Check out origin/release'), findsOneWidget);
    await tester.tap(find.text('Check out fix/drift'));
    await tester.pumpAndSettle();
    expect(opened, same(branch));
  });

  testWidgets('a minute passing redraws the times only', (tester) async {
    final now = ValueNotifier(DateTime(2026, 6, 1, 0, 5));
    final node = _node('a', lane: 0);
    await tester.pumpWidget(_app([node], now: now));
    expect(find.text('5 min ago'), findsOneWidget);
    final row = tester.widget(find.byType(CommitRow));
    now.value = DateTime(2026, 6, 1, 0, 6);
    await tester.pump();
    expect(find.text('6 min ago'), findsOneWidget);
    expect(tester.widget(find.byType(CommitRow)), same(row));
  });
}
