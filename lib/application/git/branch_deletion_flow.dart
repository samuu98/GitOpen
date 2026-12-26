import 'package:collection/collection.dart';
import 'package:gitopen/application/error_sentence.dart';
import 'package:gitopen/application/git/branch_stack.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/git/restore_points.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';

/// A linked worktree as the dialog shows it and the final guard checks it.
class WorktreeDeleteStatus {
  const WorktreeDeleteStatus({
    required this.path,
    required this.branch,
    required this.isMain,
    required this.dirty,
    required this.locked,
    this.headSha,
    this.missing = false,
    this.hasSubmodules = false,
    this.ignored = const [],
    this.fingerprint = '',
  });

  final String path;

  /// Short name of its branch, or null when its HEAD is detached.
  final String? branch;
  final String? headSha;
  final bool isMain;
  final bool dirty;
  final bool locked;

  /// The folder is gone and only git's record of it is left.
  final bool missing;
  final bool hasSubmodules;

  /// Ignored files and folders, which no restore point holds.
  final List<String> ignored;

  /// Changes when any staged, changed, untracked or ignored file does.
  final String fingerprint;

  bool _isStill(WorktreeDeleteStatus? now) =>
      now != null &&
      now.path == path &&
      now.branch == branch &&
      now.headSha == headSha &&
      now.fingerprint == fingerprint;
}

/// Snapshot used for both the warning shown to the user and the final guard.
class BranchDeleteStatus {
  const BranchDeleteStatus({
    required this.exists,
    this.sha,
    this.worktree,
    this.inUse,
  });

  final bool exists;
  final String? sha;

  /// Why git still needs the branch although no worktree has it checked out,
  /// such as `Being rebased in the main worktree`.
  final String? inUse;

  /// The worktree the branch is checked out in.
  final WorktreeDeleteStatus? worktree;
}

/// A branch on a server.
class ServerBranchStatus {
  const ServerBranchStatus({
    required this.exists,
    this.sha,
    this.verified = true,
  });

  final bool exists;
  final String? sha;

  /// False when the server did not answer: [sha] is the last one fetched.
  final bool verified;
}

/// Everything that keeps commits alive in a repository and on its servers.
class RepositoryTips {
  const RepositoryTips({
    this.branches = const {},
    this.tags = const {},
    this.detachedWorktrees = const {},
    this.servers = const {},
  });

  /// Commit of each local branch.
  final Map<String, String> branches;
  final Set<String> tags;

  /// Commit of each worktree with a detached HEAD, by path.
  final Map<String, String> detachedWorktrees;

  /// Commit of each branch by remote, or null for one that did not answer.
  final Map<String, Map<String, String>?> servers;

  /// Remotes whose branches cannot count as copies.
  Iterable<String> get silentServers =>
      servers.keys.where((remote) => servers[remote] == null);
}

/// The branch finished work goes into: what the others are merged into.
class MainBranch {
  const MainBranch(this.name, {required this.tips, this.serverName});

  final String name;

  /// Its name on a server as `<remote>/<branch>`, when it is there.
  final String? serverName;

  /// Its commit here, and on the server when it was last fetched.
  final Set<String> tips;
}

/// A branch that has all the commits of another one.
typedef BranchHolder = ({String name, bool remote});

abstract interface class BranchDeletionInspector {
  /// Names of the configured remotes.
  Future<List<String>> remotes(RepoLocation repo);

  Future<BranchDeleteStatus> inspect(RepoLocation repo, String branch);
  Future<WorktreeDeleteStatus?> inspectWorktree(
    RepoLocation repo,
    String path,
  );

  /// Asks every server for its branches.
  Future<RepositoryTips> readTips(RepoLocation repo);

  /// The branch [remoteRef] (`<remote>/<branch>`) in [tips]. Its commit is
  /// fetched when missing, so it can be counted and kept.
  Future<ServerBranchStatus> inspectServer(
    RepoLocation repo,
    String remoteRef,
    RepositoryTips tips,
  );

  /// Commits reachable from [from] and from none of [survivors].
  Future<int> countCommits(
    RepoLocation repo,
    Set<String> from,
    Set<String> survivors,
  );

  /// The commits [countCommits] counts.
  Future<Set<String>> listCommits(
    RepoLocation repo,
    Set<String> from,
    Set<String> survivors,
  );

  /// Those of [tips] from which [sha] is reachable.
  Future<Set<String>> tipsHolding(
    RepoLocation repo,
    String sha,
    Set<String> tips,
  );

  /// The default branch of the server, else the usual names, else the current
  /// branch. Null when there is no commit yet.
  Future<MainBranch?> mainBranch(RepoLocation repo);

  /// The local branches whose commits are all in [main], itself included.
  Future<Set<String>> mergedBranches(RepoLocation repo, MainBranch main);
}

/// One thing to delete, as the user confirmed it.
class BranchDeleteRequest {
  const BranchDeleteRequest(
    this.name, {
    required this.sha,
    this.remote = false,
    this.worktree,
    this.lostCommits = 0,
    this.forceBranch = false,
    this.removeWorktree = false,
    this.forceWorktree = false,
  });

  /// Removes [worktree] alone and keeps its branch.
  BranchDeleteRequest.worktree(
    WorktreeDeleteStatus this.worktree, {
    this.lostCommits = 0,
    this.forceBranch = false,
    this.forceWorktree = false,
  }) : name = worktree.path,
       sha = worktree.headSha,
       remote = false,
       removeWorktree = true;

  /// Branch name, `<remote>/<branch>` on a server, or the worktree's folder.
  final String name;

  /// The commit shown to the user: another one means it moved.
  final String? sha;
  final bool remote;

  /// The branch's worktree as shown to the user.
  final WorktreeDeleteStatus? worktree;

  /// Commits the user was told are lost.
  final int lostCommits;
  final bool forceBranch;
  final bool removeWorktree;
  final bool forceWorktree;

  bool get _worktreeOnly => name == worktree?.path;
}

class BranchDeleteResult {
  const BranchDeleteResult(
    this.name,
    this.error, {
    this.needsForce = false,
    this.changed = false,
    this.worktreeRemoved = false,
    this.worktreeLeft = false,
  });
  final String name;
  final String? error;

  /// True when it would lose commits, so the dialog can offer force instead of
  /// showing a dead end.
  final bool needsForce;

  /// True when nothing was deleted because something is no longer as shown.
  final bool changed;
  final bool worktreeRemoved;

  /// True when the branch was deleted, but not the worktree it was in.
  final bool worktreeLeft;
}

/// Checks a whole batch against what the user confirmed, saves a restore
/// point, and only then deletes.
class BranchDeletionFlow {
  const BranchDeletionFlow({
    required this.inspector,
    required this.write,
    required this.restorePoints,
    this.stacks,
  });

  final BranchDeletionInspector inspector;
  final GitWriteOperations write;
  final RestorePoints restorePoints;

  /// Puts the children of a deleted branch on its parent.
  final BranchStackOperations? stacks;

  /// Commits that would be left without any name if [request] is deleted
  /// together with [deleting].
  Future<int> lostCommits(
    RepoLocation repo,
    RepositoryTips tips,
    Iterable<BranchDeleteRequest> deleting, [
    BranchDeleteRequest? request,
  ]) async {
    final all = {...deleting, ?request};
    final from = {
      for (final r in request == null ? all : [request])
        if (!r._worktreeOnly || r.worktree!.branch == null) ?r.sha,
    };
    if (from.isEmpty) return 0;
    return inspector.countCommits(repo, from, _survivors(tips, all));
  }

  /// The commits of [request] that nothing but [listed] holds. With those of
  /// each of [listed], what any choice among them loses is known.
  Future<Set<String>> commitsOnlyIn(
    RepoLocation repo,
    RepositoryTips tips,
    Iterable<BranchDeleteRequest> listed,
    BranchDeleteRequest request,
  ) => inspector.listCommits(
    repo,
    {request.sha!},
    _survivors(tips, {...listed}),
  );

  /// Whether all the commits of [request] are in [main].
  Future<bool> isMerged(
    RepoLocation repo,
    MainBranch main,
    BranchDeleteRequest request,
  ) async => await inspector.countCommits(repo, {request.sha!}, main.tips) == 0;

  /// The other branches with all the commits of [request]: those on a server
  /// before those here, and one with its name before the rest.
  Future<List<BranchHolder>> holders(
    RepoLocation repo,
    RepositoryTips tips,
    BranchDeleteRequest request,
  ) async {
    final others = <BranchHolder, String>{
      for (final MapEntry(key: remote, value: found) in tips.servers.entries)
        for (final MapEntry(:key, :value) in (found ?? const {}).entries)
          (name: '$remote/$key', remote: true): value,
      for (final MapEntry(:key, :value) in tips.branches.entries)
        (name: key, remote: false): value,
    }..remove((name: request.name, remote: request.remote));
    if (others.isEmpty) return const [];
    final holding = await inspector.tipsHolding(
      repo,
      request.sha!,
      others.values.toSet(),
    );
    final found = [
      for (final MapEntry(:key, :value) in others.entries)
        if (holding.contains(value)) key,
    ];
    bool sameName(BranchHolder h) =>
        h.remote && h.name.endsWith('/${request.name}');
    return [...found.where(sameName), ...found.whereNot(sameName)];
  }

  /// What stays when [all] are deleted.
  Set<String> _survivors(RepositoryTips tips, Set<BranchDeleteRequest> all) {
    final branches = {
      for (final r in all)
        if (!r.remote && !r._worktreeOnly) r.name,
    };
    final servers = {
      for (final r in all)
        if (r.remote) r.name,
    };
    final worktrees = {
      for (final r in all)
        if (r.removeWorktree) r.worktree?.path,
    };
    return {
      ...tips.tags,
      for (final MapEntry(:key, :value) in tips.branches.entries)
        if (!branches.contains(key)) value,
      for (final MapEntry(:key, :value) in tips.detachedWorktrees.entries)
        if (!worktrees.contains(key)) value,
      for (final MapEntry(key: remote, value: found) in tips.servers.entries)
        for (final MapEntry(:key, :value) in (found ?? const {}).entries)
          if (!servers.contains('$remote/$key')) value,
    };
  }

  Future<List<BranchDeleteResult>> deleteMany(
    RepoLocation repo,
    List<BranchDeleteRequest> requests, {
    void Function(int done, int total)? onProgress,
    Future<String?> Function(String remoteRef, String sha)? deleteRemote,
    Future<bool> Function(List<String> files)? confirmUncovered,
  }) async {
    final results = <BranchDeleteRequest, BranchDeleteResult>{};
    List<BranchDeleteResult> all(String error, {bool changed = false}) => [
      for (final r in requests)
        results[r] ?? BranchDeleteResult(r.name, error, changed: changed),
    ];

    final running = <BranchDeleteRequest>[];
    final String point;
    try {
      final changed = await _check(repo, requests, results);
      if (changed.isNotEmpty) {
        results.clear();
        return all(
          'Nothing was deleted, because this changed after it was shown: '
          '${changed.join(', ')}. Review it again.',
          changed: true,
        );
      }
      running.addAll(requests.where((r) => !results.containsKey(r)));
      if (running.isEmpty) return all('');
      final children = await childrenOf(stacks, repo, {
        for (final r in running)
          if (!r.remote && !r._worktreeOnly) r.name,
      });
      final saved = await restorePoints.captureConfirmed(
        repo,
        running.length == 1
            ? 'Delete ${running.single.name}'
            : 'Delete ${running.length} branches',
        RestoreWriteSet(
          refs: {
            for (final r in running)
              if (!r.remote && !r._worktreeOnly) 'refs/heads/${r.name}',
            for (final child in children) 'refs/heads/$child',
          },
          worktrees: [
            for (final r in running)
              if (r.removeWorktree) ?r.worktree?.path,
          ],
          serverBranches: {
            for (final r in running)
              if (r.remote) r.name: r.sha!,
          },
        ),
        confirmUncovered: confirmUncovered,
      );
      switch (saved) {
        case GitFailure(:final message):
          return all(message);
        case GitSuccess(:final value):
          point = value;
      }
    } on Object catch (e) {
      return all('Nothing was deleted. ${errorSentence(e)}');
    }

    try {
      for (final request in running) {
        results[request] = await _delete(repo, point, request, deleteRemote);
        onProgress?.call(results.length, requests.length);
      }
    } finally {
      await restorePoints.complete(repo, point);
    }
    return all('');
  }

  /// Puts what cannot be deleted in [refused], and returns the names of what
  /// is no longer as the user confirmed it.
  Future<List<String>> _check(
    RepoLocation repo,
    List<BranchDeleteRequest> requests,
    Map<BranchDeleteRequest, BranchDeleteResult> refused,
  ) async {
    final changed = <String>[];
    final tips = await inspector.readTips(repo);
    for (final r in requests) {
      String? error;
      if (r.remote) {
        final server = await inspector.inspectServer(repo, r.name, tips);
        if (!server.exists) {
          error = 'Already deleted on the server. Fetch to update the list.';
        } else if (server.sha != r.sha || r.sha == null) {
          changed.add('${r.name} on the server');
        }
      } else {
        final WorktreeDeleteStatus? worktree;
        if (r._worktreeOnly) {
          worktree = await inspector.inspectWorktree(repo, r.name);
          if (worktree == null) error = 'Worktree no longer exists.';
        } else {
          final state = await inspector.inspect(repo, r.name);
          worktree = state.worktree;
          if (!state.exists) {
            error = 'Branch no longer exists.';
          } else if (state.inUse case final use?) {
            error = '$use.';
          } else if (state.sha != r.sha) {
            changed.add(r.name);
          }
        }
        if (error == null) {
          final same = r.worktree?._isStill(worktree) ?? worktree == null;
          if (!same) {
            changed.add('worktree ${(worktree ?? r.worktree)!.path}');
          }
          if (worktree != null) error = _refusal(worktree, r);
        }
      }
      if (error != null) refused[r] = BranchDeleteResult(r.name, error);
    }
    if (changed.isNotEmpty) return changed;

    final running = requests.where((r) => !refused.containsKey(r)).toList();
    for (final r in running) {
      final lost = await lostCommits(repo, tips, running, r);
      if (lost == 0) continue;
      if (!r.forceBranch) {
        refused[r] = BranchDeleteResult(
          r.name,
          '${commitCount(lost)} only here. Enable force delete.',
          needsForce: true,
        );
      } else if (lost > r.lostCommits) {
        changed.add('${r.name}, which now has ${commitCount(lost)} only there');
      }
    }
    return changed;
  }

  String? _refusal(WorktreeDeleteStatus worktree, BranchDeleteRequest r) {
    if (worktree.isMain) {
      return r._worktreeOnly
          ? 'The main worktree cannot be removed.'
          : 'Checked out in the main worktree.';
    }
    if (worktree.locked) return 'The linked worktree is locked.';
    if (worktree.hasSubmodules) {
      return 'The worktree has submodules, whose contents would be lost.';
    }
    if (!r.removeWorktree) {
      return 'Checked out in a linked worktree at ${worktree.path}. '
          'Enable worktree removal.';
    }
    if (worktree.dirty && !r.forceWorktree) {
      return 'The worktree has uncommitted or untracked changes. '
          'Force removal needs confirmation.';
    }
    return null;
  }

  /// Deletes [request]: the branch first, because git compares its commit in
  /// the same step, then its worktree.
  Future<BranchDeleteResult> _delete(
    RepoLocation repo,
    String point,
    BranchDeleteRequest request,
    Future<String?> Function(String remoteRef, String sha)? deleteRemote,
  ) async {
    Future<String?> step(String name, Future<String?> Function() body) async {
      await restorePoints.log(repo, point, name, done: false);
      String? error;
      try {
        error = await body();
      } on Object catch (e) {
        error = errorSentence(e);
      }
      if (error == null) await restorePoints.log(repo, point, name, done: true);
      return error;
    }

    final name = request.name;
    if (request.remote) {
      final error = await step(
        'server branch $name',
        () async => deleteRemote == null
            ? 'No connection to the server.'
            : deleteRemote(name, request.sha!),
      );
      return BranchDeleteResult(name, error);
    }
    final worktree = request.removeWorktree ? request.worktree : null;
    if (!request._worktreeOnly) {
      final error = await step(
        'branch $name',
        () async {
          final above = await stacks?.parentsWithout(repo, name) ?? const {};
          final error = _error(
            await write.deleteBranchAt(
              repo,
              name,
              request.sha!,
              worktree: worktree?.path,
            ),
          );
          if (error == null && above.isNotEmpty) {
            // The branch is gone all the same, and a parent that is gone
            // counts as none.
            await stacks?.reparent(repo, above);
          }
          return error;
        },
      );
      if (error != null) return BranchDeleteResult(name, error);
    }
    if (worktree == null) return BranchDeleteResult(name, null);
    final error = await step('worktree ${worktree.path}', () async {
      // Without force git refuses changed files itself.
      if (request.forceWorktree) {
        final now = await inspector.inspectWorktree(repo, worktree.path);
        if (now?.fingerprint != worktree.fingerprint) {
          return 'Its files changed meanwhile.';
        }
      }
      return _error(
        await write.removeWorktree(
          repo,
          worktree.path,
          force: request.forceWorktree,
        ),
      );
    });
    return BranchDeleteResult(
      name,
      error == null || request._worktreeOnly
          ? error
          : 'The branch was deleted, but its worktree at ${worktree.path} was '
                'not removed: $error A restore point holds both.',
      worktreeRemoved: error == null,
      worktreeLeft: error != null && !request._worktreeOnly,
    );
  }

  String? _error(GitResult<void> result) => switch (result) {
    GitSuccess() => null,
    GitFailure(:final message) => message,
  };
}

/// `1 commit exists`, `2 commits exist`.
String commitCount(int commits) =>
    commits == 1 ? '1 commit exists' : '$commits commits exist';
