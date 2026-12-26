@Timeout(Duration(minutes: 4))
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/branch_deletion.dart';
import 'package:gitopen/application/git/branch_deletion_flow.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/git_cli_branch_deletion_inspector.dart';
import 'package:gitopen/infrastructure/git/git_cli_read_operations.dart';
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

  group('merged branches', () {
    test('are those whose commits are in the default branch', () async {
      await branch('unmerged');
      await git(dir, ['push', '-q', '-u', 'origin', 'unmerged']);
      final done = await branch('done');
      await git(dir, ['merge', '-q', '--no-ff', '--no-edit', 'done']);
      // Merged on the server only, and fetched.
      await git(dir, ['push', '-q', 'origin', 'master']);
      await git(dir, ['reset', '-q', '--hard', 'HEAD~1']);

      final main = (await flow.inspector.mainBranch(repo))!;
      expect(main.name, 'master');
      expect(main.serverName, 'origin/master');
      expect(
        await flow.inspector.mergedBranches(repo, main),
        {'master', 'done'},
      );
      final (merged, kept) = (
        await requestFor(flow, repo, 'done'),
        await requestFor(flow, repo, 'unmerged'),
      );
      expect(merged.sha, done);
      expect(await flow.isMerged(repo, main, merged), isTrue);
      expect(await flow.isMerged(repo, main, kept), isFalse);
    });

    test('follow the default branch the server names', () async {
      await git(dir, ['branch', 'trunk']);
      await git(dir, ['push', '-q', 'origin', 'trunk']);
      await git(dir, [
        'symbolic-ref',
        'refs/remotes/origin/HEAD',
        'refs/remotes/origin/trunk',
      ]);
      expect((await flow.inspector.mainBranch(repo))!.name, 'trunk');

      // The server renamed it and nobody told this copy.
      await git(dir, ['branch', '-D', 'trunk']);
      await git(dir, ['update-ref', '-d', 'refs/remotes/origin/trunk']);
      expect((await flow.inspector.mainBranch(repo))!.name, 'master');
    });

    test('with other names it is the current branch', () async {
      await git(dir, ['remote', 'remove', 'origin']);
      await git(dir, ['branch', '-m', 'release']);
      final main = (await flow.inspector.mainBranch(repo))!;
      expect((main.name, main.serverName), ('release', null));
    });
  });

  test('says who else has the commits, the server first', () async {
    await branch('mine');
    await git(dir, ['branch', 'copy', 'mine']);
    await git(dir, ['push', '-q', 'origin', 'mine:backup', 'mine']);
    await git(dir, ['branch', 'behind', 'mine~1']);
    final tips = await flow.inspector.readTips(repo);
    final request = await requestFor(flow, repo, 'mine');
    expect(await flow.holders(repo, tips, request), [
      (name: 'origin/mine', remote: true),
      (name: 'origin/backup', remote: true),
      (name: 'copy', remote: false),
    ]);
  });

  test('the commits only listed branches hold, one check each', () async {
    await branch('low');
    await git(dir, ['checkout', '-q', '-b', 'high', 'low']);
    final top = await commit(dir, {'high.txt': 'high\n'});
    await git(dir, ['checkout', '-q', 'master']);
    final tips = await flow.inspector.readTips(repo);
    final listed = [
      await requestFor(flow, repo, 'low'),
      await requestFor(flow, repo, 'high'),
    ];
    final low = await flow.commitsOnlyIn(repo, tips, listed, listed[0]);
    final high = await flow.commitsOnlyIn(repo, tips, listed, listed[1]);
    expect(low, hasLength(2));
    expect(high.difference(low), {top});
  });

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

  test('the server side of a remote with a slash in its name', () async {
    await branch('mine');
    await git(dir, ['push', '-q', '-u', 'origin', 'mine']);
    await git(dir, ['remote', 'rename', 'origin', 'team/origin']);
    final all = await GitCliReadOperations().getBranches(repo);
    final remotes = await flow.inspector.remotes(repo);
    BranchDeletionTargets targets(String name) => branchDeletionTargets(
      all.singleWhere((branch) => branch.name == name),
      all,
      remotes,
    );
    expect(targets('mine').remoteRef, 'team/origin/mine');
    expect(targets('team/origin/mine').localName, 'mine');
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

  Future<void> undo() async {
    final id = switch (await points.list(repo)) {
      GitSuccess(:final value) => value.first.id,
      GitFailure(:final message) => fail(message),
    };
    final result = await points.restore(repo, id);
    if (result case GitFailure(:final message)) fail(message);
  }

  group('a branch git still needs is refused', () {
    for (final linked in [false, true]) {
      for (final (operation, reason) in [
        ('rebase --merge', 'Being rebased'),
        ('rebase --apply', 'Being rebased'),
        ('bisect', 'Being bisected'),
      ]) {
        final place = linked ? 'a linked' : 'the main';
        test('during a $operation in $place worktree', () async {
          await branch('busy', commits: 3);
          await git(dir, ['branch', 'free', 'busy']);
          final base = await commit(dir, {'busy-0.txt': 'other\n'});
          final at = linked ? p.join(parent.path, 'side') : dir;
          if (linked) {
            await git(dir, ['worktree', 'add', '-q', at, 'busy']);
          } else {
            await git(dir, ['checkout', '-q', 'busy']);
          }
          if (operation == 'bisect') {
            await git(at, ['bisect', 'start', 'busy', 'busy~3']);
          } else {
            await expectLater(
              git(at, [...operation.split(' '), base]),
              throwsStateError,
            );
          }
          final tip = await sha(dir, 'busy');

          final status = await flow.inspector.inspect(repo, 'busy');
          expect(status.inUse, startsWith(reason));
          expect(
            status.inUse,
            endsWith(linked ? 'side' : 'the main worktree'),
          );
          final results = await flow.deleteMany(repo, [
            await requestFor(flow, repo, 'busy', forceBranch: true),
            await requestFor(flow, repo, 'free', forceBranch: true),
          ]);
          expect(results.first.error, startsWith(reason));
          expect(results.last.error, isNull);
          expect(
            await write_.deleteBranchAt(repo, 'busy', tip),
            isA<GitFailure<void>>(),
          );
          expect(await sha(dir, 'busy'), tip);
        });
      }
    }

    test('when a rebase moves it along with another one', () async {
      await branch('first', commits: 1);
      await git(dir, ['checkout', '-q', '-b', 'second', 'first']);
      await commit(dir, {'file_0.txt': 'second\n'});
      await git(dir, ['checkout', '-q', 'master']);
      final base = await commit(dir, {'file_0.txt': 'master\n'});
      await git(dir, ['checkout', '-q', 'second']);
      await expectLater(
        git(dir, ['rebase', '--update-refs', base]),
        throwsStateError,
      );
      final request = await requestFor(flow, repo, 'first', forceBranch: true);
      final results = await flow.deleteMany(repo, [request]);
      expect(results.single.error, startsWith('Being rebased'));
      expect(await sha(dir, 'first'), request.sha);
    });

    test('when HEAD is on it and it is an alias', () async {
      await git(dir, ['symbolic-ref', 'refs/heads/alias', 'refs/heads/master']);
      await git(dir, ['symbolic-ref', 'HEAD', 'refs/heads/alias']);
      final request = await requestFor(flow, repo, 'alias');
      final results = await flow.deleteMany(repo, [request]);
      expect(results.single.error, startsWith('Checked out'));
      expect(
        await write_.deleteBranchAt(repo, 'alias', request.sha!),
        isA<GitFailure<void>>(),
      );
      expect(await sha(dir, 'HEAD'), request.sha);
    });

    test('when HEAD is on an alias in a reftable repository', () async {
      await git(dir, ['symbolic-ref', 'refs/heads/alias', 'refs/heads/master']);
      await git(dir, ['refs', 'migrate', '--ref-format=reftable']);
      final linked = p.join(parent.path, 'side');
      await git(dir, ['worktree', 'add', '-q', '--detach', linked]);
      await git(linked, ['symbolic-ref', 'HEAD', 'refs/heads/alias']);
      expect(
        (await flow.inspector.inspect(repo, 'alias')).inUse,
        allOf(startsWith('Checked out'), endsWith('side')),
      );
      final tip = await sha(dir, 'alias');
      expect(
        await write_.deleteBranchAt(repo, 'alias', tip),
        isA<GitFailure<void>>(),
      );
      await git(linked, ['checkout', '-q', '--detach']);
      await git(dir, ['symbolic-ref', 'HEAD', 'refs/heads/alias']);
      expect(
        (await flow.inspector.inspect(repo, 'alias')).inUse,
        'Checked out in the main worktree',
      );
    });

    for (final (operation, reason) in [
      ('rebase --merge', 'Being rebased'),
      ('rebase --apply', 'Being rebased'),
      ('bisect', 'Being bisected'),
      ('an alias', 'Checked out'),
      ('a checkout', 'Checked out'),
    ]) {
      test(
        'during $operation under a name in another case',
        () async {
          await branch('busy', commits: 3);
          final base = await commit(dir, {'busy-0.txt': 'other\n'});
          if (operation == 'an alias') {
            await git(dir, ['branch', '-m', 'busy', 'other']);
            await git(dir, [
              'symbolic-ref',
              'refs/heads/busy',
              'refs/heads/other',
            ]);
          }
          await git(dir, ['symbolic-ref', 'HEAD', 'refs/heads/Busy']);
          await git(dir, ['reset', '-q', '--hard']);
          if (operation == 'bisect') {
            await git(dir, ['bisect', 'start', 'Busy', 'Busy~3']);
          } else if (operation.startsWith('rebase')) {
            await expectLater(
              git(dir, [...operation.split(' '), base]),
              throwsStateError,
            );
          }
          final request = await requestFor(
            flow,
            repo,
            'busy',
            forceBranch: true,
          );
          final results = await flow.deleteMany(repo, [request]);
          expect(results.single.error, startsWith(reason));
          expect(
            await write_.deleteBranchAt(repo, 'busy', request.sha!),
            isA<GitFailure<void>>(),
          );
          expect(await sha(dir, 'busy'), request.sha);
        },
        skip: ignoresCase() ? false : 'the file system tells case apart',
      );
    }

    for (final operation in ['a checkout', 'a rebase']) {
      test(
        'during $operation in another case that the settings deny',
        () async {
          await git(dir, ['config', 'core.ignorecase', 'false']);
          await branch('busy');
          final base = await commit(dir, {'busy-0.txt': 'other\n'});
          await git(dir, ['switch', '-q', 'Busy']);
          if (operation == 'a rebase') {
            await expectLater(git(dir, ['rebase', base]), throwsStateError);
          }
          final request = await requestFor(
            flow,
            repo,
            'busy',
            forceBranch: true,
          );
          final results = await flow.deleteMany(repo, [request]);
          expect(results.single.error, isNotNull);
          expect(
            await write_.deleteBranchAt(repo, 'busy', request.sha!),
            isA<GitFailure<void>>(),
          );
          expect(await sha(dir, 'busy'), request.sha);
        },
        skip: ignoresCase() ? false : 'the file system tells case apart',
      );
    }

    test('but not for another one of a reftable repository', () async {
      await git(dir, ['refs', 'migrate', '--ref-format=reftable']);
      await git(dir, ['branch', 'busy']);
      await git(dir, ['checkout', '-q', '-b', 'Busy']);
      final request = await requestFor(flow, repo, 'busy');
      expect(request.worktree, isNull);
      final results = await flow.deleteMany(repo, [request]);
      expect(results.single.error, isNull);
      expect(
        await git(dir, ['for-each-ref', '--format=%(refname)', 'refs/heads']),
        'refs/heads/Busy\nrefs/heads/master\n',
      );
    });

    for (final linked in [false, true]) {
      final place = linked ? 'a linked' : 'the main';
      test('when $place worktree takes it during the question', () async {
        final path = await worktree('side');
        await git(path, ['init', '-q', 'nested']);
        await git(dir, ['branch', 'plain']);
        final requests = [
          await requestFor(
            flow,
            repo,
            'side',
            removeWorktree: true,
            forceWorktree: true,
            forceBranch: true,
          ),
          await requestFor(flow, repo, 'plain'),
        ];
        final taken = linked ? p.join(parent.path, 'taken') : dir;
        final results = await flow.deleteMany(
          repo,
          requests,
          confirmUncovered: (files) async {
            await git(
              dir,
              linked
                  ? ['worktree', 'add', '-q', taken, 'plain']
                  : ['checkout', '-q', 'plain'],
            );
            return true;
          },
        );
        expect(results.first.error, isNull);
        expect(results.last.error, startsWith('Checked out in the '));
        expect(await sha(taken, 'HEAD'), requests.last.sha);
      });
    }

    test('unless it goes with its missing worktree', () async {
      final path = await worktree('gone');
      Directory(path).deleteSync(recursive: true);
      final request = await requestFor(
        flow,
        repo,
        'gone',
        removeWorktree: true,
        forceBranch: true,
      );
      final results = await flow.deleteMany(repo, [request]);
      expect(results.single.error, isNull);
      expect(await git(dir, ['branch', '--list', 'gone']), isEmpty);
    });
  });

  group('an alias of a branch', () {
    Future<String> branches() => git(dir, [
      'for-each-ref',
      '--format=%(refname:lstrip=2) %(symref)',
      'refs/heads',
    ]);

    test('is deleted alone, and comes back as an alias', () async {
      final tip = await sha(dir, 'master');
      await git(dir, ['symbolic-ref', 'refs/heads/alias', 'refs/heads/master']);
      await git(dir, ['config', 'branch.alias.description', 'old name']);
      final before = await stateOf(dir);
      final request = await requestFor(flow, repo, 'alias');
      expect(request.lostCommits, 0);
      expect(
        await write_.deleteBranchAt(repo, 'alias', '1' * 40),
        isA<GitFailure<void>>(),
        reason: 'another commit than the one shown',
      );
      expect(await stateOf(dir), before);

      final results = await flow.deleteMany(repo, [request]);
      expect(results.single.error, isNull);
      expect(await branches(), 'master \n');
      expect(await sha(dir, 'HEAD'), tip);

      // The branch behind the alias can move on without blocking the undo.
      await commit(dir, {'later.txt': '1\n'});
      await undo();
      expect(await branches(), 'alias refs/heads/master\nmaster \n');
      expect(
        (await git(dir, ['config', 'branch.alias.description'])).trim(),
        'old name',
      );
      final later = await commit(dir, {'later.txt': '2\n'});
      await undo();
      expect(await branches(), 'master \n');
      expect(await sha(dir, 'master'), later);
    });

    test('is no copy of its commits, and can go with the branch', () async {
      final tip = await branch('mine');
      await git(dir, ['symbolic-ref', 'refs/heads/alias', 'refs/heads/mine']);
      final mine = await requestFor(flow, repo, 'mine', forceBranch: true);
      final alias = await requestFor(flow, repo, 'alias', forceBranch: true);
      expect([mine.lostCommits, alias.lostCommits], [2, 0]);
      final results = await flow.deleteMany(repo, [
        mine,
        BranchDeleteRequest(
          'alias',
          sha: tip,
          lostCommits: 2,
          forceBranch: true,
        ),
      ]);
      expect(results.map((r) => r.error), [null, null]);
      expect(await branches(), 'master \n');
      expect(exists(dir, '.git/refs/heads/alias'), isFalse);

      await undo();
      expect(
        await branches(),
        'alias refs/heads/mine\nmaster \nmine \n',
      );
      expect(await sha(dir, 'alias'), tip);
      await undo();
      expect(await branches(), 'master \n');
      expect(exists(dir, '.git/refs/heads/alias'), isFalse);
    });
  });
}
