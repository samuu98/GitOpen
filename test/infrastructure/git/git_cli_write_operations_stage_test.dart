import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/git_cli_write_operations.dart';
import 'package:path/path.dart' as p;
import '../../_helpers/git_sandbox.dart' show git;
import '../../_helpers/repo_fixture.dart';

void main() {
  RepoLocation loc(RepoFixture f) =>
      RepoLocation(RepoId.newId(), f.path, 'test');

  group('stageFiles', () {
    test(
      'unstages both rename paths without changing the working tree',
      () async {
        final f = await RepoFixture.withLinearHistory(1);
        addTearDown(f.dispose);
        final rename = await Process.run(
          'git',
          ['mv', 'file_0.txt', 'renamed.txt'],
          workingDirectory: f.path,
        );
        expect(rename.exitCode, 0, reason: '${rename.stderr}');
        final sut = GitCliWriteOperations();
        final result = await sut.unstageFiles(loc(f), [
          'file_0.txt',
          'renamed.txt',
        ]);
        expect(result, isA<GitSuccess<void>>());
        final cached = await Process.run(
          'git',
          ['diff', '--cached', '--name-only'],
          workingDirectory: f.path,
        );
        expect(cached.exitCode, 0, reason: '${cached.stderr}');
        expect(cached.stdout, isEmpty);
        expect(File(p.join(f.path, 'file_0.txt')).existsSync(), isFalse);
        expect(File(p.join(f.path, 'renamed.txt')).existsSync(), isTrue);
      },
    );

    test('stages a modified file', () async {
      final f = await RepoFixture.withLinearHistory(1);
      try {
        File(p.join(f.path, 'file_0.txt')).writeAsStringSync('changed');
        final sut = GitCliWriteOperations();
        final res = await sut.stageFiles(loc(f), ['file_0.txt']);
        expect(res, isA<GitSuccess<void>>());
        final status = await Process.run(
          'git',
          ['status', '--porcelain'],
          workingDirectory: f.path,
        );
        expect(status.stdout.toString(), contains('M  file_0.txt'));
      } finally {
        await f.dispose();
      }
    });

    test('unstages a staged file', () async {
      final f = await RepoFixture.withLinearHistory(1);
      try {
        File(p.join(f.path, 'file_0.txt')).writeAsStringSync('changed');
        await git(f.path, ['add', 'file_0.txt']);
        final sut = GitCliWriteOperations();
        final res = await sut.unstageFiles(loc(f), ['file_0.txt']);
        expect(res, isA<GitSuccess<void>>());
        expect(
          await git(f.path, ['status', '--porcelain']),
          ' M file_0.txt\n',
        );
        expect(
          File(p.join(f.path, 'file_0.txt')).readAsStringSync(),
          'changed',
        );
      } finally {
        await f.dispose();
      }
    });
  });
}
