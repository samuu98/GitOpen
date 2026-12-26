import 'dart:convert';
import 'dart:io';

import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/git_cli_ref_writer.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';
import 'package:gitopen/infrastructure/git/scripted_rebase.dart';
import 'package:gitopen/infrastructure/git/worktree_snapshot.dart';
import 'package:path/path.dart' as p;

/// What is staged in the worktree at [dir], as git writes it: the same text as
/// long as nothing is staged or unstaged, and empty without anything.
Future<String> readStaged(GitProcessRunner git, String dir) => git.run(dir, [
  '--no-optional-locks',
  'diff-index',
  '--cached',
  '--raw',
  '--no-renames',
  '--no-abbrev',
  '-z',
  'HEAD',
  '--',
]);

/// The paths [commits], one on each line, change.
Future<List<String>> readChangedPaths(
  GitProcessRunner git,
  String dir,
  String commits,
) async {
  final out = await git.runWithStdin(dir, [
    'diff-tree',
    '--stdin',
    '-r',
    '-z',
    '--name-only',
    '--no-renames',
    '--no-commit-id',
    '--root',
  ], commits);
  return out.split('\x00').where((path) => path.isNotEmpty).toSet().toList();
}

/// What adding the staged changes to [target] starts from, or why it cannot be
/// done. Changes nothing.
Future<GitResult<Addition>> readAddition(
  GitProcessRunner git,
  RepoLocation r,
  CommitSha target,
) async {
  GitFailure<Addition> refuse(String why) =>
      GitFailure(GitErrorKind.invalidArgument, why);

  final own = (await WorktreeSnapshotReader(git).gitDirs(r.path)).own;
  if (_operation(own) case final operation?) {
    return refuse('$operation is in progress: finish it or abort it first.');
  }
  final history = await readHistory(git, r);
  final staged = await readStaged(git, r.path);
  if (staged.isEmpty) {
    return refuse('Nothing is taken: take the lines or files to add first.');
  }
  if (staged.contains(' U\x00')) {
    return refuse('Some files are still in conflict: solve them first.');
  }
  final known = await git.capture(r.path, [
    'merge-base',
    '--is-ancestor',
    target.value,
    history.head.value,
  ]);
  if (known.exitCode != 0) {
    return refuse(
      '${target.short()} is not in the history of '
      '${history.branch == null ? 'HEAD' : 'the current branch'}.',
    );
  }
  final servers = await git.run(r.path, [
    'for-each-ref',
    '--count=1',
    '--format=%(refname:short)',
    '--contains=${target.value}',
    'refs/remotes',
  ]);
  if (servers.isNotEmpty) {
    return refuse(
      '${target.short()} is already on ${servers.trim()}: only commits that '
      'are not pushed can be changed here.',
    );
  }
  final [_, ...parents] = (await git.run(r.path, [
    'rev-list',
    '--parents',
    '--max-count=1',
    target.value,
  ])).trim().split(' ');
  if (parents.length > 1) {
    return refuse(
      '${target.short()} is a merge: making it again would undo the merge.',
    );
  }
  final range = await git.run(r.path, [
    'rev-list',
    '--reverse',
    '--topo-order',
    '--parents',
    if (parents.isNotEmpty) '^${parents.single}',
    history.head.value,
    '--',
  ]);
  final commits = <CommitSha>[];
  for (final line in const LineSplitter().convert(range)) {
    final [commit, ...parents] = line.split(' ');
    if (parents.length > 1) {
      return refuse(
        'The merge ${CommitSha(commit).short()} comes after it: making the '
        'commits again would undo the merge.',
      );
    }
    commits.add(CommitSha(commit));
  }
  if (commits.length == 1) {
    final parent = parents.firstOrNull;
    final emptied = parent == null
        ? (await git.run(r.path, ['ls-files', '--cached'])).isEmpty
        : (await git.capture(r.path, [
                'diff-index',
                '--cached',
                '--quiet',
                parent,
                '--',
              ])).exitCode ==
              0;
    if (emptied) return refuse(additionEmpties(target));
  }
  return GitSuccess(
    Addition(
      target: target,
      history: history,
      onto: parents.isEmpty ? null : CommitSha(parents.single),
      commits: commits,
      paths: await readChangedPaths(
        git,
        r.path,
        commits.map((commit) => '${commit.value}\n').join(),
      ),
      staged: staged,
    ),
  );
}

String additionEmpties(CommitSha target) =>
    'Nothing would be left of ${target.short()}: what is taken undoes it.';

String additionLost(CommitSha target) =>
    'What is taken would get lost: a commit after ${target.short()} changes '
    'the same lines back.';

String? _operation(String gitDir) {
  if (rebaseFolder(gitDir) != null) return 'A rebase';
  for (final (name, operation) in const [
    ('MERGE_HEAD', 'A merge'),
    ('CHERRY_PICK_HEAD', 'A cherry-pick'),
    ('REVERT_HEAD', 'A revert'),
    ('sequencer', 'A cherry-pick or revert'),
    ('BISECT_LOG', 'A bisect'),
  ]) {
    if (FileSystemEntity.typeSync(p.join(gitDir, name)) !=
        FileSystemEntityType.notFound) {
      return operation;
    }
  }
  return null;
}
