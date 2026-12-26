import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/application/operations/running_operation.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/working_copy/change_sheet.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/git_cli_file_reader.dart';
import 'package:gitopen/ui/working_copy/changes_reader.dart';
import 'package:gitopen/ui/working_copy/staging.dart';

import '../../_helpers/git_sandbox.dart' as sandbox;
import '../../_helpers/in_memory_db.dart';

/// The changes of a throwaway repository, without a window.
class _Changes {
  _Changes(this.repo, this.container);
  final RepoLocation repo;
  final ProviderContainer container;

  static Future<_Changes> open(
    Map<String, String> files, {
    String autocrlf = 'false',
    List<Override> overrides = const [],
  }) async {
    final folder = Directory.systemTemp.createTempSync('gitopen-staging-');
    addTearDown(() {
      try {
        folder.deleteSync(recursive: true);
      } on FileSystemException {
        // Windows may still hold a file of the last command.
      }
    });
    await sandbox.git(folder.path, ['init', '-q', '-b', 'main']);
    await sandbox.identify(folder.path);
    await sandbox.git(folder.path, ['config', 'core.autocrlf', autocrlf]);
    await sandbox.commit(folder.path, files, 'Start');
    final repo = RepoLocation(RepoId.newId(), folder.path, 'throwaway');
    final db = newInMemoryDb();
    final container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db), ...overrides],
    );
    addTearDown(db.close);
    addTearDown(container.dispose);
    container.read(activeWorkspaceIdProvider.notifier).state = repo.id;
    return _Changes(repo, container);
  }

  void write(String path, String text) => sandbox.write(repo.path, path, text);

  Future<String> git(List<String> args) => sandbox.git(repo.path, args);

  Future<SheetFile> file(String path) async =>
      (await files()).singleWhere((file) => file.path == path);

  /// Every file with its lines.
  Future<List<SheetFile>> files() async {
    container
      ..invalidate(repoStatusProvider(repo))
      ..listen(changesProvider(repo), (_, _) {});
    final listed = await container.read(changesProvider(repo).future);
    final reader = container.read(changesProvider(repo).notifier);
    return [
      for (final file in await listed.map((f) => reader.read(f.path)).wait)
        file!,
    ];
  }

  Staging get staging => container.read(stagingProvider(repo).notifier);
  StagingState get state => container.read(stagingProvider(repo));

  /// Takes or brings back the changed lines of [path] with this [content].
  Future<void> move(String path, String content, {bool take = true}) async {
    final file = await this.file(path);
    staging.takeLines(
      file,
      file.changes.where((l) => l.line.content == content),
      take: take,
    );
  }

  Future<String> index(String path) => git(['show', ':$path']);

  Future<void> stageExecutable(String path) async {
    // update-index alone leaves the reverse change on disk on Linux.
    if (!Platform.isWindows) {
      final result = await Process.run('chmod', ['u+x', '${repo.path}/$path']);
      expect(result.exitCode, 0, reason: '${result.stderr}');
    }
    await git(['update-index', '--chmod=+x', path]);
    expect(await git(['diff', '--name-only', '--', path]), isEmpty);
  }

  List<String> get failures => [
    for (final op in container.read(operationsProvider))
      if (op.status == OperationStatus.failed) op.errorMessage ?? '',
  ];
}

String _drawn(SheetFile file) => file.changes
    .map((line) {
      final mark = line.taken ? '*' : ' ';
      return '$mark${line.line.kind.name[0]}${line.line.content.trimRight()}';
    })
    .join('\n');

void main() {
  test('one line of a change goes into the index and comes back', () async {
    final changes = await _Changes.open({'a.txt': 'one\ntwo\nthree\n'});
    changes.write('a.txt', 'one\nTWO\nnew\nthree\n');
    await changes.move('a.txt', 'new');
    await changes.staging.settled;
    expect(await changes.index('a.txt'), 'one\ntwo\nnew\nthree\n');
    expect(_drawn(await changes.file('a.txt')), ' dtwo\n aTWO\n*anew');

    await changes.move('a.txt', 'two');
    await changes.staging.settled;
    expect(await changes.index('a.txt'), 'one\nnew\nthree\n');
    expect(_drawn(await changes.file('a.txt')), '*dtwo\n aTWO\n*anew');

    await changes.move('a.txt', 'new', take: false);
    await changes.staging.settled;
    expect(await changes.index('a.txt'), 'one\nthree\n');
    expect(changes.failures, isEmpty);
  });

  test('fast requests are all written, in the order they were made', () async {
    final before = [for (var i = 0; i < 30; i++) 'line $i\n'].join();
    final changes = await _Changes.open({'a.txt': before, 'b.txt': 'b\n'});
    final after = [for (var i = 0; i < 30; i++) 'new $i\n'].join();
    changes
      ..write('a.txt', after)
      ..write('b.txt', 'B\n')
      ..write('c.txt', 'c\n');
    final files = await changes.files();
    final a = files.first;
    for (final line in a.changes) {
      changes.staging.takeLines(a, [line], take: true);
    }
    changes.staging
      ..takeFiles([files[1]], take: true)
      ..takeFiles([files[2]], take: true)
      ..takeLines(a, a.changes.where((l) => l.line.newLine == 7), take: false)
      ..takeFiles([files[1]], take: false);
    expect(changes.state.takenLines(a), 59);
    await changes.staging.settled;
    expect(changes.failures, isEmpty);
    expect(await changes.index('a.txt'), after.replaceFirst('new 6\n', ''));
    expect(await changes.index('b.txt'), 'b\n');
    expect(await changes.index('c.txt'), 'c\n');
    expect((await changes.file('a.txt')).takenLines, 59);
    expect(changes.state.held, isNull);
  });

  test('what another program stages is shown, and a line taken after it goes '
      'on top of it', () async {
    final changes = await _Changes.open({'a.txt': '1\n2\n3\n4\n5\n6\n'});
    changes.write('a.txt', '1\n2\nx\n3\n4\n5\n6\ny\n');
    final stale = await changes.file('a.txt');
    await changes.git(['add', 'a.txt']);
    changes.write('a.txt', '1\n2\nx\n3\n4\n5\n6\ny\nz\n');
    expect(_drawn(await changes.file('a.txt')), '*ax\n*ay\n az');
    // The lines of a sheet that is a moment old still find their place.
    changes.staging.takeLines(
      stale,
      stale.changes.where((l) => l.line.content == 'x'),
      take: true,
    );
    await changes.staging.settled;
    await changes.move('a.txt', 'z');
    await changes.staging.settled;
    expect(changes.failures, isEmpty);
    expect(await changes.index('a.txt'), '1\n2\nx\n3\n4\n5\n6\ny\nz\n');
  });

  test('a line that cannot be written goes back, with the reason', () async {
    final changes = await _Changes.open({'a.txt': 'one\n'});
    changes.write('a.txt', 'one\ntwo\n');
    final file = await changes.file('a.txt');
    final lock = File('${changes.repo.path}/.git/index.lock')..createSync();
    changes.staging.takeLines(file, file.changes, take: true);
    expect(changes.state.takenLines(file), 1);
    await changes.staging.settled;
    lock.deleteSync();
    expect(changes.failures.single, startsWith('Could not take the line: '));
    expect((await changes.file('a.txt')).takenLines, 0);

    // The file changed under the sheet.
    changes.write('a.txt', 'one\nother\n');
    changes.staging.takeLines(file, file.changes, take: true);
    await changes.staging.settled;
    expect(changes.failures, contains(contains('The file changed')));
    expect(await changes.index('a.txt'), 'one\n');
  });

  test('a crash while writing does not stop what is taken after it', () async {
    var broken = true;
    final changes = await _Changes.open(
      {'a.txt': 'a\n', 'b.txt': 'b\n'},
      overrides: [
        workingCopyPatchReaderProvider.overrideWith((ref) {
          final git = GitCliFileReader(ref.watch(gitProcessRunnerProvider));
          return (repo, path, {required staged}) => broken
              ? throw StateError('no process')
              : git.getPatchDiff(repo, path, staged: staged);
        }),
      ],
    );
    changes
      ..write('a.txt', 'a\nx\n')
      ..write('b.txt', 'B\n');
    await changes.move('a.txt', 'x');
    expect(await changes.staging.settled, isFalse);
    expect(changes.failures.single, contains('no process'));
    broken = false;
    await changes.move('a.txt', 'x');
    expect(await changes.staging.settled, isTrue);
    expect(await changes.index('a.txt'), 'a\nx\n');
  });

  test('CRLF, a last line without a new line, odd names', () async {
    const name = 'une rose è bella.txt';
    final changes = await _Changes.open({
      name: 'one\r\ntwo\r\n',
      'end.txt': 'a\nb',
    });
    changes
      ..write(name, 'one\r\nuno\r\ntwo\r\ndue\r\n')
      ..write('end.txt', 'a\nnew\nb\nc');
    await changes.move(name, 'uno\r');
    await changes.staging.settled;
    expect(changes.failures, isEmpty);
    expect(await changes.index(name), 'one\r\nuno\r\ntwo\r\n');

    await changes.move('end.txt', 'new');
    await changes.staging.settled;
    expect(await changes.index('end.txt'), 'a\nb');
    expect(changes.failures.single, contains('does not end with a new line'));
    final end = await changes.file('end.txt');
    changes.staging.takeLines(end, end.changes, take: true);
    await changes.staging.settled;
    expect(await changes.index('end.txt'), 'a\nnew\nb\nc');
  });

  test('CRLF files that git keeps with LF', () async {
    final changes = await _Changes.open({
      'a.txt': 'one\r\ntwo\r\n',
    }, autocrlf: 'true');
    changes.write('a.txt', 'one\r\nx\r\ntwo\r\ny\r\n');
    await changes.move('a.txt', 'x');
    await changes.staging.settled;
    expect(changes.failures, isEmpty);
    expect(await changes.index('a.txt'), 'one\nx\ntwo\n');
    expect(_drawn(await changes.file('a.txt')), '*ax\n ay');
  });

  test('new, deleted, renamed, binary and intent-to-add files', () async {
    final changes = await _Changes.open({
      'old.txt': 'moved\nwith\nits\nlines\n',
      'gone.txt': 'gone\n',
      'image.bin': 'a\u0000b',
    });
    changes
      ..write('fresh.txt', 'one\ntwo\n')
      ..write('image.bin', 'a\u0000c')
      ..write('meant.txt', 'meant\n');
    File('${changes.repo.path}/gone.txt').deleteSync();
    await changes.git(['mv', 'old.txt', 'new.txt']);
    await changes.git(['add', '-N', 'meant.txt']);
    var files = await changes.files();
    expect(
      {for (final f in files) f.path: f.state.name},
      {
        'fresh.txt': 'untracked',
        'gone.txt': 'deleted',
        'image.bin': 'modified',
        'meant.txt': 'added',
        'new.txt': 'renamed',
      },
    );
    expect(_drawn(files.first), ' aone\n atwo');
    expect(_drawn(files[1]), ' dgone');
    expect(changes.state.takes(files[2]), isFalse);
    expect(changes.state.takes(files.last), isTrue);

    changes.staging.takeFiles(files, take: true);
    await changes.staging.settled;
    expect(changes.failures, isEmpty);
    files = await changes.files();
    expect([for (final f in files) changes.state.takes(f)], everyElement(true));
    expect(_drawn(files.first), '*aone\n*atwo');

    // A new file can go without some of its lines.
    await changes.move('fresh.txt', 'two', take: false);
    await changes.staging.settled;
    expect(await changes.index('fresh.txt'), 'one\n');
    await changes.move('fresh.txt', 'one', take: false);
    await changes.staging.settled;
    expect(
      await changes.git(['status', '--porcelain', 'fresh.txt']),
      '?? fresh.txt\n',
    );
    changes.staging.takeFiles(await changes.files(), take: false);
    await changes.staging.settled;
    expect(await changes.git(['diff', '--cached', '--name-only']), isEmpty);
    expect(changes.failures, isEmpty);
  });

  test('a file with nothing committed yet', () async {
    final changes = await _Changes.open({'a.txt': 'a\n'});
    await changes.git(['update-ref', '-d', 'HEAD']);
    changes.write('a.txt', 'a\nb\n');
    expect(_drawn(await changes.file('a.txt')), '*aa\n ab');
    await changes.move('a.txt', 'b');
    await changes.staging.settled;
    expect(changes.failures, isEmpty);
    expect(await changes.index('a.txt'), 'a\nb\n');
  });

  test(
    'a mode change and a submodule are taken as one, with no diff',
    () async {
      final changes = await _Changes.open({'run.sh': 'one\n'});
      final inner = '${changes.repo.path}/inner';
      await sandbox.git(changes.repo.path, ['init', '-q', 'inner']);
      await sandbox.identify(inner);
      await sandbox.commit(inner, {'i.txt': 'i\n'}, 'Inner one');
      await changes.git(['add', 'inner']);
      await changes.git(['commit', '-q', '-m', 'With a submodule']);
      await sandbox.commit(inner, {'i.txt': 'ii\n'}, 'Inner two');
      await changes.stageExecutable('run.sh');

      var files = await changes.files();
      expect([for (final f in files) f.path], ['inner', 'run.sh']);
      expect([for (final f in files) f.byLine], [false, false]);
      expect(
        _drawn(files.first),
        matches(RegExp(' dSubproject .*\n aSubproj')),
      );
      expect(files.last.note, 'Only the file mode changed');
      expect([for (final f in files) changes.state.takes(f)], [false, true]);

      // One line of it is all of it.
      changes.staging.takeFiles([files.first], take: true);
      await changes.staging.settled;
      final two = (await sandbox.git(inner, ['rev-parse', 'HEAD'])).trim();
      expect(await changes.git(['ls-files', '-s', 'inner']), contains(two));

      files = await changes.files();
      changes.staging.takeFiles(files, take: false);
      await changes.staging.settled;
      expect(changes.failures, isEmpty);
      expect(await changes.git(['diff', '--cached', '--name-only']), isEmpty);
      expect(
        await changes.git(['ls-files', '-s', 'run.sh']),
        startsWith('100644'),
      );
    },
  );

  test('a mode change in the index with lines on disk goes as one', () async {
    final changes = await _Changes.open({'run.sh': 'one\n'});
    await changes.stageExecutable('run.sh');
    changes.write('run.sh', 'one\ntwo\nthree\n');
    final file = await changes.file('run.sh');
    expect(file.byLine, isFalse);
    expect(changes.state.takes(file), isNull);
    await changes.move('run.sh', 'two');
    await changes.staging.settled;
    expect(changes.failures, isEmpty);
    expect(await changes.index('run.sh'), 'one\ntwo\nthree\n');
    expect(
      await changes.git(['ls-files', '-s', 'run.sh']),
      startsWith('100755'),
    );
  });

  test('a file that is not text in UTF-8 is taken as one', () async {
    final changes = await _Changes.open({'latin.txt': 'one\n'});
    File('${changes.repo.path}/latin.txt').writeAsBytesSync([
      ...'one\nperch'.codeUnits,
      0xE9,
      ...'\ntwo\n'.codeUnits,
    ]);
    final file = await changes.file('latin.txt');
    expect(file.changes, hasLength(2));
    expect(file.byLine, isFalse);
    expect(file.canPatch, isFalse);
    // What was misread is not written.
    await changes.move('latin.txt', 'two');
    await changes.staging.settled;
    expect(changes.failures, isEmpty);
    expect(await changes.git(['diff', '--name-only']), isEmpty);
  });

  test(
    'a line changed after a rename is taken, and the rename stays',
    () async {
      final changes = await _Changes.open({
        'old.txt': 'moved\nwith\nits\nlines\n',
      });
      await changes.git(['mv', 'old.txt', 'new.txt']);
      changes.write('new.txt', 'moved\nwith\nits\nlines\nmore\nand\n');
      await changes.move('new.txt', 'more');
      await changes.staging.settled;
      expect(changes.failures, isEmpty);
      expect(
        await changes.index('new.txt'),
        'moved\nwith\nits\nlines\nmore\n',
      );
      expect(
        await changes.git(['status', '--porcelain']),
        'RM old.txt -> new.txt\n',
      );
    },
  );

  test(
    'new content on both sides is shown though the status is the same',
    () async {
      final changes = await _Changes.open({'a.txt': 'one\n'});
      changes.write('a.txt', 'one\ntwo\n');
      await changes.git(['add', '.']);
      changes.write('a.txt', 'one\ntwo\nthree\n');
      final before = await changes.git(['status', '--porcelain']);
      expect(_drawn(await changes.file('a.txt')), '*atwo\n athree');

      changes.write('a.txt', 'one\n2\n');
      await changes.git(['add', '.']);
      changes.write('a.txt', 'one\n2\n3\n');
      expect(await changes.git(['status', '--porcelain']), before);
      expect(_drawn(await changes.file('a.txt')), '*a2\n a3');
    },
  );
}
