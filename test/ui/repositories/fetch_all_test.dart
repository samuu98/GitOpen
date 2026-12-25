import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/auth/auth_profile.dart';
import 'package:gitopen/application/auth/auth_profile_store.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/repositories/fetch_all.dart';

import '../../_helpers/in_memory_db.dart';

class _NoProfiles implements AuthProfileStore {
  @override
  Future<List<AuthProfile>> list() async => const [];

  @override
  Future<AuthProfile?> get(String id) async => null;

  @override
  Future<List<AuthProfile>> forHost(String host) async => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

void main() {
  late Directory root;
  late HttpServer server;
  late ProviderContainer container;

  /// Asked for a repository called "slow…", and never answered.
  final held = <HttpRequest>[];

  String pathOf(String name) => '${root.path}/$name'.replaceAll(r'\', '/');
  RepoLocation at(String name) =>
      RepoLocation(RepoId(name), pathOf(name), name);

  String git(String name, List<String> args) {
    final result = Process.runSync('git', [
      '-c', 'user.name=Ada', '-c', 'user.email=ada@meridian.dev', //
      '-c', 'commit.gpgsign=false', ...args,
    ], workingDirectory: pathOf(name));
    if (result.exitCode != 0) fail('$args: ${result.stderr}');
    return (result.stdout as String).trim();
  }

  void create(String name, {String? remote}) {
    Directory(pathOf(name)).createSync();
    git(name, ['init', '-q', '-b', 'main']);
    if (remote != null) git(name, ['remote', 'add', 'origin', remote]);
  }

  /// One whose server has a commit it does not know.
  void createBehind(String name) {
    create('$name-server');
    git('$name-server', ['commit', '-q', '--allow-empty', '-m', 'Start']);
    create(name, remote: '../$name-server');
  }

  String serverAt(String name) => 'http://127.0.0.1:${server.port}/$name.git';

  FetchAll fetchAll() => container.read(fetchAllProvider.notifier);
  FetchAllState state() => container.read(fetchAllProvider);

  Future<void> until(bool Function() done) async {
    while (!done()) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  setUp(() async {
    root = Directory.systemTemp.createTempSync('gitopen_fetch_all');
    held.clear();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0)
      ..listen((request) {
        if (request.uri.path.startsWith('/slow')) {
          held.add(request);
          return;
        }
        request.response
          ..statusCode = HttpStatus.unauthorized
          ..headers.set('WWW-Authenticate', 'Basic realm="Meridian"');
        unawaited(request.response.close());
      });
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(newInMemoryDb()),
        authProfileStoreProvider.overrideWithValue(_NoProfiles()),
      ],
    );
  });
  tearDown(() async {
    fetchAll().stop();
    await until(() => container.read(busyProvider).actions.isEmpty);
    container.dispose();
    await server.close(force: true);
    if (Platform.isWindows) {
      Process.runSync('attrib', ['-R', '${root.path}\\*', '/S', '/D']);
    }
    root.deleteSync(recursive: true);
  });

  test('one that fails and one that hangs do not stop the others', () async {
    createBehind('one');
    createBehind('two');
    create('local');
    create('broken', remote: '../nowhere');
    create('slow', remote: serverAt('slow'));
    fetchAll().fetch([
      for (final name in ['slow', 'broken', 'local', 'one', 'two']) at(name),
    ]);
    await until(() => state().done == 4 && held.isNotEmpty);

    for (final name in ['one', 'two']) {
      expect(state().rows[RepoId(name)], isNull);
      expect(
        git(name, ['rev-parse', 'origin/main']),
        git('$name-server', ['rev-parse', 'main']),
      );
    }
    expect(state().rows[const RepoId('slow')], isA<FetchRunning>());
    expect(state().rows[const RepoId('local')], isA<FetchWithoutRemote>());
    final failed = state().rows[const RepoId('broken')]! as FetchFailed;
    expect(failed.reason, 'There is no repository at this address.');
    expect(failed.detail, contains('does not appear to be a git repository'));
    expect(state().isRunning, isTrue);
    expect(state().succeeded, isFalse);

    // Retry, with its server back, while the slow one still runs.
    create('nowhere');
    git('nowhere', ['commit', '-q', '--allow-empty', '-m', 'Back']);
    fetchAll().fetch([at('broken')]);
    expect(state().rows[const RepoId('broken')], isA<FetchWaiting>());
    await until(() => state().done == 5);
    expect(state().rows[const RepoId('broken')], isNull);
    expect(state().total, 6);
  });

  test(
    'runs three at a time, and Stop ends them and starts no other',
    () async {
      final repos = [
        for (final name in ['slow1', 'slow2', 'slow3', 'slow4', 'slow5'])
          at(name),
      ];
      for (final repo in repos) {
        create(repo.displayName, remote: serverAt(repo.displayName));
      }
      fetchAll().fetch(repos);
      await until(() => held.length == 3);
      expect(state().rows.values.whereType<FetchRunning>(), hasLength(3));
      expect(state().rows.values.whereType<FetchWaiting>(), hasLength(2));

      fetchAll()
        ..stop()
        ..stop();
      expect(state().rows, isEmpty);
      expect(state().isRunning, isFalse);
      await until(() => container.read(busyProvider).actions.isEmpty);
      expect(held, hasLength(3));

      // Asked for again at once, none is lost.
      fetchAll()
        ..fetch(repos.take(3).toList())
        ..stop()
        ..fetch(repos.take(3).toList());
      await until(() => held.length == 6);
      expect(state().rows.values.whereType<FetchRunning>(), hasLength(3));
    },
  );

  test('one that needs a password says so and asks nobody', () async {
    create('private', remote: serverAt('private'));
    final asked = File('${root.path}/asked');
    // What git would ask, and what a credential manager is told.
    git('private', [
      'config', 'core.askPass', 'echo asked >> "${pathOf('asked')}"; echo', //
    ]);
    git('private', ['config', 'credential.helper', '']);
    git('private', [
      'config', '--add', 'credential.helper', //
      '!f() { echo "\$GCM_INTERACTIVE" >> "${pathOf('manager')}"; }; f',
    ]);
    fetchAll().fetch([at('private')]);
    await until(() => !state().isRunning);

    final failed = state().rows[const RepoId('private')]! as FetchFailed;
    expect(failed.reason, 'Sign in needed');
    expect(asked.existsSync(), isFalse);
    expect(
      File('${root.path}/manager').readAsLinesSync(),
      everyElement('never'),
    );
    expect(container.read(operationsProvider), isEmpty);
  });

  test('ssh is told not to ask', () async {
    create('ssh', remote: 'ssh://git@127.0.0.1/ssh.git');
    git('ssh', [
      'config', 'core.sshCommand', //
      'sh -c \'echo "\$@" >> "${pathOf('ssh-args')}"; exit 1\' ssh',
    ]);
    fetchAll().fetch([at('ssh')]);
    await until(() => !state().isRunning);
    expect(state().rows[const RepoId('ssh')], isA<FetchFailed>());
    expect(
      File('${root.path}/ssh-args').readAsStringSync(),
      contains('BatchMode=yes'),
    );
  });

  test('says in words what git said', () {
    expect(
      fetchFailureInWords(
        'git fetch failed (128): remote: Counting\n'
        "fatal: unable to access 'https://a.dev/': Could not resolve host\n",
      ),
      'The server at this address was not found.',
    );
    expect(
      fetchFailureInWords(
        'git fetch failed (128): remote: Counting\n'
        "fatal: unable to access 'https://a.dev/': No space left\n",
      ),
      'No space left',
    );
    expect(fetchFailureInWords('something else\n'), 'something else');
    expect(fetchFailureInWords(' \n'), 'Git did not say why');
  });
}
