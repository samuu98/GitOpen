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

  /// The repository is on `master`, one commit ahead, and `other` is ahead too.
  setUp(() async {
    box = await RemoteSandbox.create();
    base = await sha(box.dir, 'HEAD');
    await git(box.dir, ['switch', '-q', '-c', 'other']);
    await git(box.dir, ['push', '-q', '-u', 'origin', 'other']);
    await commit(box.dir, {'other.txt': '1\n'});
    await git(box.dir, ['switch', '-q', 'master']);
    await commit(box.dir, {'a.txt': '1\n'});
  });
  tearDown(() => box.dispose());

  /// The branches of the server, with their commits.
  Future<Map<String, String>> server() async {
    final refs = await git(box.server, [
      'for-each-ref',
      '--format=%(refname:lstrip=2) %(objectname)',
    ]);
    return {
      for (final line in refs.trim().split('\n'))
        line.split(' ').first: line.split(' ').last,
    };
  }

  Future<ActionResult> push() =>
      box.service.push(box.repo, prompt: NoPrompt(), progress: box.sink);

  Future<ActionResult> forcePush() async => box.service.forcePush(
    box.repo,
    (await box.service.resolveForcePush(box.repo)
            as GitSuccess<ForcePushTarget>)
        .value,
    confirmUnknown: (_) async => false,
    prompt: NoPrompt(),
    progress: box.sink,
  );

  Future<String> upstream(String branch) async => (await git(box.dir, [
    'for-each-ref',
    '--format=%(upstream)',
    'refs/heads/$branch',
  ])).trim();

  String? said() => box.sink.operations.first.errorMessage;

  const matching = ['push.default', 'matching'];
  const pattern = ['remote.origin.push', 'refs/heads/*:refs/heads/*'];

  /// Settings with which a push without a name sends more than one branch.
  const settings = {
    'push.default=matching': [matching],
    'several refspecs': [
      ['--add', 'remote.origin.push', 'refs/heads/other:refs/heads/other'],
      ['--add', 'remote.origin.push', 'refs/heads/master:refs/heads/master'],
    ],
    'a pattern': [pattern],
    'the matching refspec': [
      ['remote.origin.push', ':'],
    ],
    'a mirror': [
      ['remote.origin.mirror', 'true'],
    ],
  };
  for (final MapEntry(key: name, value: lines) in settings.entries) {
    group('with $name', () {
      setUp(() async {
        for (final line in lines) {
          await git(box.dir, ['config', ...line]);
        }
      });

      test('a push sends the current branch only', () async {
        expect((await push()).outcome, ActionOutcome.success);
        expect(await server(), {
          'master': await sha(box.dir, 'master'),
          'other': base,
        });
      });

      // Git itself refuses to force one branch to a mirror.
      if (name != 'a mirror') {
        test('a force push sends the current branch only', () async {
          await push();
          await git(box.dir, ['commit', '-q', '--amend', '-m', 'amended']);
          expect((await forcePush()).outcome, ActionOutcome.success);
          expect(await server(), {
            'master': await sha(box.dir, 'master'),
            'other': base,
          });
        });
      }
    });
  }

  for (final (name, line) in const [
    ('push.default=matching', matching),
    ('a pattern', pattern),
  ]) {
    test('with $name the first push of a branch sets its upstream', () async {
      await git(box.dir, ['config', ...line]);
      await git(box.dir, ['switch', '-q', '-c', 'topic']);
      expect((await push()).outcome, ActionOutcome.success);
      expect(await server(), {
        'master': base,
        'other': base,
        'topic': await sha(box.dir, 'topic'),
      });
      expect(await upstream('topic'), 'refs/remotes/origin/topic');
      expect(await upstream('master'), 'refs/remotes/origin/master');
    });
  }

  test('a pattern can give the branch another name on the server', () async {
    await git(box.dir, [
      ...['config', 'remote.origin.push', 'refs/heads/*:refs/heads/ada/*'],
    ]);
    expect((await push()).outcome, ActionOutcome.success);
    expect(await server(), {
      'ada/master': await sha(box.dir, 'master'),
      'master': base,
      'other': base,
    });
    // It had one already.
    expect(await upstream('master'), 'refs/remotes/origin/master');
  });

  for (final (specs, sent) in const [
    (['HEAD', 'refs/tags/*:refs/tags/*'], 'master'),
    (['master', 'other'], 'master'),
    (['refs/heads/*'], 'master'),
    (['+refs/tags/*:refs/tags/*', '@:refs/heads/ada'], 'ada'),
    (['master:ada', 'other:bob'], 'ada'),
    ([':', '^refs/heads/other'], 'master'),
  ]) {
    test('the branch alone goes with ${specs.join(' and ')}', () async {
      for (final spec in specs) {
        await git(box.dir, ['config', '--add', 'remote.origin.push', spec]);
      }
      expect((await push()).outcome, ActionOutcome.success, reason: said());
      expect(await server(), {
        'master': base,
        'other': base,
        sent: await sha(box.dir, 'master'),
      });
    });
  }

  test('a branch the settings exclude is not pushed', () async {
    for (final spec in ['refs/heads/*', '^refs/heads/master']) {
      await git(box.dir, ['config', '--add', 'remote.origin.push', spec]);
    }
    expect((await push()).outcome, ActionOutcome.failed);
    expect(said(), contains('leave out "master"'));
    expect(await server(), {'master': base, 'other': base});
  });

  test('settings that leave the branch out push nothing, and say so', () async {
    await git(box.dir, [
      ...['config', 'remote.origin.push', 'refs/heads/other:refs/heads/other'],
    ]);
    expect((await push()).outcome, ActionOutcome.failed);
    expect(said(), contains('leave out "master"'));
    expect(await server(), {'master': base, 'other': base});
  });

  test('matching pushes nothing without a branch', () async {
    await git(box.dir, ['config', ...matching]);
    await git(box.dir, ['switch', '-q', '--detach']);
    expect((await push()).outcome, ActionOutcome.failed);
    expect(await server(), {'master': base, 'other': base});
  });

  test('what git refused it still refuses, in its words', () async {
    await git(box.dir, ['config', 'push.default', 'nothing']);
    expect((await push()).outcome, ActionOutcome.failed);
    expect(said(), contains('push.default is "nothing"'));
    await git(box.dir, ['config', '--unset', 'push.default']);
    await git(box.dir, ['branch', '-q', '-u', 'origin/other']);
    expect((await push()).outcome, ActionOutcome.failed);
    expect(said(), contains('does not match'));
    expect(await server(), {'master': base, 'other': base});
  });
}
