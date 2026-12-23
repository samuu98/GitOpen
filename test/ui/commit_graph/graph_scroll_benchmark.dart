// Frame times while scrolling History over 50,000 synthetic commits. Not a
// `_test` file, so CI and `flutter test` skip it. Run it by path:
//
//   flutter test test/ui/commit_graph/graph_scroll_benchmark.dart
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/commit_graph/commit_graph_layout.dart';
import 'package:gitopen/application/git/repo_state_provider.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/commits/commit_info.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/commits/commit_signature.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/commit_graph/commit_graph_panel.dart';
import 'package:gitopen/ui/commit_graph/commit_graph_providers.dart';
import 'package:gitopen/ui/commit_graph/graph_map.dart';
import 'package:gitopen/ui/commit_graph/ref_decoration.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

import '../../_helpers/in_memory_db.dart';
import '../../_helpers/screenshot.dart';

const _count = 50000;
const _frames = 600;

/// A trunk with a side branch that leaves and joins again every few commits.
List<CommitInfo> _history() {
  final random = Random(7);
  CommitSha sha(int i) => CommitSha(i.toRadixString(16).padLeft(40, '0'));
  return [
    for (var i = 0; i < _count; i++)
      CommitInfo(
        sha: sha(i),
        parentShas: [
          if (i + 1 < _count) sha(min(_count - 1, i + 1 + random.nextInt(4))),
          if (i % 5 == 0 && i + 9 < _count) sha(i + 5 + random.nextInt(4)),
        ],
        author: CommitSignature(
          'Author Number${i % 9}',
          'a${i % 9}@example.com',
          DateTime(2026).subtract(Duration(minutes: 37 * i)),
        ),
        committer: CommitSignature(
          'Author Number${i % 9}',
          'a${i % 9}@example.com',
          DateTime(2026).subtract(Duration(minutes: 37 * i)),
        ),
        summary: 'Commit $i changes how the station reads its sensors',
        message: 'Commit $i changes how the station reads its sensors',
      ),
  ];
}

String _stats(List<int> micros) {
  final sorted = [...micros]..sort();
  double at(double q) => sorted[(sorted.length * q).floor()] / 1000;
  return 'p50 ${at(0.5).toStringAsFixed(2)} ms, '
      'p95 ${at(0.95).toStringAsFixed(2)} ms, '
      'p99 ${at(0.99).toStringAsFixed(2)} ms';
}

void main() {
  testWidgets('scroll 50,000 commits', (tester) async {
    await loadAppFonts();
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const repo = RepoLocation(RepoId('r'), '/r', 'r');
    final nodes = const DefaultCommitGraphLayout().compute(_history());
    var maxLane = 0;
    for (final n in nodes) {
      maxLane = max(maxLane, n.lane);
      for (final s in n.bottomSegments) {
        maxLane = max(maxLane, s.toLane);
      }
    }
    final data = GraphData(
      nodes,
      {
        for (var i = 0; i < _count; i += 11)
          nodes[i].commit.sha.value: [
            RefDecoration(
              name: 'feature/number-$i',
              isRemote: false,
              isTag: false,
              isCurrent: i == 0,
              syncedRemotes: i.isEven ? ['origin/feature/number-$i'] : [],
            ),
          ],
      },
      maxLane,
      hasMore: false,
    );
    final db = newInMemoryDb();
    addTearDown(db.close);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          commitGraphDataProvider(repo).overrideWith((ref) async => data),
          bisectStateProvider(repo).overrideWith((ref) async => null),
        ],
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: ThemeData(
            extensions: [
              AppPalette.light(),
              const AppSpacing.desktop(),
              const AppRadii.desktop(),
              const AppTypography.desktop(),
              const AppMotion.standard(),
            ],
          ),
          home: const Scaffold(
            body: RepaintBoundary(child: CommitGraphPanel(repo: repo)),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final list = tester.state<ScrollableState>(
      find.descendant(
        of: find.byType(GraphMap),
        matching: find.byType(Scrollable),
      ),
    );
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find
          .ancestor(
            of: find.byType(CommitGraphPanel),
            matching: find.byType(RepaintBoundary),
          )
          .first,
    );
    // One wheel notch of rows, then a fling that replaces most of the screen.
    for (final (name, step) in [('wheel', 53.0), ('fling', 611.0)]) {
      list.position.jumpTo(0);
      await tester.pump();
      final ui = <int>[];
      final raster = <int>[];
      for (var i = 0; i < _frames; i++) {
        list.position.jumpTo(list.position.pixels + step);
        final watch = Stopwatch()..start();
        await tester.pump(const Duration(milliseconds: 16));
        ui.add(watch.elapsedMicroseconds);
        if (i % 6 == 0) {
          await tester.runAsync(() async {
            final watch = Stopwatch()..start();
            final image = await boundary.toImage();
            await image.toByteData();
            raster.add(watch.elapsedMicroseconds);
            image.dispose();
          });
        }
      }
      debugPrint(
        'BENCH $name, maxLane $maxLane: build+layout+paint ${_stats(ui)}; '
        'raster ${_stats(raster)}',
      );
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
