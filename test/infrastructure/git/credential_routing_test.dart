import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/auth/auth_profile.dart';
import 'package:gitopen/application/auth/auth_spec.dart';
import 'package:gitopen/application/auth/git_url.dart';
import 'package:gitopen/application/git/auth_failure_classifier.dart';
import 'package:gitopen/application/git/git_action_ports.dart';
import 'package:gitopen/application/git/git_actions_service.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/git_lfs/git_lfs_service.dart';
import 'package:gitopen/application/operations/running_operation.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/settings/app_settings_notifier.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';
import 'package:gitopen/infrastructure/persistence/settings_repository.dart';
import 'package:logger/logger.dart';
import 'package:path/path.dart' as p;

import '../../_helpers/auth_profiles.dart';
import '../../_helpers/git_http_host.dart';
import '../../_helpers/in_memory_db.dart';

const _user = 'alice';
const _secret = r"se'gr$eto%1";

void main() {
  late Directory temp;
  late IsolatedGitRunner git;
  late GitHttpHost hostA;
  late GitHttpHost hostB;
  late RepoLocation repo;
  late ProviderContainer container;
  late FakeProfiles profiles;
  final progress = _Progress();

  Future<String> run(List<String> args, {String? cwd}) =>
      git.run(cwd ?? repo.path, args);

  setUp(() async {
    temp = Directory.systemTemp.createTempSync('gitopen-auth-');
    git = IsolatedGitRunner(temp);
    final served = Directory(p.join(temp.path, 'served'))..createSync();
    final work = Directory(p.join(temp.path, 'work'))..createSync();
    repo = RepoLocation(const RepoId('repo'), work.path, 'work');
    await run(['init', '-q']);
    await run(['commit', '-q', '--allow-empty', '-m', 'first']);
    await run(['branch', 'feature']);
    await run(['clone', '-q', '--bare', '.', p.join(served.path, 'x.git')]);
    await run(['tag', 'v1']);
    hostA = await GitHttpHost.start(served, user: _user, secret: _secret);
    hostB = await GitHttpHost.start(served);
    await run(['remote', 'add', 'origin', '${hostA.origin}/x.git']);
    await run(['remote', 'add', 'other', '${hostB.origin}/x.git']);
    // Tracking refs without contacting a server.
    for (final remote in ['origin', 'other']) {
      for (final branch in ['main', 'feature']) {
        await run(['update-ref', 'refs/remotes/$remote/$branch', branch]);
      }
    }
    profiles = FakeProfiles([_profile('a', hostA.host)]);
    final db = newInMemoryDb();
    container = ProviderContainer(
      overrides: [
        gitProcessRunnerProvider.overrideWithValue(git),
        authProfileStoreProvider.overrideWithValue(profiles),
        appSettingsProvider.overrideWith(
          (ref) => AppSettingsNotifier(SettingsRepository(db)),
        ),
      ],
    );
    git.launched.clear();
    addTearDown(() async {
      container.dispose();
      await db.close();
      await hostA.close();
      await hostB.close();
      temp.deleteSync(recursive: true);
    });
  });

  GitActionsService service() => container.read(gitActionsServiceProvider);

  void expectSecretNotInArguments() {
    for (final arg in git.launched.expand((args) => args)) {
      expect(arg, isNot(contains(_secret)));
      expect(arg, isNot(contains(base64.encode(utf8.encode(_secret)))));
      expect(
        arg,
        isNot(contains(base64.encode(utf8.encode('$_user:$_secret')))),
      );
    }
  }

  final operations =
      <String, Future<ActionResult> Function(String remote, AuthPrompt)>{
        'fetch': (remote, prompt) => service().fetchRemote(
          repo,
          remote,
          prompt: prompt,
          progress: progress,
        ),
        'push': (remote, prompt) => service().push(
          repo,
          remote: remote,
          branch: 'main',
          prompt: prompt,
          progress: progress,
        ),
        'push tag': (remote, prompt) async {
          await run(['config', 'remote.pushDefault', remote]);
          return service().pushTag(
            repo,
            'v1',
            prompt: prompt,
            progress: progress,
          );
        },
        'delete remote branch': (remote, prompt) async =>
            service().deleteRemoteBranch(
              repo,
              '$remote/feature',
              sha: (await run(['rev-parse', 'feature'])).trim(),
              prompt: prompt,
              progress: progress,
            ),
        'pull': (remote, prompt) async {
          await run(['branch', '--set-upstream-to=$remote/main']);
          return service().pull(
            repo,
            PullStrategy.ffOnly,
            prompt: prompt,
            progress: progress,
          );
        },
      };

  for (final MapEntry(key: name, value: operation) in operations.entries) {
    for (final bound in [false, true]) {
      test('$name sends nothing to a host without a saved account '
          '(repo binding: $bound)', () async {
        if (bound) {
          await container
              .read(appSettingsProvider.notifier)
              .setAuthBinding('repo', 'a');
        }
        final result = await operation('other', _Prompt());
        expect(result.outcome, ActionOutcome.failed);
        expect(hostB.requests, isNotEmpty);
        expect(hostB.credentials, isEmpty);
        expectSecretNotInArguments();
      });
    }

    test('$name signs in to the host of the saved account', () async {
      final result = await operation('origin', _Prompt());
      expect(result.outcome, ActionOutcome.success, reason: progress.error);
      expect(hostA.credentials, contains('$_user:$_secret'));
      expectSecretNotInArguments();
    });

    test('$name does not follow a redirect with the credential', () async {
      hostA.redirectTo = hostB.origin;
      final result = await operation('origin', _Prompt());
      expect(result.outcome, ActionOutcome.failed);
      expect(hostA.credentials, isNotEmpty);
      expect(hostB.credentials, isEmpty);
    });
  }

  test('requests after a redirect carry no credential', () async {
    final moved = await GitHttpHost.start(hostA.root, open: true);
    final open = await GitHttpHost.start(hostA.root, open: true);
    addTearDown(moved.close);
    addTearDown(open.close);
    moved.redirectTo = open.origin;
    profiles.add(_profile('moved', moved.host));
    await run(['remote', 'set-url', 'origin', '${moved.origin}/x.git']);
    for (final name in ['fetch', 'push']) {
      final result = await operations[name]!('origin', _Prompt());
      expect(result.outcome, ActionOutcome.success, reason: progress.error);
    }
    expect(open.requests.map((r) => r.path), contains(endsWith('-pack')));
    expect(open.credentials, isEmpty);
  });

  test('clone signs in to the host in the URL only', () async {
    final write = container.read(gitWriteOperationsProvider);
    const auth = AuthHttpsBasic(username: _user, password: _secret);
    final target = p.join(temp.path, 'cloned');
    await write
        .clone('${hostA.origin}/x.git', target, auth: auth)
        .drain<void>();
    expect(File(p.join(target, '.git', 'HEAD')).existsSync(), isTrue);
    expectSecretNotInArguments();

    hostA.redirectTo = hostB.origin;
    await expectLater(
      write
          .clone('${hostA.origin}/x.git', '$target-2', auth: auth)
          .drain<void>(),
      throwsA(anything),
    );
    expect(hostB.requests, isNotEmpty);
    expect(hostB.credentials, isEmpty);
  });

  test('a credential typed for a plain HTTP server is refused', () async {
    final before = git.launched.length;
    await expectLater(
      container
          .read(gitWriteOperationsProvider)
          .clone('http://me:$_secret@git.invalid/x.git', p.join(temp.path, 'c'))
          .drain<void>(),
      throwsA(
        isA<GitProcessException>().having(
          (e) => e.stderr,
          'stderr',
          plainHttpMessage,
        ),
      ),
    );
    expect(git.launched.length, before);
  });

  test('a saved account on a plain HTTP server is explained', () async {
    // The server is reached through a proxy, so its name is not this machine.
    const host = 'git.example.com';
    await run(['config', 'http.proxy', hostA.origin]);
    await run(['remote', 'set-url', 'origin', 'http://$host/x.git']);
    profiles.add(_profile('plain', host));
    // Git asks this before it would ask on the terminal.
    final seen = p.join(temp.path, 'seen').replaceAll(r'\', '/');
    await run([
      'config',
      'credential.helper',
      '!f() { echo "prompt=\$GIT_TERMINAL_PROMPT" > "$seen"; }; f',
    ]);
    for (final name in ['fetch', 'push', 'pull']) {
      final prompt = _Prompt();
      final result = await operations[name]!('origin', prompt);
      expect(result.outcome, ActionOutcome.failed);
      expect(progress.error, plainHttpMessage);
      expect(prompt.host, isNull);
      expect(File(seen).readAsStringSync(), 'prompt=0\n');
    }
    expect(hostA.requests, isNotEmpty);
    expect(hostA.credentials, isEmpty);
  });

  test('a credential in the clone URL is used but never kept', () async {
    final logged = <String>[];
    void listen(LogEvent event) => logged.add('${event.message}');
    Logger.addLogListener(listen);
    addTearDown(() => Logger.removeLogListener(listen));
    final write = container.read(gitWriteOperationsProvider);
    final info = '$_user:${Uri.encodeComponent(_secret)}';
    final target = p.join(temp.path, 'cloned');
    final url = 'http://$info@${hostA.host}/x.git';
    await write.clone(url, target).drain<void>();
    expect(
      (await run(['config', 'remote.origin.url'], cwd: target)).trim(),
      '${hostA.origin}/x.git',
    );
    expect(hostA.credentials.toSet(), {'$_user:$_secret'});

    Object? error;
    try {
      await write
          .clone('http://$info@${hostB.host}/x', '$target-2')
          .drain<void>();
    } on Object catch (e) {
      error = e;
    }
    for (final text in [
      '$error',
      ...logged,
      ...git.launched.expand((a) => a),
    ]) {
      expect(text, isNot(contains(_secret)));
      expect(text, isNot(contains(info)));
    }
    expect(logged, isNotEmpty);
  });

  test('a remote URL with a password is refused before git runs', () async {
    final write = container.read(gitWriteOperationsProvider);
    const url = 'https://user:token@host/x.git';
    for (final result in [
      await write.addRemote(repo, 'new', url),
      await write.setRemoteUrl(repo, 'origin', url),
    ]) {
      expect(result, isA<GitFailure<void>>());
    }
    expect(git.launched, isEmpty);
  });

  test('the account follows the identity git would commit with', () async {
    profiles
      ..clear()
      ..add(_profile('home', hostA.host, emails: {'test@example.com'}))
      ..add(_profile('work', hostA.host, emails: {'work@example.com'}));
    final resolver = container.read(authResolverProvider);
    expect((await resolver.resolveForRepo(repo))?.id, 'home');
    File(p.join(temp.path, 'work.inc')).writeAsStringSync(
      '[user]\n\temail = work@example.com\n',
    );
    File(git.config).writeAsStringSync(
      '[includeIf "gitdir/i:**/work/.git"]\n\tpath = work.inc\n',
      mode: FileMode.append,
    );
    expect((await resolver.resolveForRepo(repo))?.id, 'work');
  });

  test('a second remote uses the account saved for its own host', () async {
    final second = await GitHttpHost.start(
      hostA.root,
      user: 'bob',
      secret: 'token-b',
    );
    addTearDown(second.close);
    await run(['remote', 'set-url', 'other', '${second.origin}/x.git']);
    profiles.add(_profile('b', second.host, user: 'bob', secret: 'token-b'));
    final result = await operations['fetch']!('other', _Prompt());
    expect(result.outcome, ActionOutcome.success, reason: progress.error);
    expect(second.credentials.toSet(), {'bob:token-b'});
  });

  test('distinct fetch and push URLs each use their own account', () async {
    final pushHost = await GitHttpHost.start(
      hostA.root,
      user: 'bob',
      secret: 'token-b',
    );
    addTearDown(pushHost.close);
    final url = '${pushHost.origin}/x.git';
    await run(['remote', 'set-url', '--push', 'origin', url]);
    profiles.add(_profile('b', pushHost.host, user: 'bob', secret: 'token-b'));

    for (final operation in ['fetch', 'push']) {
      final result = await operations[operation]!('origin', _Prompt());
      expect(result.outcome, ActionOutcome.success, reason: progress.error);
    }
    expect(hostA.credentials.toSet(), {'$_user:$_secret'});
    expect(pushHost.credentials.toSet(), {'bob:token-b'});
  });

  test('a push to several hosts signs in to each with its account', () async {
    final second = await GitHttpHost.start(
      hostA.root,
      user: 'bob',
      secret: 'token-b',
    );
    addTearDown(second.close);
    for (final host in [hostA, second]) {
      final url = '${host.origin}/x.git';
      await run(['remote', 'set-url', '--add', '--push', 'origin', url]);
    }
    profiles.add(_profile('b', second.host, user: 'bob', secret: 'token-b'));
    final result = await operations['push']!('origin', _Prompt());
    expect(result.outcome, ActionOutcome.success, reason: progress.error);
    expect(hostA.credentials.toSet(), {'$_user:$_secret'});
    expect(second.credentials.toSet(), {'bob:token-b'});
  });

  test('a bare push follows pushRemote', () async {
    await run(['config', 'remote.origin.url', '${hostB.origin}/x.git']);
    await run(['remote', 'add', 'mine', '${hostA.origin}/x.git']);
    await run(['config', 'branch.main.remote', 'origin']);
    await run(['config', 'branch.main.merge', 'refs/heads/main']);
    await run(['config', 'branch.main.pushRemote', 'mine']);
    await run(['config', 'push.default', 'current']);
    final result = await service().push(
      repo,
      prompt: _Prompt(),
      progress: progress,
    );
    expect(result.outcome, ActionOutcome.success, reason: progress.error);
    expect(hostA.credentials, isNotEmpty);
    expect(hostB.requests, isEmpty);
  });

  group('Git LFS', () {
    late HttpServer storage;
    late Map<String, String> transferHeaders;
    final stored = <String, List<int>>{};
    final storageCredentials = <String?>[];
    late bool available;

    setUp(() async {
      final version = await Process.run('git', ['lfs', 'version']);
      available = version.exitCode == 0;
      if (!available) return;
      stored.clear();
      storageCredentials.clear();
      transferHeaders = {'Authorization': 'Bearer from-server'};
      storage = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => storage.close(force: true));
      storage.listen((request) async {
        final credential = request.headers.value('authorization');
        storageCredentials.add(credential);
        final body = await request.fold(<int>[], (all, d) => all..addAll(d));
        final name = request.uri.pathSegments.last;
        if (credential == null) {
          request.response
            ..statusCode = HttpStatus.unauthorized
            ..headers.set('WWW-Authenticate', 'Basic realm="storage"');
        } else if (request.method == 'PUT') {
          stored[name] = body;
        } else {
          request.response.add(stored[name]!);
        }
        await request.response.close();
      });
      hostA.extra = (request) async {
        if (!request.uri.path.contains('/info/lfs/')) return false;
        final body = await utf8.decodeStream(request);
        final response = request.response
          ..headers.set('content-type', 'application/vnd.git-lfs+json');
        if (request.uri.path.endsWith('/objects/batch')) {
          final batch = jsonDecode(body) as Map<String, dynamic>;
          final objects = (batch['objects'] as List)
              .cast<Map<String, dynamic>>();
          response.write(
            jsonEncode({
              'objects': [
                for (final object in objects)
                  {
                    ...object,
                    'actions': {
                      batch['operation']: {
                        'href':
                            'http://127.0.0.1:${storage.port}/${object['oid']}',
                        'header': transferHeaders,
                      },
                    },
                  },
              ],
            }),
          );
        } else {
          response.write('{"ours": [], "theirs": []}');
        }
        await response.close();
        return true;
      };
      await run(['lfs', 'install', '--local']);
      await run(['config', 'lfs.transfer.maxretries', '1']);
      await run(['lfs', 'track', '*.bin']);
      File(p.join(repo.path, 'a.bin')).writeAsStringSync('large content');
      await run(['add', '.']);
      await run(['commit', '-q', '-m', 'lfs']);
      git.launched.clear();
    });

    GitLfsService lfs() => container.read(gitLfsServiceProvider);
    Future<ActionResult> push() =>
        lfs().push(repo, prompt: _Prompt(), progress: progress);

    test('push, fetch and pull sign in to the matching host only', () async {
      if (!available) return markTestSkipped('git lfs is not installed');
      var result = await push();
      expect(result.outcome, ActionOutcome.success, reason: progress.error);
      expect(git.launched.last, containsAllInOrder(['push', 'origin']));
      expect(git.launched.last.last, 'refs/heads/main');
      expect(stored.values.map(utf8.decode), ['large content']);

      final cache = Directory(p.join(repo.path, '.git', 'lfs', 'objects'))
        ..deleteSync(recursive: true);
      result = await lfs().fetch(repo, prompt: _Prompt(), progress: progress);
      expect(result.outcome, ActionOutcome.success, reason: progress.error);
      expect(cache.existsSync(), isTrue);

      cache.deleteSync(recursive: true);
      final file = File(p.join(repo.path, 'a.bin'))..deleteSync();
      result = await lfs().pull(repo, prompt: _Prompt(), progress: progress);
      expect(result.outcome, ActionOutcome.success, reason: progress.error);
      expect(file.readAsStringSync(), 'large content');

      expect(hostA.credentials.toSet(), {'$_user:$_secret'});
      expect(storageCredentials.toSet(), {'Bearer from-server'});
      expectSecretNotInArguments();
    });

    test('a storage host that asks for a login gets nothing', () async {
      if (!available) return markTestSkipped('git lfs is not installed');
      transferHeaders = {};
      expect((await push()).outcome, ActionOutcome.failed);
      expect(storageCredentials, isNotEmpty);
      expect(storageCredentials.nonNulls, isEmpty);
    });

    test('a separate LFS host gets nothing', () async {
      if (!available) return markTestSkipped('git lfs is not installed');
      await run(['config', 'lfs.url', '${hostB.origin}/x.git/info/lfs']);
      expect((await push()).outcome, ActionOutcome.failed);
      expect(hostB.requests, isNotEmpty);
      expect(hostB.credentials, isEmpty);
    });
  });

  test('an account chosen after a rejection is used for that host', () async {
    profiles.clear();
    final prompt = _Prompt(_profile('a', hostA.host));
    final result = await operations['fetch']!('origin', prompt);
    expect(result.outcome, ActionOutcome.success, reason: progress.error);
    expect(prompt.host, hostA.host);
    expectSecretNotInArguments();
  });

  test('two token accounts for one host are asked about, a key is not one of '
      'them', () async {
    profiles
      ..add(_profile('b', hostA.host, user: 'bob', secret: 'token-b'))
      ..add(
        AuthProfile(
          id: 'key',
          host: hostA.host,
          username: 'key',
          spec: const AuthSsh(privateKeyPath: '/keys/id'),
        ),
      );
    final prompt = _Prompt(_profile('a', hostA.host));
    final result = await operations['fetch']!('origin', prompt);
    expect(result.outcome, ActionOutcome.success, reason: progress.error);
    expect(prompt.host, hostA.host);

    profiles
      ..clear()
      ..add(_profile('a', hostA.host))
      ..add(
        AuthProfile(
          id: 'key',
          host: hostA.host,
          username: 'key',
          spec: const AuthSsh(privateKeyPath: '/keys/id'),
        ),
      );
    final silent = _Prompt();
    final again = await operations['fetch']!('origin', silent);
    expect(again.outcome, ActionOutcome.success, reason: progress.error);
    expect(silent.host, isNull);
  });

  test('unreadable saved accounts leave git to its own sign-in', () async {
    profiles.failure = StateError('locked');
    final result = await operations['fetch']!('origin', _Prompt());
    expect(result.outcome, ActionOutcome.failed);
    expect(hostA.requests, isNotEmpty);
    expect(progress.error, 'Authentication required');
  });
}

AuthProfile _profile(
  String id,
  String host, {
  String user = _user,
  String secret = _secret,
  Set<String> emails = const {},
}) => AuthProfile(
  id: id,
  host: host,
  username: user,
  spec: AuthHttpsPat(username: user, token: secret),
  emails: emails,
);

/// Offers [answer] once, then cancels.
class _Prompt implements AuthPrompt {
  _Prompt([this.answer]);
  AuthProfile? answer;
  String? host;

  @override
  Future<AuthProfile?> forAccount(
    RepoLocation repo,
    AuthFailureReason reason, {
    required String? host,
  }) async {
    this.host = host;
    final chosen = answer;
    answer = null;
    return chosen;
  }
}

class _Progress implements ProgressSink {
  String? error;

  @override
  String start(
    OpKind kind,
    String label, {
    RepoLocation? repo,
    void Function()? onCancel,
  }) {
    error = null;
    return 'op';
  }

  @override
  void progress(String id, double? fraction, String phase) {}
  @override
  void success(String id) {}
  @override
  void failure(String id, String message) => error = message;
}
