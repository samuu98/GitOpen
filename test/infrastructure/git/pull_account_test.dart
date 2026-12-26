@Timeout(Duration(minutes: 4))
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/auth/auth_profile.dart';
import 'package:gitopen/application/auth/auth_spec.dart';
import 'package:gitopen/application/auth/remote_auth.dart';
import 'package:gitopen/application/git/auth_failure_classifier.dart';
import 'package:gitopen/application/git/git_action_ports.dart';
import 'package:gitopen/application/git/git_actions_service.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:path/path.dart' as p;

import '../../_helpers/auth_profiles.dart';
import '../../_helpers/git_http_host.dart';
import '../../_helpers/git_sandbox.dart';
import '../../_helpers/remote_sandbox.dart';

const _master = 'refs/heads/master';

/// Chooses [answer] when the fetch is refused.
class _Prompt implements AuthPrompt {
  _Prompt(this.answer);
  final AuthProfile answer;

  @override
  Future<AuthProfile?> forAccount(
    RepoLocation repo,
    AuthFailureReason reason, {
    required String? host,
  }) async => answer;
}

typedef _Remote = ({String url, AuthProfile profile});

void main() {
  late RemoteSandbox box;
  late String base;

  setUp(() async {
    box = await RemoteSandbox.create();
    box.runner = IsolatedGitRunner(box.root);
    base = await sha(box.dir, 'HEAD');
  });
  tearDown(() => box.dispose());

  /// Writes a shell script and returns the command that runs it.
  String script(String name, String body) {
    write(box.root.path, name, '#!/bin/sh\n$body\n');
    return 'sh "${p.join(box.root.path, name).replaceAll(r'\', '/')}"';
  }

  /// Writes `.bin` files with a filter that, like the one of Git LFS, needs
  /// the account: [check] fails without it.
  Future<void> filter(String check) async {
    write(box.dir, '.git/info/attributes', '*.bin filter=probe\n');
    for (final (key, value) in [
      ('smudge', script('smudge.sh', '$check || exit 1\ncat')),
      ('clean', 'cat'),
      ('required', 'true'),
    ]) {
      await git(box.dir, ['config', 'filter.probe.$key', value]);
    }
  }

  Future<_Remote> https() async {
    final host = await GitHttpHost.start(
      box.root,
      user: 'alice',
      secret: 'token-a',
    );
    addTearDown(host.close);
    final url = '${host.origin}/s';
    await git(box.dir, ['remote', 'set-url', 'origin', url]);
    await filter(
      "printf 'url=$url\\n\\n' | git credential fill | "
      'grep -qx password=token-a',
    );
    return (
      url: url,
      profile: AuthProfile(
        id: 'a',
        host: host.host,
        username: 'alice',
        spec: const AuthHttpsPat(username: 'alice', token: 'token-a'),
      ),
    );
  }

  Future<_Remote> ssh() async {
    const check = 'printenv GIT_SSH_COMMAND | grep -q pull_key';
    final serve = script('serve.sh', '''
$check || {
  echo 'git@git.example.com: Permission denied (publickey).' >&2
  exit 1
}
exec git upload-pack "\$@"''');
    await git(box.dir, ['config', 'remote.origin.uploadpack', serve]);
    await filter(check);
    return (
      url: 'git@git.example.com:s',
      profile: const AuthProfile(
        id: 'a',
        host: 'git.example.com',
        username: 'git',
        spec: AuthSsh(privateKeyPath: '/keys/pull_key'),
      ),
    );
  }

  for (final (name, remote) in [('HTTPS', https), ('SSH', ssh)]) {
    test('$name: a merge uses the account chosen for the fetch', () async {
      final (:url, :profile) = await remote();
      box.account = RemoteAuth({url: null});
      await commit(box.dir, {'a.txt': 'own\n'});
      await box.onServer(_master, base, {'theirs.bin': 'theirs\n'});

      final result = await box.service.pull(
        box.repo,
        PullStrategy.merge,
        prompt: _Prompt(profile),
        progress: box.sink,
      );
      expect(result.message, isNull);
      expect(result.outcome, ActionOutcome.success);
      expect(read(box.dir, 'theirs.bin'), 'theirs\n');
    });

    for (final restarted in [false, true]) {
      test('$name: so do a rebase and its Continue '
          '(app restarted: $restarted)', () async {
        final (:url, :profile) = await remote();
        box.account = RemoteAuth({url: null});
        // Two accounts for one server: the user has to choose.
        final other = AuthProfile(
          id: 'other',
          host: profile.host,
          username: 'other',
          spec: const AuthHttpsPat(username: 'other', token: 'token-o'),
        );
        box.profiles = FakeProfiles([other, profile]);
        await commit(box.dir, {'a.txt': 'own\n'});
        await commit(box.dir, {'own.bin': 'own\n'});
        await box.onServer(_master, base, {
          'a.txt': 'theirs\n',
          'theirs.bin': 'theirs\n',
        });

        final stopped = await box.service.pull(
          box.repo,
          PullStrategy.rebase,
          prompt: _Prompt(profile),
          progress: box.sink,
        );
        expect(
          stopped.outcome,
          ActionOutcome.conflict,
          reason: stopped.message,
        );
        expect(read(box.dir, 'theirs.bin'), 'theirs\n');
        expect(exists(box.dir, 'own.bin'), isFalse);

        write(box.dir, 'a.txt', 'both\n');
        await git(box.dir, ['add', 'a.txt']);
        // The app saves the account the user chose for this repository.
        if (restarted) box.profiles = FakeProfiles([profile]);
        final service = restarted ? box.newService() : box.service;
        final done = await service.rebaseContinue(box.repo);
        expect(done.message, isNull);
        expect(read(box.dir, 'own.bin'), 'own\n');
        expect(await git(box.dir, ['status', '--porcelain']), isEmpty);
      });
    }
  }

  group('the account of a pull that stopped', () {
    late GitHttpHost host;
    late String url;

    AuthProfile profile(String id, String token) => AuthProfile(
      id: id,
      host: host.host,
      username: id,
      spec: AuthHttpsPat(username: id, token: token),
    );

    /// The password the last commit could sign in with, or nothing.
    String used() {
      return read(box.root.path, 'used').trim();
    }

    /// `company` is the remote of the branch and `origin` another server.
    setUp(() async {
      host = await GitHttpHost.start(
        box.root,
        user: 'alice',
        secret: 'token-a',
      );
      addTearDown(host.close);
      url = '${host.origin}/s';
      await git(box.dir, ['remote', 'rename', 'origin', 'company']);
      await git(box.dir, ['remote', 'set-url', 'company', url]);
      await git(box.dir, [
        ...['remote', 'add', 'origin', 'https://git.invalid/x.git'],
      ]);
      // Two accounts for one server: the user has to choose.
      box.profiles = FakeProfiles([
        profile('alice', 'token-a'),
        profile('bob', 'token-b'),
      ]);
    });

    Future<ActionResult> pull(PullStrategy strategy) => box.service.pull(
      box.repo,
      strategy,
      prompt: _Prompt(profile('alice', 'token-a')),
      progress: box.sink,
    );

    Future<void> conflicting() async {
      await commit(box.dir, {'a.txt': 'own\n'}, 'own');
      await box.onServer(_master, base, {'a.txt': 'theirs\n'});
      final log = p.join(box.root.path, 'used').replaceAll(r'\', '/');
      write(box.dir, '.git/hooks/post-commit', '''
#!/bin/sh
printf 'url=$url\\n\\n' | git credential fill 2> /dev/null |
  sed -n 's/^password=//p' > "$log"
exit 0
''');
    }

    Future<ActionResult> goOn(PullStrategy strategy, [GitActionsService? app]) {
      final service = app ?? box.service;
      return strategy == PullStrategy.rebase
          ? service.rebaseContinue(box.repo)
          : service.mergeContinue(box.repo);
    }

    Future<void> resolve() async {
      write(box.dir, 'a.txt', 'both\n');
      await git(box.dir, ['add', 'a.txt']);
    }

    for (final strategy in [PullStrategy.merge, PullStrategy.rebase]) {
      final name = strategy.name;

      test('$name: Continue signs in with the token of now', () async {
        await conflicting();
        expect((await pull(strategy)).outcome, ActionOutcome.conflict);
        box.profiles!
          ..clear()
          ..add(profile('bob', 'token-b'))
          ..add(profile('alice', 'renewed'));
        await resolve();
        expect((await goOn(strategy)).message, isNull);
        expect(used(), 'renewed');
      });

      test('$name: Continue finds a remote that was renamed', () async {
        await conflicting();
        expect((await pull(strategy)).outcome, ActionOutcome.conflict);
        await git(box.dir, ['remote', 'rename', 'company', 'work']);
        await resolve();
        expect((await goOn(strategy)).message, isNull);
        expect(used(), 'token-a');
      });

      for (final (how, end) in [
        (
          'the app',
          () async => strategy == PullStrategy.rebase
              ? box.service.rebaseAbort(box.repo)
              : box.service.mergeAbort(box.repo),
        ),
        (
          'a terminal',
          () async => git(box.dir, [
            if (strategy == PullStrategy.rebase) 'rebase' else 'merge',
            '--abort',
          ]),
        ),
      ]) {
        test('$name: aborted in $how, it is forgotten', () async {
          await conflicting();
          expect((await pull(strategy)).outcome, ActionOutcome.conflict);
          await end();
          // Windows tells the two apart by a time in whole seconds.
          await Future<void>.delayed(const Duration(milliseconds: 1100));
          // The same commits again, but not by a pull.
          await expectLater(
            git(box.dir, [
              if (strategy == PullStrategy.rebase) 'rebase' else 'merge',
              'company/master',
            ]),
            throwsStateError,
          );
          await resolve();
          expect((await goOn(strategy)).message, isNull);
          expect(used(), isEmpty);
        });
      }
    }

    test('a step that stops again keeps it until the end', () async {
      await conflicting();
      final own = await commit(box.dir, {'a.txt': 'own 2\n'}, 'own 2');
      await commit(box.dir, {'b.txt': 'own 3\n'}, 'own 3');
      expect((await pull(PullStrategy.rebase)).outcome, ActionOutcome.conflict);

      await resolve();
      final again = await goOn(PullStrategy.rebase);
      expect(again.outcome, ActionOutcome.conflict, reason: again.message);
      expect(used(), 'token-a');

      write(box.root.path, 'used', '');
      await resolve();
      final empty = await box.service.commitEmpty(box.repo, 'Rebase');
      expect(empty.message, isNull);
      expect(read(box.dir, 'b.txt'), 'own 3\n');
      expect(used(), 'token-a');

      // It ended: the next conflict was not left by a pull.
      await git(box.dir, ['reset', '-q', '--hard', own]);
      await expectLater(
        git(box.dir, ['merge', '-q', 'company/master']),
        throwsStateError,
      );
      await resolve();
      expect((await goOn(PullStrategy.merge)).message, isNull);
      expect(used(), isEmpty);
    });

    test('a pull that fails over an open merge does not lend it', () async {
      await conflicting();
      await git(box.dir, ['fetch', '-q', box.server, _master]);
      await expectLater(
        git(box.dir, ['merge', '-q', 'FETCH_HEAD']),
        throwsStateError,
      );
      expect((await pull(PullStrategy.merge)).outcome, ActionOutcome.failed);
      await resolve();
      expect((await goOn(PullStrategy.merge)).message, isNull);
      expect(used(), isEmpty);
    });

    test('after a restart a rebase finds the remote of its branch', () async {
      await conflicting();
      expect((await pull(PullStrategy.rebase)).outcome, ActionOutcome.conflict);
      box.profiles!
        ..clear()
        ..add(profile('alice', 'token-a'));
      await resolve();
      final done = await goOn(PullStrategy.rebase, box.newService());
      expect(done.message, isNull);
      expect(used(), 'token-a');
    });
  });
}
