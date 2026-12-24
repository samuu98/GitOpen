import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/diff/build_patch_for_selection.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/diff/diff_line.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/git_cli_file_reader.dart';
import 'package:gitopen/infrastructure/git/git_cli_read_operations.dart';
import 'package:gitopen/infrastructure/git/git_cli_write_operations.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';
import 'package:path/path.dart' as p;

import '../../_helpers/git_sandbox.dart' show stashAt;

const _fixtureOverrides = {
  'GIT_DIR',
  'GIT_WORK_TREE',
  'GIT_INDEX_FILE',
  'GIT_GLOB_PATHSPECS',
  'GIT_EDITOR',
  'GIT_SEQUENCE_EDITOR',
};

// Keep fixture setup independent of both the app and the environment under
// test. The tests also run with these variables set by the test invocation.
Future<String> git(RepoLocation repo, List<String> args, {int exit = 0}) async {
  final result = await Process.run(
    'git',
    args,
    workingDirectory: repo.path,
    environment: {
      for (final entry in Platform.environment.entries)
        if (!_fixtureOverrides.contains(entry.key.toUpperCase()))
          entry.key: entry.value,
      'GIT_EDITOR': 'true',
    },
    includeParentEnvironment: false,
  );
  expect(result.exitCode, exit, reason: '${result.stderr}');
  return result.stdout.toString().trimRight();
}

Future<RepoLocation> _repo() async {
  final dir = await Directory.systemTemp.createTemp('gitopen-env-');
  addTearDown(() => dir.delete(recursive: true));
  final repo = RepoLocation(RepoId.newId(), dir.path, 'test');
  await git(repo, ['init', '-qb', 'main']);
  await git(repo, ['config', 'user.name', 'Test']);
  await git(repo, ['config', 'user.email', 'test@example.com']);
  await git(repo, ['config', 'commit.gpgsign', 'false']);
  return repo;
}

void main() {
  final write = GitCliWriteOperations();

  test('opened repo and explicit temporary index take precedence', () async {
    if (Platform.environment['GITOPEN_AMBIENT_ENV_TEST'] == '1') {
      final ambient = {
        for (final entry in Platform.environment.entries)
          entry.key.toUpperCase(): entry.value,
      };
      expect(ambient.keys, containsAll(_fixtureOverrides));
      expect(ambient['GIT_GLOB_PATHSPECS'], '1');
      expect(ambient['GIT_EDITOR'], 'false');
    }
    final repo = await _repo();
    const name = '[id].tsx';
    final file = File(p.join(repo.path, name));
    final other = File(p.join(repo.path, 'i.tsx'));
    await file.writeAsString('base\n');
    await other.writeAsString('base\n');
    await git(repo, ['add', '-A']);
    await git(repo, ['commit', '-qm', 'base']);
    await file.writeAsString('selected\n');
    await other.writeAsString('keep\n');

    expect(await write.stageFiles(repo, [name]), isA<GitSuccess<void>>());
    expect(await git(repo, ['diff', '--cached', '--name-only']), name);
    final read = GitCliReadOperations();
    expect((await read.getStatus(repo)).entries, hasLength(2));
    expect((await read.getLocalBranches(repo)).single.name, 'main');
    expect(
      (await read.getCommits(repo, const CommitQuery()).single).summary,
      'base',
    );
    expect(await write.unstageFiles(repo, [name]), isA<GitSuccess<void>>());
    final reader = GitCliFileReader(GitProcessRunner());
    final diff = (await reader.getPatchDiff(repo, name, staged: false))!;
    final lines = diff.hunks.single.lines
        .where((line) => line.kind != DiffLineKind.context)
        .toSet();
    expect(
      await write.stashPatch(
        repo,
        [buildSelectionPatch(diff, lines)],
        'selection',
        worktreePatches: [buildSelectionPatch(diff, lines, reverse: true)],
      ),
      isA<GitSuccess<void>>(),
    );
    final stash = await stashAt(repo.path);
    expect(
      (await read.getStashDiff(repo, stash.sha)).files.single.path,
      name,
    );
    expect(await git(repo, ['diff', '--cached', '--name-only']), isEmpty);
    expect(await git(repo, ['status', '--porcelain']), ' M i.tsx');
  });

  for (final operation in ['merge', 'rebase', 'cherry-pick', 'revert']) {
    test(
      '$operation continue completes with a noninteractive editor',
      () async {
        final repo = await _repo();
        final file = File(p.join(repo.path, 'conflict.txt'));
        Future<String> commit(String content) async {
          await file.writeAsString('$content\n');
          await git(repo, ['add', '-A']);
          await git(repo, ['commit', '-qm', content]);
          return git(repo, ['rev-parse', 'HEAD']);
        }

        await commit('base');
        if (operation != 'revert') {
          await git(repo, ['switch', '-qc', 'feature']);
        }
        final target = await commit('target');
        if (operation != 'revert') await git(repo, ['switch', '-q', 'main']);
        await commit('other');
        await git(repo, [operation, target], exit: 1);
        await file.writeAsString('resolved\n');
        await git(repo, ['add', '-A']);
        final result = await switch (operation) {
          'merge' => write.mergeContinue(repo),
          'rebase' => write.rebaseContinue(repo),
          'cherry-pick' => write.cherryPickContinue(repo),
          _ => write.revertContinue(repo),
        };
        expect(
          result,
          isA<GitSuccess<CommitSha>>(),
          reason: switch (result) {
            GitFailure(:final message) => message,
            _ => null,
          },
        );
        expect(await git(repo, ['show', 'HEAD:conflict.txt']), 'resolved');
        expect(await git(repo, ['status', '--porcelain']), isEmpty);
      },
    );
  }
}
