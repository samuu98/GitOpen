import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:gitopen/application/auth/auth_spec.dart';
import 'package:gitopen/application/git/branch_deletion_flow.dart';
import 'package:gitopen/application/git/restore_points.dart';
import 'package:gitopen/domain/refs/worktree.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/credential_helper.dart';
import 'package:gitopen/infrastructure/git/git_cli_read_operations.dart';
import 'package:gitopen/infrastructure/git/git_cli_ref_reader.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';
import 'package:gitopen/infrastructure/git/git_result_runner.dart';
import 'package:gitopen/infrastructure/git/worktree_snapshot.dart';
import 'package:path/path.dart' as p;

const _serverTimeout = Duration(seconds: 20);

/// Git's porcelain worktree list is authoritative for checkout ownership.
class GitCliBranchDeletionInspector implements BranchDeletionInspector {
  GitCliBranchDeletionInspector({GitProcessRunner? runner, this.auth})
    : _runner = runner ?? GitProcessRunner();

  final GitProcessRunner _runner;

  /// The saved account for a remote, when there is one.
  final Future<AuthSpec?> Function(RepoLocation repo, String remote)? auth;

  Future<List<Worktree>> _worktrees(RepoLocation repo) =>
      GitCliRefReader(_runner).getWorktrees(repo);

  @override
  Future<BranchDeleteStatus> inspect(RepoLocation repo, String branch) async {
    final sha = await _commit(repo, 'refs/heads/$branch');
    if (sha == null) return const BranchDeleteStatus(exists: false);
    final worktrees = await _worktrees(repo);
    final reader = WorktreeSnapshotReader(_runner);
    final same = await reader.sameBranch(repo.path);
    final match = worktrees
        .where((w) => same(w.branch ?? '', branch))
        .firstOrNull;
    return BranchDeleteStatus(
      exists: true,
      sha: sha,
      worktree: match == null ? null : await _status(repo, match, worktrees),
      inUse: await reader.branchUse(repo.path, branch),
    );
  }

  Future<String?> _commit(RepoLocation repo, String ref) async {
    final out = await _runner.run(repo.path, [
      'for-each-ref',
      '--format=%(refname) %(objectname)',
      ref,
    ]);
    // The pattern also matches what is under it, as a folder.
    return const LineSplitter()
        .convert(out)
        .where((line) => line.startsWith('$ref '))
        .firstOrNull
        ?.substring(ref.length + 1);
  }

  @override
  Future<WorktreeDeleteStatus?> inspectWorktree(
    RepoLocation repo,
    String path,
  ) async {
    final worktrees = await _worktrees(repo);
    final match = worktrees.where((w) => _samePath(w.path, path)).firstOrNull;
    return match == null ? null : _status(repo, match, worktrees);
  }

  Future<WorktreeDeleteStatus> _status(
    RepoLocation repo,
    Worktree worktree,
    List<Worktree> worktrees,
  ) async {
    final path = worktree.path;
    // The main worktree and the one open in the app are never removed.
    final isMain =
        _samePath(path, worktrees.first.path) || _samePath(path, repo.path);
    final missing = !Directory(path).existsSync();
    final contents = isMain || missing ? null : await _contents(path);
    return WorktreeDeleteStatus(
      path: path,
      branch: worktree.branch,
      headSha: worktree.headSha?.value,
      isMain: isMain,
      dirty: contents?.dirty ?? false,
      locked: worktree.isLocked,
      missing: missing,
      hasSubmodules: contents?.hasSubmodules ?? false,
      ignored: contents?.ignored ?? const [],
      fingerprint: contents?.fingerprint ?? (missing ? 'missing' : ''),
    );
  }

  Future<
    ({bool dirty, bool hasSubmodules, List<String> ignored, String fingerprint})
  >
  _contents(String path) async {
    final reader = WorktreeSnapshotReader(_runner);
    final written = await reader.resolve(
      path,
      const RestoreWriteSet(
        index: RestoreScope.changed,
        files: RestoreScope.everything,
      ),
    );
    final uncovered = reader.uncovered(path, written);
    final state = await reader.read(
      path,
      written,
      uncovered: uncovered.toSet(),
    );
    final ignored = (await _runner.run(path, [
      'ls-files',
      '--others',
      '--ignored',
      '--exclude-standard',
      '--directory',
      '-z',
    ])).split('\x00').where((name) => name.isNotEmpty).toList();
    final content = jsonEncode([
      state.index,
      state.files,
      state.operation,
      ignored,
      for (final file in uncovered)
        if (File(p.join(path, file)).statSync() case final stat)
          '$file ${stat.size} ${stat.modified}',
    ]);
    return (
      dirty: written.status.isNotEmpty,
      hasSubmodules: await reader.hasSubmodules(path),
      ignored: ignored,
      fingerprint: sha1.convert(utf8.encode(content)).toString(),
    );
  }

  @override
  Future<List<String>> remotes(RepoLocation repo) async =>
      const LineSplitter().convert(await _runner.run(repo.path, ['remote']));

  @override
  Future<RepositoryTips> readTips(RepoLocation repo) async {
    final refs = const LineSplitter().convert(
      await _runner.run(repo.path, [
        'for-each-ref',
        '--format=%(refname)%00%(objectname)%00%(*objectname)%00%(symref)',
        'refs/heads',
        'refs/tags',
      ]),
    );
    final branches = <String, String>{};
    final tags = <String>{};
    for (final line in refs) {
      final [name, sha, peeled, target] = line.split('\x00');
      if (!name.startsWith('refs/heads/')) {
        tags.add(peeled.isEmpty ? sha : peeled);
      } else if (target.isEmpty) {
        // An alias keeps nothing alive without the branch behind it.
        branches[name.substring('refs/heads/'.length)] = sha;
      }
    }
    final servers = await remotes(repo);
    final answers = await Future.wait(
      servers.map((remote) => _serverBranches(repo, remote)),
    );
    return RepositoryTips(
      branches: branches,
      tags: tags,
      detachedWorktrees: {
        for (final worktree in await _worktrees(repo))
          if (worktree.branch == null) worktree.path: ?worktree.headSha?.value,
      },
      servers: Map.fromIterables(servers, answers),
    );
  }

  Future<Map<String, String>?> _serverBranches(
    RepoLocation repo,
    String remote,
  ) async {
    try {
      final out = await _askServer(repo, remote, [
        'ls-remote',
        '--heads',
        '--',
        remote,
      ]);
      return {
        for (final line in const LineSplitter().convert(out))
          if (line.split('\trefs/heads/') case [final sha, final name])
            name: sha,
      };
    } on GitProcessException {
      return null;
    }
  }

  @override
  Future<ServerBranchStatus> inspectServer(
    RepoLocation repo,
    String remoteRef,
    RepositoryTips tips,
  ) async {
    final (:remote, :branch) = await GitResultRunner(
      _runner,
    ).remoteBranch(repo, remoteRef);
    final found = tips.servers[remote];
    if (found == null) {
      final sha = await _commit(repo, 'refs/remotes/$remoteRef');
      return ServerBranchStatus(
        exists: sha != null,
        sha: sha,
        verified: false,
      );
    }
    final sha = found[branch];
    if (sha == null) return const ServerBranchStatus(exists: false);
    final known = await _runner.capture(repo.path, [
      'cat-file',
      '-e',
      '$sha^{commit}',
    ]);
    if (known.exitCode != 0) {
      // Without a refmap this moves no tracking branch.
      await _askServer(repo, remote, [
        'fetch',
        '--quiet',
        '--no-tags',
        '--no-write-fetch-head',
        '--refmap=',
        '--',
        remote,
        'refs/heads/$branch',
      ]);
    }
    return ServerBranchStatus(exists: true, sha: sha);
  }

  /// Runs a network command that never asks for a password.
  Future<String> _askServer(
    RepoLocation repo,
    String remote,
    List<String> args,
  ) async {
    final helper = CredentialHelper.setup(await auth?.call(repo, remote));
    final command = [...helper.extraArgs, ...args];
    final process = await _runner.start(
      repo.path,
      command,
      environment: {
        ...helper.env,
        'GIT_TERMINAL_PROMPT': '0',
        'GCM_INTERACTIVE': 'never',
      },
    );
    final (
      out,
      error,
      exit,
    ) = await (
      process.stdout.transform(gitOutputDecoder).join(),
      process.stderr.transform(gitOutputDecoder).join(),
      process.exitCode,
    ).wait.timeout(
      _serverTimeout,
      onTimeout: () {
        unawaited(_runner.end(process));
        throw GitProcessException(command, -1, 'The server did not answer.');
      },
    );
    if (exit != 0) throw GitProcessException(command, exit, error);
    return out;
  }

  @override
  Future<int> countCommits(
    RepoLocation repo,
    Set<String> from,
    Set<String> survivors,
  ) async {
    // Servers can name commits that were never fetched: they are skipped.
    final out = await _runner.runWithStdin(
      repo.path,
      ['rev-list', '--ignore-missing', '--count', '--stdin'],
      [
        for (final sha in from) '$sha\n',
        for (final sha in survivors) '^$sha\n',
      ].join(),
    );
    return int.parse(out.trim());
  }

  @override
  Future<Set<String>> listCommits(
    RepoLocation repo,
    Set<String> from,
    Set<String> survivors,
  ) => _revList(repo, const [], from, survivors);

  @override
  Future<Set<String>> tipsHolding(
    RepoLocation repo,
    String sha,
    Set<String> tips,
  ) async {
    // What descends from it on the way to the tips, without itself.
    final after = await _revList(repo, ['--ancestry-path'], tips, {sha});
    return tips.where((tip) => tip == sha || after.contains(tip)).toSet();
  }

  Future<Set<String>> _revList(
    RepoLocation repo,
    List<String> options,
    Set<String> from,
    Set<String> without,
  ) async => const LineSplitter()
      .convert(
        await _runner.runWithStdin(
          repo.path,
          ['rev-list', '--ignore-missing', ...options, '--stdin'],
          [
            for (final sha in from) '$sha\n',
            for (final sha in without) '^$sha\n',
          ].join(),
        ),
      )
      .toSet();

  @override
  Future<MainBranch?> mainBranch(RepoLocation repo) async {
    final read = GitCliReadOperations(runner: _runner);
    final servers = await remotes(repo);
    final server = servers.contains('origin') ? 'origin' : servers.firstOrNull;
    final head = await _runner.capture(repo.path, [
      'symbolic-ref',
      '-q',
      '--short',
      'HEAD',
    ]);
    for (final name in [
      if (server != null) ?await read.getDefaultBranch(repo, server),
      'main',
      'master',
      'develop',
      (head.stdout as String).trim(),
    ]) {
      if (name.isEmpty) continue;
      final here = await _commit(repo, 'refs/heads/$name');
      final there = server == null
          ? null
          : await _commit(repo, 'refs/remotes/$server/$name');
      if (here == null && there == null) continue;
      return MainBranch(
        name,
        serverName: server == null ? null : '$server/$name',
        tips: {?here, ?there},
      );
    }
    return null;
  }

  @override
  Future<Set<String>> mergedBranches(RepoLocation repo, MainBranch main) async {
    final merged = <String>{};
    for (final tip in main.tips) {
      final out = await _runner.run(repo.path, [
        'for-each-ref',
        '--merged=$tip',
        '--format=%(refname)%00%(symref)',
        'refs/heads',
      ]);
      for (final line in const LineSplitter().convert(out)) {
        final [name, target] = line.split('\x00');
        // An alias has no commits of its own to be merged.
        if (target.isEmpty) merged.add(name.substring('refs/heads/'.length));
      }
    }
    return merged;
  }

  bool _samePath(String left, String right) {
    if (p.equals(left, right)) return true;
    try {
      return FileSystemEntity.identicalSync(left, right);
    } on FileSystemException {
      return false;
    }
  }
}
