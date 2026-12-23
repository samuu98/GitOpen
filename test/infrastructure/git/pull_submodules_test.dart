@Timeout(Duration(minutes: 4))
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/auth/auth_profile.dart';
import 'package:gitopen/application/auth/auth_spec.dart';
import 'package:gitopen/application/git/auth_failure_classifier.dart';
import 'package:gitopen/application/git/git_action_ports.dart';
import 'package:gitopen/application/git/git_actions_service.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/operations/running_operation.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/credential_helper.dart';
import 'package:path/path.dart' as p;

import '../../_helpers/auth_profiles.dart';
import '../../_helpers/git_http_host.dart';
import '../../_helpers/git_sandbox.dart';
import '../../_helpers/remote_sandbox.dart';

/// Chooses the account in [answers] for the host that asks.
class _Prompt implements AuthPrompt {
  _Prompt(this.answers);
  final Map<String, AuthProfile> answers;
  final hosts = <String?>[];

  @override
  Future<AuthProfile?> forAccount(
    RepoLocation repo,
    AuthFailureReason reason, {
    required String? host,
  }) async {
    hosts.add(host);
    return answers.remove(host);
  }
}

void main() {
  late RemoteSandbox box;
  late IsolatedGitRunner runner;
  late GitHttpHost host;
  late AuthProfile profile;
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
    profile = AuthProfile(
      id: 'a',
      host: host.host,
      username: 'alice',
      spec: account,
    );
    box.profiles = FakeProfiles([profile]);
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

  Future<ActionResult> pull(PullStrategy strategy, [AuthPrompt? prompt]) =>
      box.service.pull(
        box.repo,
        strategy,
        prompt: prompt ?? NoPrompt(),
        progress: box.sink,
      );

  Iterable<RunningOperation> updates() =>
      box.sink.operations.where((op) => op.label == 'Updating submodules');

  /// Leaves `lib` registered, as after `git submodule init`, but not cloned.
  Future<void> notCloned() async {
    for (final folder in [lib(box.dir), p.join(box.dir, '.git', 'modules')]) {
      Directory(folder).deleteSync(recursive: true);
    }
    Directory(lib(box.dir)).createSync();
  }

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
    expect(result.message, isNull);
    expect(
      updates().single.errorMessage,
      contains('Pulled, but the submodules were not updated'),
    );
    expect(
      await sha(box.dir, 'HEAD'),
      await sha(box.server, 'refs/heads/master'),
    );
    expect(read(lib(box.dir), 'lib.txt'), 'edited\n');
  });

  test('a submodule is cloned with the account of the pull', () async {
    await notCloned();
    // Two accounts for one server: the user chooses, and only once.
    final bob = AuthProfile(
      id: 'b',
      host: host.host,
      username: 'bob',
      spec: const AuthHttpsPat(username: 'bob', token: 'token-b'),
    );
    box.profiles!.add(bob);
    final prompt = _Prompt({host.host: profile});
    final result = await pull(PullStrategy.merge, prompt);
    expect(prompt.hosts, [host.host]);
    expect(result.outcome, ActionOutcome.success);
    expect(read(lib(box.dir), 'lib.txt'), '2\n');
    expect(updates(), hasLength(1));

    // Nothing is left to update.
    box.profiles = FakeProfiles([profile]);
    expect((await pull(PullStrategy.merge)).outcome, ActionOutcome.success);
    expect(updates(), hasLength(1));
  });

  test('a submodule on another server asks for an account there', () async {
    final other = await GitHttpHost.start(
      box.root,
      user: 'bob',
      secret: 'token-b',
    );
    addTearDown(other.close);
    await notCloned();
    await git(box.dir, ['config', 'submodule.lib.url', '${other.origin}/l']);
    final prompt = _Prompt({
      other.host: AuthProfile(
        id: 'b',
        host: other.host,
        username: 'bob',
        spec: const AuthHttpsPat(username: 'bob', token: 'token-b'),
      ),
    });
    final result = await pull(PullStrategy.merge, prompt);
    expect(prompt.hosts, [other.host]);
    expect(result.outcome, ActionOutcome.success);
    expect(read(lib(box.dir), 'lib.txt'), '2\n');
    expect(other.credentials, isNot(contains('alice:token-a')));
  });

  test('the update of submodules can be stopped', () async {
    await notCloned();
    final reached = Completer<void>();
    final go = Completer<void>();
    host.extra = (request) async {
      if (request.uri.path.startsWith('/l/')) {
        if (!reached.isCompleted) reached.complete();
        await go.future;
      }
      return false;
    };
    addTearDown(go.complete);
    final running = pull(PullStrategy.merge);
    await reached.future;
    final active = box.sink.cancelable.single;
    expect(active.label, 'Updating submodules');
    box.sink.notifier.cancel(active.id);
    final result = await running;
    expect(result.message, contains('update of the submodules was stopped'));
    expect(result.severity, MessageSeverity.info);
    expect(updates().single.status, OperationStatus.cancelled);

    // What it left does not stop the next one.
    host.extra = null;
    expect((await pull(PullStrategy.merge)).outcome, ActionOutcome.success);
    expect(read(lib(box.dir), 'lib.txt'), '2\n');
    expect(
      await sha(box.dir, 'HEAD'),
      await sha(box.server, 'refs/heads/master'),
    );
  });

  test('a submodule that is not in use is left alone', () async {
    await git(box.dir, ['submodule', '--quiet', 'deinit', '-f', 'lib']);
    expect((await pull(PullStrategy.merge)).outcome, ActionOutcome.success);
    expect(updates(), isEmpty);
    expect(Directory(lib(box.dir)).listSync(), isEmpty);
  });

  for (final (name, prepare) in <(String, Future<void> Function(String))>[
    (
      'the removal of a submodule',
      (dir) async {
        await git(dir, ['rm', '-q', 'lib']);
        await git(dir, ['commit', '-q', '-m', 'without lib']);
      },
    ),
    (
      'a link to a repository that is not here',
      (dir) async {
        await git(dir, [
          'update-index',
          '--add',
          '--cacheinfo',
          '160000,$newLib,elsewhere',
        ]);
        Directory(p.join(dir, 'elsewhere')).createSync();
        await git(dir, ['commit', '-q', '-m', 'link']);
      },
    ),
  ]) {
    test('$name is rebased like git', () async {
      await box.onServer('refs/heads/master', base, {'their.txt': '1\n'});
      await prepare(box.dir);
      final twin = await box.fixture.copy();
      addTearDown(twin.dispose);

      final result = await pull(PullStrategy.rebase);
      expect(await signedIn(twin.path, ['pull', '-q', '--rebase']), 0);
      expect(result.message, isNull);
      expect(result.outcome, ActionOutcome.success);
      const history = ['log', '--format=%s %T'];
      expect(await git(box.dir, history), await git(twin.path, history));
      expect(exists(box.dir, 'their.txt'), isTrue);
    });
  }

  test('a merge that records submodule work is refused like git', () async {
    final side = await commit(box.dir, {'x.txt': '1\n'});
    await git(box.dir, ['reset', '-q', '--hard', base]);
    await commit(box.dir, {'y.txt': '1\n'});
    await git(box.dir, ['merge', '-q', '--no-ff', '--no-commit', side]);
    await commit(lib(box.dir), {'mine.txt': '1\n'}, 'mine');
    await git(box.dir, ['add', 'lib']);
    await git(box.dir, ['commit', '-q', '-m', 'merge']);
    final twin = await box.fixture.copy();
    addTearDown(twin.dispose);
    final before = await state(box.dir);

    final result = await pull(PullStrategy.rebase);
    expect(await signedIn(twin.path, ['pull', '-q', '--rebase']), isNot(0));
    expect(await state(twin.path), before);
    expect(await state(box.dir), before);
    expect(result.message, contains('submodule'));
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
