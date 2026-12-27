@Timeout(Duration(minutes: 4))
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/git_actions_service.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/git/restore_points.dart';
import 'package:gitopen/application/operations/running_operation.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:path/path.dart' as p;

import '../../_helpers/git_sandbox.dart';
import '../../_helpers/remote_sandbox.dart';

const _master = 'refs/heads/master';

void main() {
  late RemoteSandbox box;
  late String base;

  setUp(() async {
    box = await RemoteSandbox.create();
    base = await sha(box.dir, 'HEAD');
  });
  tearDown(() => box.dispose());

  Future<ActionResult> pull(PullStrategy strategy) => box.service.pull(
    box.repo,
    strategy,
    prompt: NoPrompt(),
    progress: box.sink,
  );

  Future<List<RestorePoint>> saved() async =>
      (await box.points.list(box.repo) as GitSuccess<List<RestorePoint>>).value;

  test(
    'a rewritten upstream skips an equivalent change edited later',
    () async {
      await commit(box.dir, {'old.txt': '1\n'}, 'old');
      await git(box.dir, ['push', '-q', 'origin', 'master']);
      await commit(box.dir, {'same.txt': '1\n'}, 'mine');
      await commit(box.dir, {'own.txt': '2\n'}, 'keep');
      final first = await box.onServer(_master, base, {'same.txt': '1\n'});
      await box.onServer(_master, first, {'same.txt': '2\n'});
      await git(box.dir, ['fetch', '-q', 'origin']);
      int? incoming;
      final result = await box.service.pull(
        box.repo,
        PullStrategy.merge,
        prompt: NoPrompt(),
        progress: box.sink,
        chooseRewrite: (_, count) async {
          incoming = count;
          return PullStrategy.rebase;
        },
      );
      expect(incoming, 2);
      expect(result.outcome, ActionOutcome.success);
      expect(read(box.dir, 'same.txt'), '2\n');
      expect(read(box.dir, 'own.txt'), '2\n');
      expect(exists(box.dir, 'old.txt'), isFalse);
      expect(
        (await git(box.dir, [
          'log',
          '--format=%s',
          'origin/master..HEAD',
        ])).trim(),
        'keep',
      );
    },
  );

  test('a rewrite of what was never pulled here asks nothing', () async {
    await box.onServer(_master, base, {'old.txt': 'old\n'});
    await git(box.dir, ['fetch', '-q', 'origin']);
    await box.onServer(_master, base, {'other.txt': 'new\n'});
    final result = await box.service.pull(
      box.repo,
      PullStrategy.merge,
      prompt: NoPrompt(),
      progress: box.sink,
      chooseRewrite: (_, _) => fail('The branch has nothing old'),
    );
    expect(result.outcome, ActionOutcome.success);
    expect(exists(box.dir, 'old.txt'), isFalse);
    expect(read(box.dir, 'other.txt'), 'new\n');
  });

  test('a rewrite can be left alone', () async {
    await commit(box.dir, {'old.txt': 'old\n'});
    await git(box.dir, ['push', '-q', 'origin', 'master']);
    final mine = await sha(box.dir, 'HEAD');
    await box.onServer(_master, base, {'other.txt': 'new\n'});
    final result = await box.service.pull(
      box.repo,
      PullStrategy.merge,
      prompt: NoPrompt(),
      progress: box.sink,
      chooseRewrite: (_, count) async {
        expect(count, 1);
        return null;
      },
    );
    expect(result.outcome, ActionOutcome.failed);
    expect(await sha(box.dir, 'HEAD'), mine);
    expect(await saved(), isEmpty);
  });

  test('work set aside for a pull that git refuses comes back', () async {
    write(box.dir, 'file_0.txt', 'mine\n');
    write(box.dir, 'new file.txt', 'mine\n');
    await box.onServer(_master, base, {
      'file_0.txt': 'theirs\n',
      'new file.txt': 'theirs\n',
    });
    final result = await box.service.pull(
      box.repo,
      PullStrategy.merge,
      prompt: NoPrompt(),
      progress: box.sink,
      askToStash: (_) async => true,
    );
    expect(result.outcome, ActionOutcome.failed);
    expect(await sha(box.dir, 'HEAD'), base);
    expect(read(box.dir, 'file_0.txt'), 'mine\n');
    expect(read(box.dir, 'new file.txt'), 'mine\n');
    expect((await git(box.dir, ['stash', 'list'])).trim(), isEmpty);
  });

  test('a missing tracking ref is no evidence of a rewrite', () async {
    await git(box.dir, ['update-ref', '-d', 'refs/remotes/origin/master']);
    await commit(box.dir, {'mine.txt': 'local\n'});
    await box.onServer(_master, base, {'other.txt': 'new\n'});
    final result = await box.service.pull(
      box.repo,
      PullStrategy.merge,
      prompt: NoPrompt(),
      progress: box.sink,
      chooseRewrite: (_, _) => fail('There is no earlier tip'),
    );
    expect(result.outcome, ActionOutcome.success);
    expect(read(box.dir, 'mine.txt'), 'local\n');
    expect(read(box.dir, 'other.txt'), 'new\n');
  });

  test('a server advance after the last fetch rejects the push', () async {
    await box.onServer(_master, base, {'other.txt': 'remote\n'});
    await commit(box.dir, {'mine.txt': 'local\n'});
    final result = await box.service.push(
      box.repo,
      prompt: NoPrompt(),
      progress: box.sink,
    );
    expect(result.pushRejected, isTrue);
  });

  test(
    'pull after push uses the selected remote and guards the branch',
    () async {
      await git(box.dir, ['remote', 'add', 'backup', box.server]);
      final other = await box.onServer(_master, base, {
        'other.txt': 'remote\n',
      });
      await git(box.dir, ['fetch', '-q', 'backup']);
      await git(box.dir, ['branch', '--unset-upstream']);
      final target =
          (await box.service.resolveForcePush(
                    box.repo,
                    branch: 'master',
                    to: 'backup',
                  )
                  as GitSuccess<ForcePushTarget>)
              .value;
      expect(target.remote, 'backup');
      expect(target.expected, other);
      expect(
        await box.ops.checkForcePush(box.repo, target),
        isA<GitSuccess<UnknownCommits?>>(),
      );
      Future<ActionResult> recover() => box.service.pull(
        box.repo,
        PullStrategy.merge,
        from: (branch: target.branch, remote: target.remote, ref: target.ref),
        prompt: NoPrompt(),
        progress: box.sink,
      );
      await git(box.dir, ['switch', '-q', '-c', 'another']);
      expect((await recover()).outcome, ActionOutcome.failed);
      expect(await sha(box.dir, 'HEAD'), base);
      await git(box.dir, ['switch', '-q', 'master']);
      expect((await recover()).outcome, ActionOutcome.success);
      expect(await sha(box.dir, 'HEAD'), other);
    },
  );

  test('a blocked pull names and preserves new files', () async {
    write(box.dir, 'new file.txt', 'mine\n');
    await box.onServer(_master, base, {'new file.txt': 'theirs\n'});
    final result = await pull(PullStrategy.merge);
    expect(result.outcome, ActionOutcome.failed);
    expect(result.message, contains('new file.txt'));
    expect(read(box.dir, 'new file.txt'), 'mine\n');
    expect(await sha(box.dir, 'HEAD'), base);
    expect((await git(box.dir, ['stash', 'list'])).trim(), isEmpty);
  });

  test('work gone before the stash stops the pull', () async {
    write(box.dir, 'file_0.txt', 'mine\n');
    await box.onServer(_master, base, {'file_0.txt': 'theirs\n'});
    final result = await box.service.pull(
      box.repo,
      PullStrategy.merge,
      prompt: NoPrompt(),
      progress: box.sink,
      askToStash: (_) async {
        await git(box.dir, ['restore', 'file_0.txt']);
        return true;
      },
    );
    expect(result.outcome, ActionOutcome.failed);
    expect(result.message, contains('Nothing was stashed'));
    expect(await sha(box.dir, 'HEAD'), base);
  });

  test('a blocked pull keeps conflicting work in Stashes', () async {
    write(box.dir, 'file_0.txt', 'mine\n');
    final remote = await box.onServer(_master, base, {
      'file_0.txt': 'theirs\n',
    });
    final result = await box.service.pull(
      box.repo,
      PullStrategy.merge,
      prompt: NoPrompt(),
      progress: box.sink,
      chooseRewrite: (_, _) => fail('The upstream only advanced'),
      askToStash: (paths) async {
        expect(paths, contains('file_0.txt'));
        return true;
      },
    );
    expect(await sha(box.dir, 'HEAD'), remote);
    expect(result.outcome, ActionOutcome.conflict);
    expect(result.message, contains('Stashes'));
    expect(result.message, contains('file_0.txt'));
    expect(await git(box.dir, ['show', 'stash:file_0.txt']), 'mine\n');
    expect((await saved()).first.action, contains('Pull'));
  });

  test('a blocked pull restores staged work and can be undone', () async {
    write(box.dir, 'file_0.txt', 'staged\n');
    await git(box.dir, ['add', 'file_0.txt']);
    await box.onServer(_master, base, {'new.txt': 'theirs\n'});
    final result = await box.service.pull(
      box.repo,
      PullStrategy.rebase,
      prompt: NoPrompt(),
      progress: box.sink,
      askToStash: (_) async => true,
    );
    expect(result.outcome, ActionOutcome.success, reason: result.message);
    expect(await git(box.dir, ['show', ':file_0.txt']), 'staged\n');
    expect(await git(box.dir, ['stash', 'list']), isEmpty);
    expect(exists(box.dir, 'new.txt'), isTrue);
    expect(
      await box.points.restore(box.repo, (await saved()).first.id),
      isA<GitSuccess<String>>(),
    );
    expect(await sha(box.dir, 'HEAD'), base);
    expect(exists(box.dir, 'new.txt'), isFalse);
    expect(read(box.dir, 'file_0.txt'), 'staged\n');
  });

  test('a rebase leaves out the commits the server dropped', () async {
    await commit(box.dir, {'dropped.txt': '1\n'}, 'dropped');
    await git(box.dir, ['push', '-q', 'origin', 'master']);
    final own = await commit(box.dir, {'own.txt': '1\n'}, 'own');
    await box.onServer(_master, base, {'new.txt': '1\n'});
    final twin = await box.fixture.copy();
    addTearDown(twin.dispose);

    expect((await pull(PullStrategy.rebase)).message, isNull);
    await git(twin.path, ['pull', '-q', '--rebase']);
    const history = ['log', '--format=%s %T'];
    expect(await git(box.dir, history), await git(twin.path, history));
    expect(exists(box.dir, 'dropped.txt'), isFalse);
    expect(exists(box.dir, 'own.txt'), isTrue);

    expect(await git(box.dir, ['for-each-ref', 'refs/gitopen/pull']), isEmpty);
    final undone = await box.points.restore(box.repo, (await saved()).first.id);
    expect(undone, isA<GitSuccess<String>>());
    expect(await sha(box.dir, 'HEAD'), own);
  });

  test('an undo puts back every branch a rebase moved', () async {
    await git(box.dir, ['config', 'rebase.updateRefs', 'true']);
    final first = await commit(box.dir, {'one.txt': '1\n'}, 'one');
    await git(box.dir, ['branch', 'first']);
    final second = await commit(box.dir, {'two.txt': '1\n'}, 'two');
    await box.onServer(_master, base, {'new.txt': '1\n'});

    expect((await pull(PullStrategy.rebase)).message, isNull);
    expect(await sha(box.dir, 'first'), await sha(box.dir, 'master~1'));
    expect(await sha(box.dir, 'first'), isNot(first));
    final undone = await box.points.restore(box.repo, (await saved()).first.id);
    expect(undone, isA<GitSuccess<String>>());
    expect(await sha(box.dir, 'master'), second);
    expect(await sha(box.dir, 'first'), first);
  });

  test('a cancelled fetch changes nothing and says so', () async {
    await box.onServer(_master, base, {'new.txt': '1\n'});
    await box.holdFetch();
    final before = await stateOf(box.dir);

    final running = pull(PullStrategy.merge);
    await box.reached();
    final id = box.sink.cancelable.single.id;
    box.sink.notifier.cancel(id);
    final result = await running;
    expect(result.outcome, ActionOutcome.failed);
    expect(result.message, contains('fetch was stopped'));
    expect(result.severity, MessageSeverity.info);
    expect(box.sink.operations.single.status, OperationStatus.cancelled);

    // Nothing is left that could go on.
    box.release();
    await Future<void>.delayed(const Duration(seconds: 1));
    expect(await stateOf(box.dir), before);
    expect(await sha(box.dir, 'origin/master'), base);
    expect(await saved(), isEmpty);
  });

  test('a branch switched during the fetch gets nothing', () async {
    final theirs = await box.onServer(_master, base, {'new.txt': '1\n'});
    await git(box.dir, ['branch', '-q', 'other']);
    await box.holdFetch();

    final running = pull(PullStrategy.merge);
    await box.reached();
    await git(box.dir, ['switch', '-q', 'other']);
    box.release();
    final result = await running;
    expect(result.outcome, ActionOutcome.failed);
    expect(result.message, contains('Fetched, not integrated'));
    for (final branch in ['master', 'other']) {
      expect(await sha(box.dir, branch), base);
    }
    expect(await sha(box.dir, 'origin/master'), theirs);
    expect(await saved(), isEmpty);
  });

  test('the integration cannot be cancelled', () async {
    final theirs = await box.onServer(_master, base, {'new.txt': '1\n'});
    write(box.dir, '.git/hooks/post-merge', box.gate('exit 0'));
    await git(box.dir, ['config', 'core.fileMode', 'false']);

    final running = pull(PullStrategy.ffOnly);
    await box.reached();
    expect(box.sink.cancelable, isEmpty);
    box.sink.operations.map((op) => op.id).forEach(box.sink.notifier.cancel);
    box.release();
    expect((await running).outcome, ActionOutcome.success);
    expect(await sha(box.dir, 'HEAD'), theirs);
  });

  test('merges like git, and keeps an ignored file in the way', () async {
    write(box.dir, '.git/info/exclude', 'local.cfg\n');
    write(box.dir, 'local.cfg', 'mine\n');
    final own = await commit(box.dir, {'a.txt': 'own\n'});
    final first = await box.onServer(_master, base, {'local.cfg': 'theirs\n'});
    for (final strategy in PullStrategy.values) {
      final result = await pull(strategy);
      expect(result.outcome, ActionOutcome.failed);
      expect(result.message, contains('not integrated'));
      expect(read(box.dir, 'local.cfg'), 'mine\n');
      expect(await sha(box.dir, 'HEAD'), own);
    }

    // The next commit takes the file out again.
    await git(box.colleague, ['rm', '-q', 'local.cfg']);
    final second = await box.onServer(_master, first, {'b.txt': 'theirs\n'});
    expect((await pull(PullStrategy.merge)).message, isNull);
    expect(
      (await git(box.dir, ['log', '-1', '--format=%s'])).trim(),
      "Merge branch 'master' of ${box.server}",
    );
    expect(read(box.dir, 'local.cfg'), 'mine\n');

    await box.onServer(_master, second, {'a.txt': 'theirs\n'});
    final conflict = await pull(PullStrategy.merge);
    expect(conflict.outcome, ActionOutcome.conflict);
    expect(conflict.message, contains('Pull conflict in 1 file.'));
    expect(conflict.message, isNot(contains('git ')));

    // With the resolution on record, git stops with no file in conflict.
    await git(box.dir, ['merge', '--abort']);
    await git(box.dir, ['config', 'rerere.enabled', 'true']);
    await git(box.dir, ['config', 'rerere.autoUpdate', 'true']);
    await pull(PullStrategy.merge);
    write(box.dir, 'a.txt', 'both\n');
    await git(box.dir, ['commit', '-qam', 'merged']);
    await git(box.dir, ['reset', '-q', '--hard', 'HEAD~1']);
    final recorded = await pull(PullStrategy.merge);
    expect(recorded.outcome, ActionOutcome.conflict);
    expect(recorded.message, contains('already resolved'));
  });

  test('a rebase keeps an ignored folder its commits would replace', () async {
    await commit(box.dir, {'build': 'a file\n'}, 'added');
    await git(box.dir, ['rm', '-q', 'build']);
    final own = await commit(box.dir, {'a.txt': 'own\n'}, 'removed');
    write(box.dir, '.git/info/exclude', 'build/\n');
    write(box.dir, 'build/out', 'mine\n');
    await box.onServer(_master, base, {'new.txt': '1\n'});
    final result = await pull(PullStrategy.rebase);
    expect(result.outcome, ActionOutcome.failed);
    expect(result.message, contains('build/'));
    expect(read(box.dir, 'build/out'), 'mine\n');
    expect(await sha(box.dir, 'HEAD'), own);

    expect((await pull(PullStrategy.merge)).message, isNull);
    expect(read(box.dir, 'build/out'), 'mine\n');
  });

  test('an untracked file with changes on the other side is kept', () async {
    base = await commit(box.dir, {'local.cfg': 'shared\n'}, 'tracked');
    await git(box.dir, ['push', '-q', 'origin', 'master']);
    await git(box.colleague, ['fetch', '-q', box.dir, base]);
    write(box.dir, '.git/info/exclude', 'local.cfg\n');

    Future<void> untrack() async {
      await git(box.dir, ['rm', '-q', '--cached', 'local.cfg']);
      await git(box.dir, ['commit', '-q', '-m', 'untracked']);
      write(box.dir, 'local.cfg', 'mine\n');
    }

    Future<void> isKept(PullStrategy strategy) async {
      final own = await sha(box.dir, 'HEAD');
      final result = await pull(strategy);
      expect(result.outcome, ActionOutcome.failed);
      expect(result.message, contains('local.cfg'));
      expect(read(box.dir, 'local.cfg'), 'mine\n');
      expect(await sha(box.dir, 'HEAD'), own);
    }

    // The server changed it.
    await untrack();
    await box.onServer(_master, base, {'local.cfg': 'theirs\n'});
    await isKept(PullStrategy.merge);

    // An own commit did, and the server removed it.
    await git(box.dir, ['reset', '-q', '--hard', base]);
    await commit(box.dir, {'local.cfg': 'own\n'}, 'changed');
    await untrack();
    await git(box.colleague, ['switch', '-q', '--detach', '-f', base]);
    await git(box.colleague, ['rm', '-q', 'local.cfg']);
    await box.onServer(_master, base, {'new.txt': '1\n'});
    await isKept(PullStrategy.rebase);
  });

  for (final (key, values) in [
    ('pull.ff', ['no', '0', 'False']),
    ('pull.ff', ['', 'yes', 'only']),
    ('merge.ff', ['off', 'yes']),
  ]) {
    test('$key $values mean what they mean to git pull', () async {
      await box.onServer(_master, base, {'new.txt': '1\n'});
      final twin = await box.fixture.copy();
      addTearDown(twin.dispose);
      for (final value in values) {
        for (final dir in [box.dir, twin.path]) {
          await git(dir, ['reset', '-q', '--hard', base]);
          await git(dir, ['config', key, value]);
        }
        expect((await pull(PullStrategy.merge)).message, isNull);
        await git(twin.path, ['pull', '-q', '--no-rebase', '--no-edit']);
        const last = ['log', '-1', '--format=%s %P %T'];
        expect(
          await git(box.dir, last),
          await git(twin.path, last),
          reason: '$key=$value',
        );
      }
    });
  }

  test('the first pull into an empty clone works with them', () async {
    final root = box.root.path;
    await git(root, ['init', '-q', '--bare', '-b', 'master', 'new']);
    await git(root, ['clone', '-q', 'new', 'empty']);
    final dir = p.join(root, 'empty');
    final repo = RepoLocation(RepoId.newId(), dir, 'empty');
    await git(box.colleague, [
      'push',
      '-q',
      p.join(root, 'new'),
      'HEAD:$_master',
    ]);
    for (final key in ['pull.ff', 'merge.ff']) {
      await git(dir, ['config', key, 'no']);
      final result = await box.service.pull(
        repo,
        PullStrategy.merge,
        prompt: NoPrompt(),
        progress: box.sink,
      );
      expect(result.message, isNull, reason: key);
      expect(await sha(dir, 'HEAD'), base);
      await git(dir, ['config', '--unset', key]);
      await git(dir, ['update-ref', '-d', 'HEAD']);
      await git(dir, ['rm', '-r', '-q', '--cached', '.']);
      await git(dir, ['clean', '-q', '-f', '-d']);
    }
  });

  test('conflicts git resolved itself still wait for Continue', () async {
    await git(box.dir, ['config', 'rerere.enabled', 'true']);
    await git(box.dir, ['config', 'rerere.autoUpdate', 'true']);
    final own = await commit(box.dir, {'a.txt': 'own\n'}, 'own');
    final theirs = await box.onServer(_master, base, {'a.txt': 'theirs\n'});
    await git(box.dir, ['fetch', '-q', 'origin']);
    await expectLater(git(box.dir, ['merge', '-q', theirs]), throwsStateError);
    write(box.dir, 'a.txt', 'both\n');
    await git(box.dir, ['commit', '-q', '-am', 'resolved']);

    for (final (strategy, goOn) in [
      (PullStrategy.merge, box.service.mergeContinue),
      (PullStrategy.rebase, box.service.rebaseContinue),
    ]) {
      await git(box.dir, ['reset', '-q', '--hard', own]);
      final result = await pull(strategy);
      expect(result.outcome, ActionOutcome.conflict, reason: strategy.name);
      expect(result.message, contains('Continue'));
      expect(await git(box.dir, ['ls-files', '--unmerged']), isEmpty);
      expect(
        await git(box.dir, ['log', '--format=%s', '-1']),
        isNot(contains('Merge')),
      );

      expect((await goOn(box.repo)).message, isNull);
      expect(await git(box.dir, ['status', '--porcelain']), isEmpty);
      expect(await git(box.dir, ['merge-base', 'HEAD', theirs]), '$theirs\n');
      expect(read(box.dir, 'a.txt'), 'both\n');
    }
  });
}
