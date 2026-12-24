import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/commit_request.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/diff/diff_spec.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/git_cli_branch_deletion_inspector.dart';
import 'package:gitopen/infrastructure/git/git_cli_file_reader.dart';
import 'package:gitopen/infrastructure/git/git_cli_read_operations.dart';
import 'package:gitopen/infrastructure/git/git_cli_stash_safety_operations.dart';
import 'package:gitopen/infrastructure/git/git_cli_write_operations.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';
import 'package:path/path.dart' as p;

import '../../_helpers/git_sandbox.dart' show stashAt;
import '../../_helpers/history_state.dart';
import '../../_helpers/repo_fixture.dart';

Future<String> git(RepoLocation repo, List<String> args) async {
  final result = await Process.run('git', args, workingDirectory: repo.path);
  expect(result.exitCode, 0, reason: '${result.stderr}');
  return result.stdout.toString();
}

RepoLocation location(String path) =>
    RepoLocation(RepoId.newId(), path, 'test');

void success(GitResult<Object?> result) {
  expect(
    result,
    isA<GitSuccess<Object?>>(),
    reason: switch (result) {
      GitFailure(:final message) => message,
      _ => null,
    },
  );
}

void main() {
  final read = GitCliReadOperations();
  final write = GitCliWriteOperations();
  const literalPath = '[id].tsx';
  const paths = [literalPath, 'i.tsx', 'd.tsx'];
  const worktree = DiffSpecWorkingTreeVsIndex();

  test('file actions and diff use just the literal selected path', () async {
    final f = await RepoFixture.withLinearHistory(1);
    addTearDown(f.dispose);
    final repo = location(f.path);
    File file(String name) => File(p.join(f.path, name));
    for (final name in paths) {
      await file(name).writeAsString('base\n');
    }
    await git(repo, ['add', '-A']);
    await git(repo, ['commit', '-qm', 'paths']);
    for (final name in paths) {
      await file(name).writeAsString('modified\n');
    }
    final diff = await read.getDiffForFile(repo, worktree, literalPath);
    expect(diff.files.map((file) => file.path), [literalPath]);

    success(await write.stageFiles(repo, [literalPath]));
    Future<String> staged() => git(repo, ['diff', '--cached', '--name-only']);
    expect((await staged()).trim(), literalPath);
    await git(repo, ['add', '-A']);
    success(await write.unstageFiles(repo, [literalPath]));
    expect((await staged()).trim().split('\n'), ['d.tsx', 'i.tsx']);
    await git(repo, ['reset', '-q']);
    success(await write.discardChanges(repo, [literalPath]));
    expect(await file(literalPath).readAsString(), contains('base'));
    for (final sibling in paths.skip(1)) {
      expect(await file(sibling).readAsString(), 'modified\n');
    }

    await file(literalPath).writeAsString('stashed\n');
    success(await write.stashSave(repo, 'literal', paths: [literalPath]));
    final literalStash = await stashAt(repo.path);
    expect(
      (await read.getStashDiff(repo, literalStash.sha)).files.single.path,
      literalPath,
    );
    for (final sibling in paths.skip(1)) {
      expect(await file(sibling).readAsString(), 'modified\n');
    }

    await git(repo, ['rm', '-f', '--', ...paths]);
    for (final name in paths) {
      await file(name).writeAsString('untracked\n');
    }
    success(await write.cleanUntracked(repo, [literalPath]));
    expect(file(literalPath).existsSync(), isFalse);
    for (final sibling in paths.skip(1)) {
      expect(await file(sibling).readAsString(), 'untracked\n');
    }
  });

  for (final ours in [true, false]) {
    test('conflict side ours=$ours only resolves the selected path', () async {
      final f = await RepoFixture.withLinearHistory(1);
      addTearDown(f.dispose);
      final repo = location(f.path);
      Future<void> commitAll(String content) async {
        for (final name in paths) {
          await File(p.join(f.path, name)).writeAsString('$content\n');
        }
        await git(repo, ['add', '-A']);
        await git(repo, ['commit', '-qm', content]);
      }

      await commitAll('base');
      await git(repo, ['switch', '-qc', 'feature']);
      await commitAll('theirs');
      await git(repo, ['switch', '-q', 'master']);
      await commitAll('ours');
      expect(
        (await Process.run(
          'git',
          ['merge', 'feature'],
          workingDirectory: f.path,
        )).exitCode,
        1,
      );
      success(await write.takeConflictSide(repo, literalPath, ours: ours));
      expect(
        (await git(repo, ['show', ':$literalPath'])).trim(),
        ours ? 'ours' : 'theirs',
      );
      expect(
        (await git(repo, [
          'diff',
          '--name-only',
          '--diff-filter=U',
        ])).trim().split('\n'),
        ['d.tsx', 'i.tsx'],
      );
    });
  }

  test(
    'large selections fit Git and preserve unselected changes',
    () async {
      final f = await RepoFixture.withLinearHistory(1);
      addTearDown(f.dispose);
      final repo = location(f.path);
      final names = List.generate(1500, (i) => 'path $i with long spaces.txt');
      final files = names.map((name) => File(p.join(f.path, name))).toList();
      for (final file in files) {
        file.writeAsStringSync('base\n');
      }
      await git(repo, ['add', '-A']);
      await git(repo, ['commit', '-qm', 'many files']);
      for (final file in files) {
        file.writeAsStringSync('edited\n');
      }
      Future<int> stagedCount() async => (await git(repo, [
        'diff',
        '--cached',
        '--name-only',
      ])).split('\n').where((line) => line.isNotEmpty).length;
      success(await write.stageFiles(repo, names));
      expect(await stagedCount(), 1500);
      success(await write.unstageFiles(repo, names));
      expect(await stagedCount(), 0);
      success(await write.discardChanges(repo, names));
      expect(await git(repo, ['status', '--porcelain']), isEmpty);

      for (final file in files) {
        file.writeAsStringSync('stashed\n');
      }
      await File(p.join(f.path, 'file_0.txt')).writeAsString('keep\n');
      success(await write.stashSave(repo, 'selected', paths: names));
      final stashes = await read.getStashes(repo);
      final saved = <String>[];
      for (final stash in stashes) {
        saved.addAll(
          (await read.getStashDiff(
            repo,
            stash.sha,
          )).files.map((file) => file.path),
        );
      }
      expect(saved, unorderedEquals(names));
      expect(
        (await git(repo, ['status', '--porcelain'])).trim(),
        'M file_0.txt',
      );
      success(await write.stashSave(repo, 'all'));
      expect(await read.getStashes(repo), hasLength(stashes.length + 1));
      expect(await git(repo, ['status', '--porcelain']), isEmpty);

      final untracked = names.map((name) => 'new $name').toList();
      for (final name in untracked) {
        File(p.join(f.path, name)).writeAsStringSync('new\n');
      }
      success(await write.cleanUntracked(repo, untracked));
      expect(await git(repo, ['status', '--porcelain']), isEmpty);
    },
    timeout: const Timeout(Duration(minutes: 4)),
  );

  test(
    'a stale local branch leaves a same-named folder, tag and remote',
    () async {
      final f = await RepoFixture.withLinearHistory(1);
      addTearDown(f.dispose);
      final repo = location(f.path);
      final folder = await Directory(p.join(f.path, 'docs')).create();
      final file = File(p.join(folder.path, 'edit.txt'));
      await file.writeAsString('base\n');
      await git(repo, ['add', 'docs']);
      await git(repo, ['commit', '-qm', 'docs']);
      await file.writeAsString('edited\n');
      Future<void> expectRejected() async {
        expect(await write.checkout(repo, 'docs'), isA<GitFailure<void>>());
        expect(await file.readAsString(), 'edited\n');
        expect(
          (await git(repo, ['symbolic-ref', 'HEAD'])).trim(),
          'refs/heads/master',
        );
      }

      await expectRejected();
      await git(repo, ['tag', 'docs']);
      await expectRejected();
      await git(repo, ['tag', '-d', 'docs']);
      await git(repo, ['remote', 'add', 'origin', '.']);
      await git(repo, ['update-ref', 'refs/remotes/origin/docs', 'HEAD']);
      await expectRejected();
    },
  );

  test(
    'same-name tags do not change branch divergence or merged state',
    () async {
      final f = await RepoFixture.withLinearHistory(2);
      addTearDown(f.dispose);
      final repo = location(f.path);
      await git(repo, ['branch', 'release']);
      await git(repo, ['tag', 'release', 'HEAD^']);
      await git(repo, ['branch', 'older', 'HEAD^']);
      await git(repo, ['branch', '--set-upstream-to=older', 'release']);
      expect((await read.localBranchDivergence(repo))['release'], (
        ahead: 1,
        behind: 0,
      ));
      await git(repo, ['branch', '--unset-upstream', 'release']);
      expect(
        (await GitCliBranchDeletionInspector().inspect(repo, 'release')).sha,
        (await git(repo, ['rev-parse', 'refs/heads/release'])).trim(),
      );
      expect((await read.getTags(repo)).single.name, 'release');
    },
  );

  test(
    'checkout, merge and rebase honor explicit refs that share a name',
    () async {
      final f = await RepoFixture.withLinearHistory(2);
      addTearDown(f.dispose);
      final repo = location(f.path);
      final base = (await git(repo, ['rev-parse', 'HEAD^'])).trim();
      await git(repo, ['branch', 'release']);
      await git(repo, ['tag', 'release', base]);
      Future<String> head() async =>
          (await git(repo, ['rev-parse', 'HEAD'])).trim();

      success(await write.checkout(repo, 'release'));
      expect(await head(), f.headSha);
      expect(
        (await git(repo, ['symbolic-ref', 'HEAD'])).trim(),
        'refs/heads/release',
      );
      success(await write.checkout(repo, 'refs/tags/release', detach: true));
      expect(await head(), base);
      expect((await read.getStatus(repo)).isDetached, isTrue);
      success(await write.checkout(repo, f.headSha, detach: true));
      expect(await head(), f.headSha);
      success(await write.checkout(repo, base, detach: true));
      success(await write.previewMerge(repo, 'refs/heads/release'));
      success(await write.merge(repo, 'refs/heads/release'));
      expect(await head(), f.headSha);
      success(await write.checkout(repo, base, detach: true));
      await File(p.join(f.path, 'topic.txt')).writeAsString('topic\n');
      await git(repo, ['add', 'topic.txt']);
      await git(repo, ['commit', '-qm', 'topic']);
      success(
        await write.rebase(
          repo,
          'refs/heads/release',
          await historyOf(repo),
        ),
      );
      expect((await git(repo, ['rev-parse', 'HEAD^'])).trim(), f.headSha);
    },
  );

  test(
    'full push refs and the longest remote name keep tags and heads separate',
    () async {
      final f = await RepoFixture.withLinearHistory(2);
      addTearDown(f.dispose);
      final repo = location(f.path);
      final dir = await Directory.systemTemp.createTemp('gitopen-bare-');
      addTearDown(() => dir.delete(recursive: true));
      final remote = location(dir.path);
      await git(remote, ['init', '-q', '--bare']);
      await git(repo, ['remote', 'add', 'origin', '.']);
      // Git's remote-add command rejects nested names when the outer remote
      // already exists. Configure them with non-overlapping fetch refspecs.
      await git(repo, [
        'config',
        'remote.origin.fetch',
        '+refs/heads/master:refs/remotes/origin/master',
      ]);
      await git(repo, ['config', 'remote.origin/team.url', remote.path]);
      await git(repo, [
        'config',
        'remote.origin/team.fetch',
        '+refs/heads/*:refs/remotes/origin/team/*',
      ]);
      await git(repo, ['branch', 'release']);
      final base = (await git(repo, ['rev-parse', 'HEAD^'])).trim();
      await git(repo, ['tag', 'release', base]);
      await write
          .push(repo, remote: 'origin/team', ref: 'refs/tags/release')
          .drain<void>();
      expect(
        await git(remote, ['for-each-ref', '--format=%(refname)']),
        'refs/tags/release\n',
      );
      final head = (await git(repo, ['rev-parse', 'HEAD'])).trim();
      await expectLater(
        write
            .deleteRemoteBranch(repo, 'origin/team/release', sha: head)
            .drain<void>(),
        throwsA(isA<GitProcessException>()),
        reason: 'the server has only a tag with that name',
      );
      expect(
        (await git(remote, ['rev-parse', 'refs/tags/release'])).trim(),
        base,
      );
      await write
          .push(repo, remote: 'origin/team', ref: 'refs/heads/release')
          .drain<void>();
      await write.fetch(repo, remote: 'origin/team').drain<void>();
      final grouped = await read.getRemotes(repo);
      expect(
        grouped
            .singleWhere((r) => r.name == 'origin/team')
            .branches
            .single
            .fullName,
        'refs/remotes/origin/team/release',
      );
      await git(repo, ['branch', '-d', '--', 'release']);
      success(await write.checkoutTrack(repo, 'origin/team/release'));
      expect(
        (await git(repo, ['rev-parse', '--symbolic-full-name', '@{u}'])).trim(),
        'refs/remotes/origin/team/release',
      );
      await write
          .deleteRemoteBranch(repo, 'origin/team/release', sha: head)
          .drain<void>();
      expect(
        await git(remote, ['for-each-ref', '--format=%(refname)']),
        'refs/tags/release\n',
      );
    },
  );

  test('large graph ref lists retain only the specified history', () async {
    final f = await RepoFixture.withLinearHistory(2);
    addTearDown(f.dispose);
    final repo = location(f.path);
    const ref = 'refs/heads/long-branch-name-for-graph-history';
    await git(repo, ['update-ref', ref, 'HEAD^']);
    final base = (await git(repo, ['rev-parse', ref])).trim();
    final commits = await read
        .getCommits(
          repo,
          CommitQuery(refs: List.filled(1500, ref)),
        )
        .toList();
    expect(commits.single.sha.value, base);
  });

  test(
    'launch failures keep the write, read and progress result types',
    () async {
      final f = await RepoFixture.withLinearHistory(1);
      addTearDown(f.dispose);
      final noGit = GitProcessRunner(executable: p.join(f.path, 'missing-git'));
      for (final (repo, runner) in [
        (location(f.path), noGit),
        (location(p.join(f.path, 'missing-directory')), GitProcessRunner()),
      ]) {
        final writer = GitCliWriteOperations(runner: runner);
        final reader = GitCliReadOperations(runner: runner);
        final message = isA<GitFailure<Object?>>().having(
          (error) => error.message,
          'message',
          isNotEmpty,
        );
        expect(await writer.stageFiles(repo, ['file_0.txt']), message);
        expect(await writer.merge(repo, 'master'), message);
        expect(
          await writer.rebase(
            repo,
            'master',
            HistoryState(worktree: f.path, head: CommitSha(f.headSha)),
          ),
          message,
        );
        expect(await writer.cherryPick(repo, CommitSha(f.headSha)), message);
        await expectLater(
          reader.getStatus(repo),
          throwsA(isA<GitReadException>()),
        );
        await expectLater(
          writer.fetch(repo),
          emitsError(isA<GitProcessException>()),
        );
      }
    },
  );

  test(
    'Latin-1 commit and file loads without corrupting patch inputs',
    () async {
      final f = await RepoFixture.withLinearHistory(1);
      addTearDown(f.dispose);
      final repo = location(f.path);
      final file = File(p.join(f.path, 'file_0.txt'));
      await file.writeAsBytes(latin1.encode('café\n'));
      await git(repo, ['add', '-A']);
      await git(repo, ['commit', '-qm', 'Latin-1 file']);
      final rawMessage = File(p.join(f.path, '.git', 'test-message'));
      await rawMessage.writeAsBytes(latin1.encode('café\n'));
      await git(repo, [
        '-c',
        'i18n.commitEncoding=ISO-8859-1',
        '-c',
        'i18n.logOutputEncoding=ISO-8859-1',
        'commit',
        '--allow-empty',
        '-q',
        '-F',
        rawMessage.path,
      ]);
      await git(repo, ['config', 'i18n.logOutputEncoding', 'ISO-8859-1']);
      final commits = await read.getCommits(repo, const CommitQuery()).toList();
      expect(commits.first.summary, 'café');
      expect(await read.getCommitFullMessage(repo, commits.first.sha), 'café');
      expect(
        (await read.getDiff(
          repo,
          DiffSpecCommitVsParent(commits[1].sha),
        )).files.single.path,
        'file_0.txt',
      );
      expect(await read.getBlame(repo, 'file_0.txt'), hasLength(1));
      await file.writeAsBytes(latin1.encode('naïve\n'));
      expect(
        await GitCliFileReader(GitProcessRunner()).getPatchDiff(
          repo,
          'file_0.txt',
          staged: false,
        ),
        isNull,
      );
      await expectLater(
        read.readWorkingFile(repo, 'file_0.txt'),
        throwsA(isA<GitReadException>()),
      );
      await file.writeAsString('\uFEFFvalid\n');
      expect(await read.readWorkingFile(repo, 'file_0.txt'), '\uFEFFvalid\n');
    },
  );

  test(
    'reword rejects an undecodable commit message before rewriting',
    () async {
      final f = await RepoFixture.withLinearHistory(1);
      addTearDown(f.dispose);
      final repo = location(f.path);
      final tree = (await git(repo, ['rev-parse', 'HEAD^{tree}'])).trim();
      final raw = File(p.join(f.path, '.git', 'test-commit'));
      const identity = 'Test <test@example.com> 1000000000 +0000';
      await raw.writeAsBytes(
        latin1.encode(
          'tree $tree\nparent ${f.headSha}\nauthor $identity\n'
          'committer $identity\n\ncafé\n',
        ),
      );
      final id = (await git(repo, [
        'hash-object',
        '-t',
        'commit',
        '-w',
        raw.path,
      ])).trim();
      await git(repo, ['reset', '-q', '--hard', id]);
      final sha = CommitSha(id);
      expect(await read.getCommitFullMessage(repo, sha), isNull);
      expect(
        await write.rewordCommit(
          repo,
          sha,
          'edited',
          await historyOf(repo),
        ),
        isA<GitFailure<Object?>>(),
      );
      expect((await git(repo, ['rev-parse', 'HEAD'])).trim(), id);
      expect(
        await write.interactiveRebase(repo, await startFrom(repo, f.headSha), [
          RebaseTodoEntry(sha, RebaseTodoAction.reword, message: 'edited'),
        ]),
        isA<GitFailure<Object?>>(),
      );
      expect((await git(repo, ['rev-parse', 'HEAD'])).trim(), id);
    },
  );

  test('diff readers and index restore survive diff configuration', () async {
    final f = await RepoFixture.withLinearHistory(2);
    addTearDown(f.dispose);
    final repo = location(f.path);
    await git(repo, ['config', 'core.autocrlf', 'false']);
    await File(p.join(f.path, 'file_0.txt')).writeAsString('stashed\n');
    await git(repo, ['stash', 'push', '-qm', 'target']);
    final latin = File(p.join(f.path, 'file_1.txt'));
    await latin.writeAsString('index\n\n');
    await git(repo, ['add', 'file_1.txt']);
    await latin.writeAsString('worktree\n\n');
    const staged = DiffSpecIndexVsHead();
    final head = DiffSpecCommitVsParent(CommitSha(f.headSha));
    final expected = [
      await read.getDiff(repo, head),
      await read.getDiff(repo, staged),
      await read.getDiff(repo, worktree),
      await read.getStashDiff(repo, (await stashAt(repo.path)).sha),
    ];
    for (final (key, value) in [
      ('diff.mnemonicPrefix', 'true'),
      ('diff.noprefix', 'true'),
      ('diff.external', 'false'),
      ('diff.suppressBlankEmpty', 'true'),
      ('color.ui', 'always'),
    ]) {
      await git(repo, ['config', key, value]);
    }
    expect([
      await read.getDiff(repo, head),
      await read.getDiff(repo, staged),
      await read.getDiff(repo, worktree),
      await read.getStashDiff(repo, (await stashAt(repo.path)).sha),
    ], expected);
    await latin.writeAsBytes(latin1.encode('café\n\n'));
    await git(repo, ['add', 'file_1.txt']);
    final stagedBlob = await git(repo, ['rev-parse', ':file_1.txt']);
    await latin.writeAsBytes(latin1.encode('encore café\n\n'));
    success(
      await GitCliStashSafetyOperations().applyPreservingLocal(
        repo,
        await stashAt(repo.path),
        pop: false,
      ),
    );
    expect(await git(repo, ['rev-parse', ':file_1.txt']), stagedBlob);
    expect(await latin.readAsBytes(), latin1.encode('encore café\n\n'));
  });

  test('SHA-256 status, log, commit, blame and bisect', () async {
    final dir = await Directory.systemTemp.createTemp('gitopen-sha256-');
    addTearDown(() => dir.delete(recursive: true));
    final repo = location(dir.path);
    await git(repo, ['init', '-q', '--object-format=sha256', '-b', 'main']);
    await git(repo, ['config', 'user.email', 'test@example.com']);
    await git(repo, ['config', 'user.name', 'Test']);
    await git(repo, ['config', 'commit.gpgsign', 'false']);
    final file = File(p.join(dir.path, 'content.txt'));
    final commits = <CommitSha>[];
    for (final content in ['first', 'second', 'third']) {
      await file.writeAsString('$content\n');
      success(await write.stageFiles(repo, ['content.txt']));
      final commit = await write.commit(repo, CommitRequest(message: content));
      success(commit);
      commits.add((commit as GitSuccess<CommitSha>).value);
    }
    expect(commits.last.value, hasLength(64));
    expect((await read.getStatus(repo)).entries, isEmpty);
    expect(
      (await read.getCommits(repo, const CommitQuery()).toList()).map(
        (commit) => commit.sha,
      ),
      commits.reversed,
    );
    expect((await read.getBlame(repo, 'content.txt')).single.sha, commits.last);
    success(
      await write.bisectStart(repo, commits.last.value, commits.first.value),
    );
    success(await write.bisectBad(repo));
    expect((await read.getBisectState(repo))?.firstBad, commits[1]);
  });
}
