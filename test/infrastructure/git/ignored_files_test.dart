@Timeout(Duration(minutes: 4))
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/git_actions_service.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/git/merge_outcome.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/infrastructure/git/git_cli_bisect.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';
import 'package:path/path.dart' as p;

import '../../_helpers/git_http_host.dart';
import '../../_helpers/git_sandbox.dart';
import '../../_helpers/history_state.dart';
import '../../_helpers/remote_sandbox.dart';

/// Git fails when it is asked what a move changes.
class _NoDiff extends GitProcessRunner {
  @override
  Future<String> run(
    String workingDir,
    List<String> args, {
    Duration? timeout,
    Future<void>? cancel,
  }) => args.first == 'diff-tree'
      ? throw GitProcessException(args, 128, 'fatal: unreadable')
      : super.run(workingDir, args, timeout: timeout, cancel: cancel);
}

/// No action puts a commit over a file git ignores.
void main() {
  late RemoteSandbox box;
  late String dir;
  late String base;

  setUp(() async {
    box = await RemoteSandbox.create();
    dir = box.dir;
    write(dir, '.git/info/exclude', '*.cfg\nbuild/\n');
    base = await sha(dir, 'HEAD');
  });
  tearDown(() => box.dispose());

  Future<String> add(String path, String content) async {
    write(dir, path, content);
    await git(dir, ['add', '-f', '--', path]);
    await git(dir, ['commit', '-q', '-m', 'add $path']);
    return sha(dir, 'HEAD');
  }

  Future<String> remove(String path) async {
    await git(dir, ['rm', '-q', '--', path]);
    await git(dir, ['commit', '-q', '-m', 'remove $path']);
    return sha(dir, 'HEAD');
  }

  void rename(String path) => File(p.join(dir, path)).renameSync(
    p.join(dir, '$path.away.cfg'),
  );

  /// [action] says that `local.cfg` is in the way, and nothing moves.
  Future<ActionResult> refuses(Future<ActionResult> Function() action) async {
    final before = await stateOf(dir);
    final result = await action();
    expect(result.outcome, ActionOutcome.failed);
    expect(result.message, contains('local.cfg'));
    expect(result.message, contains('Move them away'));
    expect(await stateOf(dir), before);
    return result;
  }

  Future<void> works(
    Future<ActionResult> Function() action, {
    String? says,
  }) async {
    final result = await action();
    expect(result.message, says);
    expect(result.outcome, ActionOutcome.success);
  }

  test('merge and cherry-pick', () async {
    await git(dir, ['switch', '-q', '-c', 'other']);
    final theirs = await add('local.cfg', 'theirs\n');
    await git(dir, ['switch', '-q', 'master']);
    await commit(dir, {'a.txt': 'own\n'});
    write(dir, 'local.cfg', 'mine\n');

    Future<ActionResult> merge(MergeStrategy strategy) =>
        box.service.merge(box.repo, 'refs/heads/other', strategy);
    Future<ActionResult> pick() =>
        box.service.cherryPick(box.repo, CommitSha(theirs));
    for (final strategy in MergeStrategy.values) {
      await refuses(() => merge(strategy));
    }
    await refuses(pick);

    rename('local.cfg');
    await works(pick);
    await works(() => merge(MergeStrategy.defaultStrategy));
    expect(read(dir, 'local.cfg.away.cfg'), 'mine\n');
  });

  test('a revert that brings the file back', () async {
    await add('local.cfg', 'old\n');
    final removed = await remove('local.cfg');
    await commit(dir, {'a.txt': 'own\n'});
    write(dir, 'local.cfg', 'mine\n');
    Future<ActionResult> revert() =>
        box.service.revert(box.repo, CommitSha(removed));
    await refuses(revert);
    rename('local.cfg');
    await works(revert);
    expect(read(dir, 'local.cfg'), 'old\n');
    // The first commit has nothing before it to bring back.
    await works(() => box.service.revert(box.repo, CommitSha(base)));
  });

  test('a file the branch stopped tracking is no reason to refuse', () async {
    base = await add('local.cfg', 'shared\n');
    await git(dir, ['switch', '-q', '-c', 'other']);
    final theirs = await commit(dir, {'b.txt': 'theirs\n'});
    await git(dir, ['switch', '-q', 'master']);
    await remove('local.cfg');
    write(dir, 'local.cfg', 'mine\n');

    // Nothing to replay: git leaves the branch as it is.
    await works(
      () async => box.service.rebase(box.repo, base, await historyOf(box.repo)),
    );
    await works(() => box.service.cherryPick(box.repo, CommitSha(theirs)));
    await works(
      () => box.service.merge(box.repo, 'other', MergeStrategy.noFF),
    );
    // Only the last commit is made again.
    final last = await commit(dir, {'c.txt': 'own\n'}, 'typo');
    await works(
      () async => box.service.rewordCommit(
        box.repo,
        CommitSha(last),
        'fixed',
        await historyOf(box.repo),
      ),
    );
    expect(read(dir, 'local.cfg'), 'mine\n');
  });

  test('a rebase onto a branch with the file', () async {
    await git(dir, ['switch', '-q', '-c', 'other']);
    await add('local.cfg', 'theirs\n');
    await git(dir, ['switch', '-q', 'master']);
    await commit(dir, {'a.txt': 'own\n'});
    write(dir, 'local.cfg', 'mine\n');
    Future<ActionResult> rebase() async => box.service.rebase(
      box.repo,
      'refs/heads/other',
      await historyOf(box.repo),
    );
    await refuses(rebase);
    rename('local.cfg');
    await works(rebase);
  });

  test('a rebase whose own commits write the file on the way', () async {
    await git(dir, ['switch', '-q', '-c', 'other']);
    await commit(dir, {'b.txt': 'theirs\n'});
    await git(dir, ['switch', '-q', 'master']);
    final first = await commit(dir, {'a.txt': 'own\n'}, 'first');
    await add('local.cfg', 'old\n');
    await remove('local.cfg');
    final last = await commit(dir, {'c.txt': 'own\n'}, 'last');
    write(dir, 'local.cfg', 'mine\n');

    final history = await historyOf(box.repo);
    await refuses(() => box.service.rebase(box.repo, 'other', history));
    final typed = await refuses(
      () => box.service.rewordCommit(
        box.repo,
        CommitSha(first),
        'typed by hand',
        history,
      ),
    );
    expect(typed.unapplied.single.text, 'typed by hand');
    await refuses(
      () => box.service.editAtCommit(box.repo, CommitSha(first), history),
    );

    // Those before the first change of the plan are not replayed.
    Future<ActionResult> plan(int changed) async {
      final start = await startFrom(box.repo, base);
      return box.service.interactiveRebase(box.repo, start, [
        for (final (i, commit) in start.commits.indexed)
          RebaseTodoEntry(
            commit,
            i == changed ? RebaseTodoAction.drop : RebaseTodoAction.pick,
          ),
      ]);
    }

    await refuses(() => plan(0));
    expect(await sha(dir, 'HEAD'), last);
    await works(() => plan(3), says: '1 commit rewritten.');
    expect(read(dir, 'local.cfg'), 'mine\n');
  });

  test('a rebase that goes on after a stop', () async {
    await git(dir, ['switch', '-q', '-c', 'other']);
    await commit(dir, {'a.txt': 'theirs\n'});
    await git(dir, ['switch', '-q', 'master']);
    await commit(dir, {'a.txt': 'own\n'}, 'first');
    await add('local.cfg', 'old\n');
    final stopped = await box.service.rebase(
      box.repo,
      'other',
      await historyOf(box.repo),
    );
    expect(stopped.outcome, ActionOutcome.conflict);
    write(dir, 'local.cfg', 'mine\n');
    write(dir, 'a.txt', 'both\n');
    await git(dir, ['add', 'a.txt']);

    for (final step in [box.service.rebaseContinue, box.service.rebaseSkip]) {
      final before = await stateOf(dir);
      final result = await step(box.repo);
      expect(result.outcome, ActionOutcome.failed);
      expect(result.message, contains('local.cfg'));
      expect(await stateOf(dir), before);
    }
    rename('local.cfg');
    await works(() => box.service.rebaseContinue(box.repo));
    expect(read(dir, 'local.cfg'), 'old\n');
  });

  group('a normal action asks git one thing more:', () {
    late IsolatedGitRunner runner;
    setUp(() async {
      runner = box.runner = IsolatedGitRunner(box.root);
      await git(dir, ['switch', '-q', '-c', 'other']);
      await commit(dir, {'b.txt': 'theirs\n', 'shared.txt': 'theirs\n'});
      await git(dir, ['switch', '-q', 'master']);
      await commit(dir, {'a.txt': 'own\n', 'gone.txt': 'own\n'});
      await commit(dir, {'a.txt': 'again\n'});
      await remove('gone.txt');
      write(dir, 'local.cfg', 'mine\n');
    });

    /// The first word of each command after its settings.
    List<String> commands() => [
      for (final args in runner.launched)
        args[[
          for (final (i, arg) in args.indexed)
            if (!arg.startsWith('-') && (i == 0 || args[i - 1] != '-c')) i,
        ].first],
    ];

    for (final (name, action, wanted) in [
      (
        'merge',
        () => box.service.merge(box.repo, 'other', MergeStrategy.noFF),
        ['diff-tree', 'merge', 'rev-parse'],
      ),
      (
        'cherry-pick',
        () async => box.service.cherryPick(
          box.repo,
          CommitSha(await sha(dir, 'other')),
        ),
        ['diff-tree', 'cherry-pick', 'rev-parse'],
      ),
      (
        'revert',
        () async => box.service.revert(
          box.repo,
          CommitSha(await sha(dir, 'HEAD~1')),
        ),
        ['diff-tree', 'revert', 'rev-parse'],
      ),
      (
        'rebase',
        () async =>
            box.service.rebase(box.repo, 'other', await historyOf(box.repo)),
        [
          // Without the check: no second `rev-parse`.
          ...['rev-parse', 'rev-list', 'rev-parse', 'diff-tree'],
          ...['rev-parse', 'rev-parse', 'rebase', 'rev-parse'],
        ],
      ),
    ]) {
      test(name, () async {
        await works(action);
        expect(commands(), wanted);
      });
    }
  });

  group('bisect', () {
    late GitCliBisect bisect;
    setUp(() => bisect = GitCliBisect(GitProcessRunner()));

    Future<void> commits(int from, int to) async {
      for (var i = from; i <= to; i++) {
        await commit(dir, {'n$i.txt': '$i\n'}, 'n$i');
      }
    }

    /// Everything a bisect moves, the marks git keeps of it included.
    Future<Map<String, Object?>> marks() async {
      final log = File(p.join(dir, '.git', 'BISECT_LOG'));
      return {
        ...await stateOf(dir),
        'log': log.existsSync() ? log.readAsStringSync() : null,
        'half': File(p.join(dir, '.git', 'BISECT_HEAD')).existsSync(),
      };
    }

    Future<void> stays(Future<GitResult<void>> Function() step) async {
      final before = await marks();
      final result = await step();
      expect(
        (result as GitFailure<void>).message,
        allOf(contains('local.cfg'), contains('Move or rename')),
      );
      expect(await marks(), before);
    }

    Future<void> goes(Future<GitResult<void>> step) async =>
        expect(await step, isA<GitSuccess<void>>());

    test('does not start over an ignored file', () async {
      await commits(1, 2);
      await add('local.cfg', 'old\n');
      await commits(3, 5);
      await remove('local.cfg');
      await commits(6, 7);
      write(dir, 'local.cfg', 'mine\n');
      await stays(() => bisect.start(box.repo, 'HEAD', base));
      expect(await bisect.state(box.repo), isNull);

      rename('local.cfg');
      await goes(bisect.start(box.repo, 'HEAD', base));
      expect((await bisect.state(box.repo))!.candidate.value, isNot(base));
      expect(read(dir, 'local.cfg'), 'old\n');
      // A second one would lose the first.
      final before = await marks();
      expect(
        await bisect.start(box.repo, 'HEAD', base),
        isA<GitFailure<void>>(),
      );
      expect(await marks(), before);
    });

    test('does not step over one, and keeps what was said so far', () async {
      await add('local.cfg', 'old\n');
      await commits(1, 2);
      await remove('local.cfg');
      await commits(3, 6);
      write(dir, 'local.cfg', 'mine\n');
      await goes(bisect.start(box.repo, 'HEAD', base));
      final candidate = await sha(dir, 'HEAD');
      expect(exists(dir, 'n2.txt'), isTrue);
      await stays(() => bisect.bad(box.repo));
      final state = (await bisect.state(box.repo))!;
      expect(state.candidate.value, candidate);
      expect(state.bad.value, await sha(dir, 'master'));

      rename('local.cfg');
      await goes(bisect.bad(box.repo));
      expect((await bisect.state(box.repo))!.bad.value, candidate);
      expect(read(dir, 'local.cfg'), 'old\n');
      await goes(bisect.reset(box.repo));
      expect(exists(dir, 'local.cfg'), isFalse);
      expect(read(dir, 'local.cfg.away.cfg'), 'mine\n');
    });

    test('does not end over one', () async {
      await commits(1, 6);
      await add('local.cfg', 'newest\n');
      await git(dir, ['tag', 'master', base]);
      await goes(bisect.start(box.repo, 'HEAD', base));
      write(dir, 'local.cfg', 'mine\n');
      await stays(() => bisect.reset(box.repo));

      rename('local.cfg');
      await goes(bisect.reset(box.repo));
      expect(await bisect.state(box.repo), isNull);
      expect(
        (await git(dir, ['symbolic-ref', 'HEAD'])).trim(),
        'refs/heads/master',
      );
      expect(read(dir, 'local.cfg'), 'newest\n');
    });

    test('that git cannot start to move leaves nothing behind', () async {
      await commits(1, 4);
      final before = await marks();
      expect(
        await GitCliBisect(_NoDiff()).start(box.repo, 'HEAD', base),
        isA<GitFailure<void>>(),
      );
      expect(await marks(), before);
      expect(await bisect.state(box.repo), isNull);
    });

    test('that finds the commit at once stays on the branch', () async {
      await commits(1, 1);
      await goes(bisect.start(box.repo, 'HEAD', base));
      final state = (await bisect.state(box.repo))!;
      expect(state.firstBad!.value, await sha(dir, 'master'));
      expect(
        (await git(dir, ['symbolic-ref', 'HEAD'])).trim(),
        'refs/heads/master',
      );
      await goes(bisect.reset(box.repo));
    });
  });
}
