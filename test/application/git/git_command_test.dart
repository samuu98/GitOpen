import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/auth/auth_spec.dart';
import 'package:gitopen/application/git/git_command.dart';
import 'package:gitopen/infrastructure/git/credential_helper.dart';
import 'package:path/path.dart' as p;

void main() {
  group('a recorded command never holds', () {
    for (final (name, arguments, expected) in [
      (
        'the password of an address',
        ['fetch', 'https://ann:s3cret@example.com/a.git'],
        ['fetch', 'https://example.com/a.git'],
      ),
      (
        'a token given as the user of an address',
        ['clone', '--', 'https://s3cret@example.com/a.git', 'a'],
        ['clone', '--', 'https://example.com/a.git', 'a'],
      ),
      (
        'the password of an ssh address',
        ['push', 'ssh://git:s3cret@example.com/a.git'],
        ['push', 'ssh://git@example.com/a.git'],
      ),
      (
        'a token in the query of an address',
        ['fetch', 'https://example.com/a.git?access_token=s3cret'],
        ['fetch', 'https://example.com/a.git?access_token=<redacted>'],
      ),
      (
        'an extra header',
        ['-c', 'http.extraHeader=Authorization: Basic s3cret', 'fetch'],
        ['fetch'],
      ),
      (
        'an extra header of one server',
        [
          '-c',
          'http.https://example.com/.extraheader=X-Token: s3cret',
          '-c',
          'core.longpaths=true',
          'fetch',
        ],
        ['-c', 'core.longpaths=true', 'fetch'],
      ),
      (
        'an extra header given to clone',
        ['clone', '--config', 'http.extraHeader=X: s3cret', '--', 'a', 'b'],
        ['clone', '--', 'a', 'b'],
      ),
      (
        'an extra header in one argument',
        ['clone', '--config=http.extraHeader=X: s3cret', 'a'],
        ['clone', 'a'],
      ),
      (
        'an extra header read from a variable',
        ['--config-env', 'http.extraHeader=s3cret', 'fetch'],
        ['fetch'],
      ),
      (
        'an extra header written to the settings',
        ['config', '--local', 'http.extraHeader', 'X: s3cret'],
        ['config', '--local', 'http.extraHeader', '<redacted>'],
      ),
      (
        'a credential helper',
        ['-c', 'credential.helper=', '-c', 'credential.helper=!s3cret', 'push'],
        ['push'],
      ),
      (
        'a credential helper written to the settings',
        ['config', 'credential.https://example.com.helper', '!s3cret'],
        ['config', 'credential.https://example.com.helper', '<redacted>'],
      ),
      (
        'an askpass program',
        ['-c', 'core.askPass=s3cret', 'fetch'],
        ['fetch'],
      ),
      (
        'an askpass variable',
        ['-c', 'core.sshCommand=SSH_ASKPASS=s3cret ssh', 'fetch'],
        ['-c', 'core.sshCommand=SSH_ASKPASS=<redacted>', 'fetch'],
      ),
      (
        'the variables of the saved account',
        ['-c', 'alias.x=!GITOPEN_CRED_SECRET=s3cret y', 'x'],
        ['-c', 'alias.x=!GITOPEN_CRED_SECRET=<redacted>', 'x'],
      ),
    ]) {
      test(name, () {
        expect(safeArguments(arguments), expected);
        expect(jsonEncode(safeArguments(arguments)), isNot(contains('s3cret')));
      });
    }

    test('what the app itself passes to sign in', () {
      final setup = CredentialHelper.setup(
        const AuthHttpsPat(username: 'ann', token: 's3cret'),
        url: 'https://example.com/a.git',
      );
      expect(setup.extraArgs, isNotEmpty);
      expect(safeArguments([...setup.extraArgs, 'fetch', 'origin']), [
        'fetch',
        'origin',
      ]);
    });
  });

  test('names the folder only when it is another one', () {
    final command = GitCommand(const ['status'], folder: '/srv/a b');
    expect(command.line(UserShell.sh, from: '/srv/a b'), 'git status');
    expect(command.line(UserShell.sh), "git -C '/srv/a b' status");
  });

  const hard = [
    'plain',
    'with space',
    "it's",
    'curly \u2018quote\u2019',
    r'cost $HOME ${x} $(date)',
    'a & b | c ; d > e',
    '%PATH%',
    'back`tick',
    'line one\nline two',
    'say "hi" now',
    r'C:\folder with space\',
    r'ends\"quote',
    '',
    '-x.y',
    '-x:y',
    '--opt=a.b',
    '#not a comment',
    '@{u}',
    'a,b',
    '~',
    '*',
    'HEAD^',
    '=x',
  ];

  // Git runs an alias that prints each argument it got.
  const alias =
      r'!f() { for a in "$@"; do printf %s "$a" | base64 -w0; echo; done; }; f';

  Future<List<String>> received(
    UserShell shell,
    String program, [
    List<String> options = const [],
  ]) async {
    final folder = Directory.systemTemp.createTempSync('gitopen-quote-');
    addTearDown(() => folder.deleteSync(recursive: true));
    final powerShell = shell == UserShell.powerShell;
    final script =
        File(
          p.join(folder.path, powerShell ? 'run.ps1' : 'run.sh'),
        )..writeAsBytesSync([
          // Windows PowerShell reads a script without this mark as ANSI.
          if (powerShell) ...[0xEF, 0xBB, 0xBF],
          ...utf8.encode(
            'git given ${hard.map((a) => quoteForShell(a, shell)).join(' ')}\n',
          ),
        ]);
    final result = await Process.run(
      program,
      [...options, script.path],
      environment: {
        'GIT_CONFIG_COUNT': '1',
        'GIT_CONFIG_KEY_0': 'alias.given',
        'GIT_CONFIG_VALUE_0': alias,
      },
    );
    expect(result.exitCode, 0, reason: '${result.stderr}');
    final lines = const LineSplitter().convert(result.stdout as String);
    return [for (final line in lines) utf8.decode(base64Decode(line.trim()))];
  }

  test('sh passes every argument as it is', () async {
    var sh = 'sh';
    if (Platform.isWindows) {
      // Git brings its own.
      final exec = await Process.run('git', ['--exec-path']);
      final root = p.normalize(
        p.join((exec.stdout as String).trim(), '..', '..', '..'),
      );
      sh = p.join(root, 'usr', 'bin', 'sh.exe');
    }
    expect(await received(UserShell.sh, sh), hard);
  });

  for (final program in ['powershell', 'pwsh']) {
    test(
      '$program passes every argument as it is',
      () async {
        expect(
          await received(UserShell.powerShell, program, const [
            '-NoProfile',
            '-ExecutionPolicy',
            'Bypass',
            '-File',
          ]),
          hard,
        );
      },
      skip: Platform.isWindows ? false : 'PowerShell is the shell of Windows',
    );
  }

  test('an empty argument stays an argument', () {
    expect(quoteForShell('', UserShell.sh), "''");
    expect(
      quoteForShell('', UserShell.powerShell),
      r'''$(if ($PSNativeCommandArgumentPassing) {''} else {'""'})''',
    );
  });
}
