@Timeout(Duration(minutes: 4))
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/branch_deletion_flow.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/git_cli_branch_deletion_inspector.dart';
import 'package:gitopen/infrastructure/git/git_cli_restore_points.dart';
import 'package:gitopen/infrastructure/git/git_cli_write_operations.dart';
import 'package:path/path.dart' as p;

import '../../_helpers/branch_deletion.dart';
import '../../_helpers/git_sandbox.dart';
import '../../_helpers/repo_fixture.dart';

/// Deletes branches for real, and fails to remove any worktree.
class _StuckWorktrees implements GitWriteOperations {
  final _write = GitCliWriteOperations();

  @override
  Future<GitResult<void>> deleteBranchAt(
    RepoLocation r,
    String name,
    String sha, {
    String? worktree,
  }) => _write.deleteBranchAt(r, name, sha, worktree: worktree);

  @override
  Future<GitResult<void>> removeWorktree(
    RepoLocation r,
    String path, {
    bool force = false,
  }) async => const GitFailure(GitErrorKind.other, 'folder in use.');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late RepoFixture fixture;
  late Directory parent;
  late String dir;
  late String server;
  late RepoLocation repo;
  late BranchDeletionFlow flow;
  final write_ = GitCliWriteOperations();
  final points = GitCliRestorePoints();

  BranchDeletionFlow flowWith(GitWriteOperations write) => BranchDeletionFlow(
    inspector: GitCliBranchDeletionInspector(),
    write: write,
    restorePoints: points,
  );

  setUp(() async {
    fixture = await RepoFixture.withLinearHistory(1);
    parent = Directory(
      Directory.systemTemp
          .createTempSync('gitopen-delete-')
          .resolveSymbolicLinksSync(),
    );
    dir = fixture.path;
    server = p.join(parent.path, 'server.git');
    repo = RepoLocation(const RepoId('test'), dir, 'test');
    flow = flowWith(write_);
    await git(dir, ['config', 'core.autocrlf', 'false']);
    await git(dir, ['init', '-q', '--bare', server]);
    await git(dir, ['remote', 'add', 'origin', server]);
    await git(dir, ['push', '-q', 'origin', 'master']);
  });

  tearDown(() async {
    await fixture.dispose();
    try {
      parent.deleteSync(recursive: true);
    } on FileSystemException {
      // Best effort: Windows can still hold a file.
    }
  });

  /// A branch [name] with [commits] of its own, not checked out.
  Future<String> branch(String name, {int commits = 2}) async {
    await git(dir, ['checkout', '-q', '-b', name, 'master']);
    var tip = '';
    for (var i = 0; i < commits; i++) {
      tip = await commit(dir, {'$name-$i.txt': '$i\n'});
    }
    await git(dir, ['checkout', '-q', 'master']);
    return tip;
  }

  Future<String> worktree(String name) async {
    final path = p.join(parent.path, name);
    await git(dir, ['worktree', 'add', '-q', '-b', name, path]);
    return path;
  }

  Future<String?> deleteRemote(String remoteRef, String sha) async {
    try {
      await write_.deleteRemoteBranch(repo, remoteRef, sha: sha).drain<void>();
      return null;
    } on Exception catch (e) {
      return '$e';
    }
  }

  group('commits that exist only there', () {
    test('a pushed branch loses none, an unpushed one all of them', () async {
      await branch('mine');
      expect((await requestFor(flow, repo, 'mine')).lostCommits, 2);
      await git(dir, ['push', '-q', '-u', 'origin', 'mine']);
      expect((await requestFor(flow, repo, 'mine')).lostCommits, 0);
    });

    test('a stale tracking ref is not a copy', () async {
      await branch('mine');
      await git(dir, ['push', '-q', '-u', 'origin', 'mine']);
      await git(server, ['update-ref', '-d', 'refs/heads/mine']);
      expect(await sha(dir, 'refs/remotes/origin/mine'), isNotEmpty);
      expect((await requestFor(flow, repo, 'mine')).lostCommits, 2);

      final tips = await flow.inspector.readTips(repo);
      final gone = await flow.inspector.inspectServer(
        repo,
        'origin/mine',
        tips,
      );
      expect(gone.exists, isFalse);
    });

    test('a server that does not answer is no copy either', () async {
      await branch('mine');
      await git(dir, ['push', '-q', '-u', 'origin', 'mine']);
      await git(dir, ['remote', 'set-url', 'origin', '$server-missing']);
      expect((await requestFor(flow, repo, 'mine')).lostCommits, 2);
      final tips = await flow.inspector.readTips(repo);
      expect(tips.silentServers, ['origin']);
    });

    test('a branch only the server has, never fetched', () async {
      final other = p.join(parent.path, 'other');
      await git(parent.path, ['clone', '-q', server, other]);
      await git(other, ['config', 'user.name', 'Other']);
      await git(other, ['config', 'user.email', 'other@example.com']);
      final tip = await commit(other, {'theirs.txt': 'theirs\n'});
      await git(other, ['push', '-q', 'origin', 'HEAD:theirs']);

      final request = await requestFor(
        flow,
        repo,
        'origin/theirs',
        remote: true,
        forceBranch: true,
      );
      expect(request.sha, tip);
      expect(request.lostCommits, 1);
      expect(
        await git(dir, ['for-each-ref', 'refs/remotes/origin/theirs']),
        isEmpty,
      );

      final results = await flow.deleteMany(repo, [
        request,
      ], deleteRemote: deleteRemote);
      expect(results.single.error, isNull);
      expect(await git(server, ['branch', '--list', 'theirs']), isEmpty);
      final point = switch (await points.list(repo)) {
        GitSuccess(:final value) => value.single,
        GitFailure(:final message) => fail(message),
      };
      expect(point.serverBranches, {'origin/theirs': tip});
      await git(dir, ['gc', '-q', '--prune=now']);
      await write_
          .restoreRemoteBranch(repo, 'origin/theirs', sha: tip)
          .drain<void>();
      expect(await sha(server, 'refs/heads/theirs'), tip);
      await expectLater(
        write_
            .restoreRemoteBranch(repo, 'origin/theirs', sha: tip)
            .drain<void>(),
        completes,
        reason: 'already there at the same commit',
      );
    });

    test('two branches with the same commits', () async {
      final tip = await branch('one');
      await git(dir, ['branch', 'two', tip]);
      final one = await requestFor(flow, repo, 'one');
      final two = await requestFor(flow, repo, 'two');
      expect([one.lostCommits, two.lostCommits], [0, 0]);
      final tips = await flow.inspector.readTips(repo);
      expect(await flow.lostCommits(repo, tips, [one, two]), 2);

      final results = await flow.deleteMany(repo, [one, two]);
      expect(results.map((r) => r.needsForce), [true, true]);
      expect(await git(dir, ['branch', '--list', 'one', 'two']), isNotEmpty);
    });

    test('a branch deleted with its worktree', () async {
      final path = await worktree('side');
      await commit(path, {'s.txt': 'side\n'});
      final request = await requestFor(
        flow,
        repo,
        'side',
        removeWorktree: true,
      );
      expect(request.lostCommits, 1);
      expect(
        (await flow.deleteMany(repo, [request])).single.needsForce,
        isTrue,
      );
      expect(exists(path, 's.txt'), isTrue);
    });

    test('a worktree lists ignored files and its detached commits', () async {
      final path = await worktree('side');
      write(path, '.gitignore', '*.log\nbuild/\n');
      await git(path, ['add', '.gitignore']);
      await git(path, ['commit', '-q', '-m', 'ignore']);
      await git(path, ['checkout', '-q', '--detach']);
      await commit(path, {'d.txt': 'detached\n'});
      write(path, 'debug.log', 'ignored\n');
      write(path, 'build/out.bin', 'ignored\n');

      final status = (await flow.inspector.inspectWorktree(repo, path))!;
      expect(status.ignored, unorderedEquals(['build/', 'debug.log']));
      expect(status.dirty, isFalse);
      final tips = await flow.inspector.readTips(repo);
      final request = BranchDeleteRequest.worktree(status);
      expect(await flow.lostCommits(repo, tips, [request]), 1);
      final refused = await flow.deleteMany(repo, [request]);
      expect(refused.single.needsForce, isTrue);
      expect(exists(path, 'd.txt'), isTrue);
    });
  });

  group('nothing is deleted when', () {
    late String path;
    late BranchDeleteRequest side;
    late BranchDeleteRequest plain;

    setUp(() async {
      path = await worktree('side');
      write(path, 'file_0.txt', 'dirty\n');
      await git(dir, ['branch', 'plain']);
      side = await requestFor(
        flow,
        repo,
        'side',
        removeWorktree: true,
        forceWorktree: true,
        forceBranch: true,
      );
      plain = await requestFor(flow, repo, 'plain');
    });

    Future<void> nothingDeleted(String named) async {
      final before = await stateOf(dir);
      final files = bytesOf(path);
      final results = await flow.deleteMany(repo, [plain, side]);
      expect(results.map((r) => r.changed), [true, true]);
      expect(results.first.error, contains(named));
      expect(await stateOf(dir), before);
      expect(bytesOf(path), files);
    }

    test('the branch moved', () async {
      await commit(path, {'more.txt': 'more\n'});
      await nothingDeleted('side');
    });

    test('the worktree switched to another branch', () async {
      await git(path, ['checkout', '-q', '-b', 'elsewhere']);
      await nothingDeleted('worktree');
    });

    test('a dirty file has other bytes of the same length', () async {
      write(path, 'file_0.txt', 'DIRTY\n');
      await nothingDeleted('worktree');
    });

    test('the server branch moved', () async {
      await branch('shared');
      await git(dir, ['push', '-q', 'origin', 'shared']);
      final request = await requestFor(
        flow,
        repo,
        'origin/shared',
        remote: true,
      );
      final moved = await sha(dir, 'master');
      await git(server, ['update-ref', 'refs/heads/shared', moved]);
      final results = await flow.deleteMany(repo, [
        plain,
        request,
      ], deleteRemote: deleteRemote);
      expect(results.first.error, contains('origin/shared on the server'));
      expect(await sha(dir, 'plain'), isNotEmpty);
      // Even without the check above, the push itself names the commit.
      expect(await deleteRemote('origin/shared', request.sha!), isNotNull);
      expect(await sha(server, 'refs/heads/shared'), moved);
    });
  });

  test(
    'a failure after the branch says what was done, and is undone',
    () async {
      final path = await worktree('side');
      final tip = await commit(path, {'s.txt': 'side\n'});
      write(path, 'untracked.txt', 'only here\n');
      final before = await stateOf(path);
      flow = flowWith(_StuckWorktrees());
      final results = await flow.deleteMany(repo, [
        await requestFor(
          flow,
          repo,
          'side',
          removeWorktree: true,
          forceWorktree: true,
          forceBranch: true,
        ),
      ]);
      expect(
        results.single.error,
        allOf(
          contains('The branch was deleted'),
          contains('not removed: folder'),
        ),
      );
      expect(await git(dir, ['branch', '--list', 'side']), isEmpty);

      final point = switch (await points.list(repo)) {
        GitSuccess(:final value) => value.single.id,
        GitFailure(:final message) => fail(message),
      };
      expect(await points.restore(repo, point), isA<GitSuccess<String>>());
      expect(await sha(dir, 'side'), tip);
      expect(await stateOf(path), before);
    },
  );

  test('a worktree that switched meanwhile keeps its new branch', () async {
    final path = await worktree('first');
    final shown = await sha(dir, 'first');
    await git(path, ['checkout', '-q', '-b', 'second']);
    await commit(path, {'second.txt': '2\n'});
    final result = await write_.deleteBranchAt(
      repo,
      'first',
      shown,
      worktree: path,
    );
    expect(result, isA<GitFailure<void>>());
    expect(
      (await git(path, ['symbolic-ref', 'HEAD'])).trim(),
      'refs/heads/second',
    );
    expect(await sha(dir, 'first'), shown);
  });

  test('a missing worktree is cleared without touching another', () async {
    final gone = await worktree('gone');
    final other = await worktree('other');
    Directory(gone).deleteSync(recursive: true);
    Directory(other).deleteSync(recursive: true);
    final status = (await flow.inspector.inspectWorktree(repo, gone))!;
    expect(status.missing, isTrue);
    final results = await flow.deleteMany(repo, [
      BranchDeleteRequest.worktree(status),
    ]);
    expect(results.single.error, isNull);
    final left = await git(dir, ['worktree', 'list', '--porcelain']);
    expect(left, isNot(contains('branch refs/heads/gone')));
    expect(left, contains('branch refs/heads/other'));
    expect(await sha(dir, 'gone'), isNotEmpty);
  });

  test('a worktree with submodules is refused', () async {
    final outer = await RepoFixture.withSubmodule();
    addTearDown(outer.dispose);
    final path = p.join(parent.path, 'with-sub');
    await git(outer.path, ['worktree', 'add', '-q', '-b', 'sub', path]);
    await git(path, [
      '-c',
      'protocol.file.allow=always',
      'submodule',
      'update',
      '-q',
      '--init',
    ]);
    final outerRepo = RepoLocation(const RepoId('outer'), outer.path, 'outer');
    final results = await flow.deleteMany(outerRepo, [
      await requestFor(
        flow,
        outerRepo,
        'sub',
        removeWorktree: true,
        forceWorktree: true,
        forceBranch: true,
      ),
    ]);
    expect(results.single.error, contains('submodules'));
    expect(exists(path, 'sub/inner.txt'), isTrue);
  });
}
