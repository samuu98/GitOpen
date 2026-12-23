@Timeout(Duration(minutes: 4))
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/git_actions_service.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/git/restore_points.dart';
import 'package:gitopen/application/operations/running_operation.dart';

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
    expect(conflict.message, contains('Pull conflict in 1 file(s).'));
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
}
