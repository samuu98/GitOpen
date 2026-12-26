// Each test runs some thirty git processes.
@Tags(['git'])
@Timeout(Duration(minutes: 4))
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/branch_deletion_flow.dart';
import 'package:gitopen/application/git/branch_preview.dart';
import 'package:gitopen/application/git/branch_stack.dart';
import 'package:gitopen/application/git/git_actions_service.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/lost_work.dart';
import 'package:gitopen/application/git/repo_state_provider.dart';
import 'package:gitopen/application/git/restore_points.dart';
import 'package:gitopen/application/git/stopped_operation.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/git_cli_branch_deletion_inspector.dart';
import 'package:gitopen/infrastructure/git/git_cli_branch_preview_reader.dart';
import 'package:gitopen/infrastructure/git/git_cli_branch_stacks.dart';
import 'package:gitopen/infrastructure/git/git_cli_lost_work.dart';
import 'package:gitopen/infrastructure/git/git_cli_read_operations.dart';
import 'package:gitopen/infrastructure/git/git_cli_restore_points.dart';
import 'package:gitopen/infrastructure/git/git_cli_write_operations.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';
import 'package:gitopen/infrastructure/git/io_git_dir_probe.dart';
import 'package:path/path.dart' as p;

import '../../_helpers/git_sandbox.dart';

final class _CountingRunner extends GitProcessRunner {
  int calls = 0;

  @override
  Future<ProcessResult> capture(
    String workingDir,
    List<String> args, {
    Map<String, String> environment = const {},
    Duration? timeout,
    Future<void>? cancel,
    List<int>? input,
  }) {
    calls++;
    return super.capture(
      workingDir,
      args,
      environment: environment,
      timeout: timeout,
      cancel: cancel,
      input: input,
    );
  }
}

/// Git before 2.41, which does not know the format.
final class _OldGit extends GitProcessRunner {
  @override
  Future<ProcessResult> capture(
    String workingDir,
    List<String> args, {
    Map<String, String> environment = const {},
    Duration? timeout,
    Future<void>? cancel,
    List<int>? input,
  }) async => args.any((arg) => arg.contains('ahead-behind'))
      ? ProcessResult(0, 128, '', 'fatal: unknown field name: ahead-behind')
      : await super.capture(
          workingDir,
          args,
          environment: environment,
          timeout: timeout,
          cancel: cancel,
          input: input,
        );
}

void main() {
  late Directory root;
  late String dir;
  late RepoLocation repo;
  late GitCliRestorePoints points;
  late GitCliBranchStacks stacks;
  late GitActionsService app;

  /// The app as it is after a start: nothing is remembered in memory.
  void startApp() {
    points = GitCliRestorePoints();
    stacks = GitCliBranchStacks();
    app = GitActionsService(
      write: GitCliWriteOperations(points: points),
      restorePoints: points,
      stacks: stacks,
      resolveProfile: (_) async => null,
      errorText: (e) => '$e',
    );
  }

  setUp(() async {
    root = Directory(
      Directory.systemTemp
          .createTempSync('gitopen-stack-')
          .resolveSymbolicLinksSync(),
    );
    dir = p.join(root.path, 'work');
    Directory(dir).createSync();
    await git(dir, ['init', '-q', '-b', 'main']);
    await identify(dir);
    await git(dir, ['config', 'core.autocrlf', 'false']);
    await commit(dir, {'base.txt': 'base\n'}, 'Base');
    repo = RepoLocation(RepoId.newId(), dir, 'work');
    startApp();
  });

  tearDown(() => root.deleteSync(recursive: true));

  Future<void> ok(Future<ActionResult> action) async {
    final result = await action;
    expect(result.outcome, ActionOutcome.success, reason: result.message);
  }

  Future<String?> setting(String branch, [String key = 'parent']) async {
    final result = await Process.run('git', [
      'config',
      '--local',
      '--get-all',
      'branch.$branch.gitopen-$key',
    ], workingDirectory: dir);
    final value = (result.stdout as String).trim();
    return value.isEmpty ? null : value;
  }

  /// `main` <- `a` <- `b` <- `c`, one file and one commit each, then a commit
  /// on `main`. `main` is checked out.
  Future<void> stack() async {
    for (final (name, parent) in [('a', 'main'), ('b', 'a'), ('c', 'b')]) {
      await ok(app.createBranch(repo, name, checkout: true, parent: parent));
      await commit(dir, {'$name.txt': '$name\n'}, 'Add $name');
    }
    await git(dir, ['switch', '-q', 'main']);
    await commit(dir, {'main.txt': 'main\n'}, 'Move main');
  }

  Future<List<String>> log(String range) async => const LineSplitter().convert(
    await git(dir, ['log', '--reverse', '--format=%s', range]),
  );

  Future<Map<String, String>> refs() async => {
    for (final line in const LineSplitter().convert(
      await git(dir, [
        'for-each-ref',
        '--format=%(refname:lstrip=2) %(objectname)',
        'refs/heads',
      ]),
    ))
      line.split(' ').first: line.split(' ').last,
  };

  Future<ActionResult> update(String branch) async =>
      app.updateStack(repo, await stacks.plan(repo, branch));

  Future<StoppedOperation> stopped() async {
    final op = inProgressOpOf(const IoGitDirProbe(), repo);
    return GitCliReadOperations().getStoppedOperation(repo, op);
  }

  Future<ActionResult> step(OperationStep step) async =>
      app.operationStep(repo, await stopped(), step);

  Future<List<RestorePoint>> saved() async =>
      (await points.list(repo) as GitSuccess<List<RestorePoint>>).value;

  bool paused() => exists(dir, '.git/$stackStateFile');

  Future<List<LostWork>> lostWork() async =>
      (await GitCliLostWork(runner: GitProcessRunner()).find(repo).last).work;

  group('parents', () {
    test('a branch remembers the one it was created on', () async {
      await stack();
      expect(await setting('b'), 'a');
      expect(await setting('b', 'base'), await sha(dir, 'a'));
      expect((await stacks.recordedParents(repo)).keys, {'a', 'b', 'c'});
    });

    test('one made in a terminal has none until it is set', () async {
      await git(dir, ['branch', 'made']);
      expect(await stacks.recordedParents(repo), isEmpty);
      await ok(app.setParent(repo, 'made', 'main'));
      expect(await setting('made'), 'main');
      await ok(app.setParent(repo, 'made', null));
      expect(await setting('made'), isNull);
      expect(await setting('made', 'base'), isNull);
    });

    test('a rename follows, and its undo too', () async {
      await stack();
      await ok(app.renameBranch(repo, 'a', 'api'));
      expect(await setting('b'), 'api');
      expect(await setting('api'), 'main');
      final [point, ...] = await saved();
      await ok(app.restorePoint(repo, point.id));
      expect(await setting('b'), 'a');
      expect(await setting('a'), 'main');
    });

    test('a loop is refused, also when the settings hold one', () async {
      await stack();
      final result = await app.setParent(repo, 'a', 'c');
      expect(result.outcome, ActionOutcome.failed);
      expect(result.message, contains('"c" stands on "a"'));
      await git(dir, ['config', 'branch.a.gitopen-parent', 'c']);
      final plan = await stacks.plan(repo, 'c');
      expect(plan.steps, isEmpty);
      expect(plan.refusal, contains('stands on no other branch'));
    });

    test('a missing branch or the branch itself is no parent', () async {
      await stack();
      for (final parent in ['gone', 'a']) {
        final result = await app.setParent(repo, 'a', parent);
        expect(result.outcome, ActionOutcome.failed, reason: parent);
      }
      expect(await setting('a'), 'main');
    });

    group('of the children of a deleted branch', () {
      Future<void> delete(List<String> names) async {
        final tips = await refs();
        final results =
            await BranchDeletionFlow(
              inspector: GitCliBranchDeletionInspector(),
              write: GitCliWriteOperations(points: points),
              restorePoints: points,
              stacks: stacks,
            ).deleteMany(repo, [
              for (final name in names)
                BranchDeleteRequest(
                  name,
                  sha: tips[name],
                  forceBranch: true,
                  lostCommits: 9,
                ),
            ]);
        for (final result in results) {
          expect(result.error, isNull, reason: result.name);
        }
      }

      test('they get its parent, and undo gives it back', () async {
        await stack();
        await delete(['b']);
        expect(await setting('c'), 'a');
        // `b` was not merged: its commit now belongs to `c`.
        expect(await setting('c', 'base'), await sha(dir, 'a'));
        final [point, ...] = await saved();
        await ok(app.restorePoint(repo, point.id));
        expect(await setting('c'), 'b');
        expect(await setting('b'), 'a');
      });

      test('two at once are skipped together', () async {
        await stack();
        await delete(['a', 'b']);
        expect(await setting('c'), 'main');
        await ok(update('c'));
        expect(await log('main..c'), ['Add a', 'Add b', 'Add c']);
      });

      test('after a squash merge only their own commits move', () async {
        await stack();
        await git(dir, ['merge', '-q', '--squash', 'a']);
        await git(dir, ['commit', '-qm', 'Squash a']);
        await delete(['a']);
        expect(await setting('b'), 'main');
        await ok(update('b'));
        expect(await log('main..c'), ['Add b', 'Add c']);
      });

      test('they have none when it had none', () async {
        await stack();
        await git(dir, ['switch', '-q', 'c']);
        await delete(['main']);
        expect(await setting('a'), isNull);
        expect(await setting('b'), 'a');
      });
    });
  });

  group('behind', () {
    Future<Map<String, int?>> behind(GitCliBranchStacks stacks) async {
      final tips = await refs();
      return stacks.behind(
        repo,
        BranchParents(
          await stacks.recordedParents(repo),
          branches: tips.keys.toSet(),
        ),
        {
          for (final MapEntry(:key, :value) in tips.entries)
            key: CommitSha(value),
        },
      );
    }

    test('counts what a branch lacks of its parent', () async {
      await stack();
      await git(dir, ['switch', '-q', 'a']);
      await commit(dir, {'a.txt': 'a1\n'}, 'More a');
      await commit(dir, {'a.txt': 'a2\n'}, 'Even more a');
      expect(await behind(stacks), {'a': 1, 'b': 2});
    });

    test('an old git says which, without a number', () async {
      await stack();
      expect(
        await behind(GitCliBranchStacks(runner: _OldGit())),
        {'a': null},
      );
    });

    test('a thousand branches cost one call for the parents', () async {
      final tip = await sha(dir, 'main');
      final batch = Process.start('git', [
        'update-ref',
        '--stdin',
      ], workingDirectory: dir);
      final process = await batch;
      final config = StringBuffer(read(dir, '.git/config'));
      for (var i = 0; i < 1000; i++) {
        process.stdin.writeln('create refs/heads/team/branch-$i $tip');
        config.write(
          '[branch "team/branch-$i"]\n'
          '\tgitopen-parent = ${i.isEven ? 'main' : 'team/branch-${i - 1}'}\n'
          '\tgitopen-base = $tip\n',
        );
      }
      await process.stdin.close();
      expect(await process.exitCode, 0);
      write(dir, '.git/config', '$config');
      await commit(dir, {'main.txt': 'main\n'}, 'Move main');

      final runner = _CountingRunner();
      final counted = GitCliBranchStacks(runner: runner);
      final clock = Stopwatch()..start();
      final recorded = await counted.recordedParents(repo);
      final parents = clock.elapsedMilliseconds;
      expect(recorded, hasLength(1000));
      expect(runner.calls, 1);

      clock.reset();
      final reads = GitCliReadOperations();
      final locals = await reads.getLocalBranches(repo);
      final branches = clock.elapsedMilliseconds;
      clock.reset();
      final missing = await counted.behind(
        repo,
        BranchParents(recorded, branches: {for (final b in locals) b.name}),
        {for (final b in locals) b.name: b.tipSha!},
      );
      expect(missing, hasLength(500));
      // ignore: avoid_print, the measure is what this test is read for.
      print(
        'MEASURE 1001 branches: list $branches ms, parents $parents ms in 1 '
        'call, behind ${clock.elapsedMilliseconds} ms in ${runner.calls - 1} '
        'calls',
      );
    });
  });

  group('the update', () {
    test('puts every child on the new tip of its parent', () async {
      await stack();
      final result = await update('b');
      expect(result.outcome, ActionOutcome.success, reason: result.message);
      expect(result.moved.keys, ['a', 'b', 'c']);
      expect(result.moved, {...await refs()}..remove('main'));
      expect(await log('main..c'), ['Add a', 'Add b', 'Add c']);
      expect(await log('main..a'), ['Add a']);
      expect(await log('a..b'), ['Add b']);
      expect(await setting('c', 'base'), await sha(dir, 'b'));
      expect((await git(dir, ['branch', '--show-current'])).trim(), 'main');
      expect(paused(), isFalse);
      expect((await stacks.plan(repo, 'b')).steps, isEmpty);
    });

    test('leaves the other branches of the trunk alone', () async {
      await stack();
      await git(dir, ['branch', 'docs', 'main~1']);
      await ok(app.setParent(repo, 'docs', 'main'));
      final docs = await sha(dir, 'docs');
      await ok(update('a'));
      expect(await sha(dir, 'docs'), docs);
    });

    test('moves only the own commits after the parent was amended', () async {
      await stack();
      await git(dir, ['switch', '-q', 'a']);
      write(dir, 'a.txt', 'better\n');
      await git(dir, ['commit', '-qa', '--amend', '-m', 'Better a']);
      await ok(update('b'));
      expect(await log('main..c'), ['Better a', 'Add b', 'Add c']);
      expect(await git(dir, ['show', 'c:a.txt']), 'better\n');
    });

    test('and after it was rebased in a terminal, without a record', () async {
      await stack();
      for (final name in ['a', 'b', 'c']) {
        await git(dir, ['config', '--unset', 'branch.$name.gitopen-base']);
      }
      await git(dir, ['switch', '-q', 'a']);
      await git(dir, ['rebase', '-q', 'main']);
      await commit(dir, {'a.txt': 'a1\n'}, 'More a');
      final plan = await stacks.plan(repo, 'b');
      expect([for (final step in plan.steps) step.branch], ['b', 'c']);
      await ok(app.updateStack(repo, plan));
      expect(await log('main..c'), ['Add a', 'More a', 'Add b', 'Add c']);
    });

    test('and after it was squash merged', () async {
      await stack();
      await git(dir, ['switch', '-q', 'a']);
      await commit(dir, {'a.txt': 'a1\n'}, 'More a');
      await git(dir, ['switch', '-q', 'main']);
      await git(dir, ['merge', '-q', '--squash', 'a']);
      await git(dir, ['commit', '-qm', 'Squash a']);
      await commit(dir, {'a.txt': 'changed since\n'}, 'Go on');
      final plan = await stacks.plan(repo, 'c');
      expect(plan.steps.first.landed, isTrue);
      await ok(app.updateStack(repo, plan));
      expect(await sha(dir, 'a'), await sha(dir, 'main'));
      expect(await log('main..c'), ['Add b', 'Add c']);
      expect(await git(dir, ['show', 'c:a.txt']), 'changed since\n');
    });

    test('keeps the commits of a branch whose merge was undone', () async {
      await git(dir, ['switch', '-q', '-c', 'x']);
      await commit(dir, {'x.txt': 'x\n'}, 'Add x');
      await git(dir, ['switch', '-q', 'main']);
      await git(dir, ['merge', '-q', '--ff-only', 'x']);
      await git(dir, ['reset', '-q', '--hard', 'HEAD~1']);
      await commit(dir, {'main.txt': 'main\n'}, 'Move main');
      await ok(app.setParent(repo, 'x', 'main'));
      await ok(update('x'));
      expect(await log('main..x'), ['Add x']);
    });

    test('keeps commits copied one by one and then taken back', () async {
      await stack();
      await git(dir, ['switch', '-q', 'a']);
      await commit(dir, {'more.txt': 'more\n'}, 'More a');
      await git(dir, ['switch', '-q', 'main']);
      await git(dir, ['cherry-pick', 'a~1', 'a']);
      await git(dir, ['revert', '--no-edit', 'HEAD', 'HEAD~1']);
      await ok(update('a'));
      expect(await log('main..a'), ['Add a', 'More a']);
    });

    for (final (how, land) in [
      ('squash merge', ['merge', '-q', '--squash', 'a']),
      ('copy', ['cherry-pick', '--no-commit', 'a']),
    ]) {
      test('keeps the commits of a branch whose $how was reverted', () async {
        await stack();
        await git(dir, land);
        await git(dir, ['commit', '-qm', 'Land a']);
        await git(dir, ['revert', '--no-edit', 'HEAD']);
        final plan = await stacks.plan(repo, 'c');
        expect(plan.steps.first.landed, isFalse);
        await ok(app.updateStack(repo, plan));
        expect(await log('main..c'), ['Add a', 'Add b', 'Add c']);
        expect(await git(dir, ['show', 'c:a.txt']), 'a\n');
      });
    }

    test('has one restore point, and one undo brings all back', () async {
      await stack();
      await git(dir, ['switch', '-q', 'c']);
      final before = await refs();
      final base = await setting('b', 'base');
      await ok(update('c'));
      expect(exists(dir, 'main.txt'), isTrue);
      final list = await saved();
      final mine = list.where(
        (point) => point.action == 'Update the stack on main',
      );
      expect(mine, hasLength(1));
      await ok(app.restorePoint(repo, mine.single.id));
      expect(await refs(), before);
      expect(await setting('b', 'base'), base);
      expect((await git(dir, ['branch', '--show-current'])).trim(), 'c');
      expect(await git(dir, ['status', '--porcelain']), '');
      expect(exists(dir, 'main.txt'), isFalse);
    });

    test('a detached HEAD stays where it was', () async {
      await stack();
      await git(dir, ['switch', '-q', '--detach', 'b']);
      final head = await sha(dir, 'HEAD');
      await ok(update('b'));
      expect(await sha(dir, 'HEAD'), head);
      expect((await git(dir, ['branch', '--show-current'])).trim(), '');
    });

    test('a stale plan moves nothing', () async {
      await stack();
      final plan = await stacks.plan(repo, 'b');
      await git(dir, ['switch', '-q', 'b']);
      await commit(dir, {'b.txt': 'b1\n'}, 'More b');
      final before = await refs();
      final result = await app.updateStack(repo, plan);
      expect(result.outcome, ActionOutcome.failed);
      expect(result.message, contains('changed after the preview'));
      expect(await refs(), before);
    });
  });

  group('the preview', () {
    Future<List<StackPreview>> foresee(String branch) async {
      final plan = await stacks.plan(repo, branch);
      final before = await git(dir, ['count-objects', '-v']);
      final previews = await GitCliBranchPreviewReader(
        runner: GitProcessRunner(),
        reads: GitCliReadOperations(),
        probe: const IoGitDirProbe(),
      ).foreseeStack(repo, plan).toList();
      expect(await git(dir, ['count-objects', '-v']), before);
      return previews;
    }

    test('tells the commits first, then that all is clean', () async {
      await stack();
      await git(dir, ['update-ref', 'refs/remotes/origin/a', 'a']);
      final [facts, found] = await foresee('b');
      expect(
        [for (final step in facts.steps) step.conflicts],
        everyElement(isA<ConflictsPending>()),
      );
      expect(
        [for (final step in found.steps) step.step.branch],
        [
          'a',
          'b',
          'c',
        ],
      );
      for (final step in found.steps) {
        expect(step.conflicts, isA<NoConflicts>());
        expect(
          [for (final commit in step.commits) commit.summary],
          ['Add ${step.step.branch}'],
        );
      }
      expect([for (final step in found.steps) step.published], [1, 0, 0]);
    });

    test('names the branch that stops, and not the ones on it', () async {
      await stack();
      await git(dir, ['switch', '-q', 'a']);
      write(dir, 'b.txt', 'of a\n');
      await git(dir, ['add', '.']);
      await git(dir, ['commit', '-qm', 'Take b']);
      final [_, found] = await foresee('b');
      final [a, b, c] = found.steps;
      expect(a.conflicts, isA<NoConflicts>());
      expect((b.conflicts as ConflictsExpected).paths, ['b.txt']);
      expect((c.conflicts as ConflictsUnknown).reason, contains('"b"'));
      final result = await update('b');
      expect(result.outcome, ActionOutcome.conflict);
      expect((await stopped()).stack!.branch, 'b');
    });

    test('moves a squash merged branch without its commits', () async {
      await stack();
      await git(dir, ['merge', '-q', '--squash', 'a']);
      await git(dir, ['commit', '-qm', 'Squash a']);
      final [_, found] = await foresee('b');
      expect(found.steps.first.commits, isEmpty);
      expect(
        [for (final step in found.steps) step.conflicts],
        everyElement(isA<NoConflicts>()),
      );
    });
  });

  group('a commit the parent no longer has', () {
    /// `Wrong` is made on `main` by mistake, `x` starts there, `main` goes back
    /// one commit and then on, and `x` has a commit of its own.
    Future<void> wrong() async {
      await commit(dir, {'wrong.txt': 'wrong\n'}, 'Wrong');
      await ok(app.createBranch(repo, 'x', checkout: true, parent: 'main'));
      await git(dir, ['branch', '-qf', 'main', 'main~1']);
      await commit(dir, {'x.txt': 'x\n'}, 'Add x');
      await git(dir, ['switch', '-q', 'main']);
      await commit(dir, {'main.txt': 'main\n'}, 'Move main');
    }

    Future<List<String>> dropped() async => [
      for (final step in (await stacks.plan(repo, 'x')).steps)
        for (final commit in step.dropped) commit.subject,
    ];

    test('goes along with the branch', () async {
      await wrong();
      await ok(app.createBranch(repo, 'y', checkout: true, parent: 'x'));
      await commit(dir, {'y.txt': 'y\n'}, 'Add y');
      expect(await dropped(), ['Wrong']);
      await ok(update('x'));
      expect(await log('main..x'), ['Wrong', 'Add x']);
      expect(await log('x..y'), ['Add y']);
      expect((await stacks.plan(repo, 'x')).steps, isEmpty);
    });

    test('stays behind when it is left out', () async {
      await wrong();
      final plan = await stacks.plan(repo, 'x', keepDropped: false);
      expect(plan.hasDropped, isTrue);
      await ok(app.updateStack(repo, plan));
      expect(await log('main..x'), ['Add x']);
      expect([for (final work in await lostWork()) work.title], ['Wrong']);
    });

    test('waits for the person when it does not fit', () async {
      await wrong();
      // Two commits of a script can have the same second, as an amended one.
      write(dir, 'wrong.txt', 'right\n');
      await git(dir, ['add', 'wrong.txt']);
      await git(dir, ['commit', '-qm', 'Right', '--date=2020-01-01T00:00:00Z']);
      expect(await dropped(), ['Wrong']);
      final stop = await update('x');
      expect(stop.outcome, ActionOutcome.conflict, reason: stop.message);
      write(dir, 'wrong.txt', 'both\n');
      await git(dir, ['add', '-A']);
      await ok(
        app.operationStep(repo, await stopped(), OperationStep.resume),
      );
      expect(await log('main..x'), ['Wrong', 'Add x']);
      expect(
        Directory(p.join(dir, '.git'))
            .listSync()
            .map((file) => p.basename(file.path))
            .where((name) => name.startsWith('gitopen-stack')),
        isEmpty,
      );
    });

    test('is not one another branch has, or the parent in new form', () async {
      await wrong();
      final commit = await sha(dir, 'x~1');
      for (final (ref, expected) in [
        ('refs/heads/safe', <String>[]),
        ('refs/remotes/origin/safe', <String>[]),
        // The next push of the branch replaces it there.
        ('refs/remotes/origin/x', ['Wrong']),
      ]) {
        await git(dir, ['update-ref', ref, commit]);
        expect(await dropped(), expected, reason: ref);
        await git(dir, ['update-ref', '-d', ref]);
      }
      final main = await sha(dir, 'main');
      for (final amend in [
        ['--author=B <b@x>', '--date=2020-01-01T00:00:00Z', '-m', 'Copy'],
        ['-m', 'Better words'],
      ]) {
        await git(dir, ['cherry-pick', commit]);
        if (amend.length == 2) write(dir, 'wrong.txt', 'better\n');
        await git(dir, ['commit', '-qa', '--amend', ...amend]);
        expect(await dropped(), isEmpty, reason: amend.last);
        await git(dir, ['reset', '-q', '--hard', main]);
      }
    });

    test(
      'cannot go along when it is a merge with changes of its own',
      () async {
        await git(dir, ['switch', '-q', '-c', 'other']);
        await commit(dir, {'other.txt': 'other\n'}, 'Other');
        await git(dir, ['switch', '-q', 'main']);
        await git(dir, ['merge', '-q', '--no-ff', '--no-commit', 'other']);
        write(dir, 'other.txt', 'by hand\n');
        await git(dir, ['commit', '-qam', 'Merge by hand']);
        await ok(app.createBranch(repo, 'x', checkout: true, parent: 'main'));
        await git(dir, ['branch', '-qf', 'main', 'main~1']);
        await commit(dir, {'x.txt': 'x\n'}, 'Add x');
        await git(dir, ['switch', '-q', 'main']);
        await commit(dir, {'main.txt': 'main\n'}, 'Move main');
        final plan = await stacks.plan(repo, 'x');
        expect(plan.refusal, contains('cannot keep the merge'));
        await ok(
          app.updateStack(
            repo,
            await stacks.plan(repo, 'x', keepDropped: false),
          ),
        );
        expect(await log('main..x'), ['Add x']);
      },
    );

    test('is in the preview, next to the one without it', () async {
      await wrong();
      final reader = GitCliBranchPreviewReader(
        runner: GitProcessRunner(),
        reads: GitCliReadOperations(),
        probe: const IoGitDirProbe(),
      );
      final previews = await reader
          .foreseeStack(
            repo,
            await stacks.plan(repo, 'x'),
            without: await stacks.plan(repo, 'x', keepDropped: false),
          )
          .toList();
      List<String> subjects(StackPreview preview) => [
        for (final commit in preview.steps.single.commits) commit.summary,
      ];
      expect(previews, hasLength(3));
      expect(subjects(previews.last), ['Wrong', 'Add x']);
      expect(subjects(previews.last.without!), ['Add x']);
      expect(
        [previews.last, previews.last.without!].map(
          (preview) => preview.steps.single.conflicts,
        ),
        everyElement(isA<NoConflicts>()),
      );
    });
  });

  test('a plan git cannot read gives its words alone', () async {
    await stack();
    File(
      p.join(dir, '.git', 'config'),
    ).writeAsStringSync('[broken\n', mode: FileMode.append);
    final plan = await stacks.plan(repo, 'c');
    expect(plan.refusal, startsWith('fatal: bad config line'));
  });

  group('to recover', () {
    test('there is nothing after an update', () async {
      await stack();
      await ok(update('c'));
      expect(await lostWork(), isEmpty);
      await git(dir, ['merge', '-q', 'c']);
      for (final name in ['a', 'b', 'c']) {
        await git(dir, ['branch', '-qD', name]);
      }
      expect(await lostWork(), isEmpty);
    });

    test('there is nothing after a squash merge and its undo', () async {
      await stack();
      await git(dir, ['switch', '-q', 'a']);
      await commit(dir, {'more.txt': 'more\n'}, 'More of a');
      await git(dir, ['switch', '-q', 'main']);
      await git(dir, ['merge', '-q', '--squash', 'a']);
      await git(dir, ['commit', '-qm', 'Squash a']);
      await ok(update('c'));
      expect(await lostWork(), isEmpty);
      final [point, ...] = await saved();
      await ok(app.restorePoint(repo, point.id));
      expect(await lostWork(), isEmpty);
    });

    group('there is a conflict solved by hand', () {
      Future<Set<(String, int)>> commits() async => {
        for (final work in await lostWork())
          if (work.kind != LostKind.files) (work.sha!.value, work.commits),
      };

      /// The update has moved `a`, and `b` with a conflict, and stops at `c`.
      setUp(() async {
        for (final (name, parent) in [('a', 'main'), ('b', 'a'), ('c', 'b')]) {
          await ok(
            app.createBranch(repo, name, checkout: true, parent: parent),
          );
          await commit(dir, {
            name == 'a' ? 'a.txt' : 'base.txt': '$name\n',
          }, 'Add $name');
        }
        await git(dir, ['switch', '-q', 'main']);
        await commit(dir, {'base.txt': 'main\n'}, 'Move main');
        expect((await update('c')).outcome, ActionOutcome.conflict);
        write(dir, 'base.txt', 'b, by hand\n');
        await git(dir, ['add', '-A']);
        final next = await step(OperationStep.resume);
        expect(next.outcome, ActionOutcome.conflict, reason: next.message);
      });

      test('in an update that was aborted', () async {
        final solved = await sha(dir, 'b');
        await ok(step(OperationStep.abort));
        expect(await commits(), {(solved, 1)});
      });

      test('in an update, its undo and its redo', () async {
        final old = await sha(dir, 'c');
        write(dir, 'base.txt', 'c, by hand\n');
        await git(dir, ['add', '-A']);
        await ok(step(OperationStep.resume));
        final solved = await sha(dir, 'c');
        expect(await commits(), {(old, 2)});
        for (final (tip, left) in [(old, solved), (solved, old)]) {
          final point = (await saved()).firstWhere(
            (point) => point.action.endsWith('Update the stack on main'),
          );
          await ok(app.restorePoint(repo, point.id));
          expect(await sha(dir, 'c'), tip);
          expect(await commits(), {(left, 2)});
        }
      });
    });

    for (final (what, bytes, solved) in [
      ('white space', 'b  b\n'.codeUnits, 'b b\n'.codeUnits),
      ('a letter that is not UTF-8', [0xE8, 10], [0xE9, 10]),
      ('a binary file', [0, 1], [0, 2]),
    ]) {
      test('there is a commit that differs in $what', () async {
        File file() => File(p.join(dir, 'b.bin'));
        await ok(app.createBranch(repo, 'b', checkout: true, parent: 'main'));
        file().writeAsBytesSync(bytes);
        await git(dir, ['add', '-A']);
        await git(dir, ['commit', '-qm', 'Add b']);
        await git(dir, ['switch', '-q', 'main']);
        await commit(dir, {'main.txt': 'main\n'}, 'Move main');
        final old = await sha(dir, 'b');
        final first = await sha(dir, 'b~1');
        await ok(update('b'));
        expect(await lostWork(), isEmpty);
        // As a conflict solved by hand leaves it.
        await git(dir, ['switch', '-q', 'b']);
        file().writeAsBytesSync(solved);
        await git(dir, ['commit', '-qa', '--amend', '--no-edit']);
        await git(dir, ['switch', '-q', 'main']);
        final made = await sha(dir, 'b');
        final saving = await points.capture(
          repo,
          'Undo Update the stack on main',
          const RestoreWriteSet(refs: {'refs/heads/b'}),
        );
        await git(dir, ['branch', '-qf', 'b', old]);
        await git(dir, ['config', 'branch.b.gitopen-base', first]);
        await points.complete(
          repo,
          (saving as GitSuccess<RestoreCapture>).value.id!,
        );
        expect(
          [for (final work in await lostWork()) work.sha?.value],
          contains(made),
        );
      });
    }

    test('there is a commit without changes made again', () async {
      await stack();
      await git(dir, ['switch', '-q', 'c']);
      await git(dir, ['commit', '-q', '--allow-empty', '-m', 'Nothing']);
      await git(dir, ['switch', '-q', 'main']);
      final old = await sha(dir, 'c');
      await ok(update('c'));
      expect(await log('b..c'), ['Add c', 'Nothing']);
      final work = (await lostWork()).single;
      expect((work.sha!.value, work.commits), (old, 1));
    });

    test('a commit made after the update is still there', () async {
      await stack();
      await ok(update('c'));
      await git(dir, ['switch', '-q', 'c']);
      await commit(dir, {'c.txt': 'more\n'}, 'More of c');
      await git(dir, ['switch', '-q', 'main']);
      await git(dir, ['branch', '-qD', 'c']);
      final work = (await lostWork()).single;
      expect((work.title, work.reason), ('c', 'Branch deleted'));
      expect(work.message, 'More of c');
    });

    test('a deleted branch comes back to its place in the stack', () async {
      await stack();
      await git(dir, ['config', 'branch.c.description', 'Two\nlines']);
      final base = await setting('c', 'base');
      await BranchDeletionFlow(
        inspector: GitCliBranchDeletionInspector(),
        write: GitCliWriteOperations(points: points),
        restorePoints: points,
        stacks: stacks,
      ).deleteMany(repo, [
        BranchDeleteRequest(
          'c',
          sha: (await refs())['c'],
          forceBranch: true,
          lostCommits: 1,
        ),
      ]);
      expect(await setting('c'), isNull);
      final lost = GitCliLostWork(runner: GitProcessRunner());
      final work = (await lostWork()).single;
      Future<void> bringBack(String name) => ok(
        app.createBranch(
          repo,
          name,
          at: work.sha,
          configure: () => lost.restoreSettings(repo, work, name),
        ),
      );
      await bringBack('c');
      expect(await setting('c'), 'b');
      expect(await setting('c', 'base'), base);
      expect(
        await git(dir, ['config', 'branch.c.description']),
        'Two\nlines\n',
      );

      // Undo takes them away with the branch.
      final [point, ...] = await saved();
      await ok(app.restorePoint(repo, point.id));
      expect(await setting('c'), isNull);

      // What is there now is not changed.
      await git(dir, ['config', 'branch.c.gitopen-parent', 'main']);
      await bringBack('c');
      expect(await setting('c'), 'main');
      expect(await setting('c', 'base'), isNull);
    });
  });

  group('is refused before it starts', () {
    Future<String?> refusal() async {
      final before = await refs();
      final plan = await stacks.plan(repo, 'b');
      expect(plan.canStart, isFalse);
      expect((await app.updateStack(repo, plan)).outcome, ActionOutcome.failed);
      expect(await refs(), before);
      return plan.refusal;
    }

    test('with a child checked out in another worktree', () async {
      await stack();
      await git(dir, ['worktree', 'add', '-q', '../other', 'c']);
      expect(
        await refusal(),
        allOf(contains('"c"'), contains('checked out in')),
      );
    });

    test('with a file git does not track in the way', () async {
      await stack();
      write(dir, 'b.txt', 'mine\n');
      expect(await refusal(), contains('Git does not track b.txt'));
      expect(read(dir, 'b.txt'), 'mine\n');
    });

    test('with an ignored file only a commit on the way has', () async {
      await stack();
      await git(dir, ['switch', '-q', 'b']);
      await commit(dir, {'dist.js': 'built\n'}, 'Track the build');
      await git(dir, ['rm', '-q', 'dist.js']);
      await commit(dir, {'.gitignore': 'dist.js\n'}, 'Ignore the build');
      await git(dir, ['switch', '-q', 'main']);
      write(dir, '.git/info/exclude', 'dist.js\n');
      write(dir, 'dist.js', 'mine\n');
      expect(await refusal(), contains('Git does not track dist.js'));
      expect(read(dir, 'dist.js'), 'mine\n');
      final paths = await stacks.pathsOf(repo, await stacks.plan(repo, 'b'));
      expect((paths as GitSuccess<List<String>>).value, contains('dist.js'));
    });

    test('with uncommitted changes', () async {
      await stack();
      write(dir, 'base.txt', 'edited\n');
      expect(await refusal(), contains('Commit or stash base.txt first'));
    });

    test('with a merge among the own commits of a child', () async {
      await stack();
      await git(dir, ['switch', '-q', '-c', 'side', 'b']);
      await commit(dir, {'side.txt': 'side\n'}, 'Side');
      await git(dir, ['switch', '-q', 'b']);
      await git(dir, ['merge', '-q', '--no-ff', '-m', 'Join', 'side']);
      expect(await refusal(), contains('"b" has the merge'));
    });

    test('with something else in progress', () async {
      await stack();
      write(dir, '.git/MERGE_HEAD', '${await sha(dir, 'a')}\n');
      final plan = await stacks.plan(repo, 'b');
      expect(plan.refusal, contains('in progress'));
    });
  });

  group('with a conflict at the second branch', () {
    late Map<String, String> before;

    setUp(() async {
      for (final (name, parent) in [('a', 'main'), ('b', 'a'), ('c', 'b')]) {
        await ok(app.createBranch(repo, name, checkout: true, parent: parent));
        await commit(dir, {
          '$name.txt': '$name\n',
          if (name == 'b') 'base.txt': 'b\n',
        }, 'Add $name');
      }
      await git(dir, ['switch', '-q', 'main']);
      await commit(dir, {'base.txt': 'main\n'}, 'Move main');
      await git(dir, ['switch', '-q', 'c']);
      before = await refs();
      final result = await update('c');
      expect(result.outcome, ActionOutcome.conflict);
      expect(result.message, contains('stopped at b'));
    });

    test('the ones before are done, the ones after untouched', () async {
      expect(await log('main..a'), ['Add a']);
      final now = await refs();
      expect(now['b'], before['b']);
      expect(now['c'], before['c']);
      final stop = await stopped();
      expect(stop.label, 'Stack update');
      expect(stop.stack!.branches, ['a', 'b', 'c']);
      expect(stop.stack!.branch, 'b');
      expect(stop.steps, contains(OperationStep.abort));
    });

    test('Continue goes on after a restart, with the same point', () async {
      write(dir, 'base.txt', 'both\n');
      await git(dir, ['add', '-A']);
      startApp();
      final result = await step(OperationStep.resume);
      expect(result.outcome, ActionOutcome.success, reason: result.message);
      expect(result.moved.keys, ['a', 'b', 'c']);
      expect(await log('main..c'), ['Add a', 'Add b', 'Add c']);
      expect((await git(dir, ['branch', '--show-current'])).trim(), 'c');
      expect(paused(), isFalse);
      final list = await saved();
      final point = list.firstWhere(
        (point) => point.action == 'Update the stack on main',
      );
      await ok(app.restorePoint(repo, point.id));
      expect(await refs(), before);
      expect(await git(dir, ['status', '--porcelain']), '');
    });

    test('Abort puts back all of them, also after a restart', () async {
      write(dir, 'base.txt', 'half\n');
      startApp();
      final result = await step(OperationStep.abort);
      expect(result.outcome, ActionOutcome.success, reason: result.message);
      expect(await refs(), before);
      expect(await setting('a', 'base'), await sha(dir, 'main~1'));
      expect((await git(dir, ['branch', '--show-current'])).trim(), 'c');
      expect(await git(dir, ['status', '--porcelain']), '');
      expect(paused(), isFalse);
      expect(
        inProgressOpOf(const IoGitDirProbe(), repo),
        InProgressOp.none,
      );
    });

    test('Skip leaves the commit out and goes on', () async {
      final result = await step(OperationStep.skip);
      expect(result.outcome, ActionOutcome.success, reason: result.message);
      expect(await log('main..c'), ['Add a', 'Add c']);
      // The commit left out is all that is lost, next to the files of then.
      expect(
        [
          for (final work in await lostWork())
            if (work.kind != LostKind.files) work.title,
        ],
        ['Add b'],
      );
    });

    test('a rebase finished in a terminal still waits for Continue', () async {
      write(dir, 'base.txt', 'both\n');
      await git(dir, ['add', '-A']);
      await git(dir, ['-c', 'core.editor=true', 'rebase', '--continue']);
      final stop = await stopped();
      expect(stop.op, InProgressOp.rebase);
      expect(stop.stack!.rebasing, isFalse);
      expect(stop.steps, [OperationStep.resume, OperationStep.abort]);
      expect(stop.summary, contains('paused at b'));
      final result = await step(OperationStep.resume);
      expect(result.outcome, ActionOutcome.success, reason: result.message);
      expect(await log('main..c'), ['Add a', 'Add b', 'Add c']);
    });

    test('Abort is refused when a moved branch has a new commit', () async {
      await git(dir, ['rebase', '--abort']);
      await git(dir, ['switch', '-q', 'a']);
      final mine = await commit(dir, {'mine.txt': 'mine\n'}, 'Mine');
      final result = await step(OperationStep.abort);
      expect(result.outcome, ActionOutcome.failed);
      expect(result.message, contains('"a" has changed'));
      expect(await sha(dir, 'a'), mine);
      expect(paused(), isTrue);
    });

    Future<void> finishInTerminal() async {
      write(dir, 'base.txt', 'both\n');
      await git(dir, ['add', '-A']);
      await git(dir, ['-c', 'core.editor=true', 'rebase', '--continue']);
    }

    test('Continue goes on from what an older version noted', () async {
      final place = read(dir, '.git/$stackStateFile');
      expect(place, contains('"kept":[],'));
      write(
        dir,
        '.git/$stackStateFile',
        place.replaceAll('"kept":[],', ''),
      );
      write(dir, 'base.txt', 'both\n');
      await git(dir, ['add', '-A']);
      await ok(step(OperationStep.resume));
      expect(await log('main..c'), ['Add a', 'Add b', 'Add c']);
    });

    test('Abort after a commit in a terminal can be undone', () async {
      await finishInTerminal();
      expect((await stopped()).stack!.added, 0);
      final mine = await commit(dir, {'mine.txt': 'mine\n'}, 'Mine');
      final stop = await stopped();
      expect(stop.stack!.added, 1);
      expect(stop.summary, contains('b has 1 commit that the update did not'));
      final moved = await refs();
      await ok(step(OperationStep.abort));
      expect(await refs(), before);
      expect(exists(dir, 'mine.txt'), isFalse);
      final [point, ...] = await saved();
      await ok(app.restorePoint(repo, point.id));
      expect(await refs(), moved);
      expect(await sha(dir, 'b'), mine);
      expect(read(dir, 'mine.txt'), 'mine\n');
      expect(await git(dir, ['status', '--porcelain']), '');
    });

    test('Abort goes on without a branch renamed in a terminal', () async {
      await git(dir, ['branch', '-m', 'c', 'other']);
      final result = await step(OperationStep.abort);
      expect(result.outcome, ActionOutcome.success, reason: result.message);
      expect(result.message, contains('"c"'));
      expect(
        await refs(),
        {
          ...before,
          'other': before['c'],
        }..remove('c'),
      );
      expect(await sha(dir, 'HEAD'), before['c']);
      expect(paused(), isFalse);
    });

    test('Continue goes on without a branch that was deleted', () async {
      await git(dir, ['branch', '-D', 'c']);
      write(dir, 'base.txt', 'both\n');
      await git(dir, ['add', '-A']);
      final result = await step(OperationStep.resume);
      expect(result.outcome, ActionOutcome.success, reason: result.message);
      expect(result.message, contains('"c"'));
      expect(await log('main..b'), ['Add a', 'Add b']);
      expect(paused(), isFalse);
    });

    test('Continue leaves alone what stood on a renamed branch', () async {
      await finishInTerminal();
      await git(dir, ['branch', '-m', 'b', 'other']);
      final result = await step(OperationStep.resume);
      expect(result.outcome, ActionOutcome.success, reason: result.message);
      expect(result.message, allOf(contains('"b"'), contains('"c"')));
      expect(await sha(dir, 'c'), before['c']);
      expect(paused(), isFalse);
    });

    test('Abort gets out after the stopped branch was put elsewhere', () async {
      await git(dir, ['rebase', '--abort']);
      await git(dir, ['switch', '-q', '--detach']);
      await git(dir, ['branch', '-qf', 'b', 'main~1']);
      expect((await step(OperationStep.resume)).outcome, ActionOutcome.failed);
      final result = await step(OperationStep.abort);
      expect(result.outcome, ActionOutcome.success, reason: result.message);
      expect(result.message, contains('"b"'));
      expect(await sha(dir, 'a'), before['a']);
      expect(await sha(dir, 'b'), await sha(dir, 'main~1'));
      expect(paused(), isFalse);
    });

    test('the app renames and deletes none of its branches', () async {
      final now = await refs();
      final renamed = await app.renameBranch(repo, 'c', 'other');
      expect(renamed.outcome, ActionOutcome.failed);
      expect(renamed.message, contains('Being updated with its stack'));
      final [deleted] =
          await BranchDeletionFlow(
            inspector: GitCliBranchDeletionInspector(),
            write: GitCliWriteOperations(points: points),
            restorePoints: points,
            stacks: stacks,
          ).deleteMany(repo, [
            BranchDeleteRequest(
              'c',
              sha: now['c'],
              forceBranch: true,
              lostCommits: 9,
            ),
          ]);
      expect(deleted.error, contains('Being updated with its stack'));
      expect(await refs(), now);
    });

    test('a record edited by hand is dropped by Abort', () async {
      await git(dir, ['rebase', '--abort']);
      write(dir, '.git/$stackStateFile', '{"version": 1');
      expect(await stacks.place(repo), isNull);
      final result = await step(OperationStep.abort);
      expect(result.message, contains('What the update did is not known'));
      expect(paused(), isFalse);
      expect(
        inProgressOpOf(const IoGitDirProbe(), repo),
        InProgressOp.none,
      );
    });
  });
}
