import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/file_history/file_history_reader.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/diff/diff_line.dart';
import 'package:gitopen/domain/diff/file_diff.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/git_cli_file_history_reader.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';
import 'package:path/path.dart' as p;

import '../../_helpers/git_sandbox.dart';
import '../../_helpers/repo_fixture.dart';

const _ten = '1\n2\n3\n4\n5\n6\n7\n8\n9\n10\n';

void main() {
  late RepoFixture fixture;
  late String dir;
  late RepoLocation repo;
  final reader = GitCliFileHistoryReader(GitProcessRunner());

  setUp(() async {
    fixture = await RepoFixture.empty();
    dir = fixture.path;
    repo = RepoLocation(RepoId.newId(), dir, 'test');
    await git(dir, ['config', 'core.autocrlf', 'false']);
  });
  tearDown(() => fixture.dispose());

  Future<String> rename(String from, String to) async {
    await git(dir, ['mv', '--', from, to]);
    await git(dir, ['commit', '-q', '-m', 'rename to $to']);
    return sha(dir, 'HEAD');
  }

  test('lists the versions oldest first, with the name each one had', () async {
    await commit(dir, {'a.txt': _ten}, 'add');
    await commit(dir, {'a.txt': '${_ten}11\n', 'b.txt': 'b\n'}, 'grow');
    await commit(dir, {'b.txt': 'other\n'}, 'elsewhere');
    await rename('a.txt', 'nome è.txt');
    await commit(dir, {'nome è.txt': '${_ten}12\n'}, 'edit');

    final history = await reader.versions(repo, 'nome è.txt');

    expect(history.path, 'nome è.txt');
    expect(history.start, 3);
    expect(
      history.versions.map((v) => (v.summary, v.path, v.previousPath)),
      [
        ('add', 'a.txt', null),
        ('grow', 'a.txt', null),
        ('rename to nome è.txt', 'nome è.txt', 'a.txt'),
        ('edit', 'nome è.txt', null),
      ],
    );
    expect(history.versions.map((v) => v.change), [
      FileChangeKind.added,
      FileChangeKind.modified,
      FileChangeKind.renamed,
      FileChangeKind.modified,
    ]);
  });

  test('goes on under the new name of a file asked for by the old one, from '
      'the version of the commit it was asked in', () async {
    await commit(dir, {'a.txt': _ten}, 'add');
    final second = await commit(dir, {'a.txt': '${_ten}11\n'}, 'grow');
    final other = await commit(dir, {'b.txt': 'b\n'}, 'elsewhere');
    await rename('a.txt', 'b2.txt');
    await rename('b2.txt', 'c.txt');

    final history = await reader.versions(repo, 'a.txt', at: CommitSha(other));

    expect(history.path, 'c.txt');
    expect(history.versions, hasLength(4));
    expect(history.versions[history.start].sha.value, second);
  });

  test('shows where a file was deleted and came back', () async {
    await commit(dir, {'a.txt': _ten}, 'add');
    await git(dir, ['rm', '-q', 'a.txt']);
    await git(dir, ['commit', '-q', '-m', 'remove']);
    await commit(dir, {'a.txt': 'new\n'}, 'again');

    final versions = (await reader.versions(repo, 'a.txt')).versions;

    expect(versions.map((v) => v.change), [
      FileChangeKind.added,
      FileChangeKind.deleted,
      FileChangeKind.added,
    ]);
    expect(versions[1].blob, isNull);
  });

  test('finds a commit that HEAD does not have', () async {
    await commit(dir, {'a.txt': _ten}, 'add');
    await git(dir, ['switch', '-q', '-c', 'side']);
    final side = await commit(dir, {'side.txt': 'x\n'}, 'side');
    await git(dir, ['switch', '-q', '-']);

    final history = await reader.versions(
      repo,
      'side.txt',
      at: CommitSha(side),
    );
    expect(history.versions.single.sha.value, side);
  });

  group('a merge', () {
    /// Merges side into main without committing. A conflict fails it: the test
    /// says what comes of that.
    Future<void> merge() => git(dir, [
      'merge',
      '-q',
      '--no-commit',
      '--no-ff',
      'side',
    ]).onError<StateError>((_, _) => '');

    /// Commits [files] as the result of the merge.
    Future<String> settle(Map<String, String> files) =>
        commit(dir, files, 'merge');

    Future<void> side(Future<void> Function() work) async {
      await git(dir, ['switch', '-q', '-c', 'side']);
      await work();
      await git(dir, ['switch', '-q', '-']);
    }

    String ten({String one = '1', String five = '5', String last = '10'}) =>
        _ten
            .replaceFirst('1\n', '$one\n')
            .replaceFirst('5\n', '$five\n')
            .replaceFirst('10\n', '$last\n');

    test('that resolved a conflict is a version', () async {
      await commit(dir, {'a.txt': _ten}, 'add');
      await side(() => commit(dir, {'a.txt': ten(five: 'side')}, 'side'));
      await commit(dir, {'a.txt': ten(five: 'main')}, 'main');
      await merge();
      final merged = await settle({'a.txt': ten(five: 'both')});
      final after = await commit(dir, {'a.txt': '${_ten}11\n'}, 'after');
      final other = await commit(dir, {'b.txt': 'b\n'}, 'elsewhere');

      final history = await reader.versions(
        repo,
        'a.txt',
        at: CommitSha(merged),
      );
      final version = history.versions[history.start];
      expect(version.sha.value, merged);
      expect(version.blob, await sha(dir, '$merged:a.txt'));
      expect(version.change, FileChangeKind.modified);
      expect(version.previousPath, isNull);
      expect(history.startsAt, FileHistoryStart.asked);
      expect(
        history.versions.map((v) => v.summary),
        containsAllInOrder(['add', 'merge', 'after']),
      );
      expect(history.versions, hasLength(5));

      final later = await reader.versions(repo, 'a.txt', at: CommitSha(other));
      expect(later.versions[later.start].sha.value, after);
      expect(later.startsAt, FileHistoryStart.unchanged);
    });

    test(
      'that put two changes together is one, that took a side is not',
      () async {
        await commit(dir, {'a.txt': _ten, 'b.txt': _ten}, 'add');
        await side(
          () => commit(dir, {
            'a.txt': ten(last: 'side'),
            'b.txt': ten(last: 'side'),
          }, 'side'),
        );
        await commit(dir, {'a.txt': ten(one: 'main')}, 'main');
        await merge();
        final merged = await settle({'c.txt': 'c\n'});

        final both = await reader.versions(
          repo,
          'a.txt',
          at: CommitSha(merged),
        );
        expect(both.versions[both.start].sha.value, merged);
        final one = await reader.versions(repo, 'b.txt', at: CommitSha(merged));
        expect(one.versions.map((v) => v.summary), ['add', 'side']);
        expect(one.start, 1);
        expect(one.startsAt, FileHistoryStart.unchanged);
      },
    );

    test('that adds or takes away the file is one', () async {
      await commit(dir, {'a.txt': _ten}, 'add');
      await side(() => commit(dir, {'a.txt': ten(five: 'side')}, 'side'));
      await commit(dir, {'a.txt': ten(five: 'main')}, 'main');
      await merge();
      write(dir, 'new.txt', 'new\n');
      await git(dir, ['add', 'new.txt']);
      await git(dir, ['rm', '-q', '-f', 'a.txt']);
      final merged = await settle({'c.txt': 'c\n'});

      final gone = (await reader.versions(repo, 'a.txt')).versions.last;
      expect(gone.sha.value, merged);
      expect(gone.change, FileChangeKind.deleted);
      expect(gone.blob, isNull);
      final added = (await reader.versions(repo, 'new.txt')).versions.single;
      expect(added.sha.value, merged);
      expect(added.change, FileChangeKind.added);
      expect(added.blob, await sha(dir, '$merged:new.txt'));
    });

    for (final renamer in ['side', 'main']) {
      test('is one also when $renamer renamed the file', () async {
        await commit(dir, {'a.txt': _ten}, 'add');
        await side(
          () => renamer == 'side'
              ? rename('a.txt', 'z.txt')
              : commit(dir, {'a.txt': ten(last: 'side')}, 'edit'),
        );
        renamer == 'main'
            ? await rename('a.txt', 'z.txt')
            : await commit(dir, {'a.txt': ten(one: 'main')}, 'edit');
        await merge();
        final merged = await settle({'c.txt': 'c\n'});
        await commit(dir, {'z.txt': '${_ten}after\n'}, 'after');

        final history = await reader.versions(
          repo,
          'z.txt',
          at: CommitSha(merged),
        );
        expect(history.startsAt, FileHistoryStart.asked);
        final version = history.versions[history.start];
        expect(version.sha.value, merged);
        expect(version.path, 'z.txt');
        expect(version.blob, await sha(dir, '$merged:z.txt'));
        expect(history.versions.last.summary, 'after');
        expect(history.versions.first.summary, 'add');
        expect(
          history.versions.map((v) => v.sha).toSet(),
          hasLength(history.versions.length),
        );
      });
    }

    test('that renames the file is followed from the old name', () async {
      await commit(dir, {'a.txt': _ten}, 'add');
      await side(() => commit(dir, {'a.txt': ten(last: 'side')}, 'side'));
      await commit(dir, {'a.txt': ten(one: 'main')}, 'main');
      await merge();
      await git(dir, ['mv', '-f', 'a.txt', 'z.txt']);
      final merged = await settle({'c.txt': 'c\n'});

      for (final name in ['a.txt', 'z.txt']) {
        final history = await reader.versions(repo, name);
        expect(history.path, 'z.txt', reason: name);
        final version = history.versions.last;
        expect(version.sha.value, merged);
        expect(version.previousPath, 'a.txt');
        expect(version.change, FileChangeKind.renamed);
        expect(history.versions.first.summary, 'add');
      }
    });
  });

  test('says when the version of a commit is not among those found', () async {
    final first = await commit(dir, {'a.txt': _ten}, 'add');
    final other = await commit(dir, {'c.txt': 'c'}, 'other');
    await rename('a.txt', 'b.txt');
    final added = await reader.versions(repo, 'b.txt', at: CommitSha(first));
    expect((added.start, added.startsAt), (0, FileHistoryStart.asked));
    final history = await reader.versions(repo, 'b.txt', at: CommitSha(other));
    expect((history.start, history.startsAt), (1, FileHistoryStart.missing));
  });

  test('puts a commit after its parent whatever their dates', () async {
    Future<String> at(int seconds, String text) async {
      write(dir, 'a.txt', text);
      await git(dir, ['add', 'a.txt']);
      final result = await Process.run(
        'git',
        ['commit', '-q', '-m', text],
        workingDirectory: dir,
        environment: {'GIT_COMMITTER_DATE': '$seconds +0000'},
      );
      expect(result.exitCode, 0, reason: '${result.stderr}');
      return sha(dir, 'HEAD');
    }

    await at(1700000000, 'one');
    final second = await at(1700000300, 'two');
    await at(1700000200, 'three');
    await at(1700000100, 'four');

    final history = await reader.versions(repo, 'a.txt', at: CommitSha(second));

    expect(history.versions.map((v) => v.summary), [
      'one',
      'two',
      'three',
      'four',
    ]);
    expect(history.start, 1);
  });

  test('a file without commits has no versions, also before the first commit, '
      'and one renamed since has those of its committed name', () async {
    write(dir, 'new.txt', 'x\n');
    expect((await reader.versions(repo, 'new.txt')).versions, isEmpty);
    await commit(dir, {'a.txt': _ten}, 'add');
    expect((await reader.versions(repo, 'new.txt')).versions, isEmpty);

    await git(dir, ['mv', 'a.txt', 'moved.txt']);
    final moved = await reader.versions(
      repo,
      'moved.txt',
      committedPath: 'a.txt',
    );
    expect(moved.path, 'moved.txt');
    expect(moved.versions.single.path, 'a.txt');
  });

  test('git failing is a readable error', () async {
    final nowhere = RepoLocation(RepoId.newId(), p.join(dir, 'gone'), 'x');
    await expectLater(
      reader.versions(nowhere, 'a.txt'),
      throwsA(isA<GitReadException>()),
    );
  });

  test('tells links from files', () {
    const link =
        '\x01aaaaaaa\x00N\x00n@x.y\x001700000000\x00link\x00'
        '\n:000000 120000 0000000 1111111 A\x00l\x00';
    final version = parseFileVersions(link).single;
    expect(version.kind, FileVersionKind.symlink);
    expect(version.blob, '1111111');
  });

  test('a commit without a raw line has no version', () {
    const merge =
        '\x01aaaaaaa\x00N\x00n@x.y\x001700000000\x00merge\x00'
        '\x01bbbbbbb\x00N\x00n@x.y\x001600000000\x00add\x00'
        '\n:000000 100644 0000000 1111111 A\x00f\x00';
    expect(parseFileVersions(merge).single.summary, 'add');
    expect(parseFileVersions(''), isEmpty);
  });

  test('reads the exact bytes of many contents, in turn', () async {
    final binary = [for (var i = 0; i < 70000; i++) i % 256];
    File(p.join(dir, 'pixel.bin')).writeAsBytesSync(binary);
    await commit(dir, {'a.txt': 'one\n', 'empty.txt': ''}, 'add');
    await git(dir, ['add', '.']);
    await git(dir, ['commit', '-q', '-m', 'binary']);
    final blobs = reader.openBlobs(repo);
    addTearDown(blobs.close);
    Future<String> id(String path) => sha(dir, 'HEAD:$path');

    final text = await blobs.read(await id('a.txt'), maxBytes: 100);
    final bytes = await blobs.read(await id('pixel.bin'), maxBytes: 70000);
    final large = await blobs.read(await id('pixel.bin'), maxBytes: 69999);
    final empty = await blobs.read(await id('empty.txt'), maxBytes: 100);
    final missing = await blobs.read('1' * 40, maxBytes: 100);

    expect(text.bytes, 'one\n'.codeUnits);
    expect(bytes.bytes, binary);
    expect((large.tooLarge, large.sizeBytes), (true, 70000));
    expect(empty.bytes, isEmpty);
    expect(missing.exists, isFalse);
  });

  test('a stopped read fails at once and the next one works', () async {
    await commit(dir, {'a.txt': 'one\n'}, 'add');
    final blob = await sha(dir, 'HEAD:a.txt');
    final blobs = reader.openBlobs(repo);
    addTearDown(blobs.close);

    final stopped = expectLater(
      blobs.read(blob, maxBytes: 100),
      throwsA(isA<GitReadException>()),
    );
    blobs.stop();
    final next = blobs.read(blob, maxBytes: 100);

    await stopped;
    expect((await next).bytes, 'one\n'.codeUnits);
  });

  test('compares a version with the file on disk under its new name', () async {
    await commit(dir, {'a.txt': _ten}, 'add');
    await rename('a.txt', '-b è.txt');
    final versions = (await reader.versions(repo, '-b è.txt')).versions;
    expect(
      await reader.compareWithDisk(repo, versions.first, '-b è.txt'),
      isNull,
    );

    write(dir, '-b è.txt', _ten.replaceFirst('5\n', 'five\n'));
    final diff = await reader.compareWithDisk(
      repo,
      versions.first,
      '-b è.txt',
    );
    expect(diff!.path, '-b è.txt');
    expect(
      diff.hunks.single.lines
          .where((line) => line.kind != DiffLineKind.context)
          .map((line) => line.content),
      ['5', 'five'],
    );
  });

  test('says what the file on disk holds that no commit has', () async {
    await commit(dir, {'a.txt': _ten, '.gitignore': '*.log\n'}, 'add');
    write(dir, 'new.txt', 'x\n');
    write(dir, 'x.log', 'x\n');

    expect(
      await reader.onDisk(repo, 'a.txt'),
      const FileOnDisk(exists: true),
    );
    write(dir, 'a.txt', 'changed\n');
    expect(
      await reader.onDisk(repo, 'a.txt'),
      const FileOnDisk(exists: true, changed: true),
    );
    await git(dir, ['update-index', '--assume-unchanged', 'a.txt']);
    expect(
      await reader.onDisk(repo, 'a.txt'),
      const FileOnDisk(exists: true, changed: true, unprotected: true),
    );
    expect(
      await reader.onDisk(repo, 'new.txt'),
      const FileOnDisk(exists: true, changed: true, untracked: true),
    );
    expect(
      await reader.onDisk(repo, 'x.log'),
      const FileOnDisk(
        exists: true,
        changed: true,
        untracked: true,
        unprotected: true,
      ),
    );
    expect(
      await reader.onDisk(repo, 'gone.txt'),
      const FileOnDisk(exists: false),
    );
  });
}
