import 'dart:math' as math;

import 'package:gitopen/application/commit_graph/commit_graph_layout.dart';
import 'package:gitopen/application/commit_graph/commit_node.dart';
import 'package:gitopen/application/git/branch_preview.dart';
import 'package:gitopen/domain/commits/commit_info.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/commits/commit_signature.dart';
import 'package:gitopen/ui/commit_graph/commit_graph_providers.dart';
import 'package:gitopen/ui/commit_graph/ref_decoration.dart';

/// The commits of a preview among the others, and the lines that lead to them.
final class GraphGhosts {
  GraphGhosts(
    List<CommitNode> nodes,
    this.commits, {
    this.landed = false,
    this.leaving = false,
  }) : _lanes = _through(nodes, commits);

  final Set<CommitSha> commits;

  /// They are real now: their dashes close.
  final bool landed;

  /// They are not going to be: they fade.
  final bool leaving;

  /// Lanes where a line of theirs passes through a row, by row.
  final Map<int, Set<int>> _lanes;

  /// Whether the line that leaves [row] with [segment] leads to one of them.
  bool isDashed(CommitNode node, int row, int segment) {
    final parents = node.bottomSegments.length - node.commit.parentShas.length;
    return segment >= parents
        ? commits.contains(node.commit.sha)
        : _lanes[row]?.contains(node.bottomSegments[segment].fromLane) ?? false;
  }

  static Map<int, Set<int>> _through(
    List<CommitNode> nodes,
    Set<CommitSha> commits,
  ) {
    final lanes = <int, Set<int>>{};
    var left = commits.length;
    for (var row = 0; row < nodes.length && left > 0; row++) {
      final node = nodes[row];
      if (!commits.contains(node.commit.sha)) continue;
      left--;
      final segments = node.bottomSegments;
      final own = segments.length - node.commit.parentShas.length;
      for (final (i, parent) in node.commit.parentShas.indexed) {
        final lane = segments[own + i].toLane;
        // It joins a line that was going there already.
        if (segments.take(own).any((s) => s.fromLane == lane)) continue;
        for (
          var r = row + 1;
          r < nodes.length && nodes[r].commit.sha != parent;
          r++
        ) {
          (lanes[r] ??= {}).add(lane);
        }
      }
    }
    return lanes;
  }
}

/// The history as it would be after a preview is confirmed.
final class FutureGraph {
  const FutureGraph({
    required this.data,
    required this.ghosts,
    required this.origins,
  });

  final GraphData data;
  final GraphGhosts ghosts;

  /// The commit each new one is made from.
  final Map<CommitSha, CommitSha> origins;

  /// Pairs the new tip and its ancestors with the complete predicted chain.
  /// A merge can have a custom message, but both parents must match in order.
  Map<CommitSha, CommitSha> landing(GraphData actual, {CommitSha? head}) {
    final predicted = {
      for (final node in data.nodes)
        if (ghosts.commits.contains(node.commit.sha))
          node.commit.sha: node.commit,
    };
    final real = {
      for (final node in actual.nodes) node.commit.sha: node.commit,
    };
    final result = <CommitSha, CommitSha>{};
    var expected = predicted[data.headSha];
    var commit = real[head ?? actual.headSha];
    while (expected != null) {
      final parents = expected.parentShas;
      if (commit == null ||
          result.containsKey(commit.sha) ||
          commit.parentShas.length != parents.length ||
          parents.isEmpty ||
          parents.length > 2 ||
          (parents.length == 1 &&
              (commit.summary != expected.summary ||
                  commit.author != expected.author ||
                  commit.sha == origins[expected.sha])) ||
          (parents.length == 2 && commit.parentShas.last != parents.last)) {
        return const {};
      }
      result[commit.sha] = expected.sha;
      expected = predicted[parents.first];
      if (expected == null && commit.parentShas.first != parents.first) {
        return const {};
      }
      commit = real[commit.parentShas.first];
    }
    return result.length == ghosts.commits.length ? result : const {};
  }
}

/// Rows below the ones on screen that a preview still draws. The rest of a
/// long history does not change, and laying it out again would cost a frame.
const _rowsBelow = 600;

/// Draws [preview] into [now], with at least the first [rows] rows, or gives
/// null when nothing would move or [now] is not what it was worked out from.
FutureGraph? futureGraph(GraphData now, BranchPreview preview, {int rows = 0}) {
  final tips = preview.tips;
  if (tips == null || !preview.canConfirm) return null;
  final request = preview.request;
  final rebases = request.action == PreviewAction.rebase;
  final changed = rebases ? tips.source : tips.target;
  final other = rebases ? tips.target : tips.source;
  final name = request.changed.name;
  if (!request.changed.isHead &&
      !(now.refsBySha[changed.value] ?? const []).any((r) => r.isLocal(name))) {
    return null;
  }

  final made = <CommitInfo>[];
  final origins = <CommitSha, CommitSha>{};
  void make(
    List<CommitSha> parents, {
    required CommitSignature author,
    required String summary,
    CommitInfo? from,
  }) {
    // No commit has such a name, and each action has its own.
    final kind = 'fed'[request.action.index];
    final sha = CommitSha(
      '${kind * 34}${made.length.toRadixString(16).padLeft(6, '0')}',
    );
    if (from != null) origins[sha] = from.sha;
    made.add(
      CommitInfo(
        sha: sha,
        parentShas: parents,
        author: author,
        committer: author,
        summary: summary,
        message: from?.message ?? summary,
      ),
    );
  }

  void copy(CommitInfo commit, CommitSha parent) => make(
    [parent],
    author: commit.author,
    summary: commit.summary,
    from: commit,
  );

  switch (preview.result!) {
    case PreviewResult.upToDate || PreviewResult.staged:
      return null;
    case PreviewResult.fastForward:
      break;
    case PreviewResult.mergeCommit:
      final me = preview.author!;
      make(
        [changed, other],
        author: me.name.isEmpty
            ? CommitSignature('You', me.email, me.when)
            : me,
        summary: 'Merge ${request.source.name}',
      );
    case PreviewResult.picked:
      copy(preview.replayed.single, changed);
    case PreviewResult.rewritten:
      for (final commit in preview.replayed) {
        copy(commit, made.lastOrNull?.sha ?? other);
      }
  }
  final tip = made.lastOrNull?.sha ?? other;

  // The signs stay where they are until it happens. Where one would go, a
  // forecast of it stands.
  final forecasts = <String, List<RefDecoration>>{};
  for (final (branch, sha) in [
    (name, tip.value),
    ..._takenAlong(now, preview.moving, {
      for (final MapEntry(:key, :value) in origins.entries) value: key,
    }, other),
  ]) {
    (forecasts[sha] ??= []).add(
      RefDecoration(
        name: branch,
        isRemote: false,
        isTag: false,
        isCurrent: false,
        isForecast: true,
      ),
    );
  }
  final refs = {
    ...now.refsBySha,
    for (final MapEntry(key: sha, value: signs) in forecasts.entries)
      sha: [...signs, ...?now.refsBySha[sha]],
  };
  final commits = [
    ...made.reversed,
    for (final node in now.nodes.take(rows + _rowsBelow)) node.commit,
  ];
  final (:nodes, :end) = const DefaultCommitGraphLayout().computeFrom(
    const CommitGraphState(),
    commits,
  );
  final cut = now.nodes.length > rows + _rowsBelow;
  return FutureGraph(
    data: GraphData(
      nodes,
      refs,
      // The lines left out keep their room.
      cut ? math.max(end.maxLane, now.maxLane) : end.maxLane,
      hasMore: now.hasMore || cut,
      headSha: tip,
      isDetached: now.isDetached,
    ),
    ghosts: GraphGhosts(nodes, {for (final commit in made) commit.sha}),
    origins: origins,
  );
}

/// Where the branches [moving] would go: to the commits in [made], by the one
/// they were made from. A commit that is not made again leaves its branch on
/// the one before, down to [onto].
Iterable<(String, String)> _takenAlong(
  GraphData now,
  List<String> moving,
  Map<CommitSha, CommitSha> made,
  CommitSha onto,
) sync* {
  if (moving.isEmpty) return;
  final byName = {
    for (final MapEntry(key: sha, value: signs) in now.refsBySha.entries)
      for (final sign in signs)
        if (sign.isBranchHere) sign.name: sha,
  };
  final parents = {
    for (final CommitNode(:commit) in now.nodes)
      commit.sha: commit.parentShas.firstOrNull,
  };
  for (final name in moving) {
    final from = byName[name];
    if (from == null) continue;
    CommitSha? at = CommitSha(from);
    while (at != null && !made.containsKey(at)) {
      at = parents[at];
    }
    yield (name, (made[at] ?? onto).value);
  }
}
