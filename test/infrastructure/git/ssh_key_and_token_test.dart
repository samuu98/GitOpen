@Timeout(Duration(minutes: 4))
library;

import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/auth/auth_profile.dart';
import 'package:gitopen/application/auth/auth_resolver.dart';
import 'package:gitopen/application/auth/auth_spec.dart';
import 'package:gitopen/application/git/auth_failure_classifier.dart';
import 'package:gitopen/application/git/git_action_ports.dart';
import 'package:gitopen/application/git/git_actions_service.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/settings/app_settings_notifier.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/auth/secure_auth_profile_store.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';
import 'package:path/path.dart' as p;

import '../../_helpers/fake_settings_store.dart';
import '../../_helpers/git_http_host.dart';
import '../../_helpers/git_sandbox.dart';
import '../../_helpers/memory_auth_storage.dart';
import '../../_helpers/remote_sandbox.dart';

/// Stands in for ssh in front of a local repository: only the saved key opens
/// it.
const _ssh = r'''
#!/bin/sh
case " $* " in
  *" -i /keys/saved "*) ;;
  *)
    echo 'git@github.com: Permission denied (publickey).' >&2
    exit 255
    ;;
esac
while [ "$1" != git@github.com ]; do shift; done
shift
exec sh -c "$*"
''';

class _Runner extends IsolatedGitRunner {
  _Runner(super.home, this.bin);
  final String bin;

  @override
  Future<Process> start(
    String workingDir,
    List<String> args, {
    Map<String, String> environment = const {},
    GitProcessStarter? startProcess,
  }) => super.start(
    workingDir,
    args,
    environment: {
      'PATH': [
        bin,
        Platform.environment['PATH'],
      ].join(Platform.isWindows ? ';' : ':'),
      ...environment,
    },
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
  late ProviderContainer container;
  late AuthProfile key;
  late _Prompt prompt;

  setUp(() async {
    box = await RemoteSandbox.create();
    final bin = Directory(p.join(box.root.path, 'bin'))..createSync();
    write(bin.path, 'ssh', _ssh);
    if (!Platform.isWindows) {
      await Process.run('chmod', ['+x', p.join(bin.path, 'ssh')]);
    }
    final url = 'git@github.com:${box.server}';
    await git(box.dir, ['remote', 'set-url', 'origin', url]);
    write(box.dir, 'new.txt', '1\n');
    await git(box.dir, ['add', '.']);
    await git(box.dir, ['commit', '-q', '-m', 'new']);
    prompt = _Prompt();
    container = ProviderContainer(
      overrides: [
        gitProcessRunnerProvider.overrideWithValue(_Runner(box.root, bin.path)),
        authProfileStoreProvider.overrideWithValue(
          SecureAuthProfileStore(storage: MemoryAuthStorage()),
        ),
        appSettingsProvider.overrideWith(
          (_) => AppSettingsNotifier(FakeSettingsStore({})),
        ),
      ],
    );
    addTearDown(container.dispose);
    await container.read(appSettingsProvider.notifier).loaded;
    key = await container
        .read(authProfileStoreProvider)
        .upsert(
          host: 'github.com',
          username: 'my key',
          spec: const AuthSsh(privateKeyPath: '/keys/saved'),
        );
  });
  tearDown(() => box.dispose());

  AppSettingsNotifier settings() =>
      container.read(appSettingsProvider.notifier);
  Future<AuthProfile> signIn() async {
    final account = await container
        .read(authProfileStoreProvider)
        .upsert(
          host: 'github.com',
          username: 'octo',
          spec: const AuthGitHubOauth('token'),
        );
    await settings().setAuthBinding(
      accountBindingKey(box.repo.id.value, account.spec),
      account.id,
    );
    return account;
  }

  Future<void> expectPushed() async {
    final result = await container
        .read(gitActionsServiceProvider)
        .push(
          box.repo,
          remote: 'origin',
          branch: 'master',
          prompt: prompt,
          progress: box.sink,
        );
    expect(
      result.outcome,
      ActionOutcome.success,
      reason: box.sink.operations.last.errorMessage,
    );
    expect(prompt.asked, 0);
    expect(await sha(box.server, 'master'), await sha(box.dir, 'HEAD'));
  }

  test('a push over SSH uses the saved key after a sign-in', () async {
    final account = await signIn();
    expect(
      (await container.read(repoActiveProfileProvider(box.repo).future))?.id,
      account.id,
    );
    await expectPushed();
  });

  test('a key chosen by an older version stays after a sign-in', () async {
    final store = container.read(authProfileStoreProvider);
    await store.upsert(
      host: 'github.com',
      username: 'another key',
      spec: const AuthSsh(privateKeyPath: '/keys/other'),
    );
    await settings().setAuthBinding(box.repo.id.value, key.id);
    await signIn();
    await expectPushed();
  });
}
