import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/repo_state_provider.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/git_cli_bisect.dart';
import 'package:gitopen/infrastructure/git/git_cli_read_operations.dart';
import 'package:gitopen/infrastructure/git/git_cli_write_operations.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';
import 'package:gitopen/infrastructure/git/io_git_dir_probe.dart';
import 'package:path/path.dart' as p;

import '../../_helpers/repo_fixture.dart';

Future<String> git(String cwd, List<String> args) async {
  final result = await Process.run('git', args, workingDirectory: cwd);
  if (result.exitCode != 0) {
    throw StateError('git ${args.join(' ')}: ${result.stderr}');
  }
  return result.stdout.toString().trim();
}

/// The app ends before git runs [last].
class _Cut extends GitProcessRunner {
  _Cut(this.last);

  final String last;
  bool _over = false;

  @override
  Future<Process> start(
    String workingDir,
    List<String> args, {
    Map<String, String> environment = const {},
    GitProcessStarter? startProcess,
  }) {
    if (_over = _over || args.contains(last)) {
      throw GitProcessException(args, -1, 'the app is gone');
    }
    return super.start(
      workingDir,
      args,
      environment: environment,
      startProcess: startProcess,
    );
  }
}

void main() {
  test('bisect skip, good/bad, found, and reset restore branch', () async {
    final fixture = await RepoFixture.withLinearHistory(9);
    final repo = RepoLocation(RepoId.newId(), fixture.path, 'bisect');
    final writer = GitCliWriteOperations();
    final reader = GitCliReadOperations();
    try {
      final shas = <String>[];
      for (var i = 8; i >= 0; i--) {
        shas.add(await git(fixture.path, ['rev-parse', 'HEAD~$i']));
      }
      expect(
        await writer.bisectStart(repo, fixture.headSha, shas[0]),
        isA<GitSuccess<void>>(),
      );
      expect(const IoGitDirProbe().fileExists(repo, 'BISECT_LOG'), isTrue);
      final container = ProviderContainer();
      try {
        expect(
          await container.read(repoStateProvider(repo).future),
          InProgressOp.bisect,
        );
      } finally {
        container.dispose();
      }
      final initial = await reader.getBisectState(repo);
      expect(initial, isNotNull);
      expect(initial!.bad.value, fixture.headSha);
      expect(initial.good.map((sha) => sha.value), contains(shas[0]));
      expect(initial.stepsLeft, greaterThan(0));
      expect(initial.subject, isNotEmpty);

      expect(await writer.bisectSkip(repo), isA<GitSuccess<void>>());
      expect(
        (await reader.getBisectState(repo))!.candidate,
        isNot(initial.candidate),
      );
      expect(await writer.bisectReset(repo), isA<GitSuccess<void>>());
      expect(
        await git(fixture.path, ['symbolic-ref', '--short', 'HEAD']),
        'master',
      );
      expect(await git(fixture.path, ['rev-parse', 'HEAD']), fixture.headSha);

      expect(
        await writer.bisectStart(repo, fixture.headSha, shas[0]),
        isA<GitSuccess<void>>(),
      );
      for (var step = 0; step < 8; step++) {
        final state = (await reader.getBisectState(repo))!;
        if (state.firstBad != null) {
          expect(state.firstBad!.value, shas[5]);
          break;
        }
        final index = shas.indexOf(state.candidate.value);
        expect(index, greaterThan(0));
        final result = index >= 5
            ? await writer.bisectBad(repo)
            : await writer.bisectGood(repo);
        expect(result, isA<GitSuccess<void>>());
      }
      final found = (await reader.getBisectState(repo))!;
      expect(found.firstBad?.value, shas[5]);
      expect(found.bad.value, shas[5]);
      expect(await writer.bisectReset(repo), isA<GitSuccess<void>>());
      expect(await reader.getBisectState(repo), isNull);
      expect(
        await git(fixture.path, ['symbolic-ref', '--short', 'HEAD']),
        'master',
      );
      expect(await git(fixture.path, ['rev-parse', 'HEAD']), fixture.headSha);
    } finally {
      await fixture.dispose();
    }
  });

  test('dirty worktree blocks bisect start with git error', () async {
    final fixture = await RepoFixture.withLinearHistory(3);
    final repo = RepoLocation(RepoId.newId(), fixture.path, 'dirty');
    try {
      final good = await git(fixture.path, ['rev-parse', 'HEAD~2']);
      File(p.join(fixture.path, 'file_2.txt')).writeAsStringSync('dirty\n');
      final result = await GitCliWriteOperations().bisectStart(
        repo,
        fixture.headSha,
        good,
      );
      expect(result, isA<GitFailure<void>>());
      expect((result as GitFailure<void>).message, isNotEmpty);
      expect(await GitCliReadOperations().getBisectState(repo), isNull);
    } finally {
      await fixture.dispose();
    }
  });

  test('linked worktree resolves bisect markers in its gitdir', () async {
    final fixture = await RepoFixture.withLinearHistory(5);
    final linked = p.join(fixture.path, 'linked');
    try {
      await git(fixture.path, ['worktree', 'add', '-qb', 'linked', linked]);
      final repo = RepoLocation(RepoId.newId(), linked, 'linked');
      final good = await git(linked, ['rev-parse', 'HEAD~4']);
      final start = await GitCliWriteOperations().bisectStart(
        repo,
        fixture.headSha,
        good,
      );
      expect(start, isA<GitSuccess<void>>());
      expect(File(p.join(linked, '.git')).existsSync(), isTrue);
      expect(const IoGitDirProbe().fileExists(repo, 'BISECT_LOG'), isTrue);
      final container = ProviderContainer();
      try {
        expect(
          await container.read(repoStateProvider(repo).future),
          InProgressOp.bisect,
        );
      } finally {
        container.dispose();
      }
      expect(await GitCliReadOperations().getBisectState(repo), isNotNull);
      expect(
        await GitCliWriteOperations().bisectReset(repo),
        isA<GitSuccess<void>>(),
      );
      expect(await git(linked, ['symbolic-ref', '--short', 'HEAD']), 'linked');
    } finally {
      await fixture.dispose();
    }
  });

  for (final (answer, wanted) in [('Good', 'commit 2'), ('Bad', 'commit 1')]) {
    test('names the first bad commit after a last $answer', () async {
      final fixture = await RepoFixture.withLinearHistory(3);
      addTearDown(fixture.dispose);
      final repo = RepoLocation(RepoId.newId(), fixture.path, 'last');
      final bisect = GitCliBisect(GitProcessRunner());
      final base = await git(fixture.path, ['rev-parse', 'HEAD~2']);
      await bisect.start(repo, 'HEAD', base);
      expect((await bisect.state(repo))!.subject, 'commit 1');
      await (answer == 'Good' ? bisect.good(repo) : bisect.bad(repo));

      final found = (await bisect.state(repo))!;
      expect(found.subject, wanted);
      expect(
        await git(fixture.path, [
          'log',
          '-1',
          '--format=%s',
          '${found.firstBad}',
        ]),
        wanted,
      );
    });
  }

  group('a commit to test that is not checked out', () {
    late RepoLocation repo;
    late GitCliBisect bisect;
    late String tip;
    late String base;

    setUp(() async {
      final fixture = await RepoFixture.withLinearHistory(9);
      addTearDown(fixture.dispose);
      repo = RepoLocation(RepoId.newId(), fixture.path, 'cut');
      bisect = GitCliBisect(GitProcessRunner());
      tip = fixture.headSha;
      base = await git(fixture.path, ['rev-parse', 'HEAD~8']);
    });

    Future<String> sha(String name) => git(repo.path, ['rev-parse', name]);
    Future<List<String>> good() async => [
      for (final commit in (await bisect.state(repo))!.good) commit.value,
    ];

    for (final cut in ['bisect', 'checkout']) {
      test('after a step cut before its $cut is of the app', () async {
        await bisect.start(repo, tip, base);
        final shown = await sha('HEAD');
        await GitCliBisect(_Cut(cut)).good(repo);
        expect(const IoGitDirProbe().fileExists(repo, 'BISECT_HEAD'), isTrue);
        expect((await bisect.state(repo))!.candidate.value, shown);

        expect(await bisect.good(repo), isA<GitSuccess<void>>());
        expect(await good(), unorderedEquals([base, shown]));
        final next = (await bisect.state(repo))!.candidate.value;
        expect(next, isNot(shown));
        expect(await sha('HEAD'), next);
      });
    }

    test('after a cut step does not keep Reset from the branch', () async {
      await bisect.start(repo, tip, base);
      await GitCliBisect(_Cut('checkout')).good(repo);
      expect(await bisect.reset(repo), isA<GitSuccess<void>>());
      expect(await bisect.state(repo), isNull);
      expect(
        await git(repo.path, ['symbolic-ref', '--short', 'HEAD']),
        'master',
      );
    });

    test('after a cut start is of the app', () async {
      await GitCliBisect(_Cut('checkout')).start(repo, tip, base);
      expect((await bisect.state(repo))!.candidate.value, tip);
      expect(await bisect.bad(repo), isA<GitSuccess<void>>());
      final state = (await bisect.state(repo))!;
      expect(state.bad.value, tip);
      expect(state.candidate.value, isNot(tip));
      expect(await sha('HEAD'), state.candidate.value);
    });

    test('after a cut step in one started in a terminal is too', () async {
      await git(repo.path, ['bisect', 'start', tip, base]);
      final shown = await sha('HEAD');
      await GitCliBisect(_Cut('checkout')).good(repo);
      await bisect.good(repo);
      expect(await good(), unorderedEquals([base, shown]));
    });

    test('is what the banner shows and marks with --no-checkout', () async {
      await git(repo.path, ['bisect', 'start', '--no-checkout', tip, base]);
      final shown = await sha('BISECT_HEAD');
      expect((await bisect.state(repo))!.candidate.value, shown);
      expect(await bisect.good(repo), isA<GitSuccess<void>>());
      expect(await good(), unorderedEquals([base, shown]));
      expect(await sha('HEAD'), tip);
      expect(await bisect.reset(repo), isA<GitSuccess<void>>());
      expect(
        await git(repo.path, ['symbolic-ref', '--short', 'HEAD']),
        'master',
      );
    });
  });
}
