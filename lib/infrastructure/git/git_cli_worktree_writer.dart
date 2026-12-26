import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:collection/collection.dart';

import 'package:gitopen/application/diff/build_patch_for_selection.dart';
import 'package:gitopen/application/git/commit_request.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/diff_parser.dart';
import 'package:gitopen/infrastructure/git/git_cli_file_reader.dart';
import 'package:gitopen/infrastructure/git/git_cli_status_reader.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';
import 'package:gitopen/infrastructure/git/git_result_runner.dart';
import 'package:gitopen/infrastructure/git/worktree_snapshot.dart';
import 'package:path/path.dart' as p;

const patchApplyOptions = ['--whitespace=nowarn', '--no-ignore-whitespace'];

GitFailure<void> patchApplyFailure(GitErrorKind kind, String stderr) {
  final mismatch =
      stderr.contains('patch failed:') ||
      stderr.contains('patch does not apply') ||
      stderr.contains('does not match index') ||
      stderr.contains('does not exist in index') ||
      stderr.contains('No such file or directory') ||
      stderr.contains('already exists in');
  return GitFailure(kind, mismatch ? patchReviewMessage : stderr, stderr);
}

// Compare the worktree after Git's normal clean filters and EOL conversion,
// using the repository's own blob format for both sides.
Future<bool> matchesWorktreePreimage(
  GitProcessRunner runner,
  RepoLocation repo,
  String path,
  String preimage,
) async {
  final type = FileSystemEntity.typeSync(
    p.join(repo.path, path),
    followLinks: false,
  );
  if (type != FileSystemEntityType.file) return false;
  final actual = await runner.run(repo.path, [
    'hash-object',
    '--path=$path',
    '--',
    path,
  ]);
  return actual == await _blobId(runner, repo, preimage);
}

/// Whether [object] (`:0:path`, `HEAD:path`) holds exactly [preimage].
/// Compared by id: decoding the blob would drop a leading byte-order mark.
Future<bool> matchesBlobPreimage(
  GitProcessRunner runner,
  RepoLocation repo,
  String object,
  String preimage,
) async {
  final actual = await runner.run(repo.path, ['rev-parse', '--verify', object]);
  return actual == await _blobId(runner, repo, preimage);
}

Future<String> _blobId(
  GitProcessRunner runner,
  RepoLocation repo,
  String content,
) => runner.runWithStdin(repo.path, ['hash-object', '--stdin'], content);

/// Ignored files git would delete or replace while writing [paths] at [root]:
/// at the path itself, inside a folder there, or in place of a parent folder.
Future<List<String>> ignoredInTheWay(
  GitProcessRunner runner,
  String root,
  Iterable<String> paths,
) async {
  final occupied = <String>{};
  for (final path in paths) {
    final parts = path.split('/');
    for (var i = 1; i <= parts.length; i++) {
      final part = parts.take(i).join('/');
      final type = FileSystemEntity.typeSync(
        p.join(root, part),
        followLinks: false,
      );
      if (type == FileSystemEntityType.notFound) break;
      if (type != FileSystemEntityType.directory || i == parts.length) {
        occupied.add(part);
        break;
      }
    }
  }
  if (occupied.isEmpty) return const [];
  const args = [
    '--literal-pathspecs',
    'ls-files',
    '--others',
    '--ignored',
    '--exclude-standard',
    '-z',
    '--',
  ];
  return [
    for (final batch in pathBatches(args, occupied.toList()))
      ...(await runner.run(root, [
        ...args,
        ...batch,
      ])).split('\x00').where((path) => path.isNotEmpty),
  ];
}

/// The refusal for the [ignored] files found in the way, and what [helps].
GitFailure<Never> ignoredFilesFailure(List<String> ignored, String helps) =>
    GitFailure(
      GitErrorKind.dirtyWorkingTree,
      'these ignored files could be overwritten: ${ignored.join(', ')}. $helps',
    );

/// Ignored files at the paths [target] has and [from] has not: only there can
/// a move from one to the other meet a file git does not track.
Future<List<String>> ignoredWhereAdded(
  GitProcessRunner runner,
  String root,
  String from,
  String target,
) async => ignoredInTheWay(
  runner,
  root,
  (await runner.run(root, [
    'diff-tree',
    '-r',
    '-z',
    '--name-only',
    '--no-renames',
    '--diff-filter=A',
    from,
    target,
    '--',
  ])).split('\x00').where((path) => path.isNotEmpty),
);

/// Working-tree and index mutations (write/stage/unstage/discard/commit) for
/// the write-operations facade.  Moved verbatim from `GitCliWriteOperations`.
final class GitCliWorktreeWriter {
  GitCliWorktreeWriter(this._git);
  final GitResultRunner _git;

  Future<GitResult<void>> addWorktree(
    RepoLocation r,
    String path, {
    String? newBranch,
    String? ref,
  }) => _git.guard(() async {
    final args = <String>['worktree', 'add'];
    if (newBranch != null) {
      await _git.checkBranchName(r, newBranch);
      args.addAll(['-b', newBranch]);
    }
    args.addAll(['--', path]);
    if (newBranch == null && ref != null) args.add(ref);
    return _git.runVoid(r, args);
  });

  Future<GitResult<void>> removeWorktree(
    RepoLocation r,
    String path, {
    bool force = false,
  }) {
    final args = <String>['worktree', 'remove'];
    if (force) args.add('--force');
    args.addAll(['--', path]);
    return _git.runVoid(r, args);
  }

  Future<GitResult<void>> initRepo(String directory) async {
    try {
      // Run from the system temp dir: the target may not exist yet (git
      // creates it), but Process.start needs an existing working directory.
      await _git.runner.run(Directory.systemTemp.path, [
        'init',
        '--',
        directory,
      ]);
      return const GitSuccess(null);
    } on GitProcessException catch (e) {
      return GitFailure(_git.classify(e), e.stderr, e.stderr);
    }
  }

  Future<GitResult<bool>> writeWorkingFile(
    RepoLocation r,
    String relativePath,
    Uint8List content, {
    required Uint8List? expected,
  }) async {
    final full = p.join(r.path, relativePath);
    try {
      final now = await readRegularFile(full);
      if (!const ListEquality<int>().equals(now, expected)) {
        return const GitSuccess(false);
      }
      // `flush: true` so a subsequent `git add` sees the data.
      await File(full).writeAsBytes(content, flush: true);
      return const GitSuccess(true);
    } on FileSystemException catch (e) {
      return GitFailure(GitErrorKind.other, e.message, '$e');
    }
  }

  Future<GitResult<void>> writeFileVersion(
    RepoLocation r,
    String path, {
    required String blob,
    required bool executable,
  }) => _guardFiles(() async {
    if (invalidPaths([path])) return invalidPathFailure;
    final root = await _reader.root(r.path);
    // Git would remove whatever is in the way of the file.
    final parts = path.split('/');
    for (var i = 1; i <= parts.length; i++) {
      final part = parts.take(i).join('/');
      final type = FileSystemEntity.typeSync(
        p.join(root, part),
        followLinks: false,
      );
      if (type == FileSystemEntityType.notFound) break;
      final isFile = i == parts.length;
      if (type ==
          (isFile
              ? FileSystemEntityType.file
              : FileSystemEntityType.directory)) {
        continue;
      }
      return GitFailure(
        GitErrorKind.other,
        type == FileSystemEntityType.link
            ? '$part is a link now, and what it leads to is not in this '
                  'history.'
            : isFile
            ? '$part is a folder now.'
            : '$part is a file now, not a folder.',
      );
    }
    final temp = await Directory.systemTemp.createTemp('gitopen-version-');
    try {
      // An index of its own, with this file only.
      final environment = {'GIT_INDEX_FILE': p.join(temp.path, 'index')};
      await _git.runner.runWithInput(
        root,
        ['update-index', '-z', '--index-info'],
        utf8.encode('${executable ? '100755' : '100644'} $blob 0\t$path\x00'),
        environment: environment,
      );
      await _git.runner.runWithInput(
        root,
        ['checkout-index', '-q', '-a', '-f'],
        const [],
        environment: environment,
      );
      return const GitSuccess(null);
    } finally {
      await temp.delete(recursive: true);
    }
  });

  Future<GitResult<void>> stageFiles(
    RepoLocation r,
    List<String> paths,
  ) => _git.runPaths(r, ['add'], paths);

  // Path-based reset uses the empty tree on an unborn branch.
  Future<GitResult<void>> unstageFiles(
    RepoLocation r,
    List<String> paths,
  ) => _git.runPaths(r, ['reset', '-q'], paths);

  Future<GitResult<void>> stagePatch(RepoLocation r, String unifiedDiff) =>
      _applyPatch(r, unifiedDiff, index: true);

  Future<GitResult<void>> unstagePatch(RepoLocation r, String unifiedDiff) =>
      _applyPatch(r, unifiedDiff, index: true, reverse: true);

  Future<GitResult<void>> takeConflictSide(
    RepoLocation r,
    String path, {
    required bool ours,
  }) => _resolve(r, path, (stages) => _useStage(r, path, stages, ours ? 2 : 3));

  Future<GitResult<void>> keepConflictedFile(RepoLocation r, String path) =>
      _resolve(r, path, (stages) {
        final submodule = stages.values.any((e) => e.mode == submoduleMode);
        final onDisk =
            FileSystemEntity.typeSync(
              p.join(r.path, path),
              followLinks: false,
            ) !=
            FileSystemEntityType.notFound;
        if (onDisk && !submodule) return stageFiles(r, [path]);
        final left = [2, 3, 1].firstWhere(stages.containsKey);
        return _useStage(r, path, stages, left);
      });

  /// Runs [action] with the stages of [path], while it is still in conflict.
  Future<GitResult<void>> _resolve(
    RepoLocation r,
    String path,
    Future<GitResult<void>> Function(
      Map<int, ({String mode, String sha})> stages,
    )
    action,
  ) => _git.guard(() async {
    if (invalidPaths([path])) return invalidPathFailure;
    final stages = await unmergedStages(_git.runner, r, path);
    if (stages.isEmpty) {
      return GitFailure(GitErrorKind.other, '$path is no longer in conflict.');
    }
    final submodule = stages.values.any((e) => e.mode == submoduleMode);
    if (!submodule &&
        FileSystemEntity.typeSync(p.join(r.path, path), followLinks: false) ==
            FileSystemEntityType.directory) {
      // Git would delete it to make room for the file.
      return GitFailure(
        GitErrorKind.other,
        'There is a folder at $path. Move it away first.',
      );
    }
    return action(stages);
  });

  /// Resolves [path] to one of its [stages], or removes it when that side does
  /// not have it. The folder of a submodule is left alone.
  Future<GitResult<void>> _useStage(
    RepoLocation r,
    String path,
    Map<int, ({String mode, String sha})> stages,
    int stage,
  ) async {
    final entry = stages[stage];
    if (entry == null) {
      final submodule = stages.values.any((e) => e.mode == submoduleMode);
      final args = ['rm', '-q', if (submodule) '--cached' else '-f'];
      return _git.runPaths(r, args, [path]);
    }
    if (entry.mode == submoduleMode) {
      return _git.runVoid(r, [
        'update-index',
        '--cacheinfo',
        '$submoduleMode,${entry.sha},$path',
      ]);
    }
    final written = stage == 1
        ? await _git.runVoid(r, [
            'checkout-index',
            '--force',
            '--stage=1',
            '--',
            path,
          ])
        : await _git.runPaths(
            r,
            ['checkout', if (stage == 2) '--ours' else '--theirs'],
            [path],
          );
    return written is GitFailure<void> ? written : stageFiles(r, [path]);
  }

  Future<GitResult<void>> discardPatch(
    RepoLocation r,
    String unifiedDiff,
  ) => _applyPatch(r, unifiedDiff, reverse: true);

  /// Pipes [unifiedDiff] into `git apply` via stdin, mapping a failure to a
  /// classified [GitFailure] like [GitResultRunner.runVoid] does.
  Future<GitResult<void>> _applyPatch(
    RepoLocation r,
    String unifiedDiff, {
    bool index = false,
    bool reverse = false,
  }) async {
    final files = DiffParser(unifiedDiff).parse().files;
    if (files.length != 1) {
      return const GitFailure(GitErrorKind.invalidArgument, patchReviewMessage);
    }
    final file = files.single;
    final preimage = wholeFilePatchPreimage(
      file,
      reverse: reverse,
    );
    if (preimage == null) {
      return const GitFailure(GitErrorKind.invalidArgument, patchReviewMessage);
    }

    // Git can apply a hunk at the start of a file with extra lines at the
    // end. Check the entire target before asking Git to apply the patch.
    try {
      final matches = index
          ? await matchesBlobPreimage(
              _git.runner,
              r,
              ':0:${file.path}',
              preimage,
            )
          : await matchesWorktreePreimage(_git.runner, r, file.path, preimage);
      if (!matches) {
        return const GitFailure(
          GitErrorKind.invalidArgument,
          patchReviewMessage,
        );
      }
    } on GitProcessException catch (error) {
      return GitFailure(GitErrorKind.other, patchReviewMessage, error.stderr);
    } on FormatException {
      return const GitFailure(GitErrorKind.invalidArgument, patchReviewMessage);
    } on FileSystemException catch (error) {
      return GitFailure(GitErrorKind.other, patchReviewMessage, error.message);
    }
    try {
      await _git.runner.runWithStdin(r.path, [
        'apply',
        if (index) '--cached',
        if (reverse) '--reverse',
        ...patchApplyOptions,
        '-',
      ], unifiedDiff);
      return const GitSuccess(null);
    } on GitProcessException catch (e) {
      return patchApplyFailure(_git.classify(e), e.stderr);
    }
  }

  Future<GitResult<void>> discardChanges(
    RepoLocation r,
    List<String> paths,
  ) => _git.runPaths(r, ['checkout'], paths);

  Future<GitResult<void>> cleanUntracked(
    RepoLocation r,
    List<String> paths,
  ) async {
    if (paths.isEmpty) return const GitSuccess(null);
    if (invalidPaths(paths)) return invalidPathFailure;
    const args = ['--literal-pathspecs', 'clean', '-f', '--'];
    for (final batch in pathBatches(args, paths)) {
      final result = await _git.runVoid(r, [...args, ...batch]);
      if (result is GitFailure<void>) return result;
    }
    return const GitSuccess(null);
  }

  WorktreeSnapshotReader get _reader => WorktreeSnapshotReader(_git.runner);

  Future<GitResult<List<String>>> undiscardablePaths(RepoLocation r) =>
      _guardFiles(() async {
        final root = await _reader.root(r.path);
        return GitSuccess(_undiscardable(await _reader.status(root, null)));
      });

  List<String> _undiscardable(Map<String, PathStatus> status) => [
    for (final MapEntry(key: path, value: state) in status.entries)
      if (state.submodule || path.endsWith('/') || invalidPaths([path])) path,
  ]..sort();

  Future<GitResult<DiscardSelection>> selectDiscard(RepoLocation r) =>
      _guardFiles(() async {
        final read = await _readDiscard(await _reader.root(r.path));
        return switch (read) {
          GitSuccess(:final value) => GitSuccess(value.selection),
          GitFailure(:final kind, :final message, :final rawOutput) =>
            GitFailure(kind, message, rawOutput),
        };
      });

  /// The changes at [root] now, and which of them are in the index.
  Future<GitResult<({DiscardSelection selection, Set<String> staged})>>
  _readDiscard(String root) async {
    final status = await _reader.status(root, null);
    final blocked = _undiscardable(status);
    if (blocked.isNotEmpty) {
      return GitFailure(
        GitErrorKind.other,
        'Changed submodules and nested repositories cannot be discarded: '
        '${blocked.join(', ')}.',
      );
    }
    final paths = status.keys.toSet();
    final now = await _reader.read(
      root,
      (index: paths, files: paths, status: status),
    );
    if (now.rebasing || now.operation.keys.any((f) => f.endsWith('_HEAD'))) {
      return const GitFailure(
        GitErrorKind.other,
        'A merge, rebase, cherry-pick or revert is in progress. Finish or '
        'abort it before switching.',
      );
    }
    final committed = now.sha == null
        ? const <String>{}
        : (await _git.runner.run(root, [
            'ls-tree',
            '-r',
            '-z',
            '--name-only',
            now.sha!,
          ])).split('\x00').toSet();
    final tracked = paths.where(committed.contains).toList();
    final ignored = await ignoredInTheWay(_git.runner, root, tracked);
    final lost = ignored.where((path) => !paths.contains(path)).toList();
    if (lost.isNotEmpty) {
      return GitFailure(
        GitErrorKind.other,
        'Discarding would also delete ignored files that are where the last '
        'commit has other files: ${lost.join(', ')}.',
      );
    }
    String held(String path) => '${now.index[path]}${now.files[path]}';
    return GitSuccess((
      selection: DiscardSelection(
        head: '${now.branch} ${now.sha}',
        restored: {for (final path in tracked) path: held(path)},
        deleted: {
          for (final path in paths)
            if (!committed.contains(path)) path: held(path),
        },
      ),
      staged: {
        for (final path in paths)
          if (now.index[path]!.isNotEmpty) path,
      },
    ));
  }

  Future<GitResult<void>> discardSelected(
    RepoLocation r,
    DiscardSelection selection, {
    required void Function() onStart,
  }) => _guardFiles(() async {
    final root = await _reader.root(r.path);
    final Set<String> staged;
    switch (await _readDiscard(root)) {
      case GitFailure(:final kind, :final message, :final rawOutput):
        return GitFailure(kind, message, rawOutput);
      case GitSuccess(:final value):
        if (value.selection != selection) {
          return const GitFailure(
            GitErrorKind.other,
            'The files changed after they were listed. Nothing was discarded; '
            'look at the new list first.',
          );
        }
        staged = value.staged;
    }
    onStart();
    final added = selection.deleted.keys.where(staged.contains).toList();
    if (added.isNotEmpty) {
      await _git.runner.runWithStdin(root, [
        'update-index',
        '--force-remove',
        '-z',
        '--stdin',
      ], added.map((path) => '$path\x00').join());
      for (final path in added) {
        _deleteFile(root, path);
      }
    }
    final restored = await _git.runPaths(
      RepoLocation(r.id, root, r.displayName),
      ['restore', '--source=HEAD', '--staged', '--worktree'],
      selection.restored.keys.toList(),
    );
    if (restored is GitFailure<void>) return restored;
    for (final path in selection.deleted.keys) {
      if (!staged.contains(path)) _deleteFile(root, path);
    }

    final paths = {...selection.restored.keys, ...selection.deleted.keys};
    final left = (await _reader.status(
      root,
      paths,
    )).keys.where(paths.contains).toList();
    if (left.isEmpty) return const GitSuccess(null);
    return GitFailure(
      GitErrorKind.other,
      'These changes are still there: ${left.join(', ')}.',
    );
  });

  /// Deletes a file or link. A folder there now is not what was listed: it
  /// holds files of the last commit, or files that have their own entry.
  void _deleteFile(String root, String path) {
    final full = p.join(root, path);
    final type = FileSystemEntity.typeSync(full, followLinks: false);
    if (type == FileSystemEntityType.link) {
      Link(full).deleteSync();
    } else if (type != FileSystemEntityType.notFound &&
        type != FileSystemEntityType.directory) {
      File(full).deleteSync();
    }
  }

  Future<GitResult<void>> removeLeftLock(String path) => _guardFiles(
    () async => _git.runner.removeLeftLock(path)
        ? const GitSuccess(null)
        : GitFailure(
            GitErrorKind.other,
            'The lock file $path is not the one the stopped command left, so '
            'it was not removed.',
          ),
  );

  Future<GitResult<T>> _guardFiles<T>(
    Future<GitResult<T>> Function() action,
  ) => _git.guard(() async {
    try {
      return await action();
    } on FileSystemException catch (error) {
      return GitFailure(
        GitErrorKind.other,
        '${error.message}: ${error.path ?? ''}',
        '$error',
      );
    }
  });

  Future<GitResult<CommitSha>> commit(RepoLocation r, CommitRequest req) {
    final args = <String>['commit', '-m', req.message];
    if (req.amend) args.add('--amend');
    if (req.signOff) args.add('--signoff');
    if (req.sign) args.add('-S');
    if (req.authorName != null && req.authorEmail != null) {
      args.addAll(['--author', '${req.authorName} <${req.authorEmail}>']);
    }
    // Allow empty commits only on amend (to update msg of last commit)
    if (req.amend) args.add('--allow-empty');
    return _git.runThenHead(r, args);
  }
}
