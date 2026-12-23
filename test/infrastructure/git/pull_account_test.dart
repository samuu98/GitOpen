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
        if (restarted) box.account = RemoteAuth({url: profile});
        final service = restarted ? box.newService() : box.service;
        final done = await service.rebaseContinue(box.repo);
        expect(done.message, isNull);
        expect(read(box.dir, 'own.bin'), 'own\n');
        expect(await git(box.dir, ['status', '--porcelain']), isEmpty);
      });
    }
  }
}
