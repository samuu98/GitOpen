import 'dart:convert';
import 'dart:io';

import 'package:gitopen/application/diff/build_patch_for_selection.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/diff_parser.dart';
import 'package:gitopen/infrastructure/git/git_cli_worktree_writer.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';
import 'package:gitopen/infrastructure/git/git_result_runner.dart';
import 'package:path/path.dart' as p;

/// Builds a normal two-parent stash while leaving the real index untouched.
final class GitCliPartialStashWriter {
  GitCliPartialStashWriter(this._git);

  final GitResultRunner _git;

  Future<GitResult<void>> stashPatch(
    RepoLocation repo,
    List<String> patches,
    String message, {
    List<String>? worktreePatches,
  }) async {
    final toRemove = worktreePatches ?? patches;
    if (patches.length != 1 || toRemove.length != 1) {
      return const GitFailure(
        GitErrorKind.invalidArgument,
        'No patch selected',
      );
    }
    final recordPatch = patches.single;
    final removePatch = toRemove.single;
    final recording = DiffParser(recordPatch).parse().files;
    final removal = DiffParser(removePatch).parse().files;
    if (recording.length != 1 ||
        removal.length != 1 ||
        recording.single.path != removal.single.path) {
      return const GitFailure(
        GitErrorKind.invalidArgument,
        'Invalid stash patch',
      );
    }
    final path = recording.single.path;
    final oldContent = wholeFilePatchPreimage(recording.single, reverse: false);
    final workingContent = wholeFilePatchPreimage(
      removal.single,
      reverse: true,
    );
    final remainingContent = wholeFilePatchPreimage(
      removal.single,
      reverse: false,
    );
    if (oldContent == null ||
        workingContent == null ||
        remainingContent == null) {
      return const GitFailure(GitErrorKind.invalidArgument, patchReviewMessage);
    }
    const stagedChanges = GitFailure<void>(
      GitErrorKind.invalidArgument,
      'This file has staged changes: unstage them or stash the whole file',
    );
    Directory? temp;
    String? removedCommit;
    try {
      final head = (await _run(repo, ['rev-parse', 'HEAD'])).trim();
      if (await _hasStagedChanges(repo, head, path)) return stagedChanges;
      if (!await matchesBlobPreimage(
        _git.runner,
        repo,
        '$head:$path',
        oldContent,
      )) {
        return const GitFailure(
          GitErrorKind.invalidArgument,
          patchReviewMessage,
        );
      }
      temp = await Directory.systemTemp.createTemp('gitopen-stash-');
      final env = {'GIT_INDEX_FILE': p.join(temp.path, 'index')};
      await _run(repo, ['read-tree', head], extraEnv: env);
      await _run(
        repo,
        ['apply', '--cached', ...patchApplyOptions, '-'],
        input: recordPatch,
        extraEnv: env,
      );
      final worktreeTree = (await _run(repo, [
        'write-tree',
      ], extraEnv: env)).trim();
      final headTree = (await _run(repo, ['rev-parse', '$head^{tree}'])).trim();
      if (worktreeTree == headTree) {
        return const GitFailure(
          GitErrorKind.invalidArgument,
          'No change selected',
        );
      }
      final indexCommit = (await _run(
        repo,
        ['commit-tree', headTree, '-p', head],
        input: 'index on $head\n',
      )).trim();
      final stashCommit = (await _run(
        repo,
        ['commit-tree', worktreeTree, '-p', head, '-p', indexCommit],
        input: 'On HEAD: $message\n',
      )).trim();

      if ((await _run(repo, ['rev-parse', 'HEAD'])).trim() != head) {
        return const GitFailure(
          GitErrorKind.invalidArgument,
          patchReviewMessage,
        );
      }
      if (await _hasStagedChanges(repo, head, path)) return stagedChanges;
      if (!await matchesWorktreePreimage(
        _git.runner,
        repo,
        path,
        workingContent,
      )) {
        return const GitFailure(
          GitErrorKind.invalidArgument,
          patchReviewMessage,
        );
      }
      await _run(
        repo,
        ['apply', '--reverse', ...patchApplyOptions, '-'],
        input: removePatch,
      );
      removedCommit = stashCommit;
      await _run(repo, ['stash', 'store', '-m', message, stashCommit]);
      return const GitSuccess(null);
    } on GitProcessException catch (e) {
      if (removedCommit != null) {
        try {
          if (!await matchesWorktreePreimage(
            _git.runner,
            repo,
            path,
            remainingContent,
          )) {
            throw const FormatException(patchReviewMessage);
          }
          await _run(
            repo,
            ['apply', ...patchApplyOptions, '-'],
            input: removePatch,
          );
        } on Object {
          return GitFailure(
            GitErrorKind.other,
            'Stash and worktree restoration failed. The selection is in '
            'commit $removedCommit. ${e.stderr}',
          );
        }
      }
      return patchApplyFailure(_git.classify(e), e.stderr);
    } on FormatException {
      return const GitFailure(GitErrorKind.invalidArgument, patchReviewMessage);
    } on FileSystemException catch (e) {
      return GitFailure(GitErrorKind.other, e.message, '$e');
    } finally {
      if (temp != null) {
        try {
          await temp.delete(recursive: true);
        } on FileSystemException {
          // A temporary index can be cleaned up later by the OS.
        }
      }
    }
  }

  Future<bool> _hasStagedChanges(
    RepoLocation repo,
    String head,
    String path,
  ) async {
    final staged = await _run(repo, [
      'diff',
      '--cached',
      '--name-only',
      '--no-renames',
      head,
      '--',
      path,
    ]);
    return staged.isNotEmpty;
  }

  Future<String> _run(
    RepoLocation repo,
    List<String> args, {
    String? input,
    Map<String, String> extraEnv = const {},
  }) async {
    late final Process proc;
    try {
      proc = await Process.start(
        _git.runner.executable,
        args,
        workingDirectory: repo.path,
        environment: buildGitEnvironment(extraEnv),
      );
    } on ProcessException catch (e) {
      throw GitProcessException(args, -1, e.message);
    }
    if (input != null) proc.stdin.add(utf8.encode(input));
    await proc.stdin.close();
    final stdout = proc.stdout.transform(utf8.decoder).join();
    final stderr = proc.stderr.transform(utf8.decoder).join();
    final exit = await proc.exitCode;
    final out = await stdout;
    final err = await stderr;
    if (exit != 0) throw GitProcessException(args, exit, err);
    return out;
  }
}
