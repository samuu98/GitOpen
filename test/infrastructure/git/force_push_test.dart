@Timeout(Duration(minutes: 4))
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/git_actions_service.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/git_write_operations.dart';

import '../../_helpers/git_sandbox.dart';
import '../../_helpers/remote_sandbox.dart';

void main() {
  late RemoteSandbox box;
  late String base;

  setUp(() async {
    box = await RemoteSandbox.create();
    base = await sha(box.dir, 'HEAD');
  });
  tearDown(() => box.dispose());

  Future<ForcePushTarget> confirmed() async =>
      (await box.service.resolveForcePush(box.repo)
              as GitSuccess<ForcePushTarget>)
          .value;

  Future<ActionResult> push(ForcePushTarget target) => box.service.forcePush(
    box.repo,
    target,
    prompt: NoPrompt(),
    progress: box.sink,
  );

  Future<String> onServer(String branch) => sha(box.server, branch);

  test('an amended commit replaces the one on the server', () async {
    await commit(box.dir, {'a.txt': '1\n'});
    await git(box.dir, ['push', '-q', 'origin', 'HEAD:refs/heads/topic']);
    await git(box.dir, ['fetch', '-q', 'origin']);
    await git(box.dir, ['branch', '-q', '-u', 'origin/topic']);
    await git(box.dir, ['config', 'push.default', 'upstream']);
    final old = await onServer('topic');
    await git(box.dir, ['commit', '-q', '--amend', '-m', 'amended']);

    final target = await confirmed();
    expect(
      (target.branch, target.remote, target.destination, target.expected),
      ('master', 'origin', 'topic', old),
    );
    expect(target.urls, [box.server]);
    expect((await push(target)).outcome, ActionOutcome.success);
    expect(await onServer('topic'), await sha(box.dir, 'HEAD'));
    expect(await onServer('master'), base);
  });

  test('nothing is pushed when the confirmed target changed', () async {
    await commit(box.dir, {'a.txt': '1\n'});
    await git(box.dir, ['branch', '-q', 'other', base]);
    final target = await confirmed();

    Future<void> refused() async {
      final result = await push(target);
      expect(result.outcome, ActionOutcome.failed);
      expect(result.message, contains('Nothing was pushed'));
      expect(await onServer('master'), base);
    }

    await git(box.dir, ['switch', '-q', 'other']);
    await refused();
    await git(box.dir, ['switch', '-q', 'master']);
    for (final (key, value) in [
      ('remote.pushDefault', box.colleague),
      ('remote.origin.pushurl', box.colleague),
      ('remote.origin.push', 'refs/heads/*:refs/heads/copy/*'),
    ]) {
      await git(box.dir, ['config', key, value]);
      await refused();
      await git(box.dir, ['config', '--unset', key]);
    }
    expect(box.sink.operations, isEmpty);
    expect((await push(target)).outcome, ActionOutcome.success);
  });

  test("a colleague's commits are not deleted, fetched or not", () async {
    await commit(box.dir, {'a.txt': '1\n'});
    final theirs = await box.onServer('refs/heads/master', base, {
      'b.txt': '2\n',
    });

    // Not fetched: the server itself refuses.
    expect((await push(await confirmed())).outcome, ActionOutcome.failed);
    expect(
      box.sink.operations.single.errorMessage,
      contains('nothing was pushed'),
    );
    expect(await onServer('master'), theirs);

    await git(box.dir, ['fetch', '-q', 'origin']);
    final result = await push(await confirmed());
    expect(result.outcome, ActionOutcome.failed);
    expect(result.message, contains('1 commit(s)'));
    expect(await onServer('master'), theirs);

    // Integrated, then dropped on purpose.
    await git(box.dir, ['merge', '-q', '--no-edit', 'origin/master']);
    await git(box.dir, ['reset', '-q', '--hard', 'HEAD~1']);
    expect((await push(await confirmed())).outcome, ActionOutcome.success);
    expect(await onServer('master'), await sha(box.dir, 'HEAD'));
  });

  test('a branch the server is not known to have is only created', () async {
    await git(box.dir, ['switch', '-q', '-c', 'fresh']);
    final made = await commit(box.dir, {'a.txt': '1\n'});
    await box.onServer('refs/heads/fresh', base, {'b.txt': '2\n'});

    final target = await confirmed();
    expect((target.expected, target.hasUpstream), (null, false));
    expect((await push(target)).outcome, ActionOutcome.failed);
    expect(await onServer('fresh'), isNot(made));

    await git(box.server, ['update-ref', '-d', 'refs/heads/fresh']);
    expect((await push(target)).outcome, ActionOutcome.success);
    expect(await onServer('fresh'), made);
    expect(
      (await git(box.dir, ['rev-parse', '--abbrev-ref', '@{u}'])).trim(),
      'origin/fresh',
    );
  });
}
