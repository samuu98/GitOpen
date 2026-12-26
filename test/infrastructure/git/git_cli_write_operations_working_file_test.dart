import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/git_cli_read_operations.dart';
import 'package:gitopen/infrastructure/git/git_cli_write_operations.dart';
import 'package:path/path.dart' as p;

import '../../_helpers/git_sandbox.dart' show git;
import '../../_helpers/repo_fixture.dart';

void main() {
  RepoLocation loc(RepoFixture f) =>
      RepoLocation(RepoId.newId(), f.path, 'test');

  group('writeWorkingFile', () {
    test('overwrites an existing file with the given content', () async {
      final f = await RepoFixture.withLinearHistory(1);
      try {
        const resolved = 'resolved content\n';
        final sut = GitCliWriteOperations();
        final res = await sut.writeWorkingFile(
          loc(f),
          'file_0.txt',
          utf8.encode(resolved),
          expected: File(p.join(f.path, 'file_0.txt')).readAsBytesSync(),
        );
        expect(res, isA<GitSuccess<void>>());
        expect(
          File(p.join(f.path, 'file_0.txt')).readAsStringSync(),
          resolved,
        );
      } finally {
        await f.dispose();
      }
    });

    test('writes nothing over a file that changed since it was read', () async {
      final f = await RepoFixture.withLinearHistory(1);
      addTearDown(f.dispose);
      final file = File(p.join(f.path, 'file_0.txt'))
        ..writeAsStringSync('by hand\n');
      final sut = GitCliWriteOperations();
      Future<void> expectRefused(Uint8List? expected) async {
        final res = await sut.writeWorkingFile(
          loc(f),
          'file_0.txt',
          utf8.encode('resolved\n'),
          expected: expected,
        );
        expect((res as GitSuccess<bool>).value, isFalse);
      }

      await expectRefused(utf8.encode('before\n'));
      await expectRefused(null);
      expect(file.readAsStringSync(), 'by hand\n');
      file.deleteSync();
      await expectRefused(utf8.encode('by hand\n'));
      expect(file.existsSync(), isFalse);
    });

    test('creates the file when it does not yet exist', () async {
      final f = await RepoFixture.withLinearHistory(1);
      try {
        final sut = GitCliWriteOperations();
        final res = await sut.writeWorkingFile(
          loc(f),
          'new.txt',
          utf8.encode('hello\n'),
          expected: null,
        );
        expect(res, isA<GitSuccess<void>>());
        expect(File(p.join(f.path, 'new.txt')).existsSync(), isTrue);
      } finally {
        await f.dispose();
      }
    });

    test('round-trips through readWorkingFile (CRLF preserved)', () async {
      final f = await RepoFixture.withLinearHistory(1);
      try {
        const body = 'one\r\ntwo\r\nthree';
        final write = GitCliWriteOperations();
        await write.writeWorkingFile(
          loc(f),
          'rt.txt',
          utf8.encode(body),
          expected: null,
        );
        final read = await GitCliReadOperations().readWorkingFile(
          loc(f),
          'rt.txt',
        );
        expect(utf8.decode(read!), body);
      } finally {
        await f.dispose();
      }
    });

    test('resolved file can be staged after writing', () async {
      // End-to-end: craft a conflicting merge, resolve a file in memory, write
      // it back, then `git add` it — the working-tree state must clear the
      // unmerged flag for that path.
      final f = await RepoFixture.empty();
      try {
        final file = File(p.join(f.path, 'conflict.txt'));
        await file.writeAsString('base\n');
        await git(f.path, ['add', 'conflict.txt']);
        await git(f.path, ['commit', '-q', '-m', 'base']);

        await git(f.path, ['checkout', '-q', '-b', 'feature']);
        await file.writeAsString('theirs\n');
        await git(f.path, ['add', 'conflict.txt']);
        await git(f.path, ['commit', '-q', '-m', 'feature change']);

        await git(f.path, ['checkout', '-q', 'master']);
        await file.writeAsString('ours\n');
        await git(f.path, ['add', 'conflict.txt']);
        await git(f.path, ['commit', '-q', '-m', 'master change']);

        // Trigger the conflict (merge exits non-zero — that's expected).
        final merge = await Process.run('git', [
          'merge',
          'feature',
        ], workingDirectory: f.path);
        expect(merge.exitCode, 1, reason: '${merge.stderr}');
        expect(
          await git(f.path, ['diff', '--name-only', '--diff-filter=U']),
          'conflict.txt\n',
        );

        final loc0 = loc(f);
        final write = GitCliWriteOperations();
        await write.writeWorkingFile(
          loc0,
          'conflict.txt',
          utf8.encode('resolved\n'),
          expected: file.readAsBytesSync(),
        );
        final staged = await write.stageFiles(loc0, ['conflict.txt']);
        expect(staged, isA<GitSuccess<void>>());

        final status = await Process.run(
          'git',
          ['status', '--porcelain'],
          workingDirectory: f.path,
        );
        // After resolving + staging, the path should no longer be unmerged
        // (no 'UU'); it should be a normal staged modification ('M ').
        expect(status.stdout.toString(), isNot(contains('UU conflict.txt')));
        expect(status.stdout.toString(), contains('M  conflict.txt'));
      } finally {
        await f.dispose();
      }
    });
  });
}
