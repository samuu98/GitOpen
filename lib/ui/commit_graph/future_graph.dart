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

  // The sign goes along when its commit goes away or nothing else would show;
  // on a new commit it arrives with the commit itself.
  final moves =
      preview.result == PreviewResult.rewritten ||
      preview.result == PreviewResult.fastForward;
  final refs = moves
      ? _takenAlong(
          _moved(now.refsBySha, name, from: changed.value, to: tip.value),
          now,
          preview.moving,
          {for (final MapEntry(:key, :value) in origins.entries) value: key},
          other,
        )
      : now.refsBySha;
  final commits = [
    ...made.reversed,
    ..._reachable(now.nodes.take(rows + _rowsBelow), {
      ...refs.keys,
      for (final commit in made)
        for (final parent in commit.parentShas) parent.value,
      if (tips.branch == null && !request.changed.isHead) tips.head.value,
    }, all: !moves),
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
    ),
    ghosts: GraphGhosts(nodes, {for (final commit in made) commit.sha}),
    origins: origins,
  );
}

/// The commits that some branch or tag still leads to.
Iterable<CommitInfo> _reachable(
  Iterable<CommitNode> nodes,
  Set<String> from, {
  required bool all,
}) sync* {
  for (final CommitNode(:commit) in nodes) {
    if (!all && !from.contains(commit.sha.value)) continue;
    from.addAll([for (final parent in commit.parentShas) parent.value]);
    yield commit;
  }
}

/// The signs once the branches [moving] are on the commits in [made], by the
/// one they were made from. A commit that is not made again leaves its branch
/// on the one before, down to [onto].
Map<String, List<RefDecoration>> _takenAlong(
  Map<String, List<RefDecoration>> refs,
  GraphData now,
  List<String> moving,
  Map<CommitSha, CommitSha> made,
  CommitSha onto,
) {
  if (moving.isEmpty) return refs;
  final byName = {
    for (final MapEntry(key: sha, value: signs) in now.refsBySha.entries)
      for (final sign in signs)
        if (!sign.isRemote && !sign.isTag) sign.name: sha,
  };
  final parents = {
    for (final CommitNode(:commit) in now.nodes)
      commit.sha: commit.parentShas.firstOrNull,
  };
  return moving.fold(refs, (refs, name) {
    final from = byName[name];
    if (from == null) return refs;
    CommitSha? at = CommitSha(from);
    while (at != null && !made.containsKey(at)) {
      at = parents[at];
    }
    final to = made[at] ?? onto;
    return _moved(refs, name, from: from, to: to.value, isCurrent: false);
  });
}

/// The signs once the local branch [name] is on another commit.
Map<String, List<RefDecoration>> _moved(
  Map<String, List<RefDecoration>> refs,
  String name, {
  required String from,
  required String to,
  bool isCurrent = true,
}) {
  final there = refs[to] ?? const <RefDecoration>[];
  bool isIts(RefDecoration r) =>
      r.isRemote && r.name.substring(r.name.indexOf('/') + 1) == name;
  final left = <RefDecoration>[
    for (final ref in refs[from] ?? const <RefDecoration>[])
      if (!ref.isLocal(name))
        ref
      else
        for (final server in ref.syncedRemotes)
          RefDecoration(
            name: server,
            isRemote: true,
            isTag: false,
            isCurrent: false,
          ),
  ];
  return {
    ...refs,
    from: left,
    to: [
      RefDecoration(
        name: name,
        isRemote: false,
        isTag: false,
        isCurrent: isCurrent,
        syncedRemotes: [for (final ref in there.where(isIts)) ref.name],
      ),
      for (final ref in there)
        if (!isIts(ref)) ref,
    ]..sort(compareDecorations),
  }..removeWhere((_, signs) => signs.isEmpty);
}
