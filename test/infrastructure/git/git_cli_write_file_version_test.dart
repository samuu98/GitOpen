import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/restore_points.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/git_cli_restore_points.dart';
import 'package:gitopen/infrastructure/git/git_cli_write_operations.dart';
import 'package:path/path.dart' as p;

import '../../_helpers/git_sandbox.dart';
import '../../_helpers/repo_fixture.dart';

void main() {
  late RepoFixture fixture;
  late String dir;
  late RepoLocation repo;
  final writer = GitCliWriteOperations();

  setUp(() async {
    fixture = await RepoFixture.empty();
    dir = fixture.path;
    repo = RepoLocation(RepoId.newId(), dir, 'test');
    await git(dir, ['config', 'core.autocrlf', 'false']);
  });
  tearDown(() => fixture.dispose());

  Future<GitResult<void>> bring(String path, String blob) =>
      writer.writeFileVersion(repo, path, blob: blob, executable: false);

  test('writes what a checkout would and leaves the index alone', () async {
    final image = [for (var i = 0; i < 5000; i++) (i * 7) % 256];
    write(
      dir,
      '.gitattributes',
      '*.txt text eol=crlf\n'
          '*.wide text working-tree-encoding=UTF-16LE eol=lf\n',
    );
    File(p.join(dir, 'pixel.png')).writeAsBytesSync(image);
    File(p.join(dir, 'è.wide')).writeAsBytesSync([0x61, 0, 0x0a, 0]);
    await commit(dir, {'sub/è.txt': 'one\r\ntwo\r\n', '.x': ''}, 'first');
    await git(dir, ['add', '.']);
    await git(dir, ['commit', '-q', '-m', 'all']);
    final blobs = {
      for (final path in ['sub/è.txt', 'pixel.png', 'è.wide'])
        path: await sha(dir, 'HEAD:$path'),
    };
    final first = bytesOf(dir);
    for (final path in blobs.keys) {
      write(dir, path, 'later\n');
    }
    await git(dir, ['add', '.']);
    await git(dir, ['commit', '-q', '-m', 'later']);
    Directory(p.join(dir, 'sub')).deleteSync(recursive: true);
    final index = await git(dir, ['ls-files', '-s']);

    for (final MapEntry(key: path, value: blob) in blobs.entries) {
      expect(await bring(path, blob), isA<GitSuccess<void>>());
    }

    expect(bytesOf(dir), first);
    expect(await git(dir, ['ls-files', '-s']), index);
    expect(
      (await git(dir, [
        '-c',
        'core.quotepath=false',
        'status',
        '--porcelain',
      ])).split('\n').where((line) => line.isNotEmpty),
      everyElement(startsWith(' M ')),
    );
  });

  test('nothing gives way, neither a folder nor a file in its place', () async {
    await commit(dir, {'a/b.txt': 'one\n'}, 'first');
    final blob = await sha(dir, 'HEAD:a/b.txt');
    write(dir, 'folder/kept.txt', 'kept\n');
    write(dir, 'file', 'kept\n');
    final before = bytesOf(dir);

    for (final (path, reason) in [
      ('folder', 'folder is a folder now.'),
      ('file/b.txt', 'file is a file now, not a folder.'),
    ]) {
      final result = await bring(path, blob);
      expect((result as GitFailure<void>).message, reason);
    }
    expect(bytesOf(dir), before);
  });

  test('does not write through a link', () async {
    await commit(dir, {'a.txt': 'one\n'}, 'first');
    final blob = await sha(dir, 'HEAD:a.txt');
    write(dir, 'target/kept.txt', 'kept\n');
    final link = p.join(dir, 'link');
    if (Platform.isWindows) {
      await Process.run('cmd', [
        '/c',
        'mklink',
        '/J',
        p.windows.normalize(link),
        p.windows.normalize(p.join(dir, 'target')),
      ]);
    } else {
      Link(link).createSync(p.join(dir, 'target'));
    }

    final result = await bring('link/kept.txt', blob);

    expect((result as GitFailure<void>).message, startsWith('link is a link'));
    expect(read(dir, 'target/kept.txt'), 'kept\n');
  });

  test('a restore point gives back what was replaced', () async {
    final first = await commit(dir, {'a.txt': 'one\n'}, 'first');
    await commit(dir, {'a.txt': 'two\n'}, 'second');
    write(dir, 'a.txt', 'not committed\n');
    final blob = await sha(dir, '$first:a.txt');
    final points = GitCliRestorePoints();

    final result = await points.protect(
      repo,
      'Bring back a.txt',
      const RestoreWriteSet.files(['a.txt']),
      () => bring('a.txt', blob),
    );
    expect(result, isA<GitSuccess<void>>());
    expect(read(dir, 'a.txt'), 'one\n');

    final list =
        (await points.list(repo) as GitSuccess<List<RestorePoint>>).value;
    expect(
      await points.restore(repo, list.single.id),
      isA<GitSuccess<String>>(),
    );
    expect(read(dir, 'a.txt'), 'not committed\n');
  });
}
