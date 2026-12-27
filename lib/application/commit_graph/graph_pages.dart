import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:gitopen/application/commit_graph/commit_graph_layout.dart';
import 'package:gitopen/application/commit_graph/commit_node.dart';
import 'package:gitopen/application/commit_search_provider.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/domain/commits/commit_info.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';

/// Commits fetched in the first page and added on each scroll-to-load. A small
/// first page paints fast; more stream in as the user scrolls.
const int graphPageSize = 300;

/// Hard ceiling so the graph never appears to hang indefinitely on a slow
/// or corrupted repo.  60s is generous — most large monorepos return
/// 2000 commits in <5s.  When exceeded we surface a clear error to the
/// UI rather than spinning forever.
const graphReadTimeout = Duration(seconds: 60);

/// Cancelling the subscription also runs the log reader's cleanup, which
/// terminates its git process. [enough] ends the read early; [stop] drops it.
Future<List<CommitInfo>> collectGraphCommits(
  Stream<CommitInfo> stream,
  Duration timeout, {
  bool Function(List<CommitInfo> commits)? enough,
  Future<void>? stop,
}) async {
  final commits = <CommitInfo>[];
  final result = Completer<List<CommitInfo>>();
  late final StreamSubscription<CommitInfo> subscription;
  subscription = stream.listen(
    (commit) {
      commits.add(commit);
      if (enough == null || !enough(commits)) return;
      unawaited(subscription.cancel());
      if (!result.isCompleted) result.complete(commits);
    },
    onError: (Object error, StackTrace stack) {
      if (!result.isCompleted) result.completeError(error, stack);
    },
    onDone: () {
      if (!result.isCompleted) result.complete(commits);
    },
  );
  void abandon(Exception error) {
    if (result.isCompleted) return;
    unawaited(subscription.cancel());
    result.completeError(error);
  }

  final timer = Timer(
    timeout,
    () => abandon(TimeoutException('git log timed out', timeout)),
  );
  unawaited(stop?.then((_) => abandon(const GraphReadReplaced())));
  try {
    return await result.future;
  } finally {
    timer.cancel();
    unawaited(subscription.cancel());
  }
}

/// A read dropped because History now asks for something else.
final class GraphReadReplaced implements Exception {
  const GraphReadReplaced();
}

/// What History shows: the commits [tips] reach, all or those of a search.
@immutable
final class GraphQuery {
  const GraphQuery(this.tips, this.search);

  /// Object IDs and not names: a ref that moves between two pages would shift
  /// the second. Empty asks git for every ref.
  final List<String> tips;
  final CommitSearch search;

  CommitQuery commits({int? skip, int? take}) => CommitQuery(
    skip: skip,
    take: take,
    refs: tips.isEmpty ? null : tips,
    grep: search.grep,
    author: search.author,
    touchingContent: search.touchingContent,
    after: search.after,
    before: search.before,
  );

  @override
  bool operator ==(Object other) =>
      other is GraphQuery &&
      other.search == search &&
      listEquals(other.tips, tips);

  @override
  int get hashCode => Object.hash(search, Object.hashAll(tips));
}

typedef _Pages = ({
  GraphQuery? query,
  List<CommitNode> nodes,
  CommitGraphState end,
  bool hasMore,
});

/// The commits of one repository read so far. The next page asks git only for
/// its own commits and goes on with the lines where the last one left them.
final class GraphPages {
  _Pages _pages = (
    query: null,
    nodes: const [],
    end: const CommitGraphState(),
    hasMore: false,
  );
  GraphQuery? _wanted;
  Completer<void>? _stop;
  Future<void> _turn = Future.value();

  /// The rows to read again when the history changes, once the list has been
  /// scrolled: pages far below the ones in view are not.
  int? rowsInUse;

  List<CommitNode> get nodes => _pages.nodes;
  int get maxLane => _pages.end.maxLane;

  /// Whether the last page came back full — i.e. older commits likely remain.
  bool get hasMore => _pages.hasMore;

  /// Makes sure the first [count] commits of [query] are there, and the one
  /// that [opened] gives at the end, which newer ones can push further down.
  Future<void> load(
    GitReadOperations git,
    RepoLocation repo,
    GraphQuery query,
    int count, {
    CommitSha? Function()? opened,
  }) {
    if (_wanted != query) _drop();
    _wanted = query;
    return _inTurn(query, () async {
      final before = _pages;
      final kept = _sameHistory(query);
      final from = kept ? _pages : _start(query);
      if (!kept || from.hasMore && from.nodes.length < count) {
        await _append(git, repo, from, count: count);
      }
      final sha = opened?.call();
      if (sha == null || !hasMore || _has(_pages, sha)) return;
      // A search never finds a commit that does not match it, and would read
      // to its end.
      if (query.search.isEmpty ||
          before.query?.search == query.search && _has(before, sha)) {
        await _readUntil(git, repo, query, sha);
      }
    });
  }

  /// Reads on until [sha] is there. False when no tip reaches it.
  Future<bool> loadUntil(
    GitReadOperations git,
    RepoLocation repo,
    CommitSha sha,
  ) async {
    final query = _wanted;
    if (query == null) return false;
    return _inTurn(query, () => _readUntil(git, repo, query, sha));
  }

  static bool _has(_Pages pages, CommitSha sha) =>
      pages.nodes.any((node) => node.commit.sha == sha);

  Future<bool> _readUntil(
    GitReadOperations git,
    RepoLocation repo,
    GraphQuery query,
    CommitSha sha,
  ) async {
    final tips = _pages.query?.tips ?? const [];
    if (!await git.commitExists(repo, sha.value)) return false;
    if (tips.isNotEmpty) {
      final outside = CommitQuery(
        refs: [sha.value, for (final tip in tips) '^$tip'],
        take: 1,
      );
      if (!await git.getCommits(repo, outside).isEmpty) return false;
    }
    final from = tips.isEmpty ? _start(query) : _pages;
    await _append(
      git,
      repo,
      from,
      count: from.nodes.length + 1,
      until: sha,
    );
    rowsInUse = _pages.nodes.length;
    return _has(_pages, sha);
  }

  /// Drops the read in progress, if any, with its git process.
  void close() {
    _wanted = null;
    _drop();
  }

  void _drop() {
    final stop = _stop;
    if (stop != null && !stop.isCompleted) stop.complete();
  }

  _Pages _start(GraphQuery query) => (
    query: query,
    nodes: const [],
    end: const CommitGraphState(),
    hasMore: true,
  );

  /// One read at a time, since each starts where the one before ended.
  Future<T> _inTurn<T>(GraphQuery query, Future<T> Function() read) {
    final result = _turn.then((_) {
      if (_wanted != query) throw const GraphReadReplaced();
      return read();
    });
    _turn = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  /// Whether [query] reaches the same commits as the pages do. A branch made
  /// on a commit of the list, or deleted below another, changes nothing.
  bool _sameHistory(GraphQuery query) {
    final read = _pages.query;
    if (read == null || read.search != query.search) return false;
    if (read.tips.isEmpty || query.tips.isEmpty) return false;
    final before = read.tips.toSet();
    final now = query.tips.toSet();
    final added = now.difference(before);
    final removed = before.difference(now);
    if (added.isEmpty && removed.isEmpty) return true;
    if (!query.search.isEmpty) return false;
    final shown = <String>{};
    final parents = <String>{};
    for (final node in _pages.nodes) {
      shown.add(node.commit.sha.value);
      for (final parent in node.commit.parentShas) {
        parents.add(parent.value);
      }
    }
    return shown.containsAll(added) && parents.containsAll(removed);
  }

  /// Reads the commits after [from], up to [count] in all, or up to the end
  /// of the page that holds [until].
  Future<void> _append(
    GitReadOperations git,
    RepoLocation repo,
    _Pages from, {
    required int count,
    CommitSha? until,
  }) async {
    final query = from.query!;
    if (query.search.invalidDate != null) {
      _pages = (
        query: from.query,
        nodes: const [],
        end: from.end,
        hasMore: false,
      );
      return;
    }
    final skip = from.nodes.length;
    final stop = _stop = Completer<void>();
    var found = false;
    var full = false;
    final commits = await collectGraphCommits(
      git.getCommits(
        repo,
        query.commits(
          skip: skip == 0 ? null : skip,
          take: until == null ? count - skip : null,
        ),
      ),
      graphReadTimeout,
      stop: stop.future,
      enough: until == null
          ? null
          : (commits) {
              found = found || commits.last.sha == until;
              final total = skip + commits.length;
              return full = found && total % graphPageSize == 0;
            },
    );
    // Run the layout in a background isolate so a big page cannot pin the
    // UI thread.
    //
    // A search leaves out the commits in between, so its lines would lead
    // nowhere and take a lane each: every hit is a stop on one lane instead.
    final page = query.search.isEmpty && commits.isNotEmpty
        ? await compute(_layOut, (from.end, commits))
        : (
            nodes: [
              for (final commit in commits)
                CommitNode(
                  commit: commit,
                  lane: 0,
                  color: 0,
                  topSegments: const [],
                  bottomSegments: const [],
                ),
            ],
            end: from.end,
          );
    _pages = (
      query: from.query,
      nodes: [...from.nodes, ...page.nodes],
      end: page.end,
      hasMore: until == null ? commits.length >= count - skip : full,
    );
  }
}

/// Top-level as [compute] requires.
({List<CommitNode> nodes, CommitGraphState end}) _layOut(
  (CommitGraphState, List<CommitInfo>) page,
) => const DefaultCommitGraphLayout().computeFrom(page.$1, page.$2);
