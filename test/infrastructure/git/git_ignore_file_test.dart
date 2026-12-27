@Timeout(Duration(minutes: 4))
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/working_copy/ignore_pattern.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/git_ignore_file.dart';

import '../../_helpers/git_sandbox.dart';
import '../../_helpers/repo_fixture.dart';

void main() {
  late RepoFixture fixture;
  late RepoLocation repo;
  const file = GitIgnoreFile();

  setUp(() async {
    fixture = await RepoFixture.withLinearHistory(1);
    repo = RepoLocation(const RepoId('test'), fixture.path, 'test');
  });
  tearDown(() => fixture.dispose());

  test('is created with one line', () async {
    expect(await file.add(repo, '/a.log'), isA<GitSuccess<void>>());
    expect(read(repo.path, '.gitignore'), '/a.log\n');
  });

  for (final (name, before, after) in [
    ('line ends of Windows', 'x\r\ny\r\n', 'x\r\ny\r\n*.log\r\n'),
    ('no end on the last line', 'x\r\ny', 'x\r\ny\r\n*.log\r\n'),
    ('one line without an end', 'x', 'x\n*.log\n'),
    ('empty lines at the end', 'x\n\n', 'x\n\n*.log\n'),
    ('nothing in it', '', '*.log\n'),
  ]) {
    test('keeps what is there: $name', () async {
      write(repo.path, '.gitignore', before);
      await file.add(repo, '*.log');
      expect(read(repo.path, '.gitignore'), after);
    });
  }

  test('bytes that are no text stay', () async {
    final at = File('${repo.path}/.gitignore')..writeAsBytesSync([0xE9, 0x0A]);
    await file.add(repo, '*.é');
    expect(at.readAsBytesSync(), [0xE9, 0x0A, 0x2A, 0x2E, 0xC3, 0xA9, 0x0A]);
  });

  test('a file in UTF-16 stays as it is', () async {
    final bytes = [0xFF, 0xFE, 0x61, 0x00];
    final at = File('${repo.path}/.gitignore')..writeAsBytesSync(bytes);
    expect(await file.add(repo, '*.log'), isA<GitFailure<void>>());
    expect(at.readAsBytesSync(), bytes);
  });

  test('says why it cannot be written', () async {
    Directory('${repo.path}/.gitignore').createSync();
    expect(await file.add(repo, '*.log'), isA<GitFailure<void>>());
  });

  test('git leaves out exactly what was asked', () async {
    const names = [
      '#plan.txt',
      '!plan.txt',
      'a[1].txt',
      'a1.txt',
      'sub/#plan.txt',
      'sub[x]/one.txt',
      'subx/one.txt',
      'è già.txt',
    ];
    for (final name in names) {
      write(repo.path, name, 'new\n');
    }
    Future<Set<String>> left() async => (await git(repo.path, [
      'ls-files',
      '-o',
      '--exclude-standard',
      '-z',
    ])).split('\x00').where((n) => n.isNotEmpty).toSet();

    for (final (path, target, gone) in [
      for (final name in names) (name, IgnoreTarget.file, {name}),
      (
        'sub[x]/one.txt',
        IgnoreTarget.folder,
        {'sub[x]/one.txt'},
      ),
      ('a1.txt', IgnoreTarget.ending, names.toSet()),
    ]) {
      await file.add(repo, ignorePattern(path, target)!);
      expect({...names}.difference(await left()), gone, reason: path);
      File('${repo.path}/.gitignore').deleteSync();
    }
  });
}
