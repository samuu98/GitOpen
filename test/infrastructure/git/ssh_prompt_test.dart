@Timeout(Duration(minutes: 4))
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/auth/auth_profile.dart';
import 'package:gitopen/application/auth/auth_spec.dart';
import 'package:gitopen/application/auth/remote_auth.dart';
import 'package:gitopen/application/git/auth_failure_classifier.dart';
import 'package:gitopen/application/git/git_action_ports.dart';
import 'package:gitopen/application/git/git_actions_service.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';
import 'package:path/path.dart' as p;

import '../../_helpers/git_http_host.dart';
import '../../_helpers/git_sandbox.dart';
import '../../_helpers/remote_sandbox.dart';

/// Stands in for ssh in front of a local repository. Like OpenSSH it asks for
/// the passphrase of a real key in a window or on the terminal, or not at all.
const _ssh = r'''
#!/bin/sh
here=${0%/*}
batch=no
while [ $# -gt 0 ]; do
  case $1 in
    -i) key=$2; shift ;;
    -o)
      options="$options $2"
      [ "$2" = BatchMode=yes ] && batch=yes
      shift
      ;;
    -F) shift ;;
    *) break ;;
  esac
  shift
done
shift
if [ -f "$here/unknown-host" ]; then
  echo 'Host key verification failed.' >&2
  exit 255
fi
# Tries the logins a server offers after it refused the key.
refuse() {
  for option in PasswordAuthentication KbdInteractiveAuthentication; do
    case $options in *"$option=no"*) continue ;; esac
    [ $batch = no ] && [ -n "$SSH_ASKPASS" ] && "$SSH_ASKPASS" "$option: "
  done
  echo 'git@git.example.com: Permission denied (publickey,password).' >&2
  exit 255
}
opens() { ssh-keygen -y -P "$1" -f "$key" > /dev/null 2>&1; }
if ! opens ''; then
  if [ $batch = no ] && [ "$SSH_ASKPASS_REQUIRE" != force ]; then
    : > "$here/terminal"
  fi
  if [ $batch = yes ] || [ -z "$SSH_ASKPASS" ] ||
    ! opens "$("$SSH_ASKPASS" "Enter passphrase for key '$key': ")"; then
    refuse
  fi
fi
[ -f "$here/refused-key" ] && refuse
exec sh -c "$*"
''';

class _Runner extends IsolatedGitRunner {
  _Runner(super.home, this.extra);
  final Map<String, String> extra;

  @override
  Map<String, String> get hostEnvironment => extra;

  @override
  Future<Process> start(
    String workingDir,
    List<String> args, {
    Map<String, String> environment = const {},
    GitProcessStarter? startProcess,
  }) => super.start(
    workingDir,
    args,
    environment: {...extra, ...environment},
    startProcess: startProcess,
  );
}

class _Prompt implements AuthPrompt {
  int asked = 0;

  @override
  Future<AuthProfile?> forAccount(
    RepoLocation repo,
    AuthFailureReason reason, {
    required String? host,
  }) async {
    asked++;
    return null;
  }
}

void main() {
  late RemoteSandbox box;
  late Directory bin;
  late String key;
  late _Prompt prompt;

  Future<void> executable(String name, String body) async {
    write(bin.path, name, body);
    if (!Platform.isWindows) {
      await Process.run('chmod', ['+x', p.join(bin.path, name)]);
    }
  }

  setUp(() async {
    box = await RemoteSandbox.create();
    bin = Directory(p.join(box.root.path, 'bin'))..createSync();
    key = p.join(bin.path, 'id_test');
    prompt = _Prompt();
    await executable('ssh', _ssh);
    await executable(
      'askpass',
      '#!/bin/sh\necho "\$1" >> "\${0%/*}/asked"\necho "open sesame"\n',
    );
    final made = await Process.run('ssh-keygen', [
      ...['-q', '-t', 'ed25519', '-N', 'open sesame', '-f', key],
    ]);
    expect(made.exitCode, 0, reason: '${made.stderr}');
    final url = 'git@git.example.com:${box.server}';
    await git(box.dir, ['remote', 'set-url', 'origin', url]);
    box.account = RemoteAuth({
      url: AuthProfile(
        id: 'a',
        host: 'git.example.com',
        username: 'git',
        spec: AuthSsh(privateKeyPath: key),
      ),
    });
  });
  tearDown(() => box.dispose());

  Future<ActionResult> fetch({required bool askpass, bool agent = false}) {
    box.runner = _Runner(box.root, {
      'PATH': [
        bin.path,
        Platform.environment['PATH'],
      ].join(Platform.isWindows ? ';' : ':'),
      if (askpass)
        'SSH_ASKPASS': p.join(bin.path, 'askpass').replaceAll(r'\', '/'),
      if (agent) 'SSH_AUTH_SOCK': '/tmp/agent',
    });
    return box.service.fetch(box.repo, prompt: prompt, progress: box.sink);
  }

  String? error() => box.sink.operations.single.errorMessage;

  test('a graphical askpass gives the passphrase of a key', () async {
    final theirs = await box.onServer(
      'refs/heads/master',
      await sha(box.dir, 'HEAD'),
      {'new.txt': '1\n'},
    );
    final result = await fetch(askpass: true);
    expect(result.outcome, ActionOutcome.success, reason: error());
    expect(await sha(box.dir, 'origin/master'), theirs);
    expect(exists(bin.path, 'terminal'), isFalse);
  });

  test('a refused key opens no window for a password', () async {
    write(bin.path, 'refused-key', '');
    expect((await fetch(askpass: true)).outcome, ActionOutcome.failed);
    expect(read(bin.path, 'asked'), startsWith('Enter passphrase for key'));
    expect(read(bin.path, 'asked').trim().split('\n'), hasLength(1));
    // The app asks for another account instead.
    expect(prompt.asked, 1);
  });

  test('without one and with an agent it says to load the key', () async {
    await fetch(askpass: false, agent: true);
    expect(error(), contains('Load the key with ssh-add'));
    expect(error(), isNot(contains('start GitOpen')));
    expect(prompt.asked, 0);
  });

  test('without an agent too it says how to start one', () async {
    expect((await fetch(askpass: false)).outcome, ActionOutcome.failed);
    // The only way on a Windows computer as it comes: Git's own ssh does not
    // use the agent of Windows.
    expect(error(), contains('Git Bash on Windows'));
    expect(error(), contains(r'eval "$(ssh-agent)"'));
    expect(error(), contains('start GitOpen from there'));
    // Another prompt for an account would only choose the same key again.
    expect(prompt.asked, 0);
    expect(exists(bin.path, 'terminal'), isFalse);
  });

  test('a server never seen before must be accepted once', () async {
    write(bin.path, 'unknown-host', '');
    expect((await fetch(askpass: false)).outcome, ActionOutcome.failed);
    expect(error(), contains('Connect to it once in a terminal'));
    expect(prompt.asked, 0);
  });
}
