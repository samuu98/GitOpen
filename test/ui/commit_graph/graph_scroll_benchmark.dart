// Frame times while scrolling History over 50,000 synthetic commits. Not a
// `_test` file, so CI and `flutter test` skip it. Run it by path:
//
//   flutter test test/ui/commit_graph/graph_scroll_benchmark.dart
import 'dart:convert';
import 'dart:math';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/commit_graph/commit_graph_layout.dart';
import 'package:gitopen/application/commit_graph/commit_node.dart';
import 'package:gitopen/application/git/branch_preview.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/git/repo_state_provider.dart';
import 'package:gitopen/application/git/stopped_operation.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/settings/app_settings_notifier.dart';
import 'package:gitopen/domain/commits/commit_info.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/commits/commit_signature.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/domain/status/repo_status.dart';
import 'package:gitopen/domain/status/working_file_entry.dart';
import 'package:gitopen/infrastructure/git/git_identity_service.dart';
import 'package:gitopen/ui/commit_graph/commit_graph_panel.dart';
import 'package:gitopen/ui/commit_graph/commit_graph_providers.dart';
import 'package:gitopen/ui/commit_graph/graph_map.dart';
import 'package:gitopen/ui/commit_graph/ref_decoration.dart';
import 'package:gitopen/ui/commit_graph/ref_sign.dart';
import 'package:gitopen/ui/conflicts/conflict_draft.dart';
import 'package:gitopen/ui/conflicts/conflict_resolution_panel.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

import '../../_helpers/fake_settings_store.dart';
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

  testWidgets('drag a branch and preview it over 50,000 commits', (
    tester,
  ) async {
    await loadAppFonts();
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const repo = RepoLocation(RepoId('r'), '/r', 'r');
    final (:nodes, :end) = const DefaultCommitGraphLayout().computeFrom(
      const CommitGraphState(),
      _history(),
    );
    RefDecoration sign(String name, {bool current = false}) => RefDecoration(
      name: name,
      isRemote: false,
      isTag: false,
      isCurrent: current,
    );
    final data = GraphData(
      nodes,
      {
        nodes[0].commit.sha.value: [sign('main', current: true)],
        for (var i = 11; i < _count; i += 11)
          nodes[i].commit.sha.value: [sign('feature/number-$i')],
      },
      end.maxLane,
      hasMore: false,
      headSha: nodes[0].commit.sha,
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appSettingsProvider.overrideWith(
            (ref) => AppSettingsNotifier(FakeSettingsStore()),
          ),
          commitGraphDataProvider(repo).overrideWith((ref) async => data),
          bisectStateProvider(repo).overrideWith((ref) async => null),
          branchesProvider(repo).overrideWith((ref) async => []),
          repoStateProvider(
            repo,
          ).overrideWith((ref) async => InProgressOp.none),
          repoStatusProvider(repo).overrideWith(
            (ref) async => const RepoStatus(
              isDetached: false,
              isBare: false,
              entries: [],
            ),
          ),
          branchPreviewReaderProvider.overrideWithValue(_Foreseen(nodes)),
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
          home: const Scaffold(body: CommitGraphPanel(repo: repo)),
        ),
      ),
    );
    await tester.pumpAndSettle();

    Finder signOf(String name) => find.byWidgetPredicate(
      (w) => w is RefSign && w.decoration.name == name,
    );
    final dragging = <int>[];
    final opening = <int>[];
    Future<void> frames(int count, List<int> into) async {
      for (var i = 0; i < count; i++) {
        final watch = Stopwatch()..start();
        await tester.pump(const Duration(milliseconds: 16));
        into.add(watch.elapsedMicroseconds);
      }
    }

    // The first round warms the code up.
    for (var round = 0; round < 11; round++) {
      if (round == 1) {
        dragging.clear();
        opening.clear();
      }
      final from = tester.getCenter(signOf('feature/number-11'));
      final to = tester.getCenter(signOf('main'));
      final mouse = await tester.startGesture(
        from,
        kind: PointerDeviceKind.mouse,
      );
      await mouse.moveBy(const Offset(5, 5));
      for (var i = 0; i <= 60; i++) {
        await mouse.moveTo(Offset.lerp(from, to, i / 60)!);
        await frames(1, dragging);
      }
      await mouse.up();
      await frames(40, opening);
      expect(find.text('preview'), findsOneWidget);
      await tester.tap(find.text('Rebase').first);
      await frames(40, opening);
      expect(find.text('preview'), findsWidgets);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await frames(40, opening);
      expect(find.text('preview'), findsNothing);
    }
    debugPrint(
      'BENCH drag ${_stats(dragging)}; card, switch and cancel '
      '${_stats(opening)}, worst ${opening.reduce(max) / 1000} ms',
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('open a conflict in the line of 50,000 commits', (tester) async {
    await loadAppFonts();
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const repo = RepoLocation(RepoId('r'), '/r', 'r');
    final (:nodes, :end) = const DefaultCommitGraphLayout().computeFrom(
      const CommitGraphState(),
      _history(),
    );
    final git = _Stopped(nodes);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appSettingsProvider.overrideWith(
            (ref) => AppSettingsNotifier(FakeSettingsStore()),
          ),
          gitReadOperationsProvider.overrideWithValue(git),
          conflictDraftsProvider.overrideWithValue(ConflictDrafts()),
          gitIdentityServiceProvider.overrideWithValue(_Me()),
          commitGraphDataProvider(repo).overrideWith(
            (ref) async => GraphData(
              nodes,
              {
                for (var i = 0; i < _count; i += 11)
                  nodes[i].commit.sha.value: [
                    RefDecoration(
                      name: 'feature/number-$i',
                      isRemote: false,
                      isTag: false,
                      isCurrent: i == 0,
                    ),
                  ],
              },
              end.maxLane,
              hasMore: false,
              headSha: nodes[0].commit.sha,
            ),
          ),
          bisectStateProvider(repo).overrideWith((ref) async => null),
          branchesProvider(repo).overrideWith((ref) async => []),
          remoteBranchesProvider(repo).overrideWith((ref) async => []),
          repoStateProvider(repo).overrideWith(
            (ref) async =>
                git.inConflict ? InProgressOp.merge : InProgressOp.none,
          ),
          repoStatusProvider(repo).overrideWith((ref) => git.getStatus(repo)),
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
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) => CommitGraphPanel(
                repo: repo,
                inConflict:
                    ref.watch(repoStatusProvider(repo)).value?.hasConflicts ??
                    false,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(CommitGraphPanel)),
    );
    Future<void> frames(int count, List<int> into) async {
      for (var i = 0; i < count; i++) {
        final watch = Stopwatch()..start();
        await tester.pump(const Duration(milliseconds: 16));
        into.add(watch.elapsedMicroseconds);
      }
    }

    Future<void> turn(List<int> into, {required bool on}) async {
      git.inConflict = on;
      container
        ..invalidate(repoStatusProvider(repo))
        ..invalidate(repoStateProvider(repo));
      await frames(40, into);
      expect(
        find.byType(ConflictResolutionPanel),
        on ? findsOneWidget : findsNothing,
      );
    }

    Future<void> scroll(String name) async {
      final position = tester
          .state<ScrollableState>(
            find
                .descendant(
                  of: find.byType(GraphMap),
                  matching: find.byType(Scrollable),
                )
                .first,
          )
          .position;
      // Slowly past the view, then away from it.
      for (final (pace, step, count) in [
        ('wheel', 53.0, 20),
        ('fling', 611.0, 60),
      ]) {
        final took = <int>[];
        for (var round = 0; round < 10; round++) {
          position.jumpTo(0);
          await tester.pump();
          for (var i = 0; i < count; i++) {
            position.jumpTo(position.pixels + step);
            await frames(1, took);
          }
        }
        position.jumpTo(0);
        await tester.pump();
        debugPrint('BENCH $pace, $name: ${_stats(took)}');
      }
    }

    final opening = <int>[];
    final closing = <int>[];
    // The first round warms the code up.
    for (var round = 0; round < 11; round++) {
      if (round == 1) {
        opening.clear();
        closing.clear();
      }
      await turn(opening, on: true);
      await turn(closing, on: false);
    }
    for (final (name, took) in [('open', opening), ('close', closing)]) {
      debugPrint(
        'BENCH $name a conflict: ${_stats(took)}, '
        'worst ${took.reduce(max) / 1000} ms',
      );
    }
    await scroll('no conflict');
    await turn([], on: true);
    await scroll('conflict open');
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

class _Me extends GitIdentityService {
  @override
  Future<({String? name, String? email})> readEffective(
    RepoLocation repo,
  ) async => (name: 'Author Number0', email: 'a0@example.com');
}

/// A merge of one file, stopped while [inConflict].
class _Stopped implements GitReadOperations {
  _Stopped(this.nodes);

  final List<CommitNode> nodes;
  bool inConflict = false;

  @override
  Future<RepoStatus> getStatus(RepoLocation repo) async => RepoStatus(
    isDetached: false,
    isBare: false,
    currentBranch: 'feature/number-0',
    entries: [
      if (inConflict)
        const WorkingFileEntry(
          path: 'lib/units.dart',
          indexState: WorkingFileState.unmodified,
          workingTreeState: WorkingFileState.conflicted,
          unmerged: UnmergedKind.bothModified,
        ),
    ],
  );

  @override
  Future<StoppedOperation> getStoppedOperation(
    RepoLocation repo,
    InProgressOp op,
  ) async => StoppedOperation(
    op: op,
    commit: nodes[11].commit.sha,
    subject: nodes[11].commit.summary,
    name: 'feature/number-11',
    waiting: true,
  );

  @override
  Stream<CommitInfo> getCommits(RepoLocation repo, CommitQuery query) =>
      Stream.value(nodes[11].commit);

  @override
  Future<Uint8List?> readWorkingFile(RepoLocation repo, String path) async =>
      path == 'lib/units.dart'
      ? utf8.encode(
          [
            for (var i = 0; i < 300; i++)
              i % 60 == 30
                  ? '<<<<<<< HEAD\nfinal ours$i = $i;\n=======\n'
                        'final theirs$i = $i;\n>>>>>>> feature/number-11\n'
                  : 'final line$i = $i;\n',
          ].join(),
        )
      : null;

  @override
  Future<Uint8List?> readConflictSide(
    RepoLocation repo,
    String path, {
    required bool ours,
  }) async => null;

  @override
  Future<bool> isConflictEdited(RepoLocation repo, String path) async => false;

  @override
  Future<int> conflictMarkerSize(RepoLocation repo, String path) async => 7;

  @override
  Future<Map<String, int?>> conflictMarkersLeft(
    RepoLocation repo,
    List<String> paths,
  ) async => {for (final path in paths) path: 5};

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} is not faked');
}

/// What git would answer, at once.
class _Foreseen implements BranchPreviewReader {
  _Foreseen(this.nodes);

  final List<CommitNode> nodes;

  @override
  Stream<BranchPreview> foresee(
    RepoLocation repo,
    PreviewRequest request,
  ) async* {
    final rebases = request.action == PreviewAction.rebase;
    final facts = BranchPreview(
      request: request,
      tips: PreviewTips(
        source: nodes[11].commit.sha,
        target: nodes[0].commit.sha,
        head: nodes[0].commit.sha,
        branch: 'refs/heads/main',
      ),
      result: rebases ? PreviewResult.rewritten : PreviewResult.mergeCommit,
      replayed: rebases
          ? [for (var i = 30; i >= 11; i--) nodes[i].commit]
          : const [],
      commits: 20,
      author: nodes[0].commit.author,
    );
    yield facts;
    yield facts.copyWith(conflicts: const NoConflicts());
  }

  @override
  Future<PreviewTips?> tips(RepoLocation repo, PreviewRequest request) async =>
      null;
}
