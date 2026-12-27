import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/application/branch_visibility_provider.dart';
import 'package:gitopen/application/commit_graph/commit_node.dart';
import 'package:gitopen/application/commit_graph/graph_pages.dart';
import 'package:gitopen/application/commit_search_provider.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/refs/branch.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/commit_graph/ref_decoration.dart';

/// Per-repo upper bound on how many commits the graph currently loads. Starts
/// at [graphPageSize] and grows by a page each time the user scrolls near the
/// bottom; [commitGraphDataProvider] then adds the missing commits (keeping
/// the visible graph via skipLoadingOnReload).
/// Keep this small user setting across repository switches.
final graphLimitProvider = StateProvider.family<int, RepoLocation>(
  (ref, repo) => graphPageSize,
);

/// The pages behind [commitGraphDataProvider]. They stay when the repository
/// leaves the screen, so that one that did not change comes back at once.
final graphPagesProvider = Provider.family<GraphPages, RepoLocation>(
  (_, _) => GraphPages(),
);

/// Ends the read in progress when History goes away, not when it reads again.
final _graphReadProvider = Provider.autoDispose.family<void, RepoLocation>(
  (ref, repo) => ref.onDispose(ref.watch(graphPagesProvider(repo)).close),
);

/// What History showed last, for when the repository comes back.
class LastGraph {
  GraphData? data;
  double offset = 0;
  double historyOffset = 0;
  int? historyRows;
  CommitSearch search = CommitSearch.none;
}

final lastGraphProvider = Provider.family<LastGraph, RepoLocation>(
  (_, _) => LastGraph(),
);

class GraphData {
  GraphData(
    this.nodes,
    this.refsBySha,
    this.maxLane, {
    required this.hasMore,
    this.search = CommitSearch.none,
    this.query,
    this.headSha,
    this.isDetached = false,
  });
  final List<CommitNode> nodes;
  final Map<String, List<RefDecoration>> refsBySha;
  final int maxLane;

  /// Whether the last page came back full — i.e. older commits likely remain.
  final bool hasMore;
  final CommitSearch search;
  final GraphQuery? query;

  /// The tip of the current branch.
  final CommitSha? headSha;

  /// Whether no branch is checked out: the repository status then knows the
  /// commit, and may come later than the graph.
  final bool isDetached;
}

/// How many more hits a count reads: a word in every commit of a long history
/// would keep git and the window busy for a number nobody uses.
const searchCountLimit = 2000;

/// Only a full first page needs a separate count. Null when there are more hits
/// than [searchCountLimit] after it.
final searchCountProvider = FutureProvider.autoDispose
    .family<int?, (RepoLocation, GraphQuery)>((ref, key) async {
      final (repo, query) = key;
      final done = Completer<int?>();
      var count = graphPageSize;
      final read = ref.watch(gitReadOperationsProvider)
          .getCommits(repo, query.commits(
            skip: graphPageSize,
            take: searchCountLimit,
          ))
          .timeout(graphReadTimeout)
          .listen(
            (_) => count++,
            onError: done.completeError,
            onDone: () => done.complete(
              count < graphPageSize + searchCountLimit ? count : null,
            ),
            cancelOnError: true,
          );
      ref.onDispose(read.cancel);
      return done.future;
    }, retry: (_, _) => null);

final commitGraphDataProvider = FutureProvider.autoDispose
    .family<GraphData, RepoLocation>(_readGraph);

Future<GraphData> _readGraph(Ref ref, RepoLocation repo) async {
  final git = ref.watch(gitReadOperationsProvider);
  ref.watch(_graphReadProvider(repo));
  final pages = ref.watch(graphPagesProvider(repo));
  final last = ref.watch(lastGraphProvider(repo));

  // Watch hidden refs so the provider re-runs when visibility changes.
  final hidden = ref.watch(hiddenRefsProvider(repo.id));

  // Watch the search terms so the provider re-runs when the query changes.
  // When empty, the CommitQuery below carries null search fields and the
  // graph behaves exactly as before search existed.
  final logger = ref.read(loggerProvider);
  final search = ref.watch(commitSearchProvider(repo.id));
  final limit = ref.watch(graphLimitProvider(repo));

  logger.i('graph: start load for ${repo.displayName}');
  final readingTags = git.getTags(repo)..ignore();
  // Share the branch fetch with the sidebar — same repo, same data, no
  // need to spawn a second `git for-each-ref`.
  final branches = await ref.watch(branchesProvider(repo).future);
  final tags = await readingTags;
  logger.i('graph: branches=${branches.length}, tags=${tags.length}');

  // The history starts from the visible branches, from HEAD when it is on no
  // branch, and from the tags.
  final current = branches.where((b) => b.isCurrent).firstOrNull;
  final visible = visibleBranches(branches, hidden);
  final tips = {
    for (final branch in visible) ?branch.tipSha?.value,
    if (current == null && (branches.isNotEmpty || tags.isNotEmpty))
      ?await _headTip(git, repo),
    for (final tag in tags) tag.targetSha.value,
  };

  // Load only the current page window; it grows as the user scrolls toward the
  // bottom. Bodies are loaded on demand in the details panel, so each row
  // costs ~150 bytes.
  // A newer search can finish while this one still waits for refs. Only the
  // current read may replace the shared pages or the last graph.
  if (!ref.mounted) throw const GraphReadReplaced();
  // An empty ref list would ask Git for every branch again.
  if (tips.isEmpty && visible.isEmpty && branches.isNotEmpty) {
    pages.close();
    return last.data = GraphData(
      const [],
      const {},
      0,
      hasMore: false,
      search: search,
    );
  }
  final query = GraphQuery(tips.toList(), search);
  try {
    await pages.load(
      git,
      repo,
      query,
      // The list may still have to follow a new search.
      search == last.search || (!search.isEmpty && search == last.data?.search)
          ? pages.rowsInUse ?? limit
          : search.isEmpty
          ? last.historyRows ?? limit
          : graphPageSize,
      opened: () =>
          ref.mounted ? ref.read(openedCommitProvider(repo.id)) : null,
    );
  } on TimeoutException {
    final error = TimeoutException(
      'git log did not return within ${graphReadTimeout.inSeconds}s '
      'on ${repo.displayName}.  Repo is likely very large; try '
      'hiding some branches or check that .git is on local disk.',
      graphReadTimeout,
    );
    logger.w('graph: git log timeout — ${error.message}');
    throw error;
  }
  if (!ref.mounted) throw const GraphReadReplaced();
  logger.i('graph: commits=${pages.nodes.length}, tips=${tips.length}');

  // Bucket all branches by tip sha, splitting locals from remotes.
  final localsBySha = <String, List<Branch>>{};
  final remotesBySha = <String, List<Branch>>{};
  for (final b in visible) {
    final tip = b.tipSha;
    if (tip == null) continue;
    final bucket = b.isRemote ? remotesBySha : localsBySha;
    (bucket[tip.value] ??= []).add(b);
  }

  final refsBySha = <String, List<RefDecoration>>{};
  final consumedRemotes = <String>{}; // refs/remotes/<full> already merged

  // First pass: locals (possibly merged with their tracked remote(s)).
  for (final entry in localsBySha.entries) {
    final sha = entry.key;
    for (final b in entry.value) {
      final merged = <String>[];
      // A local branch with upstream pointing to a remote that also lives at
      // this same sha gets merged.
      if (b.upstreamFullName != null) {
        final remotesHere = remotesBySha[sha] ?? const [];
        for (final r in remotesHere) {
          if (r.fullName == b.upstreamFullName) {
            merged.add(r.name); // e.g. "origin/master"
            consumedRemotes.add(r.fullName);
          }
        }
      }
      // Also fold remotes that share the bare branch name even without
      // explicit upstream config (covers detached configurations).
      final remotesHere = remotesBySha[sha] ?? const [];
      for (final r in remotesHere) {
        if (consumedRemotes.contains(r.fullName)) continue;
        final remoteBare = r.name.contains('/')
            ? r.name.substring(r.name.indexOf('/') + 1)
            : r.name;
        if (remoteBare == b.name) {
          merged.add(r.name);
          consumedRemotes.add(r.fullName);
        }
      }

      (refsBySha[sha] ??= []).add(
        RefDecoration(
          name: b.name,
          isRemote: false,
          isTag: false,
          isCurrent: b.isCurrent,
          syncedRemotes: merged,
        ),
      );
    }
  }

  // Second pass: remote refs that weren't merged into any local.
  for (final entry in remotesBySha.entries) {
    final sha = entry.key;
    for (final r in entry.value) {
      if (consumedRemotes.contains(r.fullName)) continue;
      (refsBySha[sha] ??= []).add(
        RefDecoration(
          name: r.name,
          isRemote: true,
          isTag: false,
          isCurrent: false,
        ),
      );
    }
  }

  // Tags (never merged with branches).
  for (final t in tags) {
    (refsBySha[t.targetSha.value] ??= []).add(
      RefDecoration(
        name: t.name,
        isRemote: false,
        isTag: true,
        isCurrent: false,
      ),
    );
  }

  // Sort within each sha: current first, then locals, then tags, then remotes.
  for (final list in refsBySha.values) {
    list.sort(compareDecorations);
  }

  return last.data = GraphData(
    pages.nodes,
    refsBySha,
    pages.maxLane,
    hasMore: pages.hasMore,
    query: query,
    search: search,
    headSha: current?.tipSha,
    isDetached: current == null && branches.isNotEmpty,
  );
}

/// Index of the colour of the line HEAD is on, as the graph last drew it. It
/// stays when the graph goes away, and keeps nothing of the graph alive.
final headLineColorProvider = StateProvider.family<int?, RepoId>(
  (ref, repo) => null,
);

/// The commit HEAD is on, or null on a branch that has none yet.
Future<String?> _headTip(GitReadOperations git, RepoLocation repo) async {
  try {
    final head = git.getCommits(
      repo,
      const CommitQuery(refSpec: 'HEAD', take: 1),
    );
    return (await head.toList()).firstOrNull?.sha.value;
  } on GitReadException {
    return null;
  }
}
