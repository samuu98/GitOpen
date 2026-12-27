import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/repo_state_provider.dart';
import 'package:gitopen/application/workspaces/repo_glance.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/git_cli_repo_glance_reader.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';
import 'package:path/path.dart' as p;

/// Notes the commands, and hangs in the folders called "stuck".
class _WatchedRunner extends GitProcessRunner {
  final List<List<String>> commands = [];
  final List<Process> hanging = [];

  @override
  Future<Process> start(
    String workingDir,
    List<String> args, {
    Map<String, String> environment = const {},
    GitProcessStarter? startProcess,
  }) async {
    commands.add(args);
    if (p.basename(workingDir) != 'stuck') {
      return super.start(workingDir, args, environment: environment);
    }
    // Waits for an input that never comes.
    final process = await super.start(workingDir, ['hash-object', '--stdin']);
    hanging.add(process);
    return process;
  }
}

void main() {
  late Directory root;
  late _WatchedRunner runner;
  late GitCliRepoGlanceReader reader;

  String pathOf(String name) => p.join(root.path, name);
  RepoLocation at(String name) =>
      RepoLocation(RepoId(name), pathOf(name), name);
  Future<RepoSeen> seen(String name) async =>
      await reader.read(at(name)) as RepoSeen;

  void git(String name, List<String> args, {bool mayFail = false}) {
    final result = Process.runSync('git', [
      '-c', 'user.name=Ada', '-c', 'user.email=ada@meridian.dev', //
      '-c', 'commit.gpgsign=false', ...args,
    ], workingDirectory: pathOf(name));
    if (result.exitCode != 0 && !mayFail) fail('$args: ${result.stderr}');
  }

  void write(String name, String file, String text) =>
      File(p.join(pathOf(name), file)).writeAsStringSync(text);

  void commit(String name, String message) =>
      git(name, ['commit', '-q', '--allow-empty', '-m', message]);

  /// A repository with one commit, whose "main" follows the one of a server.
  void create(String name) {
    Directory(pathOf(name)).createSync();
    git(name, ['init', '-q', '-b', 'main']);
    write(name, 'a.txt', 'a\n');
    git(name, ['add', '-A']);
    commit(name, 'Start');
    git(name, ['init', '-q', '--bare', '-b', 'main', '../$name.git']);
    git(name, ['remote', 'add', 'origin', '../$name.git']);
    git(name, ['push', '-q', '-u', 'origin', 'main']);
  }

  /// Leaves "main" one commit behind its server.
  void fallBehind(String name) {
    commit(name, 'From a colleague');
    git(name, ['push', '-q']);
    git(name, ['reset', '-q', '--hard', 'HEAD~1']);
  }

  setUp(() {
    root = Directory.systemTemp.createTempSync('gitopen_glance');
    runner = _WatchedRunner();
    reader = GitCliRepoGlanceReader(runner: runner);
  });
  tearDown(() {
    if (Platform.isWindows) {
      Process.runSync('attrib', ['-R', '${root.path}\\*', '/S', '/D']);
    }
    root.deleteSync(recursive: true);
  });

  test('a clean repository has nothing waiting', () async {
    create('clean');
    final glance = await seen('clean');
    expect(glance.branch, 'main');
    expect(glance.upstream, 'origin/main');
    expect((glance.changed, glance.ahead, glance.behind), (0, 0, 0));
    expect(glance.isUpstreamGone, isFalse);
    expect(glance.operation, InProgressOp.none);
    expect(glance.lastFetch, isNull);
    expect(glance.needsAttention, isFalse);
  });

  test('counts files changed, commits to push and to pull', () async {
    create('busy');
    write('busy', 'a.txt', 'b\n');
    write('busy', 'new.txt', 'n\n');
    expect((await seen('busy')).changed, 2);
    git('busy', ['stash', '-q', '-u']);

    fallBehind('busy');
    var glance = await seen('busy');
    expect((glance.changed, glance.ahead, glance.behind), (0, 0, 1));
    expect(glance.needsAttention, isTrue);

    commit('busy', 'Mine');
    commit('busy', 'Mine too');
    glance = await seen('busy');
    expect((glance.ahead, glance.behind), (2, 1));

    git('busy', ['reset', '-q', '--hard', 'origin/main']);
    commit('busy', 'Mine');
    glance = await seen('busy');
    expect((glance.ahead, glance.behind), (1, 0));
  });

  test(
    'counts the files in a new folder once and leaves ignored files out',
    () async {
      create('new');
      Directory(
        p.join(pathOf('new'), 'src', 'sub'),
      ).createSync(recursive: true);
      write('new', 'src/one', 'a');
      write('new', 'src/sub/two', 'b');
      write('new', 'src/out.tmp', 'ignored');
      write('new', '.git/info/exclude', '*.tmp\n');
      expect((await seen('new')).changed, 2);

      // Both a staged deletion and an untracked replacement at the same path.
      git('new', ['rm', '--cached', 'a.txt']);
      expect((await seen('new')).changed, 3);
    },
  );

  test('tells no upstream from one that is gone', () async {
    create('alone');
    git('alone', ['switch', '-q', '-c', 'side']);
    var glance = await seen('alone');
    expect(glance.branch, 'side');
    expect(glance.upstream, isNull);
    expect(glance.isUpstreamGone, isFalse);

    git('alone', ['push', '-q', '-u', 'origin', 'side']);
    git('alone', ['push', '-q', 'origin', ':side']);
    glance = await seen('alone');
    expect(glance.upstream, 'origin/side');
    expect(glance.isUpstreamGone, isTrue);
  });

  test('a repository without commits is read', () async {
    Directory(pathOf('new')).createSync();
    git('new', ['init', '-q', '-b', 'main']);
    write('new', 'a.txt', 'a\n');
    final glance = await seen('new');
    expect(glance.headSha, isNull);
    expect(glance.branch, 'main');
    expect(glance.changed, 1);
    expect(await reader.hasRemote(at('new')), isFalse);
  });

  test('says where a detached HEAD is', () async {
    create('detached');
    git('detached', ['switch', '-q', '--detach']);
    final glance = await seen('detached');
    expect(glance.isDetached, isTrue);
    expect(glance.branch, isNull);
    expect(glance.headSha, isNotNull);
    expect(await reader.hasRemote(at('detached')), isTrue);
  });

  test('finds a rebase that stopped, with its step', () async {
    create('rebasing');
    git('rebasing', ['switch', '-q', '-c', 'side']);
    write('rebasing', 'a.txt', 'side\n');
    git('rebasing', ['commit', '-q', '-a', '-m', 'Side']);
    git('rebasing', ['switch', '-q', 'main']);
    write('rebasing', 'a.txt', 'main\n');
    git('rebasing', ['commit', '-q', '-a', '-m', 'Main']);
    git('rebasing', ['rebase', 'side'], mayFail: true);
    final glance = await seen('rebasing');
    expect(glance.operation, InProgressOp.rebase);
    expect(glance.step, (current: 1, total: 1));
    expect(glance.needsAttention, isTrue);
  });

  test('a linked worktree has its own branch and the shared fetch', () async {
    create('main');
    git('main', ['worktree', 'add', '-q', '-b', 'side', '../linked']);
    final fetched = DateTime(2026, 1, 1, 10);
    File(p.join(pathOf('main'), '.git', 'FETCH_HEAD'))
      ..writeAsStringSync('sha\n')
      ..setLastModifiedSync(fetched);
    write('linked', 'a.txt', 'b\n');
    final glance = await seen('linked');
    expect(glance.branch, 'side');
    expect(glance.changed, 1);
    expect(glance.lastFetch, fetched);
    expect((await seen('main')).changed, 0);
  });

  test('says why a repository cannot be read', () async {
    create('outer');
    // Git would answer for the repository around these.
    Directory(pathOf('outer/plain')).createSync();
    Directory(pathOf('outer/broken/.git')).createSync(recursive: true);
    for (final (name, trouble) in [
      ('gone', RepoTrouble.missing),
      ('outer.git', RepoTrouble.bare),
      ('outer/plain', RepoTrouble.notARepository),
      ('outer/broken', RepoTrouble.notARepository),
    ]) {
      final glance = await reader.read(at(name));
      expect(
        glance,
        isA<RepoUnreadable>().having((g) => g.trouble, 'trouble', trouble),
        reason: name,
      );
    }
  });

  test('a git that hangs is given up', () async {
    Directory(pathOf('stuck/.git')).createSync(recursive: true);
    reader = GitCliRepoGlanceReader(
      runner: runner,
      timeout: const Duration(milliseconds: 300),
    );
    final glance = await reader.read(at('stuck'));
    expect((glance as RepoUnreadable).trouble, RepoTrouble.slow);
    await Future.wait([for (final git in runner.hanging) git.exitCode]);
  });

  test('takes no lock and writes nothing', () async {
    create('read');
    git('read', ['fetch', '-q']);
    // Same content, other time: git would refresh the index if it could.
    File(
      p.join(pathOf('read'), 'a.txt'),
    ).setLastModifiedSync(DateTime(2026, 1, 1, 10));
    final watched = [
      for (final name in ['index', 'FETCH_HEAD'])
        File(p.join(pathOf('read'), '.git', name)),
    ];
    for (final file in watched) {
      file.setLastModifiedSync(DateTime(2026, 1, 1, 11));
    }
    final before = [for (final file in watched) file.readAsBytesSync()];

    expect((await seen('read')).changed, 0);
    expect(await reader.hasRemote(at('read')), isTrue);

    for (final (i, file) in watched.indexed) {
      expect(file.readAsBytesSync(), before[i], reason: file.path);
      expect(file.lastModifiedSync(), DateTime(2026, 1, 1, 11));
    }
    expect(runner.commands, isNotEmpty);
    for (final command in runner.commands) {
      expect(command.first, '--no-optional-locks', reason: '$command');
    }
  });

  test('one that hangs holds nobody, and leaving stops it', () async {
    create('one');
    Directory(pathOf('stuck/.git')).createSync(recursive: true);
    final names = ['stuck', 'gone', 'one', 'one', 'one', 'one'];
    final read = <String>[];
    final others = Completer<void>();
    final reading =
        ReadRepositories(reader)([
          for (final name in names) at(name),
        ]).listen((glance) {
          read.add(glance.repo.displayName);
          if (read.length == names.length - 1) others.complete();
        });
    await others.future;
    expect(read, isNot(contains('stuck')));
    expect(runner.hanging, hasLength(1));

    await reading.cancel();
    await runner.hanging.single.exitCode;
  });
}
