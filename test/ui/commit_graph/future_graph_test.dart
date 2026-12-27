import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/commit_graph/commit_node.dart';
import 'package:gitopen/application/git/branch_preview.dart';
import 'package:gitopen/application/git/merge_outcome.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/commit_graph/commit_graph_providers.dart';
import 'package:gitopen/ui/commit_graph/future_graph.dart';
import 'package:gitopen/ui/commit_graph/ref_decoration.dart';

import '../../_helpers/git_sandbox.dart';

const _main = PreviewEnd.local('main');
const _side = PreviewEnd.local('side');

void main() {
  late Directory root;
  late String dir;
  late RepoLocation repo;
  var minute = 0;

  /// Commits [files] a minute after the one before, so the order is certain.
  Future<String> add(Map<String, String> files, String message) async {
    final when = '2026-01-01T10:${'${++minute}'.padLeft(2, '0')}:00Z';
    for (final MapEntry(:key, :value) in files.entries) {
      write(dir, key, value);
      await git(dir, ['add', key]);
    }
    final made = await Process.run(
      'git',
      ['commit', '-q', '-m', message],
      workingDirectory: dir,
      environment: {'GIT_AUTHOR_DATE': when, 'GIT_COMMITTER_DATE': when},
    );
    expect(made.exitCode, 0, reason: '${made.stderr}');
    return sha(dir, 'HEAD');
  }

  setUp(() async {
    minute = 0;
    root = dirOf(Directory.systemTemp.createTempSync('future_graph_'));
    dir = root.path;
    repo = RepoLocation(RepoId.newId(), dir, 'repo');
    await git(dir, ['init', '-q', '-b', 'main']);
    for (final MapEntry(:key, :value) in const {
      'user.name': 'Nora',
      'user.email': 'nora@example.com',
      'commit.gpgsign': 'false',
      'core.autocrlf': 'false',
    }.entries) {
      await git(dir, ['config', key, value]);
    }
    await add({'a': 'a'}, 'base');
    await add({'a': 'b'}, 'base 2');
    await git(dir, ['switch', '-q', '-c', 'side', 'HEAD~1']);
    await add({'s1': 's'}, 'side 1');
    await add({'s2': 's'}, 'side 2');
    await git(dir, ['switch', '-q', 'main']);
    await add({'m1': 'm'}, 'main 1');
    await git(dir, ['branch', 'old', 'side~1']);
    await git(dir, ['switch', '-q', 'side']);
    await add({'s3': 's'}, 'side 3');
  });

  tearDown(() => root.deleteSync(recursive: true));

  /// The history as the panel reads it.
  Future<GraphData> graph() async {
    final container = ProviderContainer()
      ..listen(commitGraphDataProvider(repo), (_, _) {});
    try {
      return await container.read(commitGraphDataProvider(repo).future);
    } finally {
      container.dispose();
    }
  }

  Future<BranchPreview> foresee(
    PreviewAction action,
    PreviewEnd source,
    PreviewEnd target, {
    MergeStrategy strategy = MergeStrategy.defaultStrategy,
  }) async {
    final container = ProviderContainer();
    try {
      return await container
          .read(branchPreviewReaderProvider)
          .foresee(
            repo,
            PreviewRequest(
              action: action,
              source: source,
              target: target,
              strategy: strategy,
            ),
          )
          .last;
    } finally {
      container.dispose();
    }
  }

  /// Each row: its line, how many lines leave it, and the signs on it.
  List<Object> shape(GraphData data, {bool signs = true}) => [
    for (final node in data.nodes)
      (
        node.lane,
        node.color,
        node.commit.parentShas.length,
        [
          for (final s in node.bottomSegments) (s.fromLane, s.toLane, s.color),
        ].toString(),
        [
          if (signs)
            for (final ref
                in data.refsBySha[node.commit.sha.value] ??
                    const <RefDecoration>[])
              '${ref.name} ${ref.syncedRemotes}',
        ].toString(),
      ),
  ];

  /// The commit each local branch is on, or would go to: its message, and
  /// whether it is one that is not there yet.
  Map<String, (String, bool)> places(
    GraphData data, {
    bool forecast = false,
    Set<CommitSha> made = const {},
  }) => {
    for (final CommitNode(:commit) in data.nodes)
      for (final ref in data.refsBySha[commit.sha.value] ?? <RefDecoration>[])
        if (forecast ? ref.isForecast : ref.isBranchHere)
          ref.name: (commit.summary, made.contains(commit.sha)),
  };

  test('a merge is drawn where the real one will be', () async {
    final now = await graph();
    final preview = await foresee(PreviewAction.merge, _side, _main);

    final future = futureGraph(now, preview)!;

    expect(future.data.nodes.first.commit.summary, 'Merge side');
    expect(future.ghosts.commits, {future.data.headSha});
    expect(places(future.data), places(now));
    expect(
      places(future.data, forecast: true, made: future.ghosts.commits),
      {'main': ('Merge side', true)},
    );

    await git(dir, ['switch', '-q', 'main']);
    await git(dir, ['merge', '-q', '--no-edit', 'side']);
    final merged = await graph();
    expect(future.landing(merged), {merged.headSha: future.data.headSha});
    expect(shape(future.data, signs: false), shape(merged, signs: false));

    await git(dir, ['switch', '-q', '-c', 'another', 'main^1']);
    await git(dir, ['merge', '-q', '--no-edit', 'old']);
    expect(future.landing(await graph()), isEmpty);
  });

  test('a rebase leaves what others still lead to', () async {
    await git(dir, ['update-ref', 'refs/remotes/origin/side', 'side']);
    await git(dir, ['config', 'branch.side.remote', 'origin']);
    await git(dir, ['config', 'branch.side.merge', 'refs/heads/side']);
    final now = await graph();
    final preview = await foresee(PreviewAction.rebase, _side, _main);

    final future = futureGraph(now, preview)!;

    expect(future.ghosts.commits, hasLength(3));
    expect(
      future.data.nodes.map((n) => n.commit.summary),
      containsAllInOrder(['side 3', 'side 2', 'side 1', 'side 3', 'main 1']),
    );
    expect(
      places(future.data, forecast: true, made: future.ghosts.commits),
      {'side': ('side 3', true)},
    );
    await git(dir, ['rebase', '-q', 'main']);
    final rebased = await graph();
    expect(future.landing(now), isEmpty);
    expect(
      future.landing(rebased).values,
      unorderedEquals(future.ghosts.commits),
    );
    expect(shape(future.data, signs: false), shape(rebased, signs: false));
  });

  test('a rebase takes along the branches the settings say', () async {
    await git(dir, ['config', 'rebase.updateRefs', 'true']);
    await git(dir, ['update-ref', 'refs/remotes/origin/old', 'old']);
    await git(dir, ['branch', 'also', 'side']);
    final now = await graph();
    final preview = await foresee(PreviewAction.rebase, _side, _main);
    expect(preview.moving, ['also', 'old']);

    final FutureGraph(:data, :ghosts) = futureGraph(now, preview)!;

    expect(places(data), places(now));
    final would = places(data, forecast: true, made: ghosts.commits);
    await git(dir, ['rebase', '-q', 'main']);
    final after = places(await graph());
    expect(would.keys, unorderedEquals(['side', 'also', 'old']));
    expect(
      {for (final MapEntry(:key, :value) in would.entries) key: value.$1},
      {for (final name in would.keys) name: after[name]!.$1},
    );
    expect(would.values.every((place) => place.$2), isTrue);
  });

  test('a rebase leaves in sight what goes only once confirmed', () async {
    final now = await graph();
    final preview = await foresee(PreviewAction.rebase, _side, _main);

    final future = futureGraph(now, preview)!;

    final old = {for (final node in now.nodes) node.commit.summary: node};
    expect(future.origins.values, {
      for (final name in ['side 1', 'side 2', 'side 3']) old[name]!.commit.sha,
    });
    expect(
      future.data.nodes.map((n) => n.commit.sha),
      containsAll(now.nodes.map((n) => n.commit.sha)),
    );
    expect(places(future.data), places(now));
  });

  test('a fast-forward leaves the sign, and says where it goes', () async {
    await git(dir, ['update-ref', 'refs/remotes/origin/old', 'side']);
    final now = await graph();
    final preview = await foresee(
      PreviewAction.merge,
      _side,
      const PreviewEnd.local('old'),
    );
    expect(preview.result, PreviewResult.fastForward);

    final future = futureGraph(now, preview)!;

    expect(future.ghosts.commits, isEmpty);
    expect(places(future.data), places(now));
    expect(places(future.data, forecast: true), {'old': ('side 3', false)});
    // It comes first, so that it is never behind a "+1".
    expect(
      future.data.refsBySha[future.data.headSha!.value]!.first.isForecast,
      isTrue,
    );
    await git(dir, ['switch', '-q', 'old']);
    await git(dir, ['merge', '-q', 'side']);
    expect(
      shape(future.data, signs: false),
      shape(await graph(), signs: false),
    );
  });

  test('a cherry-pick adds one stop', () async {
    final now = await graph();
    final picked = CommitSha(await sha(dir, 'main'));
    final preview = await foresee(
      PreviewAction.cherryPick,
      PreviewEnd.commit(picked),
      _side,
    );

    final future = futureGraph(now, preview)!;

    expect(future.origins.values, [picked]);
    await git(dir, ['cherry-pick', picked.value]);
    expect(
      shape(future.data, signs: false),
      shape(await graph(), signs: false),
    );
  });

  test('nothing is drawn for a refusal, a squash or a moved branch', () async {
    final now = await graph();
    final nothing = await foresee(
      PreviewAction.merge,
      const PreviewEnd.local('old'),
      _side,
    );
    expect(futureGraph(now, nothing), isNull);
    final squash = await foresee(
      PreviewAction.merge,
      _side,
      _main,
      strategy: MergeStrategy.squash,
    );
    expect(futureGraph(now, squash), isNull);

    await add({'s4': 's'}, 'side 4');
    final later = await foresee(PreviewAction.rebase, _side, _main);
    expect(futureGraph(now, later), isNull);
  });

  test('the line of a new stop is dashed down to its parent', () async {
    final now = await graph();
    final preview = await foresee(PreviewAction.merge, _side, _main);
    final FutureGraph(:data, :ghosts) = futureGraph(now, preview)!;

    final dashed = [
      for (final (row, node) in data.nodes.indexed)
        for (final (i, line) in node.bottomSegments.indexed)
          if (ghosts.isDashed(node, row, i))
            '${node.commit.summary} ${line.fromLane}>${line.toLane}',
    ];

    // side 3 is the next row, main 1 the one after it.
    expect(dashed, ['Merge side 0>0', 'Merge side 0>1', 'side 3 0>0']);
  });
}

/// The folder by the name git gives it.
Directory dirOf(Directory made) => Directory(made.resolveSymbolicLinksSync());
