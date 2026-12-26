import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/domain/files/file_revision.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/git_cli_file_reader.dart';
import 'package:gitopen/infrastructure/git/git_cli_read_operations.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';
import 'package:path/path.dart' as p;

import '../../_helpers/repo_fixture.dart';

/// A file that must not stay open while other work of the app goes on: on
/// Windows git cannot replace it then.
class _NotHeld implements File {
  _NotHeld(this.path);

  @override
  final String path;

  @override
  bool existsSync() => true;

  @override
  Future<int> length() async => 5;

  @override
  Future<Uint8List> readAsBytes() async => fail('$path is held open');

  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError();
}

final class _NoHeldFiles extends IOOverrides {
  @override
  File createFile(String path) => _NotHeld(path);
}

void main() {
  RepoLocation loc(RepoFixture f) =>
      RepoLocation(RepoId.newId(), f.path, 'test');

  test('lists the files of more untracked folders than fit on one command '
      'line', () async {
    final f = await RepoFixture.withLinearHistory(1);
    try {
      final folders = [
        for (var i = 0; i < 600; i++) '${'generated-'.padRight(60, 'x')}$i/',
      ];
      expect(folders.join(' ').length, greaterThan(32000));
      for (final folder in folders) {
        Directory(p.join(f.path, folder)).createSync();
        File(p.join(f.path, folder, 'a.txt')).writeAsStringSync('');
      }
      final reader = GitCliFileReader(GitProcessRunner());
      expect(
        await reader.untrackedFiles(loc(f), folders),
        unorderedEquals([for (final folder in folders) '${folder}a.txt']),
      );
    } finally {
      await f.dispose();
    }
  });

  group('readWorkingFile', () {
    test('reads back the exact bytes written to a working-tree file', () async {
      final f = await RepoFixture.withLinearHistory(1);
      try {
        const body = 'line one\nline two\n';
        File(p.join(f.path, 'note.txt')).writeAsStringSync(body);
        final sut = GitCliReadOperations();
        final read = await sut.readWorkingFile(loc(f), 'note.txt');
        expect(utf8.decode(read!), body);
      } finally {
        await f.dispose();
      }
    });

    test('is read in one go, away from the interface', () async {
      final f = await RepoFixture.withLinearHistory(1);
      try {
        File(p.join(f.path, 'note.txt')).writeAsStringSync('body\n');
        final sut = GitCliReadOperations();
        final (read, shown) = await IOOverrides.runWithIOOverrides(
          () async => (
            await sut.readWorkingFile(loc(f), 'note.txt'),
            await sut.getFileBytes(
              loc(f),
              const FileRevisionWorkingTree(),
              'note.txt',
            ),
          ),
          _NoHeldFiles(),
        );
        expect(utf8.decode(read!), 'body\n');
        expect(utf8.decode(shown.bytes!), 'body\n');
      } finally {
        await f.dispose();
      }
    });

    test('preserves conflict markers verbatim', () async {
      final f = await RepoFixture.withLinearHistory(1);
      try {
        const conflicted =
            'a\n'
            '<<<<<<< HEAD\n'
            'ours\n'
            '=======\n'
            'theirs\n'
            '>>>>>>> feature\n'
            'z\n';
        File(p.join(f.path, 'c.txt')).writeAsStringSync(conflicted);
        final sut = GitCliReadOperations();
        final read = await sut.readWorkingFile(loc(f), 'c.txt');
        expect(utf8.decode(read!), conflicted);
      } finally {
        await f.dispose();
      }
    });

    test('preserves CRLF line endings', () async {
      final f = await RepoFixture.withLinearHistory(1);
      try {
        const body = 'one\r\ntwo\r\n';
        File(p.join(f.path, 'crlf.txt')).writeAsStringSync(body);
        final sut = GitCliReadOperations();
        final read = await sut.readWorkingFile(loc(f), 'crlf.txt');
        expect(utf8.decode(read!), body);
      } finally {
        await f.dispose();
      }
    });
  });
}
