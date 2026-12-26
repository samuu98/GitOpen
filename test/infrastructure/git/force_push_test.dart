@Timeout(Duration(minutes: 4))
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/git_actions_service.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/git/restore_points.dart';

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

  /// What the second confirmation showed, and its answer.
  final asked = <UnknownCommits>[];
  late Future<bool> Function() answer;
  setUp(() {
    asked.clear();
    answer = () async => false;
  });

  Future<ActionResult> push(ForcePushTarget target) => box.service.forcePush(
    box.repo,
    target,
    confirmUnknown: (commits) {
      asked.add(commits);
      return answer();
    },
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

  test('a branch asked by its name goes without being checked out', () async {
    await git(box.dir, ['switch', '-q', '-c', 'topic']);
    await commit(box.dir, {'a.txt': '1\n'});
    await git(box.dir, ['push', '-q', 'origin', 'topic']);
    await git(box.dir, ['fetch', '-q', 'origin']);
    final old = await onServer('topic');
    await git(box.dir, ['commit', '-q', '--amend', '-m', 'amended']);
    final mine = await sha(box.dir, 'topic');
    await git(box.dir, ['switch', '-q', 'master']);

    Future<ForcePushTarget> named() async =>
        (await box.service.resolveForcePush(box.repo, branch: 'topic')
                as GitSuccess<ForcePushTarget>)
            .value;
    final target = await named();
    expect(
      (target.branch, target.destination, target.sha, target.expected),
      ('topic', 'topic', mine, old),
    );

    // The branch moved after the confirmation.
    await git(box.dir, ['branch', '-q', '-f', 'topic', base]);
    expect((await push(target)).outcome, ActionOutcome.failed);
    expect(await onServer('topic'), old);

    // Somebody else moved it on the server.
    await git(box.dir, ['branch', '-q', '-f', 'topic', mine]);
    final theirs = await box.onServer('refs/heads/topic', old, {
      'b.txt': '2\n',
    });
    expect((await push(await named())).outcome, ActionOutcome.failed);
    expect(await onServer('topic'), theirs);

    await git(box.server, ['update-ref', 'refs/heads/topic', old]);
    expect((await push(await named())).outcome, ActionOutcome.success);
    expect(await onServer('topic'), mine);
    expect(await onServer('master'), base);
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
    expect(asked.single.count, 1);
    expect(asked.single.first.single, endsWith(' change'));
    expect(await onServer('master'), theirs);

    // Integrated, then dropped on purpose.
    await git(box.dir, ['merge', '-q', '--no-edit', 'origin/master']);
    await git(box.dir, ['reset', '-q', '--hard', 'HEAD~1']);
    expect((await push(await confirmed())).outcome, ActionOutcome.success);
    expect(await onServer('master'), await sha(box.dir, 'HEAD'));
    expect(asked, hasLength(1));
  });

  group('commits the local branch does not know', () {
    late String old;

    /// Pushes seven commits of `topic`.
    setUp(() async {
      await git(box.dir, ['switch', '-q', '-c', 'topic']);
      for (var i = 1; i <= 7; i++) {
        old = await commit(box.dir, {'a.txt': '$i\n'}, 'attempt $i');
      }
      await git(box.dir, ['push', '-q', '-u', 'origin', 'topic']);
    });

    Future<void> replacedAfterAsking() async {
      final target = await confirmed();
      expect(target.expected, old);
      expect((await push(target)).outcome, ActionOutcome.failed);
      expect(await onServer('topic'), old);
      expect(asked.single.count, 7);
      expect(asked.single.first, hasLength(5));
      expect(
        asked.single.first.first,
        '${(await git(box.dir, ['rev-parse', '--short', old])).trim()} '
        'attempt 7',
      );

      answer = () async => true;
      final result = await push(target);
      expect(result.message, isNull);
      expect(result.outcome, ActionOutcome.success);
      expect(await onServer('topic'), await sha(box.dir, 'HEAD'));
    }

    test('are shown when the branch was created again', () async {
      await git(box.dir, ['switch', '-q', 'master']);
      await git(box.dir, ['branch', '-q', '-D', 'topic']);
      await git(box.dir, ['switch', '-q', '-c', 'topic']);
      await commit(box.dir, {'b.txt': '1\n'}, 'again');
      await replacedAfterAsking();
    });

    test('are shown when the reflog was cleaned', () async {
      await git(box.dir, ['reset', '-q', '--hard', base]);
      await commit(box.dir, {'b.txt': '1\n'}, 'without the secret');
      await git(box.dir, ['reflog', 'expire', '--expire=now', '--all']);
      await replacedAfterAsking();
    });

    test('stay when the server or the branch moved meanwhile', () async {
      await git(box.dir, ['reset', '-q', '--hard', base]);
      await git(box.dir, ['reflog', 'expire', '--expire=now', '--all']);
      final target = await confirmed();
      late String theirs;
      answer = () async {
        theirs = await box.onServer('refs/heads/topic', old, {'c.txt': '1\n'});
        return true;
      };
      expect((await push(target)).outcome, ActionOutcome.failed);
      expect(await onServer('topic'), theirs);

      answer = () async {
        await commit(box.dir, {'d.txt': '1\n'});
        return true;
      };
      final result = await push(target);
      expect(result.message, contains('Nothing was pushed'));
      expect(await onServer('topic'), theirs);
    });
  });

  group('an undo', () {
    Future<GitResult<String>> undo() async => box.points.restore(
      box.repo,
      (await box.points.list(box.repo) as GitSuccess<List<RestorePoint>>)
          .value
          .first
          .id,
    );

    test('leaves a commit made during the push on its branch', () async {
      final old = await commit(box.dir, {'a.txt': '1\n'});
      await git(box.dir, ['push', '-q', 'origin', 'master']);
      await git(box.dir, ['commit', '-q', '--amend', '-m', 'amended']);
      final amended = await sha(box.dir, 'HEAD');
      write(box.dir, '.git/hooks/pre-push', box.gate('exit 0'));

      final running = push(await confirmed());
      await box.reached();
      final made = await commit(box.dir, {'b.txt': '1\n'}, 'meanwhile');
      box.release();
      expect((await running).outcome, ActionOutcome.success);
      expect(await onServer('master'), amended);

      // The first undoes the push, the second does it again.
      for (final tracking in [old, amended]) {
        expect(await undo(), isA<GitSuccess<String>>());
        expect(await sha(box.dir, 'origin/master'), tracking);
        expect(await sha(box.dir, 'master'), made);
        expect(await git(box.dir, ['status', '--porcelain']), isEmpty);
      }
    });

    test('takes back the upstream the push set', () async {
      await git(box.dir, ['switch', '-q', '-c', 'fresh']);
      final made = await commit(box.dir, {'a.txt': '1\n'});
      expect((await push(await confirmed())).outcome, ActionOutcome.success);
      const upstream = ['for-each-ref', '--format=%(upstream)', '--count=1'];
      Future<String> followed() async =>
          (await git(box.dir, [...upstream, 'refs/heads/fresh'])).trim();
      expect(await followed(), 'refs/remotes/origin/fresh');
      expect(await undo(), isA<GitSuccess<String>>());
      expect(await followed(), isEmpty);
      expect(await undo(), isA<GitSuccess<String>>());
      expect(await followed(), 'refs/remotes/origin/fresh');
      expect(await sha(box.dir, 'fresh'), made);
    });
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
