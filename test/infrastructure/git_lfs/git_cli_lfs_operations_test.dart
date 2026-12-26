import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';
import 'package:gitopen/infrastructure/git_lfs/git_cli_lfs_operations.dart';

import '../../_helpers/git_sandbox.dart';

void main() {
  test('LFS progress decodes split and malformed UTF-8 bytes', () async {
    final process = _FakeProcess();
    final sut = GitCliLfsOperations(
      startProcess: (executable, args, cwd, environment) async => process,
    );
    final repo = RepoLocation(RepoId.newId(), 'unused', 'repo');
    final lines = sut.fetch(repo).map((event) => event.rawLine).toList();
    process.output
      ..add([0x63, 0x61, 0x66, 0xC3])
      ..add([0xA9, 0x0A, 0xFF, 0x0A]);
    process.exit.complete(0);
    await Future.wait([process.output.close(), process.errors.close()]);
    expect(await lines, ['café', '\uFFFD']);
  });

  test('Cancel ends an LFS transfer that says nothing', () async {
    final process = _FakeProcess();
    addTearDown(process.dispose);
    final runner = _FakeRunner(process);
    final sut = GitCliLfsOperations(runner: runner);
    final repo = RepoLocation(RepoId.newId(), 'unused', 'repo');
    final subscription = sut.fetch(repo).listen((_) {});

    await runner.started.future.timeout(const Duration(seconds: 5));
    await subscription.cancel().timeout(const Duration(seconds: 5));

    expect(runner.stopped, [process]);
  });

  test('Cancel ends git-lfs too while the server is silent', () async {
    final version = await Process.run('git', ['lfs', 'version']);
    if (version.exitCode != 0) {
      markTestSkipped('git lfs is not installed');
      return;
    }
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    final asked = Completer<void>();
    final hungUp = Completer<void>();
    server.listen((socket) {
      void end([Object? _]) {
        if (!hungUp.isCompleted) hungUp.complete();
      }

      socket.listen(
        (_) {
          if (!asked.isCompleted) asked.complete();
        },
        onError: end,
        onDone: end,
      );
    });

    final fixture = await Directory.systemTemp.createTemp('gitopen-lfs-test-');
    addTearDown(() => fixture.delete(recursive: true));
    await git(fixture.path, ['init', '-q']);
    await identify(fixture.path);
    await git(fixture.path, [
      'config',
      'lfs.url',
      'http://127.0.0.1:${server.port}/',
    ]);
    write(fixture.path, '.gitattributes', '*.bin filter=lfs\n');
    write(
      fixture.path,
      'large.bin',
      'version https://git-lfs.github.com/spec/v1\n'
          'oid sha256:${'a' * 64}\n'
          'size 1000\n',
    );
    await git(fixture.path, ['add', '.']);
    await git(fixture.path, ['commit', '-qm', 'Large file']);

    final repo = RepoLocation(RepoId.newId(), fixture.path, 'repo');
    final subscription = GitCliLfsOperations().fetch(repo).listen((_) {});
    await asked.future.timeout(const Duration(seconds: 60));
    expect(hungUp.isCompleted, isFalse);

    await subscription.cancel().timeout(const Duration(seconds: 30));
    await hungUp.future.timeout(const Duration(seconds: 5));
  });

  test('track and untrack pattern when git lfs is available', () async {
    final version = await Process.run('git', ['lfs', 'version']);
    if (version.exitCode != 0) {
      markTestSkipped('git lfs is not installed');
      return;
    }

    // A bare `git init` keeps the spawn count low: under a loaded suite each
    // extra fixture step (config, initial commit) pushed this past its timeout.
    final fixture = await Directory.systemTemp.createTemp('gitopen-lfs-test-');
    addTearDown(() => fixture.delete(recursive: true));
    final init = await Process.run('git', [
      'init',
      '-q',
    ], workingDirectory: fixture.path);
    expect(init.exitCode, 0, reason: init.stderr.toString());
    final repo = RepoLocation(RepoId.newId(), fixture.path, 'repo');
    final sut = GitCliLfsOperations();

    await sut.track(repo, '*.bin');
    expect((await sut.trackedPatterns(repo)).single.pattern, '*.bin');
    await sut.untrack(repo, '*.bin');
    expect(await sut.trackedPatterns(repo), isEmpty);
  });
}

final class _FakeRunner extends GitProcessRunner {
  _FakeRunner(this.process);

  final _FakeProcess process;
  final started = Completer<void>();
  final stopped = <Process>[];

  @override
  Future<Process> start(
    String workingDir,
    List<String> args, {
    Map<String, String> environment = const {},
    GitProcessStarter? startProcess,
  }) async {
    started.complete();
    return process;
  }

  @override
  Future<void> stop(Process process, {required String repoDir}) async {
    stopped.add(process);
    unawaited(this.process.dispose());
  }
}

final class _FakeProcess implements Process {
  final output = StreamController<List<int>>();
  final errors = StreamController<List<int>>();
  final exit = Completer<int>();

  @override
  Stream<List<int>> get stdout => output.stream;

  @override
  Stream<List<int>> get stderr => errors.stream;

  @override
  Future<int> get exitCode => exit.future;

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    if (!exit.isCompleted) exit.complete(-1);
    return true;
  }

  Future<void> dispose() async {
    if (!exit.isCompleted) exit.complete(-1);
    await output.close();
    await errors.close();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
