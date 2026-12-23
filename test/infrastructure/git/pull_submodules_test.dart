@Timeout(Duration(minutes: 4))
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/auth/auth_profile.dart';
import 'package:gitopen/application/auth/auth_spec.dart';
import 'package:gitopen/application/auth/remote_auth.dart';
import 'package:gitopen/application/git/git_actions_service.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/infrastructure/git/credential_helper.dart';
import 'package:path/path.dart' as p;

import '../../_helpers/git_http_host.dart';
import '../../_helpers/git_sandbox.dart';
import '../../_helpers/remote_sandbox.dart';

void main() {
  late RemoteSandbox box;
  late IsolatedGitRunner runner;
  late GitHttpHost host;
  late String base;
  late String oldLib;
  late String newLib;

  const account = AuthHttpsPat(username: 'alice', token: 'token-a');

  /// Runs git in [dir] signed in, as a user of a terminal is.
  Future<int> signedIn(String dir, List<String> args) async {
    final helper = CredentialHelper.setup(account, url: host.origin);
    final result = await runner.capture(dir, [
      ...helper.extraArgs,
      ...args,
    ], environment: helper.env);
    return result.exitCode;
  }

  String lib(String dir) => p.join(dir, 'lib');

  /// `submodule.recurse` is on, and the server moves `lib` to a new commit.
  setUp(() async {
    box = await RemoteSandbox.create();
    box.runner = runner = IsolatedGitRunner(box.root);
    host = await GitHttpHost.start(box.root, user: 'alice', secret: 'token-a');
    addTearDown(host.close);
    final root = box.root.path;
    final work = p.join(root, 'work');
    await git(root, ['init', '-q', '--bare', '-b', 'master', 'l']);
    await git(root, ['clone', '-q', 'l', 'work']);
    await git(work, ['config', 'core.autocrlf', 'false']);
    oldLib = await commit(work, {'lib.txt': '1\n'}, 'old');
    await git(work, ['push', '-q', 'origin', 'HEAD:refs/heads/master']);

    final url = '${host.origin}/s';
    box.account = RemoteAuth({
      url: AuthProfile(
        id: 'a',
        host: host.host,
        username: 'alice',
        spec: account,
      ),
    });
    await git(box.dir, ['remote', 'set-url', 'origin', url]);
    expect(
      await signedIn(box.dir, [
        'submodule',
        '--quiet',
        'add',
        '${host.origin}/l',
        'lib',
      ]),
      0,
    );
    await git(lib(box.dir), ['config', 'core.autocrlf', 'false']);
    await git(box.dir, ['commit', '-q', '-m', 'add lib']);
    await git(box.dir, ['config', 'submodule.recurse', 'true']);
    base = await sha(box.dir, 'HEAD');

    newLib = await commit(work, {'lib.txt': '2\n'}, 'new');
    await git(work, ['push', '-q', 'origin', 'HEAD:refs/heads/master']);
    await git(box.colleague, ['fetch', '-q', box.dir, base]);
    await git(box.colleague, ['switch', '-q', '--detach', base]);
    await git(box.colleague, [
      'update-index',
      '--cacheinfo',
      '160000,$newLib,lib',
    ]);
    await git(box.colleague, ['commit', '-q', '-m', 'move lib']);
    await git(box.colleague, [
      'push',
      '-q',
      box.server,
      'HEAD:refs/heads/master',
    ]);
  });
  tearDown(() => box.dispose());

  Future<ActionResult> pull(PullStrategy strategy) => box.service.pull(
    box.repo,
    strategy,
    prompt: NoPrompt(),
    progress: box.sink,
  );

  Future<List<String>> state(String dir) async => [
    await git(dir, ['log', '--format=%s %T']),
    await git(dir, ['status', '--porcelain']),
    await git(lib(dir), ['log', '--format=%s %T']),
    await git(lib(dir), ['status', '--porcelain', '--branch']),
  ];

  for (final (strategy, option) in [
    (PullStrategy.ffOnly, '--ff-only'),
    (PullStrategy.merge, '--no-rebase'),
    (PullStrategy.rebase, '--rebase'),
  ]) {
    test('${strategy.name} leaves submodules like git pull', () async {
      if (strategy != PullStrategy.ffOnly) {
        await commit(box.dir, {'own.txt': '1\n'}, 'own');
      }
      // Work in the submodule that the repository does not record.
      await git(lib(box.dir), ['switch', '-q', '-c', 'mine']);
      await commit(lib(box.dir), {'mine.txt': '1\n'}, 'mine');
      final twin = await box.fixture.copy();
      addTearDown(twin.dispose);

      final result = await pull(strategy);
      expect(result.message, isNull);
      expect(result.outcome, ActionOutcome.success);
      expect(await signedIn(twin.path, ['pull', '-q', option]), 0);
      expect(await state(box.dir), await state(twin.path));
      expect(read(lib(box.dir), 'lib.txt'), '2\n');

      // With nothing to fetch, a submodule left behind still moves.
      for (final dir in [box.dir, twin.path]) {
        await git(lib(dir), ['switch', '-q', '--detach', oldLib]);
      }
      expect((await pull(strategy)).message, isNull);
      expect(await signedIn(twin.path, ['pull', '-q', option]), 0);
      expect(await state(box.dir), await state(twin.path));
      expect(await sha(lib(box.dir), 'HEAD'), newLib);
    });
  }

  test('a submodule that cannot move is not a failed merge', () async {
    write(lib(box.dir), 'lib.txt', 'edited\n');
    final result = await pull(PullStrategy.merge);
    expect(result.outcome, ActionOutcome.failed);
    expect(result.message, contains('submodules were not updated'));
    expect(result.message, isNot(contains('not integrated')));
    expect(
      await sha(box.dir, 'HEAD'),
      await sha(box.server, 'refs/heads/master'),
    );
    expect(read(lib(box.dir), 'lib.txt'), 'edited\n');
  });

  test('a rebase of recorded submodule work is refused like git', () async {
    await git(lib(box.dir), ['switch', '-q', '-c', 'mine']);
    await commit(lib(box.dir), {'mine.txt': '1\n'}, 'mine');
    await git(box.dir, ['commit', '-q', '-am', 'record mine']);
    final twin = await box.fixture.copy();
    addTearDown(twin.dispose);
    final before = await state(box.dir);

    final result = await pull(PullStrategy.rebase);
    expect(await signedIn(twin.path, ['pull', '-q', '--rebase']), isNot(0));
    expect(await state(twin.path), before);
    expect(await state(box.dir), before);
    expect(result.outcome, ActionOutcome.failed);
    expect(result.message, contains('submodule'));
  });
}
