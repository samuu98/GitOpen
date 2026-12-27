import 'dart:convert';
import 'dart:io';

import 'package:gitopen/application/git/stopped_operation.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/domain/status/repo_status.dart';
import 'package:gitopen/domain/status/working_file_entry.dart';
import 'package:gitopen/infrastructure/git/git_cli_branch_stacks.dart';
import 'package:gitopen/infrastructure/git/git_cli_file_reader.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';
import 'package:gitopen/infrastructure/git/scripted_rebase.dart';
import 'package:gitopen/infrastructure/git/worktree_snapshot.dart';
import 'package:path/path.dart' as p;

/// The mode of a submodule in the index.
const submoduleMode = '160000';

/// The stages of [path] in the index: 1 common ancestor, 2 ours, 3 theirs.
/// Empty when it is not in conflict.
Future<Map<int, ({String mode, String sha})>> unmergedStages(
  GitProcessRunner runner,
  RepoLocation repo,
  String path,
) async {
  final out = await runner.run(repo.path, [
    '--literal-pathspecs',
    'ls-files',
    '--unmerged',
    '-z',
    '--',
    path,
  ]);
  return {
    for (final record in out.split('\x00'))
      if (record.split('\t') case [
        final entry,
        ...final name,
      ] when name.join('\t') == path)
        if (entry.split(' ') case [final mode, final sha, final stage])
          int.parse(stage): (mode: mode, sha: sha),
  };
}

/// Whether git still has to make a commit out of the one a rebase,
/// cherry-pick or revert stopped at.
bool commitWaits(String gitDir) {
  bool has(String name) => File(p.join(gitDir, name)).existsSync();
  final rebase = rebaseFolder(gitDir);
  if (rebase == null) return has('CHERRY_PICK_HEAD') || has('REVERT_HEAD');
  final folder = p.basename(rebase.path);
  if (!has('REBASE_HEAD')) return false;
  // Git keeps the message until the commit is made, by whoever does. The older
  // rebase, over patches, has no such file.
  return folder != 'rebase-merge' || has('MERGE_MSG') && !has('$folder/amend');
}

/// Reads and parses `git status --porcelain=v2` for the read-operations
/// facade.  Moved verbatim from `GitCliReadOperations`.
final class GitCliStatusReader {
  GitCliStatusReader(this._runner);
  final GitProcessRunner _runner;

  Future<RepoStatus> getStatus(RepoLocation repo) async {
    final stdout = await _runner.run(repo.path, [
      // `--no-optional-locks` keeps this read-only status from refreshing and
      // rewriting `.git/index`, which would otherwise wake the repo watcher
      // and feed an auto-refresh loop.
      '--no-optional-locks', 'status', '--porcelain=v2', '--branch', '-z',
    ]);

    String? branch;
    CommitSha? headSha;
    var detached = false;
    var ahead = 0;
    var behind = 0;
    String? upstream;
    var compared = false;
    final entries = <WorkingFileEntry>[];

    // With -z, records are NUL-terminated. Split on NUL to get tokens.
    // Type-2 (rename/copy) entries consume two consecutive tokens: the entry
    // itself and then the original path.
    final tokens = stdout.split('\x00');
    // Drop a trailing empty token from the final NUL terminator.
    if (tokens.isNotEmpty && tokens.last.isEmpty) tokens.removeLast();

    var i = 0;
    while (i < tokens.length) {
      final tok = tokens[i];

      if (tok.startsWith('# branch.oid ')) {
        final value = tok.substring('# branch.oid '.length);
        if (value != '(initial)') headSha = CommitSha(value);
        i++;
        continue;
      }
      if (tok.startsWith('# branch.head ')) {
        final value = tok.substring('# branch.head '.length);
        if (value == '(detached)') {
          detached = true;
        } else {
          branch = value;
        }
        i++;
        continue;
      }
      if (tok.startsWith('# branch.upstream ')) {
        upstream = tok.substring('# branch.upstream '.length);
        i++;
        continue;
      }
      if (tok.startsWith('# branch.ab ')) {
        compared = true;
        // Format: "# branch.ab +<ahead> -<behind>"
        final value = tok.substring('# branch.ab '.length);
        final m = RegExp(r'\+(\d+)\s+-(\d+)').firstMatch(value);
        if (m != null) {
          ahead = int.tryParse(m.group(1)!) ?? 0;
          behind = int.tryParse(m.group(2)!) ?? 0;
        }
        i++;
        continue;
      }
      if (tok.startsWith('# ')) {
        i++;
        continue;
      }

      // Each record kind has a fixed minimum field count (path is the last
      // field). A short or malformed record — corrupt output, future format
      // drift — is skipped rather than crashing status for the whole repo.
      if (tok.startsWith('1 ')) {
        // 1 XY sub mH mI mW hH hI path  (space-separated; path is field 8)
        final parts = tok.split(' ');
        if (parts.length < 9 || parts[1].length < 2) {
          i++;
          continue;
        }
        final xy = parts[1];
        final path = parts.sublist(8).join(' ');
        entries.add(
          WorkingFileEntry(
            path: path,
            indexState: _mapIndex(xy[0]),
            workingTreeState: _mapWorktree(xy[1]),
            isSubmodule: parts[4] == submoduleMode || parts[5] == submoduleMode,
            submoduleCommitOnly: parts[2] == 'SC..',
          ),
        );
        i++;
        continue;
      }
      if (tok.startsWith('2 ')) {
        // 2 XY sub mH mI mW hH hI Xscore newPath
        // followed by origPath as the next NUL-separated token
        final parts = tok.split(' ');
        if (parts.length < 10 || parts[1].length < 2) {
          // Don't consume the next token: a malformed rename record can't be
          // trusted to carry its origPath companion.
          i++;
          continue;
        }
        final xy = parts[1];
        final newPath = parts.sublist(9).join(' ');
        final origPath = i + 1 < tokens.length ? tokens[i + 1] : null;
        entries.add(
          WorkingFileEntry(
            path: newPath,
            indexState: _mapIndex(xy[0]),
            workingTreeState: _mapWorktree(xy[1]),
            isSubmodule: parts[4] == submoduleMode || parts[5] == submoduleMode,
            submoduleCommitOnly: parts[2] == 'SC..',
            oldPath: origPath,
          ),
        );
        i += 2;
        continue;
      }
      if (tok.startsWith('u ')) {
        // unmerged: u XY sub m1 m2 m3 mW h1 h2 h3 path
        final parts = tok.split(' ');
        if (parts.length < 11 || parts[1].isEmpty) {
          i++;
          continue;
        }
        final xy = parts[1];
        final path = parts.sublist(10).join(' ');
        entries.add(
          WorkingFileEntry(
            path: path,
            indexState: _mapIndex(xy[0]),
            workingTreeState: WorkingFileState.conflicted,
            unmerged: UnmergedKind.of(xy),
            isSubmodule: parts.sublist(3, 6).contains(submoduleMode),
            stages: (
              ours: (mode: parts[4], id: parts[8]),
              theirs: (mode: parts[5], id: parts[9]),
            ),
          ),
        );
        i++;
        continue;
      }
      if (tok.startsWith('? ')) {
        entries.add(
          WorkingFileEntry(
            path: tok.substring(2),
            indexState: WorkingFileState.unmodified,
            workingTreeState: WorkingFileState.untracked,
          ),
        );
        i++;
        continue;
      }
      if (tok.startsWith('! ')) {
        entries.add(
          WorkingFileEntry(
            path: tok.substring(2),
            indexState: WorkingFileState.unmodified,
            workingTreeState: WorkingFileState.ignored,
          ),
        );
        i++;
        continue;
      }
      // Unknown token: skip
      i++;
    }

    final folders = <String, List<String>>{
      for (final entry in entries)
        if (entry.path.endsWith('/')) entry.path: [],
    };
    if (folders.isNotEmpty) {
      final inside = await GitCliFileReader(_runner).untrackedFiles(
        repo,
        folders.keys.toList(),
      );
      for (final path in inside) {
        for (
          var end = path.indexOf('/');
          end >= 0;
          end = path.indexOf('/', end + 1)
        ) {
          if (folders[path.substring(0, end + 1)] case final files?) {
            files.add(path);
            break;
          }
        }
      }
    }
    return RepoStatus(
      untrackedFolders: folders,
      currentBranch: branch,
      headSha: headSha,
      isDetached: detached,
      isBare: false,
      entries: entries,
      ahead: ahead,
      behind: behind,
      upstream: upstream,
      // Without its upstream git has nothing to compare the branch with.
      isUpstreamGone: upstream != null && headSha != null && !compared,
    );
  }

  Future<StoppedOperation> getStoppedOperation(
    RepoLocation repo,
    InProgressOp op,
  ) async {
    final dirs = await WorktreeSnapshotReader(_runner).gitDirs(repo.path);
    String? read(String name) {
      final file = File(p.join(dirs.own, name));
      if (!file.existsSync()) return null;
      return utf8.decode(file.readAsBytesSync(), allowMalformed: true).trim();
    }

    CommitSha? commitIn(String name) =>
        switch (const LineSplitter().convert(read(name) ?? '')) {
          [final sha, ...] => CommitSha(sha),
          _ => null,
        };

    final rebasing = op == InProgressOp.rebase;
    final stack = rebasing
        ? await GitCliBranchStacks(runner: _runner).place(repo)
        : null;
    if (rebasing && rebaseFolder(dirs.own) == null) {
      return StoppedOperation(
        op: op,
        stack: stack,
        start: stack == null ? null : CommitSha(stack.head),
      );
    }
    final folder = p.basename(rebaseFolder(dirs.own)?.path ?? '');
    final commit = commitIn(switch (op) {
      InProgressOp.rebase => 'REBASE_HEAD',
      InProgressOp.cherryPick => 'CHERRY_PICK_HEAD',
      InProgressOp.revert => 'REVERT_HEAD',
      _ => 'MERGE_HEAD',
    });
    final onto = rebasing ? commitIn('$folder/onto') : null;
    final named = switch (op) {
      InProgressOp.rebase => onto,
      InProgressOp.merge => commit,
      _ => null,
    };
    final todo = rebasing || op == InProgressOp.merge
        ? const <String>[]
        : const LineSplitter().convert(read('sequencer/todo') ?? '');
    final lastDone = const LineSplitter()
        .convert(read('$folder/done') ?? '')
        .lastOrNull;
    return StoppedOperation(
      op: op,
      commit: commit,
      subject: commit == null
          ? ''
          : (await _runner.run(repo.path, [
              'log',
              '-1',
              '--encoding=UTF-8',
              '--format=%s',
              commit.value,
              '--',
            ])).trim(),
      onto: onto,
      name: named == null
          ? null
          : await _nameAt(repo, named, not: read('$folder/head-name')),
      waiting: op != InProgressOp.merge && commitWaits(dirs.own),
      folds:
          rebasing &&
          const {
            'f',
            'fixup',
            's',
            'squash',
          }.contains(lastDone?.split(' ').first),
      empty: await _nothingStaged(repo),
      sequence: todo.length > 1,
      resolved: await _resolvedPaths(repo),
      start: rebasing
          ? commitIn('$folder/orig-head')
          : commitIn('sequencer/head'),
      paths: await _changedBy(repo, todo),
      stack: stack,
    );
  }

  /// A branch, remote branch or tag at [commit].
  Future<String?> _nameAt(
    RepoLocation repo,
    CommitSha commit, {
    String? not,
  }) async {
    final out = await _runner.run(repo.path, [
      'for-each-ref',
      '--points-at=${commit.value}',
      '--format=%(refname)%00%(refname:short)%00%(symref)',
      'refs/heads',
      'refs/remotes',
      'refs/tags',
    ]);
    for (final line in const LineSplitter().convert(out)) {
      if (line.split('\x00') case [
        final ref,
        final short,
        '',
      ] when ref != not) {
        return short;
      }
    }
    return null;
  }

  Future<bool> _nothingStaged(RepoLocation repo) async {
    const args = ['diff-index', '--cached', '--quiet', 'HEAD', '--'];
    return (await _runner.capture(repo.path, args)).exitCode == 0;
  }

  Future<List<String>> _resolvedPaths(RepoLocation repo) async {
    final out = await _runner.run(repo.path, [
      'ls-files',
      '--resolve-undo',
      '-z',
    ]);
    return {
      for (final record in out.split('\x00'))
        if (record.indexOf('\t') case final tab when tab > 0)
          record.substring(tab + 1),
    }.toList();
  }

  /// Files the commits of a sequencer [todo] list change.
  Future<List<String>> _changedBy(RepoLocation repo, List<String> todo) async {
    final commits = [
      for (final line in todo)
        if (line.split(' ') case ['pick' || 'revert', final commit, ...])
          commit,
    ];
    if (commits.isEmpty) return const [];
    final full = await _runner.run(repo.path, ['rev-parse', ...commits]);
    final out = await _runner.runWithStdin(repo.path, [
      'diff-tree',
      '--stdin',
      '-r',
      '-m',
      '-z',
      '--name-only',
      '--no-renames',
      '--no-commit-id',
      '--root',
    ], full);
    return out.split('\x00').where((path) => path.isNotEmpty).toSet().toList();
  }

  WorkingFileState _mapIndex(String c) {
    switch (c) {
      case 'M':
      case 'T':
        return WorkingFileState.modified;
      case 'A':
        return WorkingFileState.added;
      case 'D':
        return WorkingFileState.deleted;
      case 'R':
      case 'C':
        return WorkingFileState.renamed;
      default:
        return WorkingFileState.unmodified;
    }
  }

  WorkingFileState _mapWorktree(String c) {
    switch (c) {
      case 'M':
      case 'T':
        return WorkingFileState.modified;
      case 'A':
        return WorkingFileState.added;
      case 'D':
        return WorkingFileState.deleted;
      case 'R':
      case 'C':
        return WorkingFileState.renamed;
      case 'U':
        return WorkingFileState.conflicted;
      case '?':
        return WorkingFileState.untracked;
      case '!':
        return WorkingFileState.ignored;
      default:
        return WorkingFileState.unmodified;
    }
  }
}
