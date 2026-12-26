import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/git/merge_outcome.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/git_cli_write_operations.dart';
import 'package:path/path.dart' as p;

import '../../_helpers/git_sandbox.dart' show git, sha;
import '../../_helpers/history_state.dart';
import '../../_helpers/repo_fixture.dart';

void main() {
  test('cherry-pick applies a commit from another branch', () async {
    final f = await RepoFixture.withLinearHistory(1);
    try {
      await git(f.path, ['checkout', '-b', 'feature']);
      File(p.join(f.path, 'cp.txt')).writeAsStringSync('hi');
      await git(f.path, ['add', '.']);
      await git(f.path, ['commit', '-m', 'pick me']);
      final featSha = await sha(f.path, 'HEAD');
      await git(f.path, ['checkout', 'master']);
      final sut = GitCliWriteOperations();
      final res = await sut.cherryPick(
        RepoLocation(RepoId.newId(), f.path, 't'),
        CommitSha(featSha),
      );
      expect(res, isA<GitSuccess<CherryPickOutcome>>());
      expect(
        (res as GitSuccess<CherryPickOutcome>).value,
        isA<CherryPickApplied>(),
      );
      expect(await sha(f.path, 'HEAD~1'), f.headSha);
      expect(await git(f.path, ['log', '-1', '--format=%s']), 'pick me\n');
      expect(File(p.join(f.path, 'cp.txt')).readAsStringSync(), 'hi');
    } finally {
      await f.dispose();
    }
  });

  test('reset --hard moves HEAD', () async {
    final f = await RepoFixture.withLinearHistory(3);
    try {
      final older = await sha(f.path, 'HEAD~2');
      final sut = GitCliWriteOperations();
      final repo = RepoLocation(RepoId.newId(), f.path, 't');
      final res = await sut.reset(
        repo,
        CommitSha(older),
        ResetMode.hard,
        await historyOf(repo),
      );
      expect(res, isA<GitSuccess<void>>());
      expect(await sha(f.path, 'HEAD'), older);
      expect(await git(f.path, ['status', '--porcelain']), isEmpty);
      expect(await git(f.path, ['ls-files']), 'file_0.txt\n');
      expect(File(p.join(f.path, 'file_2.txt')).existsSync(), isFalse);
    } finally {
      await f.dispose();
    }
  });
}
