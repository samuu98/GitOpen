// Each test runs some fifty git processes.
@Timeout(Duration(minutes: 4))
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/git/restore_points.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/git_cli_read_operations.dart';
import 'package:gitopen/infrastructure/git/git_cli_restore_points.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';
import 'package:gitopen/infrastructure/git/junction.dart';
import 'package:path/path.dart' as p;

import '../../_helpers/git_sandbox.dart';
import '../../_helpers/repo_fixture.dart';

T ok<T>(GitResult<T> result) => switch (result) {
  GitSuccess(:final value) => value,
  GitFailure(:final message) => throw TestFailure(message),
};

String refusal<T>(GitResult<T> result) => switch (result) {
  GitFailure(:final message) => message,
  GitSuccess() => throw TestFailure('expected a refusal'),
};

/// Refuses every write git is asked to do in the private store.
final class _NoStoreRunner extends GitProcessRunner {
  @override
  Future<String> runWithInput(
    String cwd,
    List<String> args,
    List<int> input, {
    Map<String, String> environment = const {},
  }) => args.any((arg) => arg.startsWith('--git-dir='))
      ? throw GitProcessException(args, 128, 'disk full')
      : super.runWithInput(cwd, args, input, environment: environment);
}

/// Whether links can be created: Windows asks for a privilege.
bool _canLink() {
  final folder = Directory.systemTemp.createTempSync('gitopen-link-');
  try {
    Link(p.join(folder.path, 'link')).createSync(folder.path);
    return true;
  } on FileSystemException {
    return false;
  } finally {
    folder.deleteSync(recursive: true);
  }
}

void main() {
  late RepoFixture fixture;
  late String dir;
  late RepoLocation repo;
  late GitCliRestorePoints points;
  final folders = <Directory>[];

  Directory temp() {
    final folder = Directory.systemTemp.createTempSync('gitopen-points-');
    folders.add(folder);
    // Git lists worktrees by their long Windows path.
    return Directory(folder.resolveSymbolicLinksSync());
  }

  RepoLocation at(String path) =>
      RepoLocation(RepoId.newId(), path, p.basename(path));

  setUp(() async {
    fixture = await RepoFixture.withLinearHistory(1);
    dir = p.normalize(fixture.path);
    repo = at(dir);
    points = GitCliRestorePoints();
    await git(dir, ['config', 'core.autocrlf', 'false']);
    await git(dir, ['config', 'gc.auto', '0']);
  });

  tearDown(() async {
    await fixture.dispose();
    for (final folder in folders) {
      try {
        folder.deleteSync(recursive: true);
      } on FileSystemException {
        // Best effort: Windows can still hold a file.
      }
    }
    folders.clear();
  });

  Future<void> update() async =>
      git(dir, ['submodule', '--quiet', 'update', '--init']);

  Future<String> capture(String action, RestoreWriteSet writes) async =>
      ok(await points.capture(repo, action, writes)).id!;

  const wipe = RestoreWriteSet(
    head: true,
    index: RestoreScope.changed,
    files: RestoreScope.everything,
  );

  Future<void> makeBusy() async {
    await commit(dir, {
      '.gitattributes': '*.crlf text eol=crlf\n',
      'staged.txt': 'one\n',
      'unstaged.txt': 'one\n',
      'both.txt': 'one\n',
      'deleted.txt': 'one\n',
      'old name.txt': 'a\nb\nc\n',
      'script.sh': '#!/bin/sh\n',
      'mixed.txt': 'one\r\ntwo\nthree\r\n',
      'clean.crlf': 'one\n',
      'dir/kept.txt': 'one\n',
    });
  }

  Future<void> dirty() async {
    write(dir, 'staged.txt', 'staged\n');
    await git(dir, ['add', 'staged.txt']);
    write(dir, 'both.txt', 'staged\n');
    await git(dir, ['add', 'both.txt']);
    write(dir, 'both.txt', 'unstaged over staged\n');
    write(dir, 'unstaged.txt', 'unstaged\n');
    File(p.join(dir, 'deleted.txt')).deleteSync();
    await git(dir, ['mv', 'old name.txt', 'new name.txt']);
    await git(dir, ['update-index', '--chmod=+x', 'script.sh']);
    write(dir, 'mixed.txt', 'one\ntwo\r\nthree\n\r\nfour');
    write(dir, 'intended.txt', 'not added yet\n');
    await git(dir, ['add', '-N', 'intended.txt']);
    write(dir, 'untracked à.txt', 'only here\r\nmixed\n');
    write(dir, 'new dir/deep/file.txt', 'only here\n');
  }

  group('files and index', () {
    test(
      'capture changes nothing, and restore gives everything back',
      () async {
        await makeBusy();
        await dirty();
        final index = File(p.join(dir, '.git', 'index'));
        final before = await stateOf(dir);
        final indexBytes = index.readAsBytesSync();

        final id = await capture('Reset', wipe);
        expect(index.readAsBytesSync(), indexBytes);
        expect(await stateOf(dir), before);

        await git(dir, ['reset', '-q', '--hard']);
        await git(dir, ['clean', '-fdq']);
        await points.complete(repo, id);
        final wiped = await stateOf(dir);
        expect(exists(dir, 'untracked à.txt'), isFalse);

        final redo = ok(await points.restore(repo, id));
        expect(await stateOf(dir), before);

        ok(await points.restore(repo, redo));
        expect(await stateOf(dir), wiped);
      },
    );

    test('a conflicted merge comes back and can be continued', () async {
      await makeBusy();
      await git(dir, ['checkout', '-q', '-b', 'other']);
      final theirs = await commit(dir, {
        'staged.txt': 'theirs\n',
        'clean.crlf': 'theirs\n',
      });
      await git(dir, ['checkout', '-q', 'master']);
      final ours = await commit(dir, {'staged.txt': 'ours\n'});
      await expectLater(git(dir, ['merge', 'other']), throwsStateError);
      write(dir, 'untracked.txt', 'only here\n');
      final before = await stateOf(dir);

      final id = await capture('Reset', wipe);
      expect(await stateOf(dir), before);
      await git(dir, ['reset', '-q', '--hard']);
      await git(dir, ['clean', '-fdq']);
      await points.complete(repo, id);
      ok(await points.restore(repo, id));

      expect(await stateOf(dir), before);
      write(dir, 'staged.txt', 'both\n');
      await git(dir, ['add', 'staged.txt']);
      await git(dir, ['commit', '-q', '--no-edit']);
      expect(
        (await git(dir, ['log', '-1', '--format=%P'])).trim(),
        '$ours $theirs',
      );
    });

    test('a merge of a commit no branch names survives reset and gc', () async {
      await git(dir, ['checkout', '-q', '-b', 'gone']);
      final theirs = await commit(dir, {'file_0.txt': 'theirs\n'});
      await git(dir, ['checkout', '-q', 'master']);
      await commit(dir, {'file_0.txt': 'ours\n'});
      await git(dir, ['branch', '-D', 'gone']);
      await expectLater(git(dir, ['merge', theirs]), throwsStateError);
      final before = await stateOf(dir);

      final id = await capture('Reset', wipe);
      await git(dir, ['reset', '-q', '--hard']);
      await points.complete(repo, id);
      await git(dir, ['reflog', 'expire', '--expire=now', '--all']);
      await git(dir, ['gc', '-q', '--prune=now']);

      ok(await points.restore(repo, id));
      expect(await stateOf(dir), before);
      write(dir, 'file_0.txt', 'both\n');
      await git(dir, ['add', 'file_0.txt']);
      await git(dir, ['commit', '-q', '--no-edit']);
      expect(await sha(dir, 'HEAD^2'), theirs);
    });

    group('a staged deletion with the file on disk again', () {
      /// `kept.txt`, `folder` and `file/a.txt` are staged as deleted. On disk
      /// there is now a new file, a folder and a file in their places.
      Future<Map<String, Object>> recreate(String at) async {
        await commit(at, {
          'kept.txt': 'one\n',
          'folder': 'one\n',
          'file/a.txt': 'one\n',
        });
        await git(at, ['rm', '-q', '-r', '--', 'kept.txt', 'folder', 'file']);
        write(at, 'kept.txt', 'only here\r\nmixed\n');
        write(at, 'folder/inside.txt', 'only here\n');
        write(at, 'file', 'only here\n');
        write(at, 'untracked.txt', 'not touched\n');
        return stateOf(at);
      }

      test('survives a hard reset', () async {
        final before = await recreate(dir);
        final id = await capture(
          'Reset',
          RestoreWriteSet.reset(
            CommitSha(await sha(dir, 'HEAD')),
            ResetMode.hard,
          ),
        );
        await git(dir, ['reset', '-q', '--hard']);
        await points.complete(repo, id);
        expect(read(dir, 'kept.txt'), 'one\n');
        expect(read(dir, 'folder'), 'one\n');
        expect(read(dir, 'file/a.txt'), 'one\n');
        expect(read(dir, 'untracked.txt'), 'not touched\n');

        ok(await points.restore(repo, id));
        expect(await stateOf(dir), before);
      });

      test('is reported when a repository stands there', () async {
        await commit(dir, {'nested': 'one\n'});
        await git(dir, ['rm', '-q', 'nested']);
        await git(dir, ['init', '-q', 'nested']);
        final capture = ok(
          await points.capture(
            repo,
            'Reset',
            RestoreWriteSet.reset(
              CommitSha(await sha(dir, 'HEAD')),
              ResetMode.hard,
            ),
          ),
        );
        expect(capture.uncovered, ['nested/']);
      });

      test('survives a stash applied over it', () async {
        write(dir, 'file_0.txt', 'stashed\n');
        await git(dir, ['stash', 'push', '-q']);
        final stash = CommitSha(await sha(dir, 'stash@{0}'));
        final before = await recreate(dir);
        final id = await capture(
          'Apply stash',
          RestoreWriteSet.stashApply(stash, overLocal: true),
        );
        await git(dir, ['reset', '-q', '--hard']);
        await git(dir, ['clean', '-fdq']);
        await points.complete(repo, id);

        ok(await points.restore(repo, id));
        expect(await stateOf(dir), before);
      });

      test('survives the removal of its worktree', () async {
        final tree = p.normalize(p.join(temp().path, 'side'));
        await git(dir, ['worktree', 'add', '-q', '-b', 'side', tree]);
        final before = await recreate(tree);
        final id = await capture('Remove', RestoreWriteSet(worktrees: [tree]));
        await git(dir, ['worktree', 'remove', '--force', tree]);
        await points.complete(repo, id);

        ok(await points.restore(repo, id));
        expect(await stateOf(tree), before);
      });
    });

    test('a change that is only staged survives gc', () async {
      write(dir, 'file_0.txt', 'staged only\n');
      await git(dir, ['add', 'file_0.txt']);
      write(dir, 'file_0.txt', 'on disk\n');
      final before = await stateOf(dir);
      final id = await capture('Reset', wipe);
      await git(dir, ['reset', '-q', '--hard']);
      await points.complete(repo, id);
      await git(dir, ['gc', '-q', '--prune=now']);

      ok(await points.restore(repo, id));
      expect(await stateOf(dir), before);
      expect(await git(dir, ['show', ':file_0.txt']), 'staged only\n');
    });

    test('works on a branch without commits', () async {
      final empty = await RepoFixture.empty();
      addTearDown(empty.dispose);
      repo = at(empty.path);
      write(empty.path, 'first.txt', 'staged\n');
      await git(empty.path, ['add', 'first.txt']);
      write(empty.path, 'first.txt', 'on disk\n');
      final before = await stateOf(empty.path);
      final id = await capture('Discard', wipe);
      expect(await stateOf(empty.path), before);
      await git(empty.path, ['rm', '-q', '-f', 'first.txt']);
      await points.complete(repo, id);

      ok(await points.restore(repo, id));
      expect(await stateOf(empty.path), before);
    });

    test('works with a split index', () async {
      await makeBusy();
      await git(dir, ['update-index', '--split-index']);
      await dirty();
      final before = await stateOf(dir);
      final id = await capture('Reset', wipe);
      expect(await stateOf(dir), before);
      await git(dir, ['reset', '-q', '--hard']);
      await git(dir, ['clean', '-fdq']);
      await points.complete(repo, id);

      ok(await points.restore(repo, id));
      expect(await stateOf(dir), before);
    });

    test('works in a linked worktree, and only there', () async {
      final linked = p.join(temp().path, 'linked');
      await git(dir, ['worktree', 'add', '-q', '-b', 'side', linked]);
      write(linked, 'file_0.txt', 'staged\n');
      await git(linked, ['add', 'file_0.txt']);
      write(linked, 'untracked.txt', 'only here\n');
      final before = await stateOf(linked);
      final main = repo;
      repo = at(linked);
      final id = await capture('Reset', wipe);
      expect(await stateOf(linked), before);
      await git(linked, ['reset', '-q', '--hard']);
      await git(linked, ['clean', '-fdq']);
      await points.complete(repo, id);

      expect(refusal(await points.restore(main, id)), contains('linked'));
      ok(await points.restore(repo, id));
      expect(await stateOf(linked), before);
    });

    test('discarding one file does not read the others', () async {
      write(dir, 'large.bin', 'not to be read\n');
      write(dir, 'file_0.txt', 'mine\n');
      final large = await sha(dir, 'HEAD:file_0.txt');
      final id = await capture(
        'Discard',
        const RestoreWriteSet.files(['file_0.txt']),
      );
      await git(dir, ['checkout', '-q', '--', 'file_0.txt']);
      await points.complete(repo, id);
      final saved = await git(dir, [
        '--git-dir=${p.join(dir, '.git', 'gitopen', 'undo.git')}',
        'ls-tree',
        '--name-only',
        'refs/points/$id:files',
      ]);
      expect(saved.trim().split('\n'), hasLength(1));
      expect(saved, isNot(contains(large)));

      ok(await points.restore(repo, id));
      expect(read(dir, 'file_0.txt'), 'mine\n');
      expect(read(dir, 'large.bin'), 'not to be read\n');
    });

    for (final ignored in [false, true]) {
      final kind = ignored ? 'ignored' : 'untracked';

      Future<void> discard(String path, Map<String, String> mine) async {
        await commit(dir, {path: 'one\n'});
        File(p.join(dir, path)).deleteSync();
        if (path == 'file/a.txt') Directory(p.join(dir, 'file')).deleteSync();
        for (final MapEntry(:key, :value) in mine.entries) {
          write(dir, key, value);
          if (ignored) write(dir, '.git/info/exclude', '/$key\n');
        }
        final before = await stateOf(dir);
        final id = await capture('Discard', RestoreWriteSet.files([path]));
        await git(dir, ['checkout', '-q', '--', path]);
        await points.complete(repo, id);
        expect(read(dir, path), 'one\n');
        for (final name in mine.keys) {
          expect(File(p.join(dir, name)).existsSync(), isFalse);
        }

        ok(await points.restore(repo, id));
        expect(await stateOf(dir), before);
      }

      test('discarding a deletion keeps an $kind file in its folder', () async {
        await discard('folder', {'folder/deep/inside.txt': 'only here\n'});
      });

      test('discarding a deletion keeps an $kind file above it', () async {
        await discard('file/a.txt', {'file': 'only here\n'});
      });
    }

    test(
      'names that differ only in case are the same file',
      () async {
        await git(dir, ['checkout', '-q', '-b', 'target']);
        final target = await commit(dir, {
          'Docs/x': 'theirs\n',
          'Build': 'theirs\n',
          'Readme': 'theirs\n',
        });
        await git(dir, ['checkout', '-q', 'master']);
        write(dir, 'docs', 'only here\n');
        write(dir, 'build/out', 'only here too\n');
        write(dir, 'README', 'and here\n');
        final before = await stateOf(dir);
        final id = await capture(
          'Reset',
          RestoreWriteSet.reset(CommitSha(target), ResetMode.hard),
        );
        await git(dir, ['reset', '-q', '--hard', target]);
        await points.complete(repo, id);
        final reset = await stateOf(dir);
        expect(bytesOf(dir).keys, contains('Docs/x'));
        expect(exists(dir, 'build/out'), isFalse);

        final redo = ok(await points.restore(repo, id));
        expect(await stateOf(dir), before);
        ok(await points.restore(repo, redo));
        expect((await stateOf(dir))['status'], reset['status']);
        expect(read(dir, 'Docs/x'), 'theirs\n');
        expect(read(dir, 'Build'), 'theirs\n');
      },
      skip: ignoresCase() ? false : 'the file system tells case apart',
    );

    group('a submodule folder git leaves alone is not in the way', () {
      late String plain;
      late String withSub;

      setUp(() async {
        plain = await sha(dir, 'HEAD');
        final sub = p.join(dir, 'sub');
        await git(dir, ['init', '-q', sub]);
        await git(sub, ['config', 'user.email', 'test@example.com']);
        await git(sub, ['config', 'user.name', 'Test']);
        await commit(sub, {'inner.txt': 'inner\n'});
        await git(dir, ['-c', 'advice.addEmbeddedRepo=false', 'add', 'sub']);
        await git(dir, ['commit', '-q', '-m', 'submodule']);
        withSub = await sha(dir, 'HEAD');
        write(dir, 'sub/mine.txt', 'only here\n');
      });

      Future<void> check(
        RestoreWriteSet writes,
        List<String> command,
      ) async {
        final before = await stateOf(dir);
        final saved = ok(await points.capture(repo, 'Action', writes));
        expect(saved.uncovered, isEmpty);
        await git(dir, command);
        await points.complete(repo, saved.id!);
        expect(read(dir, 'sub/mine.txt'), 'only here\n');

        ok(await points.restore(repo, saved.id!));
        expect(await stateOf(dir), before);
      }

      test('when a hard reset brings back its entry', () async {
        await git(dir, ['rm', '-q', '--cached', 'sub']);
        await check(
          RestoreWriteSet.reset(CommitSha(withSub), ResetMode.hard),
          ['reset', '-q', '--hard'],
        );
      });

      test('when a hard reset goes to a commit that has it', () async {
        await git(dir, ['reset', '-q', '--hard', plain]);
        await check(
          RestoreWriteSet.reset(CommitSha(withSub), ResetMode.hard),
          ['reset', '-q', '--hard', withSub],
        );
      });

      test('when a checkout goes to a commit that has it', () async {
        await git(dir, ['reset', '-q', '--hard', plain]);
        await check(
          RestoreWriteSet(
            head: true,
            index: RestoreScope.listed,
            files: RestoreScope.listed,
            target: withSub,
          ),
          ['checkout', '-q', '--detach', withSub],
        );
      });

      test('when a rebase replays a commit that moved it', () async {
        await git(dir, ['checkout', '-q', '-b', 'onto']);
        final onto = await commit(dir, {'other.txt': 'one\n'});
        await git(dir, ['checkout', '-q', 'master']);
        // Files the submodule ignores are in no status.
        write(dir, 'sub/.git/info/exclude', 'mine.txt\n');
        await check(
          RestoreWriteSet(
            head: true,
            index: RestoreScope.changed,
            files: RestoreScope.changed,
            target: onto,
            paths: const ['sub'],
          ),
          ['rebase', '-q', onto],
        );
      });
    });

    test('a submodule folder replaced by a file is reported', () async {
      final target = await commit(dir, {'sub': 'a file\n'});
      await git(dir, ['rm', '-q', 'sub']);
      final sub = p.join(dir, 'sub');
      await git(dir, ['init', '-q', sub]);
      await git(sub, ['config', 'user.email', 'test@example.com']);
      await git(sub, ['config', 'user.name', 'Test']);
      await commit(sub, {'inner.txt': 'inner\n'});
      await git(dir, ['-c', 'advice.addEmbeddedRepo=false', 'add', 'sub']);
      final saved = ok(
        await points.capture(
          repo,
          'Reset',
          RestoreWriteSet.reset(CommitSha(target), ResetMode.hard),
        ),
      );
      await git(dir, ['reset', '-q', '--hard']);
      expect(read(dir, 'sub'), 'a file\n');
      expect(saved.uncovered, ['sub/']);
    });

    test('applying a stash keeps the ignored files it replaces', () async {
      write(dir, 'build', 'stashed\n');
      await git(dir, ['add', 'build']);
      await git(dir, ['stash', 'push', '-q']);
      final stash = await sha(dir, 'stash@{0}');
      write(dir, '.git/info/exclude', '/build/\n');
      write(dir, 'build/out', 'only here\n');
      final before = await stateOf(dir);
      final id = await capture(
        'Apply stash',
        RestoreWriteSet.stashApply(CommitSha(stash)),
      );
      await git(dir, ['stash', 'apply', '-q', stash]);
      await points.complete(repo, id);
      expect(read(dir, 'build'), 'stashed\n');

      ok(await points.restore(repo, id));
      expect(await stateOf(dir), before);
    });

    test('a rebase keeps what only a commit in the middle replaces', () async {
      final base = await sha(dir, 'HEAD');
      await commit(dir, {'build': 'for a while\n', 'mixed': 'a file\n'});
      await git(dir, ['rm', '-q', 'build', 'mixed']);
      await commit(dir, {'mixed/tracked': 'in a folder\n'});
      await git(dir, ['checkout', '-q', '-b', 'onto', base]);
      final onto = await commit(dir, {'other.txt': 'one\n'});
      await git(dir, ['checkout', '-q', 'master']);
      write(dir, '.git/info/exclude', '/build/\n/mixed/out\n');
      write(dir, 'build/out', 'only here\n');
      write(dir, 'mixed/out', 'here too\n');
      final id = await capture(
        'Rebase',
        RestoreWriteSet(
          head: true,
          index: RestoreScope.changed,
          files: RestoreScope.changed,
          target: onto,
          paths: const ['build', 'mixed', 'mixed/tracked'],
        ),
      );
      await git(dir, ['rebase', '-q', onto]);
      await points.complete(repo, id);
      expect(exists(dir, 'build/out'), isFalse);
      expect(exists(dir, 'mixed/out'), isFalse);

      ok(await points.restore(repo, id));
      expect(read(dir, 'build/out'), 'only here\n');
      expect(read(dir, 'mixed/out'), 'here too\n');
      expect(read(dir, 'mixed/tracked'), 'in a folder\n');
    });

    group('a junction', () {
      late String linked;

      /// Makes [path] a junction to [linked], which gets the files it had.
      Future<void> junction(String path) async {
        final folder = Directory(p.join(dir, path));
        linked = p.join(temp().path, 'linked & 100%');
        if (folder.existsSync()) {
          folder.renameSync(linked);
        } else {
          Directory(linked).createSync();
        }
        await createJunction(folder.path, linked);
        write(linked, 'mine.txt', 'only here\n');
        write(linked, 'deep/mine.txt', 'only here too\n');
      }

      Future<void> check(
        RestoreWriteSet writes,
        List<String> command, {
        required String path,
        required bool stays,
      }) async {
        final before = await stateOf(dir);
        final behind = bytesOf(linked);
        final id = await capture('Action', writes);
        expect(bytesOf(linked), behind);
        await git(dir, command);
        await points.complete(repo, id);
        expect(bytesOf(linked), isNot(behind));
        expect(isJunction(p.join(dir, path)), stays);
        final after = [await stateOf(dir), bytesOf(linked)];

        final redo = ok(await points.restore(repo, id));
        expect(isJunction(p.join(dir, path)), isTrue);
        expect(Link(p.join(dir, path)).targetSync(), linked);
        expect(await stateOf(dir), before);
        expect(bytesOf(linked), behind);

        ok(await points.restore(repo, redo));
        expect([await stateOf(dir), bytesOf(linked)], after);
      }

      test('is written through by a discard', () async {
        await commit(dir, {'dir/a.txt': 'one\n', 'dir/b.txt': 'one\n'});
        await junction('dir');
        write(linked, 'a.txt', 'changed\n');
        await check(
          const RestoreWriteSet.files(['dir/a.txt']),
          ['checkout', '-q', '--', 'dir/a.txt'],
          path: 'dir',
          stays: true,
        );
      });

      Future<String> withoutFolder() async {
        final target = await sha(dir, 'HEAD');
        await commit(dir, {'dir/a.txt': 'one\n', 'dir/b.txt': 'one\n'});
        await junction('dir');
        write(linked, 'a.txt', 'changed\n');
        return target;
      }

      test('goes with the last file behind it, and comes back', () async {
        final target = await withoutFolder();
        await check(
          RestoreWriteSet.reset(CommitSha(target), ResetMode.hard),
          ['reset', '-q', '--hard', target],
          path: 'dir',
          stays: false,
        );
      });

      for (final (place, path) in [
        ('where a file goes', 'build'),
        ('in a folder where a file goes', 'build/inner'),
      ]) {
        test('$place is emptied, and comes back', () async {
          final old = await sha(dir, 'HEAD');
          final target = await commit(dir, {'build': 'theirs\n'});
          await git(dir, ['reset', '-q', '--hard', old]);
          write(dir, '.git/info/exclude', '/build\n');
          if (path != 'build') Directory(p.join(dir, 'build')).createSync();
          await junction(path);
          await check(
            RestoreWriteSet.reset(CommitSha(target), ResetMode.hard),
            ['reset', '-q', '--hard', target],
            path: path,
            stays: false,
          );
        });
      }

      test('is not made again over files that changed meanwhile', () async {
        final target = await withoutFolder();
        final id = await capture(
          'Reset',
          RestoreWriteSet.reset(CommitSha(target), ResetMode.hard),
        );
        await git(dir, ['reset', '-q', '--hard', target]);
        await points.complete(repo, id);
        write(linked, 'a.txt', 'new\n');
        final after = [await stateOf(dir), bytesOf(linked)];
        expect(
          refusal(await points.restore(repo, id)),
          contains('dir/a.txt'),
        );
        expect([await stateOf(dir), bytesOf(linked)], after);

        final folder = p.join(temp().path, 'recovered');
        ok(await points.recover(repo, id, folder));
        expect(read(folder, 'dir/a.txt'), 'changed\n');
        expect(isJunction(p.join(folder, 'dir')), isFalse);
        expect(bytesOf(linked), after[1]);
      });
    }, skip: Platform.isWindows ? false : 'only Windows has junctions');

    group('a symbolic link', () {
      late String linked;

      setUp(() async {
        await commit(dir, {'dir/a.txt': 'one\n', 'dir/b.txt': 'one\n'});
        linked = p.join(temp().path, 'linked');
        Directory(p.join(dir, 'dir')).renameSync(linked);
        Link(p.join(dir, 'dir')).createSync(linked);
        write(linked, 'a.txt', 'not of this repository\n');
      });

      Future<void> check(
        RestoreWriteSet writes,
        List<String> command, {
        required bool stays,
      }) async {
        final link = p.join(dir, 'dir');
        final before = await stateOf(dir);
        final behind = bytesOf(linked);
        final id = await capture('Action', writes);
        await git(dir, command);
        await points.complete(repo, id);
        expect(FileSystemEntity.isLinkSync(link), stays);
        final after = await stateOf(dir);

        final redo = ok(await points.restore(repo, id));
        expect(Link(link).targetSync(), linked);
        expect(await stateOf(dir), before);
        ok(await points.restore(repo, redo));
        expect(await stateOf(dir), after);
        expect(FileSystemEntity.isLinkSync(link), stays);
        expect(bytesOf(linked), behind);
      }

      test('that a discard replaces comes back', () async {
        await check(
          const RestoreWriteSet.files(['dir/a.txt']),
          ['checkout', '-q', '--', 'dir/a.txt'],
          stays: false,
        );
      });

      test('that a reset leaves stays', () async {
        final target = await sha(dir, 'HEAD~1');
        await check(
          RestoreWriteSet.reset(CommitSha(target), ResetMode.hard),
          ['reset', '-q', '--hard', target],
          stays: true,
        );
      });
    }, skip: _canLink() ? false : 'links need a privilege here');

    group('a submodule replaced', () {
      late RepoFixture outer;
      late String withSub;

      setUp(() async {
        outer = await RepoFixture.withSubmodule();
        dir = p.normalize(outer.path);
        repo = at(dir);
        await git(dir, ['config', 'core.autocrlf', 'false']);
        await update();
        withSub = await sha(dir, 'HEAD');
      });

      tearDown(() => outer.dispose());

      /// A commit with [path] instead of the submodule.
      Future<RestoreWriteSet> to(String path) async {
        await git(dir, ['rm', '-q', 'sub']);
        final target = await commit(dir, {path: 'theirs\n'});
        await git(dir, ['reset', '-q', '--hard', withSub]);
        await update();
        return RestoreWriteSet.reset(CommitSha(target), ResetMode.hard);
      }

      for (final path in ['sub', 'sub/x.txt', 'sub/inner.txt']) {
        test('by $path is not reported when it is clean', () async {
          final writes = await to(path);
          final before = await stateOf(dir);
          final saved = ok(await points.capture(repo, 'Reset', writes));
          expect(saved.uncovered, isEmpty);
          await git(dir, ['reset', '-q', '--hard', writes.target!]);
          await points.complete(repo, saved.id!);
          expect(read(dir, path), 'theirs\n');

          ok(await points.restore(repo, saved.id!));
          expect((await stateOf(dir))['status'], before['status']);
          await update();
          expect(await stateOf(dir), before);
        });
      }

      test('is not reported when a rebase names it', () async {
        final saved = ok(
          await points.capture(
            repo,
            'Rebase',
            RestoreWriteSet(
              head: true,
              index: RestoreScope.changed,
              files: RestoreScope.changed,
              target: withSub,
              paths: const ['sub'],
            ),
          ),
        );
        expect(saved.uncovered, isEmpty);
      });

      for (final (kind, change) in <(String, Future<void> Function(String))>[
        ('a change', (sub) async => write(sub, 'inner.txt', 'mine\n')),
        ('an untracked file', (sub) async => write(sub, 'new.txt', 'mine\n')),
        (
          'an ignored file',
          (sub) async {
            write(dir, '.git/modules/sub/info/exclude', '*.log\n');
            write(sub, 'new.log', 'mine\n');
          },
        ),
        (
          'another commit',
          (sub) async {
            await git(sub, ['config', 'user.email', 'test@example.com']);
            await git(sub, ['config', 'user.name', 'Test']);
            await commit(sub, {'inner.txt': 'mine\n'});
          },
        ),
        (
          'a change its settings hide',
          (sub) async {
            await git(dir, ['config', 'submodule.sub.ignore', 'all']);
            write(sub, 'inner.txt', 'mine\n');
          },
        ),
        (
          'a repository of its own',
          (sub) async {
            File(p.join(sub, '.git')).deleteSync();
            Directory(
              p.join(dir, '.git', 'modules', 'sub'),
            ).renameSync(p.join(sub, '.git'));
            await git(dir, [
              'config',
              '--file',
              p.join(sub, '.git', 'config'),
              '--unset',
              'core.worktree',
            ]);
          },
        ),
      ]) {
        test('by a file is reported when it has $kind', () async {
          final writes = await to('sub');
          await change(p.join(dir, 'sub'));
          final saved = ok(await points.capture(repo, 'Reset', writes));
          expect(saved.uncovered, ['sub/']);
        });
      }
    });

    for (final mode in [ResetMode.soft, ResetMode.mixed]) {
      test('undoing a ${mode.name} reset leaves dirty files alone', () async {
        final old = await sha(dir, 'HEAD');
        await commit(dir, {'second.txt': 'two\n'});
        write(dir, 'file_0.txt', 'dirty\r\nmixed\n');
        write(dir, 'untracked.txt', 'mine\n');
        final before = await stateOf(dir);
        final id = await capture(
          'Reset',
          RestoreWriteSet.reset(CommitSha(old), mode),
        );
        await git(dir, ['reset', '-q', '--${mode.name}', old]);
        await points.complete(repo, id);
        write(dir, 'untracked.txt', 'edited after the reset\n');
        final stat = File(p.join(dir, 'file_0.txt')).statSync();

        ok(await points.restore(repo, id));
        final after = await stateOf(dir);
        expect(after['refs'], before['refs']);
        expect(after['index'], before['index']);
        expect(read(dir, 'file_0.txt'), 'dirty\r\nmixed\n');
        expect(read(dir, 'untracked.txt'), 'edited after the reset\n');
        expect(
          File(p.join(dir, 'file_0.txt')).statSync().modified,
          stat.modified,
        );
      });
    }

    test('undoing an action that left conflicts clears them', () async {
      write(dir, 'file_0.txt', 'stashed\n');
      await git(dir, ['stash', 'push', '-q', '-m', 'mine']);
      final stash = await sha(dir, 'stash@{0}');
      await commit(dir, {'file_0.txt': 'committed\n'});
      final before = await stateOf(dir);
      final id = await capture(
        'Apply stash',
        RestoreWriteSet.stashApply(CommitSha(stash)),
      );
      await expectLater(git(dir, ['stash', 'apply', stash]), throwsStateError);
      await points.complete(repo, id);
      expect(await git(dir, ['ls-files', '-u']), isNotEmpty);

      ok(await points.restore(repo, id));
      expect(await stateOf(dir), before);
    });
  });

  group('restore refuses and changes nothing when', () {
    late String id;
    late String first;

    setUp(() async {
      first = await sha(dir, 'HEAD');
      await commit(dir, {'second.txt': 'two\n'});
      write(dir, 'file_0.txt', 'mine\n');
      write(dir, 'untracked.txt', 'only here\n');
      id = await capture(
        'Reset',
        RestoreWriteSet(
          head: true,
          index: RestoreScope.changed,
          files: RestoreScope.everything,
          target: first,
        ),
      );
      await git(dir, ['reset', '-q', '--hard', first]);
      await git(dir, ['clean', '-fdq']);
      await points.complete(repo, id);
    });

    Future<void> refused(String named) async {
      final before = await stateOf(dir);
      expect(refusal(await points.restore(repo, id)), contains(named));
      expect(await stateOf(dir), before);
      expect(exists(dir, '.git/index.lock'), isFalse);
    }

    test('a branch moved', () async {
      await git(dir, ['commit', '-q', '--allow-empty', '-m', 'more']);
      await refused('master');
    });

    test('HEAD is on another branch', () async {
      await git(dir, ['checkout', '-q', '-b', 'other']);
      await refused('HEAD');
    });

    test('an entry was staged', () async {
      write(dir, 'second.txt', 'new content\n');
      await git(dir, ['add', 'second.txt']);
      File(p.join(dir, 'second.txt')).deleteSync();
      await refused('staged second.txt');
    });

    test('an affected file has other bytes', () async {
      write(dir, 'file_0.txt', 'edited later\n');
      await refused('file_0.txt');
    });

    test('a new untracked file is in the way', () async {
      write(dir, 'untracked.txt', 'someone else\n');
      await refused('untracked.txt');
    });

    test('a rebase started', () async {
      Directory(p.join(dir, '.git', 'rebase-merge')).createSync();
      await refused('rebase');
    });
  });

  group('store', () {
    test('points are absent from graph, refs, search and mirror', () async {
      write(dir, 'untracked.txt', 'secret of mine\n');
      await git(dir, ['branch', 'feature']);
      await git(dir, ['checkout', '-q', 'feature']);
      final tip = await commit(dir, {'f.txt': 'f\n'}, 'only on feature');
      await git(dir, ['checkout', '-q', 'master']);
      final id = await capture(
        'Delete',
        const RestoreWriteSet(
          files: RestoreScope.everything,
          refs: {'refs/heads/feature'},
        ),
      );
      await git(dir, ['branch', '-D', 'feature']);
      File(p.join(dir, 'untracked.txt')).deleteSync();
      await points.complete(repo, id);

      final reads = GitCliReadOperations();
      final graph = await reads.getCommits(repo, const CommitQuery()).toList();
      expect(graph.map((c) => c.sha.value), [await sha(dir, 'HEAD')]);
      expect(await reads.getBranches(repo), hasLength(1));
      expect(await reads.getTags(repo), isEmpty);

      final bare = temp().path;
      await git(bare, ['init', '-q', '--bare']);
      await git(dir, ['push', '-q', '--mirror', bare]);
      final objects = await git(bare, [
        'cat-file',
        '--batch-all-objects',
        '--batch-check=%(objecttype) %(objectname)',
      ]);
      final blobs = objects.split('\n').where((l) => l.startsWith('blob'));
      final contents = [
        for (final blob in blobs)
          await git(bare, ['cat-file', 'blob', blob.split(' ').last]),
      ];
      expect(contents, isNot(contains('secret of mine\n')));

      await git(dir, ['reflog', 'expire', '--expire=now', '--all']);
      await git(dir, ['gc', '-q', '--prune=now']);
      ok(await points.restore(repo, id));
      expect(await sha(dir, 'feature'), tip);
      expect(read(dir, 'untracked.txt'), 'secret of mine\n');
    });

    test('points older than 30 days are removed', () async {
      write(dir, 'file_0.txt', 'mine\n');
      final id = await capture(
        'Discard',
        const RestoreWriteSet.files(['file_0.txt']),
      );
      await points.complete(repo, id);
      const old = '20200101T000000Z-0000000000';
      final undo = '--git-dir=${p.join(dir, '.git', 'gitopen', 'undo.git')}';
      await git(dir, [
        undo,
        'update-ref',
        'refs/points/$old',
        'refs/points/$id',
      ]);
      await git(dir, [
        'update-ref',
        'refs/gitopen/keep/$old',
        'refs/gitopen/keep/$id',
      ]);
      expect(ok(await points.list(repo)).map((e) => e.id), [id, old]);

      final next = await capture('Discard', const RestoreWriteSet.stashDrop());
      await points.complete(repo, next);
      expect(ok(await points.list(repo)).map((e) => e.id), [next, id]);
      expect(
        await git(dir, ['for-each-ref', 'refs/gitopen']),
        isNot(contains(old)),
      );

      ok(await points.prune(repo, before: DateTime.now()));
      expect(ok(await points.list(repo)), isEmpty);
    });

    test('an action does not start when its point cannot be saved', () async {
      write(dir, 'file_0.txt', 'mine\n');
      var started = false;
      final result = await GitCliRestorePoints(runner: _NoStoreRunner())
          .protect(
            repo,
            'Discard',
            const RestoreWriteSet.files(['file_0.txt']),
            () async {
              started = true;
              return const GitSuccess<void>(null);
            },
          );
      expect(refusal(result), contains('disk full'));
      expect(started, isFalse);
      expect(ok(await points.list(repo)), isEmpty);
    });

    test('files too large to save must be accepted', () async {
      File(p.join(dir, 'huge.bin')).openSync(mode: FileMode.write)
        ..truncateSync(201 * 1024 * 1024)
        ..closeSync();
      write(dir, 'small.txt', 'mine\n');
      const writes = RestoreWriteSet(files: RestoreScope.everything);
      final asked = <List<String>>[];
      var started = 0;
      Future<GitResult<void>> attempt({required bool accept}) => points.protect(
        repo,
        'Discard',
        writes,
        () async {
          started++;
          await git(dir, ['clean', '-fdq']);
          return const GitSuccess(null);
        },
        confirmUncovered: (files) async {
          asked.add(files);
          return accept;
        },
      );

      expect(refusal(await attempt(accept: false)), contains('huge.bin'));
      expect(started, 0);
      ok(await attempt(accept: true));
      expect(asked, [
        ['huge.bin'],
        ['huge.bin'],
      ]);
      expect(started, 1);

      ok(await points.restore(repo, ok(await points.list(repo)).first.id));
      expect(read(dir, 'small.txt'), 'mine\n');
      expect(exists(dir, 'huge.bin'), isFalse);
    });
  });

  group('refs and worktrees', () {
    test('a worktree removed with its branch comes back attached', () async {
      final tree = p.normalize(p.join(temp().path, 'side'));
      await git(dir, ['worktree', 'add', '-q', '-b', 'side', tree]);
      await git(dir, ['config', 'branch.side.description', 'my side']);
      final tip = await commit(tree, {'s.txt': 'side\n'});
      write(tree, 's.txt', 'staged\n');
      await git(tree, ['add', 's.txt']);
      write(tree, 'file_0.txt', 'dirty\r\n\n');
      write(tree, 'untracked.txt', 'only here\n');
      final before = await stateOf(tree);

      final id = await capture(
        'Delete side',
        RestoreWriteSet(refs: const {'refs/heads/side'}, worktrees: [tree]),
      );
      expect(await stateOf(tree), before);
      await git(dir, ['worktree', 'remove', '--force', tree]);
      await git(dir, ['branch', '-D', 'side']);
      await points.complete(repo, id);
      await git(dir, ['reflog', 'expire', '--expire=now', '--all']);
      await git(dir, ['gc', '-q', '--prune=now']);

      final redo = ok(await points.restore(repo, id));
      expect(await stateOf(tree), before);
      expect(await sha(tree, 'HEAD'), tip);
      expect(
        (await git(dir, ['config', 'branch.side.description'])).trim(),
        'my side',
      );

      ok(await points.restore(repo, redo));
      expect(exists(tree, '.'), isFalse);
      expect(await git(dir, ['branch', '--list', 'side']), isEmpty);
    });

    test('a removed worktree is refused when its place is taken', () async {
      final tree = p.normalize(p.join(temp().path, 'side'));
      await git(dir, ['worktree', 'add', '-q', '-b', 'side', tree]);
      final id = await capture(
        'Remove',
        RestoreWriteSet(refs: const {'refs/heads/side'}, worktrees: [tree]),
      );
      await git(dir, ['worktree', 'remove', '--force', tree]);
      await points.complete(repo, id);

      write(tree, 'other.txt', 'someone else\n');
      expect(refusal(await points.restore(repo, id)), contains('side'));
      expect(read(tree, 'other.txt'), 'someone else\n');
      Directory(tree).deleteSync(recursive: true);
      await git(dir, ['checkout', '-q', 'side']);
      expect(refusal(await points.restore(repo, id)), contains('checked out'));
      await git(dir, ['checkout', '-q', 'master']);
      ok(await points.restore(repo, id));
      expect(read(tree, 'file_0.txt'), 'content 0\n');
    });

    test('a missing worktree keeps what was staged in it', () async {
      final tree = p.normalize(p.join(temp().path, 'side'));
      await git(dir, ['worktree', 'add', '-q', '-b', 'side', tree]);
      write(tree, 'file_0.txt', 'staged\n');
      await git(tree, ['add', 'file_0.txt']);
      Directory(tree).deleteSync(recursive: true);
      final id = await capture('Clear', RestoreWriteSet(worktrees: [tree]));
      await git(dir, ['worktree', 'remove', '--force', tree]);
      await points.complete(repo, id);
      await git(dir, ['gc', '-q', '--prune=now']);

      ok(await points.restore(repo, id));
      expect(await git(tree, ['show', ':file_0.txt']), 'staged\n');
      expect((await git(tree, ['branch', '--show-current'])).trim(), 'side');
    });

    test('a rebase in progress is saved but not restored in place', () async {
      write(dir, 'file_0.txt', 'mine\n');
      Directory(p.join(dir, '.git', 'rebase-merge')).createSync();
      final id = await capture(
        'Discard',
        const RestoreWriteSet.files(['file_0.txt']),
      );
      await git(dir, ['checkout-index', '-f', 'file_0.txt']);
      await points.complete(repo, id);
      expect(refusal(await points.restore(repo, id)), contains('rebase'));
      expect(read(dir, 'file_0.txt'), 'content 0\n');

      final folder = p.join(temp().path, 'saved');
      ok(await points.recover(repo, id, folder));
      expect(read(folder, 'file_0.txt'), 'mine\n');
    });

    test('a dropped stash comes back on top with its message', () async {
      write(dir, 'file_0.txt', 'stashed\n');
      await git(dir, ['stash', 'push', '-q', '-m', 'keep this']);
      final stash = await sha(dir, 'stash@{0}');
      final id = await capture('Drop', const RestoreWriteSet.stashDrop());
      await git(dir, ['stash', 'drop', '-q']);
      await points.complete(repo, id);
      await git(dir, ['gc', '-q', '--prune=now']);

      final redo = ok(await points.restore(repo, id));
      expect(
        (await git(dir, ['stash', 'list', '--format=%H %gs'])).trim(),
        '$stash On master: keep this',
      );
      ok(await points.restore(repo, redo));
      expect(await git(dir, ['stash', 'list']), isEmpty);
    });
  });

  group('the app died during', () {
    test('a discard: the file is recovered in a new folder', () async {
      write(dir, 'untracked.txt', 'only here\n');
      final id = await capture(
        'Delete file',
        const RestoreWriteSet.files(['untracked.txt']),
      );
      File(p.join(dir, 'untracked.txt')).deleteSync();

      points = GitCliRestorePoints();
      expect(ok(await points.list(repo)).single.complete, isFalse);
      expect(refusal(await points.restore(repo, id)), contains('new place'));
      final folder = p.join(temp().path, 'saved');
      final state = await stateOf(dir);
      final data = ok(await points.recover(repo, id, folder));
      expect(data.folder, folder);
      expect(read(folder, 'untracked.txt'), 'only here\n');
      expect(await stateOf(dir), {...state, 'refs': anything});
    });

    test('a worktree removal: branch and files are recovered', () async {
      final tree = p.normalize(p.join(temp().path, 'side'));
      await git(dir, ['worktree', 'add', '-q', '-b', 'side', tree]);
      final tip = await commit(tree, {'s.txt': 'side\n'});
      write(tree, 'untracked.txt', 'only here\n');
      final id = await capture(
        'Delete side',
        RestoreWriteSet(refs: const {'refs/heads/side'}, worktrees: [tree]),
      );
      await git(dir, ['worktree', 'remove', '--force', tree]);
      await git(dir, ['branch', '-D', 'side']);
      await git(dir, ['gc', '-q', '--prune=now']);

      final folder = p.join(temp().path, 'saved');
      final data = ok(await points.recover(repo, id, folder));
      expect(await sha(dir, data.branches.single), tip);
      expect(read(folder, 'untracked.txt'), 'only here\n');
      expect(read(folder, 's.txt'), 'side\n');

      // The same point can be copied again.
      final again = p.join(temp().path, 'again');
      final second = ok(await points.recover(repo, id, again));
      expect(second.branches.single, isNot(data.branches.single));
      expect(await sha(dir, second.branches.single), tip);
      expect(read(again, 'untracked.txt'), 'only here\n');
    });

    test('a copy that fails leaves nothing behind', () async {
      await git(dir, ['branch', 'side']);
      write(dir, 'untracked.txt', 'only here\n');
      final id = await capture(
        'Delete side',
        const RestoreWriteSet(
          refs: {'refs/heads/side'},
          files: RestoreScope.everything,
        ),
      );
      final state = await stateOf(dir);
      final worktrees = await git(dir, ['worktree', 'list']);
      // The folder cannot be made below a file.
      final file = File(p.join(temp().path, 'file'))..writeAsStringSync('');
      refusal(await points.recover(repo, id, p.join(file.path, 'saved')));
      expect(await stateOf(dir), state);

      final folder = p.join(temp().path, 'saved');
      // Refuses the branches, after the folder was built.
      final hook = File(p.join(dir, '.git', 'hooks', 'reference-transaction'))
        ..createSync(recursive: true)
        ..writeAsStringSync(
          '#!/bin/sh\n'
          r'test "$1" != prepared || ! grep -q refs/heads/recovered/'
          '\n',
        );
      if (!Platform.isWindows) {
        await Process.run('chmod', ['+x', hook.path]);
      }
      refusal(await points.recover(repo, id, folder));
      expect(Directory(folder).existsSync(), isFalse);
      expect(await stateOf(dir), state);
      expect(await git(dir, ['worktree', 'list']), worktrees);

      hook.deleteSync();
      ok(await points.recover(repo, id, folder));
      expect(read(folder, 'untracked.txt'), 'only here\n');
    });
  });
}
