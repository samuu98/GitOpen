import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/stash_safety_operations.dart';
import 'package:gitopen/domain/refs/stash.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/diff_parser.dart';
import 'package:gitopen/infrastructure/git/git_cli_status_reader.dart';
import 'package:gitopen/infrastructure/git/git_cli_worktree_writer.dart'
    show patchApplyOptions;
import 'package:gitopen/infrastructure/git/git_process_runner.dart';
import 'package:gitopen/infrastructure/git/git_result_runner.dart';
import 'package:gitopen/infrastructure/git/stash_list.dart';

export 'package:gitopen/application/git/stash_safety_operations.dart'
    show StashRestoreResult;

const _backupMessage = 'GitOpen local edits before applying stash';

final class GitCliStashSafetyOperations implements StashSafetyOperations {
  GitCliStashSafetyOperations({GitProcessRunner? runner})
    : _runner = runner ?? GitProcessRunner();

  final GitProcessRunner _runner;

  StashList get _stashes => StashList(_runner);

  @override
  Future<GitResult<List<String>>> overlap(
    RepoLocation repo,
    Stash stash,
  ) async {
    try {
      final paths = (await _runner.run(repo.path, [
        ...gitDiffConfig,
        'stash',
        'show',
        ...gitDiffOptions,
        '--name-only',
        '-z',
        '--include-untracked',
        stash.sha.value,
      ])).split('\x00').where((path) => path.isNotEmpty).toSet();
      final status = await GitCliStatusReader(_runner).getStatus(repo);
      final dirty = [
        for (final entry in status.entries) ...[
          entry.path,
          ?entry.oldPath,
        ],
      ];
      final overlap =
          paths
              .where(
                (path) => dirty.any(
                  (entry) =>
                      entry == path ||
                      (entry.endsWith('/') && path.startsWith(entry)),
                ),
              )
              .toList()
            ..sort();
      return GitSuccess(overlap);
    } on GitProcessException catch (error) {
      return GitFailure(
        GitResultRunner(_runner).classify(error),
        error.stderr,
      );
    }
  }

  @override
  Future<GitResult<StashRestoreResult>> applyPreservingLocal(
    RepoLocation repo,
    Stash stash, {
    required bool pop,
  }) async {
    final targetSha = stash.sha.value;
    String? localSha;
    var localDropped = false;
    try {
      final before = await _stashes.read(repo.path);
      if (pop) {
        await _stashes.locate(repo.path, targetSha, shown: stash.index);
      }
      await _runner.run(repo.path, [
        'stash',
        'push',
        '-u',
        '-m',
        _backupMessage,
      ]);
      // Another program can add stashes at the same time.
      final added = [
        for (final entry in await _stashes.read(repo.path))
          if (!before.contains(entry) && entry.message.endsWith(_backupMessage))
            entry.sha,
      ];
      if (added.length != 1) {
        return GitFailure(
          GitErrorKind.other,
          added.isEmpty
              ? 'No local backup was created; the target stash was left '
                    'untouched.'
              : 'More than one local backup was created at once; your edits '
                    'are in the newest stashes.',
        );
      }
      localSha = added.single;
      try {
        await _runner.run(repo.path, ['stash', 'apply', targetSha]);
      } on GitProcessException catch (error) {
        final localRef = await _describe(repo, localSha);
        final files = await GitResultRunner(_runner).listUnmergedPaths(repo);
        final reason = files.isNotEmpty
            ? 'Resolve conflicts in Changes for ${files.join(', ')}.'
            : error.stderr.trim().isEmpty
            ? 'Git could not apply the stash.'
            : error.stderr;
        return GitFailure(
          GitResultRunner(_runner).classify(error),
          '$reason Target stash was kept. Local edits are in $localRef.',
        );
      }
      // Give git's three-way stash merge an index that matches the applied
      // target. Otherwise it refuses to touch a locally modified path before
      // it can create the normal unmerged index entries.
      await _runner.run(repo.path, ['add', '-A']);
      try {
        await _runner.run(repo.path, ['stash', 'apply', localSha]);
      } on GitProcessException catch (error) {
        final localRef = await _describe(repo, localSha);
        final unmerged = await GitResultRunner(_runner).listUnmergedPaths(repo);
        if (unmerged.isNotEmpty) {
          return GitSuccess(
            StashRestoreResult(
              conflicts: unmerged,
              localStash: localRef,
            ),
          );
        }
        return GitFailure(
          GitResultRunner(_runner).classify(error),
          'Target stash was kept. Local edits are in $localRef. '
          'Git could not restore your local edits. ${error.stderr}',
        );
      }
      await _runner.run(repo.path, ['reset', '--mixed']);
      final stagedPatch = await _runner.runBytes(repo.path, [
        ...gitDiffConfig,
        'diff',
        ...gitDiffOptions,
        '--binary',
        '$localSha^1',
        '$localSha^2',
      ]);
      if (stagedPatch.isNotEmpty) {
        await _runner.runWithInput(
          repo.path,
          ['apply', '--cached', ...patchApplyOptions, '-'],
          stagedPatch,
        );
      }
      await _stashes.drop(repo.path, localSha);
      localDropped = true;
      if (pop) {
        await _stashes.drop(repo.path, targetSha, shown: stash.index);
      }
      return const GitSuccess(StashRestoreResult());
    } on GitProcessException catch (error) {
      final localRef = localSha == null || localDropped
          ? null
          : await _describe(repo, localSha);
      final localMessage = localDropped
          ? 'Local edits are in the worktree.'
          : localRef == null
          ? 'Local edits remain in the worktree or a new stash.'
          : 'Local edits are in $localRef.';
      return GitFailure(
        GitResultRunner(_runner).classify(error),
        '${error.stderr} $localMessage '
        'The target stash was kept unless both changes were applied cleanly.',
      );
    }
  }

  Future<String> _describe(RepoLocation repo, String sha) async {
    final index = (await _stashes.read(
      repo.path,
    )).indexWhere((entry) => entry.sha == sha);
    return index < 0 ? sha : 'stash@{$index} ($sha)';
  }
}
