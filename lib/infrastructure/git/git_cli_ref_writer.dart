import 'dart:convert';
import 'dart:io';

import 'package:gitopen/application/auth/git_url.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/refs/stash.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/git_cli_ref_reader.dart';
import 'package:gitopen/infrastructure/git/git_cli_restore_points.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';
import 'package:gitopen/infrastructure/git/git_result_runner.dart';
import 'package:gitopen/infrastructure/git/stash_list.dart';
import 'package:gitopen/infrastructure/git/worktree_snapshot.dart';
import 'package:path/path.dart' as p;

/// Whether [commit] is [descendant] or in its history.
Future<bool> isAncestor(
  GitResultRunner git,
  RepoLocation repo,
  String commit,
  String descendant,
) async {
  final args = ['merge-base', '--is-ancestor', commit, descendant];
  final result = await git.capture(repo.path, args);
  if (result.exitCode > 1) {
    throw GitProcessException(args, result.exitCode, result.stderr as String);
  }
  return result.exitCode == 0;
}

/// Where the worktree of [repo] is now.
Future<HistoryState> readHistory(
  GitProcessRunner runner,
  RepoLocation repo,
) async {
  final [root, head, branch, ...] = const LineSplitter().convert(
    await runner.run(repo.path, [
      'rev-parse',
      '--show-toplevel',
      'HEAD^{commit}',
      '--symbolic-full-name',
      'HEAD',
    ]),
  );
  return HistoryState(
    worktree: root,
    head: CommitSha(head),
    branch: branch == 'HEAD' ? null : branch,
  );
}

const historyChanged = GitFailure<Never>(
  GitErrorKind.other,
  historyChangedMessage,
);

/// Ref bookkeeping (branch/remote/tag/stash CRUD, reset, submodule update)
/// for the write-operations facade.  Every command is a classified
/// fire-and-forget `runVoid`.  Moved verbatim from `GitCliWriteOperations`.
final class GitCliRefWriter {
  GitCliRefWriter(this._git);
  final GitResultRunner _git;

  Future<GitResult<void>> createBranch(
    RepoLocation r,
    String name, {
    CommitSha? at,
    bool checkout = false,
  }) => _git.guard(() async {
    await _git.checkBranchName(r, name);
    return _git.runVoid(r, [
      if (checkout) ...[
        'switch',
        '--no-overwrite-ignore',
        '-c',
        name,
        '--',
      ] else ...[
        'branch',
        '--',
        name,
      ],
      if (at != null) at.value,
    ]);
  });

  Future<GitResult<void>> checkout(
    RepoLocation r,
    String ref, {
    bool force = false,
    bool detach = false,
  }) => _git.guard(() async {
    if (invalidPaths([ref])) return invalidPathFailure;
    if (!detach) await _git.checkBranchName(r, ref);
    return _git.runVoid(r, [
      'switch',
      '--no-guess',
      // Git replaces ignored files by default, and no restore point has them.
      '--no-overwrite-ignore',
      if (force) '--discard-changes',
      if (detach) '--detach',
      '--',
      ref,
    ]);
  });

  Future<GitResult<void>> checkoutTrack(RepoLocation r, String remoteRef) =>
      _git.guard(() async {
        final target = await _git.remoteBranch(r, remoteRef);
        await _git.checkBranchName(r, target.branch);
        return _git.runVoid(r, [
          'switch',
          '--no-guess',
          '--no-overwrite-ignore',
          '--track',
          '-c',
          target.branch,
          '--',
          'refs/remotes/$remoteRef',
        ]);
      });

  Future<GitResult<PullRequestCheckout>> resolvePullRequest(
    RepoLocation r,
    String fetched,
    int number,
  ) => _git.guard(() async {
    final sha = (await _git.runner.run(r.path, [
      'rev-parse',
      '--verify',
      '$fetched^{commit}',
    ])).trim();
    final branch = 'pr/$number';
    final tips = {
      for (final line in const LineSplitter().convert(
        await _git.runner.run(r.path, [
          'for-each-ref',
          '--format=%(refname:lstrip=2) %(objectname)',
          'refs/heads/pr/',
        ]),
      ))
        line.substring(0, line.lastIndexOf(' ')): line.substring(
          line.lastIndexOf(' ') + 1,
        ),
    };
    final tip = tips[branch];
    var suffix = 2;
    while (tips.containsKey('$branch-$suffix')) {
      suffix++;
    }
    return GitSuccess(
      PullRequestCheckout(
        branch: branch,
        sha: sha,
        tip: tip,
        isCurrent: await _currentBranch(r) == 'refs/heads/$branch',
        ownCommits: tip != null && !await isAncestor(_git, r, tip, sha),
        worktree: await _otherWorktree(r, branch),
        freeName: '$branch-$suffix',
      ),
    );
  });

  Future<GitResult<void>> checkoutPullRequest(
    RepoLocation r,
    PullRequestCheckout request,
  ) => _git.guard(() async {
    final PullRequestCheckout(:branch, :sha, :tip) = request;
    if (tip == null) {
      return createBranch(r, branch, at: CommitSha(sha), checkout: true);
    }
    if (await _otherWorktree(r, branch) case final path?) {
      return GitFailure(
        GitErrorKind.other,
        '"$branch" is checked out in the worktree $path.',
      );
    }
    final ref = 'refs/heads/$branch';
    if (await _currentBranch(r) == ref) {
      return _git.runVoid(r, [
        'merge',
        '--ff-only',
        '--no-overwrite-ignore',
        '--',
        sha,
      ]);
    }
    if (!await isAncestor(_git, r, tip, sha)) {
      return GitFailure(
        GitErrorKind.nonFastForward,
        '"$branch" has commits the pull request does not have.',
      );
    }
    // Git refuses when the branch is not at the commit it was compared at.
    await _git.runner.run(r.path, ['update-ref', ref, sha, tip]);
    final result = await checkout(r, branch);
    if (result is GitFailure<void>) {
      await _git.runner.run(r.path, ['update-ref', ref, tip, sha]);
    }
    return result;
  });

  Future<String?> _currentBranch(RepoLocation r) async =>
      (await WorktreeSnapshotReader(_git.runner).head(r.path)).branch;

  /// Folder of another worktree that has [branch] checked out.
  Future<String?> _otherWorktree(RepoLocation r, String branch) async {
    final root = await WorktreeSnapshotReader(_git.runner).root(r.path);
    return (await GitCliRefReader(_git.runner).getWorktrees(r))
        .where((tree) => tree.branch == branch)
        .map((tree) => tree.path)
        .where((path) => !p.equals(path, root))
        .firstOrNull;
  }

  Future<GitResult<void>> deleteBranch(
    RepoLocation r,
    String name, {
    bool force = false,
    bool remote = false,
  }) => _git.guard(() async {
    if (remote) {
      final target = await _git.remoteBranch(r, name);
      return _git.runVoid(r, [
        'push',
        '--delete',
        '--',
        target.remote,
        'refs/heads/${target.branch}',
      ]);
    }
    await _git.checkBranchName(r, name);
    final flag = force ? '-D' : '-d';
    return _git.runVoid(r, ['branch', flag, '--', name]);
  });

  Future<GitResult<void>> deleteBranchAt(
    RepoLocation r,
    String name,
    String sha, {
    String? worktree,
  }) => _git.guard(() async {
    await _git.checkBranchName(r, name);
    final ref = 'refs/heads/$name';
    final reader = WorktreeSnapshotReader(_git.runner);
    final use = await reader.branchUse(r.path, name);
    if (use != null) return GitFailure(GitErrorKind.other, '$use.');
    final same = await reader.sameBranch(r.path);
    for (final tree in await GitCliRefReader(_git.runner).getWorktrees(r)) {
      if (!same(tree.branch ?? '', name)) continue;
      if (worktree != null && p.equals(tree.path, worktree)) continue;
      return GitFailure(
        GitErrorKind.other,
        'Checked out in the worktree ${tree.path}.',
      );
    }
    var detached = false;
    try {
      if (worktree != null && Directory(worktree).existsSync()) {
        // Detached, its files are still compared with the same commit.
        await _git.runner.run(worktree, [
          'update-ref',
          '--no-deref',
          'HEAD',
          sha,
          sha,
        ]);
        detached = true;
      }
      final now = await _git.capture(r.path, [
        'rev-parse',
        '-q',
        '--verify',
        ref,
      ]);
      await _git.runner.run(r.path, [
        // An alias goes alone, not with the branch behind it. When that one is
        // already gone, there is no commit left to compare.
        if (now.exitCode == 0) ...[
          'update-ref',
          '--no-deref',
          '-d',
          ref,
          sha,
        ] else ...[
          'symbolic-ref',
          '-d',
          ref,
        ],
      ]);
    } on GitProcessException catch (error) {
      if (detached) {
        await _git.runner.capture(worktree!, ['symbolic-ref', 'HEAD', ref]);
      }
      return GitFailure(_git.classify(error), error.stderr, error.stderr);
    }
    await removeBranchConfig(_git.runner, r, name);
    return const GitSuccess(null);
  });

  Future<GitResult<void>> renameBranch(
    RepoLocation r,
    String oldName,
    String newName,
  ) => _git.guard(() async {
    await _git.checkBranchName(r, oldName);
    await _git.checkBranchName(r, newName);
    // Git refuses the rest by itself.
    final use = await WorktreeSnapshotReader(
      _git.runner,
    ).stackUse(r.path, oldName);
    if (use != null) return GitFailure(GitErrorKind.other, '$use.');
    return _git.runVoid(r, ['branch', '-m', '--', oldName, newName]);
  });

  Future<GitResult<void>> setUpstream(
    RepoLocation r,
    String branch,
    String upstream,
  ) => _git.guard(() async {
    await _git.checkBranchName(r, branch);
    if (invalidPaths([upstream])) return invalidPathFailure;
    return _git.runVoid(r, [
      'branch',
      '--set-upstream-to=$upstream',
      '--',
      branch,
    ]);
  });

  Future<GitResult<void>> addRemote(
    RepoLocation r,
    String name,
    String url,
  ) async => splitUrlCredential(url).auth == null
      ? _git.runVoid(r, ['remote', 'add', name, url])
      : _urlWithCredential;

  static const _urlWithCredential = GitFailure<void>(
    GitErrorKind.invalidArgument,
    urlCredentialMessage,
  );

  Future<GitResult<void>> removeRemote(RepoLocation r, String name) =>
      _git.runVoid(r, ['remote', 'remove', name]);

  Future<GitResult<void>> renameRemote(
    RepoLocation r,
    String oldName,
    String newName,
  ) => _git.runVoid(r, ['remote', 'rename', oldName, newName]);

  Future<GitResult<void>> setRemoteUrl(
    RepoLocation r,
    String name,
    String url,
  ) async => splitUrlCredential(url).auth == null
      ? _git.runVoid(r, ['remote', 'set-url', name, url])
      : _urlWithCredential;

  Future<GitResult<void>> createTag(
    RepoLocation r,
    String name, {
    CommitSha? at,
    String? message,
  }) => _git.guard(() async {
    await _checkTagName(r, name);
    final args = <String>['tag'];
    if (message != null) args.addAll(['-a', '-m', message]);
    args.addAll(['--', name]);
    if (at != null) args.add(at.value);
    return _git.runVoid(r, args);
  });

  Future<GitResult<void>> deleteTag(RepoLocation r, String name) =>
      _git.guard(() async {
        await _checkTagName(r, name);
        return _git.runVoid(r, ['tag', '-d', '--', name]);
      });

  Future<void> _checkTagName(RepoLocation repo, String name) async {
    final args = ['check-ref-format', 'refs/tags/$name'];
    if (invalidPaths([name]) || name.startsWith('-')) {
      throw GitProcessException(args, -1, 'Invalid Git tag name: $name');
    }
    await _git.runner.run(repo.path, args);
  }

  Future<GitResult<void>> stashSave(
    RepoLocation r,
    String message, {
    bool includeUntracked = false,
    bool stagedOnly = false,
    List<String> paths = const [],
  }) async {
    final args = <String>['stash', 'push', '-m', message];
    if (includeUntracked) args.add('-u');
    if (stagedOnly) args.add('--staged');
    if (paths.isEmpty) return _git.runVoid(r, args);
    if (invalidPaths(paths)) return invalidPathFailure;
    final selected = ['--literal-pathspecs', ...args, '--'];
    var saved = 0;
    for (final batch in pathBatches(selected, paths)) {
      try {
        final args = [...selected, ...batch];
        final result = await _git.capture(r.path, args);
        final out = result.stdout as String;
        if (const LineSplitter()
            .convert(out)
            .any(
              (line) =>
                  line.startsWith('Saved working directory and index state'),
            )) {
          saved++;
        }
        if (result.exitCode != 0) {
          throw GitProcessException(
            args,
            result.exitCode,
            result.stderr as String,
          );
        }
      } on GitProcessException catch (error) {
        final message = saved == 0
            ? error.stderr
            : '$saved stash entries already saved before Git stopped. '
                  '${error.stderr}';
        return GitFailure(_git.classify(error), message, error.stderr);
      }
    }
    return const GitSuccess(null);
  }

  Future<GitResult<void>> stashPop(RepoLocation r, Stash stash) async {
    var applied = false;
    try {
      final stashes = StashList(_git.runner);
      await stashes.locate(r.path, stash.sha.value, shown: stash.index);
      await _git.runner.run(r.path, ['stash', 'apply', stash.sha.value]);
      applied = true;
      await stashes.drop(r.path, stash.sha.value, shown: stash.index);
      return const GitSuccess(null);
    } on GitProcessException catch (error) {
      return GitFailure(
        _git.classify(error),
        applied
            ? 'The stash was applied, but not removed from the list. '
                  '${error.stderr}'
            : error.stderr,
        error.stderr,
      );
    }
  }

  Future<GitResult<void>> stashApply(RepoLocation r, Stash stash) =>
      _git.runVoid(r, ['stash', 'apply', stash.sha.value]);

  Future<GitResult<void>> stashDrop(RepoLocation r, Stash stash) async {
    try {
      await StashList(
        _git.runner,
      ).drop(r.path, stash.sha.value, shown: stash.index);
      return const GitSuccess(null);
    } on GitProcessException catch (error) {
      return GitFailure(_git.classify(error), error.stderr, error.stderr);
    }
  }

  Future<GitResult<void>> checkHistory(RepoLocation r, HistoryState expected) =>
      _git.guard(
        () async => await readHistory(_git.runner, r) == expected
            ? const GitSuccess(null)
            : historyChanged,
      );

  Future<GitResult<void>> reset(
    RepoLocation r,
    CommitSha to,
    ResetMode mode,
    HistoryState expected,
  ) async {
    final flag = switch (mode) {
      ResetMode.soft => '--soft',
      ResetMode.mixed => '--mixed',
      ResetMode.hard => '--hard',
    };
    final checked = await checkHistory(r, expected);
    if (checked is GitFailure<void>) return checked;
    return _git.runVoid(r, ['reset', flag, to.value]);
  }

  Future<GitResult<void>> updateSubmodule(
    RepoLocation r,
    String path, {
    bool init = true,
  }) => _git.runVoid(r, _submoduleUpdateArgs(init: init, path: path));

  Future<GitResult<void>> updateAllSubmodules(
    RepoLocation r, {
    bool init = true,
  }) => _git.runVoid(r, _submoduleUpdateArgs(init: init));

  /// Builds the argv for `git submodule update`, optionally `--init` and
  /// optionally scoped to a single [path] (after `--`).
  ///
  /// We deliberately do NOT force `protocol.file.allow=always`: that would
  /// re-enable the local/`file://` submodule transport git disables by default
  /// (CVE-2022-39253 mitigation). Submodules over https/ssh initialize fine;
  /// users who genuinely vendor local-path submodules can opt in via their own
  /// `git config protocol.file.allow` rather than have the client weaken it
  /// for everyone.
  List<String> _submoduleUpdateArgs({required bool init, String? path}) {
    return <String>[
      if (path != null) '--literal-pathspecs',
      'submodule',
      'update',
      if (init) '--init',
      if (path != null) ...['--', path],
    ];
  }
}
