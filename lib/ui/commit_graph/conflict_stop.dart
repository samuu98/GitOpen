import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/git/stopped_operation.dart';
import 'package:gitopen/domain/commits/commit_info.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/ui/commit_graph/commit_graph_providers.dart';
import 'package:gitopen/ui/commit_graph/future_graph.dart';
import 'package:gitopen/ui/commit_graph/stopped_graph.dart';

/// The dashed stop of the commit being prepared, from the first file in
/// conflict until git makes the commit or the operation is given up. The graph
/// and the status are read one after the other, so it stays as it was while
/// the two do not agree.
class ConflictStop {
  FutureGraph? _drawn;
  StoppedCommit? _commit;
  GraphData? _from;
  bool _isOpen = false;
  bool _leaving = false;

  /// The commit it became in the last [follow], if it did.
  CommitSha? landed;

  bool get isDrawn => _drawn != null;

  /// Whether the conflict is open under it.
  bool get isOpen => _isOpen;
  GraphGhosts? get ghosts => _drawn?.ghosts;

  void clear() {
    _drawn = null;
    _commit = null;
    _from = null;
    _isOpen = false;
    _leaving = false;
  }

  /// The graph with the stop in it, or null for [now] as it is. [loading] says
  /// that the graph is being read again, and [head] is where HEAD is.
  GraphData? follow(
    GraphData now,
    AsyncValue<StoppedCommit?> read, {
    required bool loading,
    required CommitSha? head,
  }) {
    landed = null;
    final commit = read.value;
    final busy = loading || read.isLoading;
    if (commit != null && commit.files > 0) {
      // What is known of the operation may be older than the conflict.
      if (!isDrawn && read.isLoading) return null;
      _isOpen = true;
      if (isDrawn && busy && !_agree(now, commit)) return _drawn!.data;
      return _draw(now, commit);
    }
    if (!isDrawn) return null;
    final before = _commit!;
    if (busy) return _drawn!.data;
    _isOpen = false;
    if (commit != null &&
        commit.op == before.op &&
        commit.head == before.head) {
      return _agree(now, before) ? _draw(now, before) : _drawn!.data;
    }
    final made = commit == null && !read.hasError
        ? _madeFrom(before, now, now.headSha ?? head)
        : null;
    if (made != null) {
      clear();
      landed = made;
      return null;
    }
    // HEAD moved, and the graph is not read again yet.
    if (head != before.head && identical(now, _from)) return _drawn!.data;
    if (!_leaving) {
      _leaving = true;
      _drawn = FutureGraph(
        data: _drawn!.data,
        ghosts: GraphGhosts(_drawn!.data.nodes, {stopSha}, leaving: true),
        origins: const {},
      );
    }
    return _drawn!.data;
  }

  GraphData _draw(GraphData now, StoppedCommit commit) {
    if (_leaving || !identical(now, _from) || commit != _commit) {
      _drawn = stoppedGraph(now, commit);
      _commit = commit;
      _from = now;
      _leaving = false;
    }
    return _drawn!.data;
  }

  static const _newest = 1000;

  /// Whether [now] was read with HEAD where [commit] has it.
  static bool _agree(GraphData now, StoppedCommit commit) => commit.isDetached
      ? now.isDetached &&
            now.nodes.take(_newest).any((n) => n.commit.sha == commit.head)
      : now.headSha == commit.head;

  /// The commit made out of [stop], on the way from [tip] down to where it was
  /// going.
  static CommitSha? _madeFrom(
    StoppedCommit stop,
    GraphData now,
    CommitSha? tip,
  ) {
    if (tip == stop.head || stop.op == InProgressOp.none) return null;
    final newest = <CommitSha, CommitInfo>{
      for (final node in now.nodes.take(_newest)) node.commit.sha: node.commit,
    };
    var commit = newest[tip];
    while (commit != null) {
      final parent = commit.parentShas.firstOrNull;
      if (parent == stop.head) {
        final isIt = stop.op == InProgressOp.merge
            ? stop.merged.isNotEmpty &&
                  listEquals(commit.parentShas.skip(1).toList(), stop.merged)
            : commit.summary == stop.summary &&
                  (stop.op != InProgressOp.rebase ||
                      commit.author == stop.author);
        return isIt ? commit.sha : null;
      }
      commit = newest[parent];
    }
    return null;
  }
}
