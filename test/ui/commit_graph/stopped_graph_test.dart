import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/commit_graph/commit_graph_layout.dart';
import 'package:gitopen/application/commit_graph/commit_node.dart';
import 'package:gitopen/application/git/stopped_operation.dart';
import 'package:gitopen/domain/commits/commit_info.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/commits/commit_signature.dart';
import 'package:gitopen/domain/status/repo_status.dart';
import 'package:gitopen/domain/status/working_file_entry.dart';
import 'package:gitopen/ui/commit_graph/commit_graph_providers.dart';
import 'package:gitopen/ui/commit_graph/conflict_stop.dart';
import 'package:gitopen/ui/commit_graph/stopped_graph.dart';

final _nora = CommitSignature('Nora', 'nora@meridian.dev', DateTime(2026));
CommitSha _sha(int i) => CommitSha(i.toRadixString(16).padLeft(40, '0'));

CommitInfo _commit(int i, List<int> parents, {String? summary}) => CommitInfo(
  sha: _sha(i),
  parentShas: parents.map(_sha).toList(),
  author: _nora,
  committer: _nora,
  summary: summary ?? 'Commit $i',
  message: '',
);

GraphData _graph(
  List<CommitInfo> commits, {
  bool hasMore = false,
  int? head,
  bool isDetached = false,
}) {
  final (:nodes, :end) = const DefaultCommitGraphLayout().computeFrom(
    const CommitGraphState(),
    commits,
  );
  return GraphData(
    nodes,
    const {},
    end.maxLane,
    hasMore: hasMore,
    headSha: head == null ? null : _sha(head),
    isDetached: isDetached,
  );
}

StoppedCommit _stop(
  int head, {
  List<int> merged = const [],
  InProgressOp op = InProgressOp.merge,
  int files = 1,
  bool isDetached = false,
  String summary = 'The commit',
}) => StoppedCommit(
  op: op,
  head: _sha(head),
  isDetached: isDetached,
  files: files,
  summary: summary,
  author: _nora,
  merged: merged.map(_sha).toList(),
);

/// Follows every line of the stop in [drawn] down to its parent, and checks
/// that nothing else is in its lane on the way.
void _expectLines(GraphData now, GraphData drawn, {required int parents}) {
  expect(drawn.nodes.length, now.nodes.length + 1);
  final ghost = drawn.nodes.first;
  expect(ghost.commit.sha, stopSha);
  expect(ghost.commit.parentShas, hasLength(parents));
  for (final (i, parent) in ghost.commit.parentShas.indexed) {
    var lane = ghost.bottomSegments[i].toLane;
    for (var r = 1; r < drawn.nodes.length; r++) {
      final node = drawn.nodes[r];
      if (node.commit.sha == parent) {
        expect(lane, node.lane, reason: 'line $i ends in row $r');
        break;
      }
      expect(node.lane, isNot(lane), reason: 'line $i goes past row $r');
      final own = node.bottomSegments.where((s) => s.fromLane == lane);
      expect(own, hasLength(1), reason: 'line $i is alone in row $r');
      lane = own.single.toLane;
    }
  }
  for (final (r, node) in now.nodes.indexed) {
    final there = drawn.nodes[r + 1];
    expect((there.lane, there.color), (node.lane, node.color));
    final own = node.bottomSegments;
    expect(
      there.bottomSegments.skip(there.bottomSegments.length - own.length),
      own,
    );
  }
}

void main() {
  test('the stop is on the line of HEAD, and nothing else moves', () {
    // Main has a newer commit than the branch HEAD is on, as in the mockup.
    final now = _graph([
      _commit(1, [4]),
      _commit(2, [3]),
      _commit(3, [4]),
      _commit(4, []),
    ]);
    final stopped = stoppedGraph(now, _stop(2, merged: [1]));
    _expectLines(now, stopped.data, parents: 2);
    final ghost = stopped.data.nodes.first;
    expect((ghost.lane, ghost.color), (1, now.nodes[1].color));
    expect(stopped.data.headSha, stopSha);
    expect(stopped.data.maxLane, now.maxLane);
    expect(stopped.ghosts.isDashed(ghost, 0, 0), isTrue);
    // In the row of main: the line of the stop, then the one of main.
    expect(stopped.ghosts.isDashed(stopped.data.nodes[1], 1, 0), isTrue);
    expect(stopped.ghosts.isDashed(stopped.data.nodes[1], 1, 1), isFalse);
  });

  test('the lines find their way in any history', () {
    final random = Random(3);
    for (var round = 0; round < 200; round++) {
      const count = 24;
      final now = _graph([
        for (var i = 1; i <= count; i++)
          _commit(i, [
            if (i < count) min(count, i + 1 + random.nextInt(5)),
            if (i + 7 < count && random.nextInt(4) == 0) i + 6,
          ]),
      ]);
      final picks = [for (var i = 1; i <= count; i++) i]..shuffle(random);
      final merged = picks.sublist(1, 1 + random.nextInt(4));
      final stopped = stoppedGraph(now, _stop(picks.first, merged: merged));
      _expectLines(now, stopped.data, parents: merged.length + 1);
    }
  });

  test('a parent that is not in the list', () {
    final commits = [
      _commit(1, [2]),
      _commit(2, [3]),
    ];
    // Older commits are still to come: the line goes on towards them.
    final more = _graph(commits, hasMore: true);
    final stopped = stoppedGraph(more, _stop(9));
    expect(stopped.data.nodes.first.commit.parentShas, [_sha(9)]);
    expect(stopped.data.nodes.last.bottomSegments, hasLength(2));
    // Two lines never look like one, wherever the commits are.
    expect(lineColors(more.nodes, [_sha(9), _sha(1), null]), [1, 0, 2]);
    // The graph has eight colours, and starts over.
    final ninth = CommitNode(
      commit: more.nodes.last.commit,
      lane: 0,
      color: 8,
      topSegments: const [],
      bottomSegments: const [],
    );
    expect(lineColors([ninth], [ninth.commit.sha, null]), [8, 1]);
    final both = stoppedGraph(more, _stop(1, merged: [9])).data.nodes.first;
    expect([for (final line in both.bottomSegments) line.color], [0, 1]);
    // On a hidden branch: there is nowhere to go.
    final hidden = stoppedGraph(_graph(commits), _stop(9, merged: [1]));
    expect(hidden.data.nodes.first.commit.parentShas, [_sha(1)]);
    // A repository without commits.
    final empty = stoppedGraph(_graph(const []), _stop(9));
    expect(empty.data.nodes.single.bottomSegments, isEmpty);
  });

  test('what the stop says', () {
    String say(StoppedOperation? stopped, {int files = 1, bool on = true}) =>
        stoppedCommit(
          RepoStatus(
            isDetached: !on,
            isBare: false,
            currentBranch: 'main',
            entries: [
              for (var i = 0; i < files; i++)
                WorkingFileEntry(
                  path: '$i',
                  indexState: WorkingFileState.unmodified,
                  workingTreeState: WorkingFileState.conflicted,
                ),
            ],
          ),
          stopped,
          author: _nora,
        ).summary;
    StoppedOperation op(
      InProgressOp op, {
      String? name,
      bool waiting = true,
      String subject = 'Fix it',
    }) => StoppedOperation(
      op: op,
      commit: _sha(5),
      name: name,
      subject: subject,
      waiting: waiting,
    );
    expect(
      say(op(InProgressOp.merge, name: 'origin/main', waiting: false)),
      'Merge origin/main into main',
    );
    expect(
      say(op(InProgressOp.merge, waiting: false), on: false),
      'Merge commit 0000000',
    );
    expect(say(op(InProgressOp.cherryPick)), 'Fix it');
    expect(say(op(InProgressOp.rebase, subject: '')), '0000000');
    expect(say(op(InProgressOp.revert)), 'Revert "Fix it"');
    expect(
      say(op(InProgressOp.rebase, waiting: false), files: 2),
      '2 files are in conflict',
    );
    expect(say(null), '1 file is in conflict');
  });

  group('the stop stays until the graph and the status agree', () {
    final before = _graph([
      _commit(2, [3]),
      _commit(3, []),
    ], head: 2);
    const loading = AsyncLoading<StoppedCommit?>();

    ConflictStop drawn(StoppedCommit commit, [GraphData? graph]) {
      final stop = ConflictStop();
      expect(
        stop.follow(
          graph ?? before,
          AsyncData(commit),
          loading: false,
          head: commit.head,
        ),
        isNotNull,
      );
      expect(stop.isOpen, isTrue);
      return stop;
    }

    test('and becomes the commit made', () {
      final stop = drawn(_stop(2, merged: [3]));
      final after = _graph([
        _commit(1, [2, 3]),
        _commit(2, [3]),
        _commit(3, []),
      ], head: 1);
      // The graph comes first, and then the status without conflicts.
      final kept = stop.follow(
        after,
        // What Riverpod gives while it reads again.
        // ignore: invalid_use_of_internal_member
        loading.copyWithPrevious(AsyncData(_stop(2, merged: [3]))),
        loading: false,
        head: _sha(2),
      );
      expect(kept!.nodes.first.commit.sha, stopSha);
      expect(kept.nodes, hasLength(3));
      expect(
        stop.follow(
          after,
          const AsyncData(null),
          loading: false,
          head: _sha(1),
        ),
        isNull,
      );
      expect(stop.landed, _sha(1));
      expect(stop.isDrawn, isFalse);
    });

    test('also when the status comes first', () {
      final stop = drawn(_stop(2, merged: [3]));
      final kept = stop.follow(
        before,
        const AsyncData(null),
        loading: false,
        head: _sha(1),
      );
      expect(kept!.nodes.first.commit.sha, stopSha);
      expect(stop.isOpen, isFalse);
      expect(stop.ghosts!.leaving, isFalse);
    });

    test('a rebase goes on, and the stop is one of its commits', () {
      final commit = _stop(
        3,
        op: InProgressOp.rebase,
        isDetached: true,
        summary: 'Commit 2',
      );
      final graph = _graph([_commit(3, [])], isDetached: true);
      final after = _graph([
        _commit(1, [2]),
        _commit(2, [3]),
        _commit(3, []),
      ], head: 1);
      final stop = drawn(commit, graph)
        ..follow(after, const AsyncData(null), loading: false, head: _sha(1));
      expect(stop.landed, _sha(2));
    });

    test('a different merge at the same base does not land', () {
      final stop = drawn(_stop(2, merged: [3]));
      final after = _graph([
        _commit(1, [2, 4]),
        _commit(2, [3]),
        _commit(4, [3]),
        _commit(3, []),
      ], head: 1);
      stop.follow(after, const AsyncData(null), loading: false, head: _sha(1));
      expect(stop.landed, isNull);
      expect(stop.ghosts!.leaving, isTrue);
    });

    test('a rebase that stops again has not landed', () {
      final stop = drawn(
        _stop(2, op: InProgressOp.rebase, summary: 'Commit 1'),
      );
      final after = _graph([
        _commit(1, [2]),
        _commit(2, [3]),
        _commit(3, []),
      ], isDetached: true);
      stop.follow(
        after,
        AsyncData(
          _stop(1, op: InProgressOp.rebase, files: 0, isDetached: true),
        ),
        loading: false,
        head: _sha(1),
      );
      expect(stop.landed, isNull);
    });

    test('a commit left out leaves', () {
      final stop = drawn(
        _stop(3, op: InProgressOp.rebase, isDetached: true),
        _graph([_commit(3, [])], isDetached: true),
      );
      final after = _graph([
        _commit(1, [3]),
        _commit(3, []),
      ], head: 1);
      stop.follow(after, const AsyncData(null), loading: false, head: _sha(1));
      expect(stop.landed, isNull);
      expect(stop.ghosts!.leaving, isTrue);
    });

    test('an abort leaves', () {
      final stop = drawn(_stop(2))
        ..follow(before, const AsyncData(null), loading: false, head: _sha(2));
      expect(stop.ghosts!.leaving, isTrue);
      expect(stop.landed, isNull);
    });

    test('an operation that still waits keeps it, closed', () {
      final stop = drawn(_stop(2))
        ..follow(
          before,
          AsyncData(_stop(2, files: 0)),
          loading: false,
          head: _sha(2),
        );
      expect(stop.isDrawn, isTrue);
      expect(stop.isOpen, isFalse);
      expect(stop.ghosts!.leaving, isFalse);
    });
  });
}
