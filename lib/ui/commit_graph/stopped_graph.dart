import 'dart:convert';
import 'dart:math' as math;

import 'package:equatable/equatable.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/commit_graph/commit_node.dart';
import 'package:gitopen/application/commit_graph/lane_segment.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/git/repo_state_provider.dart';
import 'package:gitopen/application/git/stopped_operation.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/commits/commit_info.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/commits/commit_signature.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/domain/status/repo_status.dart';
import 'package:gitopen/domain/status/working_file_entry.dart';
import 'package:gitopen/ui/commit_graph/commit_graph_providers.dart';
import 'package:gitopen/ui/commit_graph/future_graph.dart';
import 'package:gitopen/ui/conflicts/conflict_side_card.dart';

/// Stands for the commit being prepared. No commit has such a name.
final CommitSha stopSha = CommitSha('${'b' * 34}000000');

/// The commit git waits to make, or what else left files in conflict.
final class StoppedCommit extends Equatable {
  const StoppedCommit({
    required this.op,
    required this.head,
    required this.isDetached,
    required this.files,
    required this.summary,
    required this.author,
    this.merged = const [],
  });

  /// [InProgressOp.none] when nothing known is in progress.
  final InProgressOp op;

  /// The commit it goes on top of, null on a branch that has none yet.
  final CommitSha? head;
  final bool isDetached;

  /// How many files are in conflict.
  final int files;
  final String summary;
  final CommitSignature author;

  /// The other parents of a merge.
  final List<CommitSha> merged;

  @override
  List<Object?> get props => [
    op,
    head,
    isDetached,
    files,
    summary,
    author,
    merged,
  ];
}

/// The user, by the name git writes in the commits of a repository.
final _meProvider = FutureProvider.autoDispose
    .family<CommitSignature, RepoLocation>((ref, repo) async {
      final me = await ref
          .watch(gitIdentityServiceProvider)
          .readEffective(repo);
      final name = me.name ?? '';
      return CommitSignature(
        name.isEmpty ? 'You' : name,
        me.email ?? '',
        _notYet,
      );
    }, retry: (_, _) => null);

/// It has no date before it is made.
final _notYet = DateTime.utc(1970);

/// What the graph shows as the commit being prepared, or null when no file is
/// in conflict and no operation waits.
final stoppedCommitProvider = FutureProvider.autoDispose
    .family<StoppedCommit?, RepoLocation>((ref, repo) async {
      final status = await ref.watch(repoStatusProvider(repo).future);
      StoppedOperation? stopped;
      try {
        stopped = await ref.watch(stoppedOperationProvider(repo).future);
      } on GitReadException {
        // The files are in conflict all the same.
      }
      if (stopped == null && !status.hasConflicts) return null;
      final commit = stopped?.commit;
      final merges = stopped?.op == InProgressOp.merge && commit != null;
      final copies =
          commit != null &&
          stopped!.waiting &&
          (stopped.op == InProgressOp.rebase ||
              stopped.op == InProgressOp.cherryPick);
      // The name is worth less than the conflict: without it, it is "You".
      final author =
          (copies
                  ? await _orNull(
                      ref.watch(conflictCommitProvider((repo, commit)).future),
                    )
                  : null)
              ?.author ??
          await _orNull(ref.watch(_meProvider(repo).future)) ??
          CommitSignature('You', '', _notYet);
      final merged = merges
          ? await _merged(ref.watch(gitReadOperationsProvider), repo, commit)
          : const <CommitSha>[];
      return stoppedCommit(status, stopped, author: author, merged: merged);
    }, retry: (_, _) => null);

Future<T?> _orNull<T>(Future<T> read) async {
  try {
    return await read;
  } on Exception {
    return null;
  }
}

/// Every commit being merged: git has one per line, and [first] is known.
Future<List<CommitSha>> _merged(
  GitReadOperations git,
  RepoLocation repo,
  CommitSha first,
) async {
  try {
    // A linked worktree keeps it elsewhere: then the first has to do.
    final bytes = await git.readWorkingFile(repo, '.git/MERGE_HEAD');
    if (bytes == null) return [first];
    return {
      first,
      for (final line in const LineSplitter().convert(
        utf8.decode(bytes, allowMalformed: true),
      ))
        if (_sha.hasMatch(line.trim())) CommitSha(line.trim()),
    }.toList();
  } on GitReadException {
    return [first];
  }
}

final _sha = RegExp(r'^[0-9a-f]{40,64}$');

/// What to say of the commit that waits in [status] and [stopped].
StoppedCommit stoppedCommit(
  RepoStatus status,
  StoppedOperation? stopped, {
  required CommitSignature author,
  List<CommitSha> merged = const [],
}) {
  final files = status.entries
      .where((e) => e.workingTreeState == WorkingFileState.conflicted)
      .length;
  final branch = status.isDetached ? null : status.currentBranch;
  final subject = switch (stopped) {
    null => '',
    StoppedOperation(subject: '') => stopped.commitLabel,
    _ => stopped.subject,
  };
  final summary = switch (stopped) {
    StoppedOperation(op: InProgressOp.merge, :final commit?) => [
      'Merge ${stopped.name ?? 'commit ${commit.short()}'}',
      if (merged.length > 1) 'and ${merged.length - 1} more',
      if (branch != null) 'into $branch',
    ].join(' '),
    // At an `edit` stop the commit is made already.
    StoppedOperation(waiting: true, commit: _?) =>
      stopped.op == InProgressOp.revert ? 'Revert "$subject"' : subject,
    _ => files == 1 ? '1 file is in conflict' : '$files files are in conflict',
  };
  return StoppedCommit(
    op: stopped?.op ?? InProgressOp.none,
    head: status.headSha,
    isDetached: status.isDetached,
    files: files,
    summary: summary,
    author: author,
    merged: merged,
  );
}

/// How many colours the lines of the graph have, in every theme.
const _colors = 8;

/// The colour of the line of each of [shas] in [nodes]. One that is not there
/// gets a colour none of the others has, while there are any: the graph has
/// [_colors] and starts over.
List<int> lineColors(List<CommitNode> nodes, List<CommitSha?> shas) {
  final colors = {
    for (final node in nodes)
      if (shas.contains(node.commit.sha)) node.commit.sha: node.color,
  };
  final taken = {for (final color in colors.values) color % _colors};
  int free() {
    var color = 0;
    while (color < _colors && !taken.add(color)) {
      color++;
    }
    return color;
  }

  return [for (final sha in shas) colors[sha] ?? free()];
}

/// Draws [stop] on top of [now], on the lane of the commit it goes on, with a
/// line to each of its parents. Nothing that is there moves: the lines go down
/// where there is room for them.
FutureGraph stoppedGraph(GraphData now, StoppedCommit stop) {
  final nodes = now.nodes;
  final parents = [?stop.head, ...stop.merged];
  final rows = <CommitSha, int>{};
  for (var r = 0; r < nodes.length && rows.length < parents.length; r++) {
    final sha = nodes[r].commit.sha;
    if (parents.contains(sha)) rows[sha] = r;
  }
  // One on a hidden branch has no place to go to.
  final drawn = [
    for (final sha in parents)
      if (rows.containsKey(sha) || now.hasMore) sha,
  ];
  int rowOf(CommitSha sha) => rows[sha] ?? nodes.length;

  // Where each lane is taken first, from the top down to the last parent.
  final taken = <int, int>{};
  final last = drawn.fold(0, (row, sha) => math.max(row, rowOf(sha)));
  for (var r = 0; r < math.min(last + 1, nodes.length); r++) {
    taken.putIfAbsent(nodes[r].lane, () => r);
    for (final line in nodes[r].bottomSegments) {
      taken
        ..putIfAbsent(line.fromLane, () => r)
        ..putIfAbsent(line.toLane, () => r);
    }
  }
  final lanes = <CommitSha, int>{};
  bool isFree(int lane, int down) =>
      (taken[lane] ?? down) >= down && !lanes.containsValue(lane);
  for (final sha in drawn) {
    final row = rows[sha];
    if (row != null && isFree(nodes[row].lane, row)) {
      lanes[sha] = nodes[row].lane;
    }
  }
  for (final sha in drawn) {
    if (lanes.containsKey(sha)) continue;
    var lane = 0;
    while (!isFree(lane, rowOf(sha))) {
      lane++;
    }
    lanes[sha] = lane;
  }

  final colors = Map.fromIterables(drawn, lineColors(nodes, drawn));
  final lane = drawn.isEmpty ? 0 : lanes[drawn.first]!;
  final color = colors[drawn.firstOrNull] ?? 0;
  final ghost = CommitNode(
    commit: CommitInfo(
      sha: stopSha,
      parentShas: drawn,
      author: stop.author,
      committer: stop.author,
      summary: stop.summary,
      message: stop.summary,
    ),
    lane: lane,
    color: color,
    topSegments: const [],
    bottomSegments: [
      for (final sha in drawn) LaneSegment(lane, lanes[sha]!, colors[sha]!),
    ],
  );
  final passing = List.generate(
    math.min(last, nodes.length),
    (_) => <LaneSegment>[],
  );
  for (final sha in drawn) {
    final from = lanes[sha]!;
    final row = rowOf(sha);
    for (var r = 0; r < row; r++) {
      final to = r + 1 == row && rows.containsKey(sha) ? nodes[row].lane : from;
      passing[r].add(LaneSegment(from, to, colors[sha]!));
    }
  }
  final all = [
    ghost,
    for (final (r, lines) in passing.indexed)
      CommitNode(
        commit: nodes[r].commit,
        lane: nodes[r].lane,
        color: nodes[r].color,
        topSegments: nodes[r].topSegments,
        bottomSegments: [...lines, ...nodes[r].bottomSegments],
      ),
    ...nodes.skip(passing.length),
  ];
  return FutureGraph(
    data: GraphData(
      all,
      now.refsBySha,
      lanes.values.fold(now.maxLane, math.max),
      hasMore: now.hasMore,
      headSha: stopSha,
    ),
    ghosts: GraphGhosts(all, {stopSha}),
    origins: const {},
  );
}
