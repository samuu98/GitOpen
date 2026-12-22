import 'dart:io';

import 'package:gitopen/application/diff/build_patch_for_selection.dart';
import 'package:gitopen/application/git/commit_request.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/diff_parser.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';
import 'package:gitopen/infrastructure/git/git_result_runner.dart';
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

  Future<GitResult<void>> writeWorkingFile(
    RepoLocation r,
    String relativePath,
    String content,
  ) async {
    if (invalidPaths([relativePath])) return invalidPathFailure;
    try {
      final file = File(p.join(r.path, relativePath));
      // Write the bytes verbatim (UTF-8) so the caller's chosen line endings
      // survive — the merge editor assembles CRLF/LF exactly as the original
      // file had them. `flush: true` so a subsequent `git add` sees the data.
      await file.writeAsString(content, flush: true);
      return const GitSuccess(null);
    } on FileSystemException catch (e) {
      return GitFailure(GitErrorKind.other, e.message, '$e');
    }
  }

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
  }) async {
    final side = ours ? '--ours' : '--theirs';
    final checkout = await _git.runPaths(r, ['checkout', side], [path]);
    if (checkout is GitFailure<void>) return checkout;
    return stageFiles(r, [path]);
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
