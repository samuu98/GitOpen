import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/application/commit_graph/commit_graph_layout.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/git/repo_state_provider.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/settings/app_settings_notifier.dart';
import 'package:gitopen/domain/commits/commit_info.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/commits/commit_signature.dart';
import 'package:gitopen/domain/diff/diff_line.dart';
import 'package:gitopen/domain/diff/diff_result.dart';
import 'package:gitopen/domain/diff/diff_spec.dart';
import 'package:gitopen/domain/diff/file_diff.dart';
import 'package:gitopen/domain/files/file_tree_entry.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/bottom_panel/opened_commit.dart';
import 'package:gitopen/ui/commit_graph/commit_graph_panel.dart';
import 'package:gitopen/ui/commit_graph/commit_graph_providers.dart';
import 'package:gitopen/ui/commit_graph/graph_lines_painter.dart';
import 'package:gitopen/ui/commit_graph/ref_decoration.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

import 'diff_view_harness.dart';
import 'fake_settings_store.dart';

const historyRepo = RepoLocation(RepoId('r'), '/r', 'r');

CommitSha shaOf(int i) => CommitSha(i.toRadixString(16).padLeft(40, '0'));

CommitInfo historyCommit(int i, {int? count, String? message}) {
  final random = Random(i);
  bool there(int parent) => count == null || parent < count;
  final when = DateTime(2026, 6, 13).subtract(Duration(minutes: 37 * i));
  final author = CommitSignature('Ada Ferreira', 'ada@x.io', when);
  return CommitInfo(
    sha: shaOf(i),
    parentShas: [
      if (there(i + 1)) shaOf(i + 1),
      if (i % 5 == 0 && there(i + 7)) shaOf(i + 3 + random.nextInt(4)),
    ],
    author: author,
    committer: author,
    summary: 'Commit $i',
    message: message ?? 'Commit $i',
  );
}

/// [commits] with their lines, newest first.
GraphData historyOf(
  List<CommitInfo> commits, {
  bool hasMore = false,
  Map<String, List<RefDecoration>> refs = const {},
}) {
  final nodes = const DefaultCommitGraphLayout().compute(commits);
  var maxLane = 0;
  for (final node in nodes) {
    maxLane = max(maxLane, node.lane);
    for (final line in node.bottomSegments) {
      maxLane = max(maxLane, line.toLane);
    }
  }
  return GraphData(nodes, refs, maxLane, hasMore: hasMore);
}

/// Git behind an opened commit, which says what it was asked and which reads
/// were stopped.
class HistoryGit implements GitReadOperations {
  HistoryGit({this.message, this.files, this.commit});

  final String? message;
  final CommitInfo? commit;

  /// What every commit changes.
  final List<FileDiff>? files;

  /// Holds every answer back until it completes.
  Completer<void>? gate;
  final asked = <String>[];
  final stopped = <String>[];

  Future<void> _answer(String what, [Future<void>? cancel]) async {
    asked.add(what);
    unawaited(cancel?.then((_) => stopped.add(what)));
    await gate?.future;
  }

  static int _index(String sha) => int.parse(sha.substring(24), radix: 16);

  List<FileDiff> get _files =>
      files ??
      [
        for (final name in [
          'lib/wind/rose.dart',
          'lib/units.dart',
          'README.md',
        ])
          fileDiffFixture(
            name,
            linesAdded: 40,
            linesDeleted: 2,
            lines: [
              for (var i = 1; i <= 40; i++)
                DiffLine(
                  kind: i.isEven ? DiffLineKind.addition : DiffLineKind.context,
                  content: 'final reading$i = station.read($i);',
                  newLine: i,
                  oldLine: i.isEven ? null : i,
                ),
            ],
          ),
      ];

  @override
  Stream<CommitInfo> getCommits(RepoLocation repo, CommitQuery query) async* {
    await _answer('commit ${_index(query.refSpec!)}');
    yield commit ?? historyCommit(_index(query.refSpec!));
  }

  @override
  Future<String?> getCommitFullMessage(RepoLocation repo, CommitSha sha) async {
    await _answer('message ${_index(sha.value)}');
    return message;
  }

  @override
  Future<List<FileDiff>> getCommitFiles(
    RepoLocation repo,
    CommitSha sha, {
    Future<void>? cancel,
  }) async {
    await _answer('files ${_index(sha.value)}', cancel);
    return _files;
  }

  @override
  Future<DiffResult> getDiff(
    RepoLocation repo,
    DiffSpec spec, {
    bool ignoreWhitespace = false,
    Future<void>? cancel,
  }) async {
    final sha = (spec as DiffSpecCommitVsParent).commitSha;
    await _answer('diff ${_index(sha.value)}', cancel);
    return DiffResult(files: _files);
  }

  @override
  Future<List<FileTreeEntry>> getFileTree(
    RepoLocation repo,
    CommitSha sha,
    String path, {
    bool recursive = false,
  }) async {
    await _answer('tree ${_index(sha.value)}');
    return const [];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

/// The History panel over made-up commits, in a window of 1000 by `height`,
/// with a field above it and a button below.
class HistoryPanel {
  HistoryPanel._(this.tester, this.git, this.data, this.container);

  final WidgetTester tester;
  final HistoryGit git;
  final StateProvider<Future<GraphData>> data;
  final ProviderContainer container;

  static Future<HistoryPanel> pump(
    WidgetTester tester, {
    Future<GraphData>? data,
    HistoryGit? git,
    double width = 1000,
    double height = 700,
    double openHeight = 240,
    double textScale = 1,
    bool reduceMotion = false,
    AppPalette? palette,
    GlobalKey? window,
    bool settle = true,
  }) async {
    tester.view.physicalSize = Size(width, height);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final reader = git ?? HistoryGit();
    final now = StateProvider<Future<GraphData>>(
      (ref) =>
          data ??
          Future.value(
            historyOf([
              for (var i = 0; i < 60; i++) historyCommit(i, count: 60),
            ]),
          ),
    );
    final container = ProviderContainer(
      overrides: [
        gitReadOperationsProvider.overrideWithValue(reader),
        commitGraphDataProvider(
          historyRepo,
        ).overrideWith((ref) => ref.watch(now)),
        bisectStateProvider(historyRepo).overrideWith((ref) async => null),
        appSettingsProvider.overrideWith(
          (ref) => AppSettingsNotifier(
            FakeSettingsStore({'opened_commit_height': openHeight}),
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    // The app reads them before its first frame.
    container.read(appSettingsProvider);
    await tester.pump();
    await tester.pumpWidget(
      RepaintBoundary(
        key: window,
        child: UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: ThemeData(
              fontFamily: AppTypography.family,
              extensions: [
                palette ?? AppPalette.dark(),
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
              body: Column(
                children: [
                  if (window == null)
                    const SizedBox(height: 40, child: TextField()),
                  const Expanded(child: CommitGraphPanel(repo: historyRepo)),
                  if (window == null)
                    SizedBox(
                      height: 40,
                      child: TextButton(
                        onPressed: () {},
                        child: const Text('After'),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    final panel = HistoryPanel._(tester, reader, now, container);
    if (settle) await tester.pumpAndSettle();
    return panel;
  }

  Finder row(int i) => find.text('Commit $i').first;

  /// The top of the row of commit [i] in the window.
  double topOf(int i) => tester.getCenter(row(i)).dy - _rowHeight / 2;
  double get _rowHeight => GraphMetrics.comfortable.rowHeight;

  Finder get panel => find.byType(OpenedCommit);

  /// The commit open now, or null.
  int? get opened {
    final sha = container.read(openedCommitProvider(historyRepo.id));
    return sha == null ? null : int.parse(sha.value, radix: 16);
  }

  int? get selected {
    final sha = container.read(selectedCommitShaProvider);
    return sha == null ? null : int.parse(sha.value, radix: 16);
  }

  Rect get list => tester.getRect(find.byType(CommitGraphPanel));

  ScrollPosition get scroll => tester
      .stateList<ScrollableState>(
        find.descendant(
          of: find.byType(CommitGraphPanel),
          matching: find.byType(Scrollable),
        ),
      )
      .firstWhere((state) => state.position.axis == Axis.vertical)
      .position;

  GraphLinesPainter get painter => tester
      .widgetList<CustomPaint>(find.byType(CustomPaint))
      .map((widget) => widget.painter)
      .whereType<GraphLinesPainter>()
      .single;

  Future<void> click(int i) async {
    await tester.tapAt(tester.getCenter(row(i)));
    await tester.pump();
  }
}
