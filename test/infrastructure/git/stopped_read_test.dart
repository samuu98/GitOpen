import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/git_cli_branch_deletion_inspector.dart';
import 'package:gitopen/infrastructure/git/git_cli_file_history_reader.dart';
import 'package:gitopen/infrastructure/git/git_cli_read_operations.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';

import '../../_helpers/git_sandbox.dart' as sandbox;
import '../../_helpers/repo_fixture.dart';
import '../../_helpers/stuck_git.dart';

void main() {
  group('a read that is stopped ends with the process that does the work', () {
    late StuckGit git;
    late RepoFixture fixture;
    late RepoLocation repo;

    setUp(() async {
      git = await StuckGit.create();
      fixture = await RepoFixture.withLinearHistory(1);
      repo = RepoLocation(RepoId.newId(), fixture.path, 'test');
    });
    tearDown(() async {
      await git.dispose();
      await fixture.dispose();
    });

    test('after a cancel', () async {
      final cancel = Completer<void>();
      final read = git.runner.run(repo.path, ['fsck'], cancel: cancel.future);
      final failed = expectLater(read, throwsA(isA<GitProcessException>()));
      await git.working;
      cancel.complete();
      await git.gone;
      await failed;
    });

    test('after its limit', () async {
      await expectLater(
        git.hurried(
          () => git.runner.run(
            repo.path,
            ['fsck'],
            timeout: const Duration(seconds: 30),
          ),
        ),
        throwsA(isA<GitProcessException>()),
      );
      await git.gone;
    });

    test('for a history that has said nothing yet', () async {
      final commits = GitCliReadOperations(runner: git.runner)
          .getCommits(repo, const CommitQuery(touchingContent: 'rare'))
          .listen((_) {});
      await git.working;
      unawaited(commits.cancel());
      await git.gone;
    });

    test('for the versions of a file', () async {
      final cancel = Completer<void>();
      final read = GitCliFileHistoryReader(
        git.only((args) => args.contains('log')),
      ).versions(repo, 'a.txt', cancel: cancel.future);
      final failed = expectLater(read, throwsA(isA<GitReadException>()));
      await git.working;
      cancel.complete();
      await git.gone;
      await failed;
    });

    test('for the branches of a server', () async {
      await git.hurried(
        () => GitCliReadOperations(runner: git.runner).getRemoteBranches(repo),
      );
      await git.gone;
    });

    test('for a server asked before a deletion', () async {
      await sandbox.git(repo.path, ['remote', 'add', 'origin', 'nowhere']);
      final tips = await git.hurried(
        () => GitCliBranchDeletionInspector(
          runner: git.only((args) => args.contains('ls-remote')),
        ).readTips(repo),
      );
      expect(tips.silentServers, ['origin']);
      await git.gone;
    });
  });
}
