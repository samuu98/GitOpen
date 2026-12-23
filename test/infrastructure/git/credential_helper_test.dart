import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/auth/auth_spec.dart';
import 'package:gitopen/infrastructure/git/credential_helper.dart';

import '../../_helpers/git_http_host.dart';

void main() {
  const url = 'https://github.com/o/r.git';

  group('CredentialHelper for HTTPS', () {
    test('answers for its own origin with the values from the environment', () {
      final h = CredentialHelper.setup(
        const AuthGitHubOauth('gho_token'),
        url: url,
      );
      expect(h.env, {
        'GITOPEN_CRED_USER': 'x-access-token',
        'GITOPEN_CRED_SECRET': 'gho_token',
      });
      final keys = [for (final arg in h.extraArgs) arg.split('=').first];
      const helper = 'credential.https://github.com.helper';
      expect(keys, ['-c', helper, '-c', helper]);
      // The first value drops the system helpers, for this origin only.
      expect(h.extraArgs[1], '$helper=');
      expect(h.extraArgs.join(), isNot(contains('gho_token')));
    });

    test('is not used without a URL or over plain HTTP', () {
      const auth = AuthHttpsPat(username: 'u', token: 't');
      for (final h in [
        CredentialHelper.setup(auth),
        CredentialHelper.setup(auth, url: 'http://git.example.com/r.git'),
      ]) {
        expect(h.env, isEmpty);
        expect(h.extraArgs, isEmpty);
      }
    });
  });

  test('an SSH key path reaches ssh as one argument', () async {
    final home = Directory.systemTemp.createTempSync('gitopen-ssh-');
    addTearDown(() => home.deleteSync(recursive: true));
    final path = Platform.isWindows
        ? r"C:\Users\Jo O'Neil\my keys\id_ed25519"
        : r'''/home/Jo O'Neil/my "keys"/$id\1''';
    final h = CredentialHelper.setup(
      AuthSsh(privateKeyPath: path),
      url: 'git@github.com:o/r.git',
      host: const {},
    );
    expect(h.extraArgs, isEmpty);

    // An alias runs in the same shell git uses for GIT_SSH_COMMAND.
    const alias =
        r'''alias.probe=!ssh() { printf '%s\n' "$@"; }; '''
        r'eval "$GIT_SSH_COMMAND host"; :';
    final result = await IsolatedGitRunner(home).capture(
      home.path,
      ['-c', alias, 'probe'],
      environment: h.env,
    );
    expect(const LineSplitter().convert(result.stdout as String), [
      '-i',
      if (Platform.isWindows) path.replaceAll(r'\', '/') else path,
      '-F',
      '/dev/null',
      '-o',
      'IdentitiesOnly=yes',
      '-o',
      'BatchMode=yes',
      'host',
    ]);
  });

  test('each SSH server gets its own key, or the ssh of the system', () async {
    final home = Directory.systemTemp.createTempSync('gitopen-ssh-');
    addTearDown(() => home.deleteSync(recursive: true));
    const work = AuthSsh(privateKeyPath: '/keys/work');
    final h = CredentialHelper.setup(
      const AuthPerUrl({
        'git@Work.example.com:a': work,
        'ssh://git@[::1]:2222/b': AuthSsh(privateKeyPath: '/keys/home'),
        'git@github.com:c': AuthSystemDefault(),
      }),
      host: const {},
    );
    expect(h.env['GIT_SSH_VARIANT'], 'ssh');
    final runner = IsolatedGitRunner(home);
    Future<String> run(String server, {String? configured}) async {
      final alias =
          r'''alias.probe=!ssh() { echo "ssh $*"; }; other() { echo "other $*"; }; '''
          'eval "\$GIT_SSH_COMMAND -p 22 $server \\"up \'/a b\'\\""; :';
      final result = await runner.capture(
        home.path,
        [
          if (configured != null) ...['-c', 'core.sshCommand=$configured'],
          '-c',
          alias,
          'probe',
        ],
        environment: h.env,
      );
      return (result.stdout as String).trim();
    }

    const rest = '-F /dev/null -o IdentitiesOnly=yes -o BatchMode=yes';
    const args = "-p 22 git@Work.example.com up '/a b'";
    expect(await run('git@Work.example.com'), 'ssh -i /keys/work $rest $args');
    expect(await run('::1'), startsWith('ssh -i /keys/home $rest'));
    const github = "-p 22 git@github.com up '/a b'";
    expect(await run('git@github.com'), 'ssh $github');
    expect(
      await run('git@github.com', configured: 'other -v'),
      'other -v $github',
    );

    // An account for the API is no key, and leaves the server its own ssh.
    final mixed = CredentialHelper.setup(
      const AuthPerUrl({
        'git@github.com:a': AuthGitHubOauth('gho_token'),
        'git@work.example.com:b': work,
      }),
      host: const {},
    );
    expect(mixed.env['GITOPEN_CRED_SECRET'], 'gho_token');
    expect(mixed.env['GIT_SSH_COMMAND'], startsWith('f() {'));

    // One key for all of them needs no choice.
    final same = CredentialHelper.setup(
      const AuthPerUrl({'git@a.example.com:a': work, 'git@b.org:b': work}),
      host: const {},
    );
    expect(same.env, {'GIT_SSH_COMMAND': "ssh -i '/keys/work' $rest"});
  });

  test('ssh may ask only when a program can show a window', () {
    Map<String, String> env(Map<String, String> host) => CredentialHelper.setup(
      const AuthSsh(privateKeyPath: '/keys/id'),
      url: 'git@github.com:o/r.git',
      host: host,
    ).env;
    const batch = 'BatchMode=yes';
    expect(env({})['GIT_SSH_COMMAND'], contains(batch));
    expect(env({'SSH_ASKPASS': ''})['GIT_SSH_COMMAND'], contains(batch));
    final asking = env({'SSH_ASKPASS': '/usr/bin/ask'});
    expect(asking['GIT_SSH_COMMAND'], isNot(contains(batch)));
  });
}
