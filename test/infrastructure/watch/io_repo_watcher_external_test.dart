import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/watch/repo_change.dart';
import 'package:gitopen/domain/diff/diff_spec.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/git_cli_read_operations.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';
import 'package:gitopen/infrastructure/watch/io_repo_watcher.dart';
import 'package:path/path.dart' as p;

import '../../_helpers/repo_fixture.dart';

void main() {
  late RepoFixture fixture;

  setUp(() async => fixture = await RepoFixture.withLinearHistory(2));

  Future<void> git(String cwd, List<String> args) async {
    final result = await Process.run('git', args, workingDirectory: cwd);
    expect(result.exitCode, 0, reason: '${result.stderr}');
  }

  /// Watches [path], and returns a function that runs a step and gives the
  /// changes seen until [quiet] passes without a new one.
  Future<Future<Set<RepoChange>> Function(Future<void> Function())> watch(
    String path, {
    required bool recursive,
    Duration quiet = const Duration(milliseconds: 700),
  }) async {
    var seen = <RepoChange>{};
    var last = DateTime.now();
    final sub = IoRepoWatcher(recursive: recursive)
        .changes(RepoLocation(RepoId.newId(), path, 't'))
        .listen((change) {
          seen.add(change);
          last = DateTime.now();
        });
    // Windows cannot delete a folder that is still watched.
    addTearDown(() async {
      await sub.cancel();
      await fixture.dispose();
    });
    await Future<void>.delayed(const Duration(milliseconds: 300));
    return (Future<void> Function() step) async {
      seen = {};
      await step();
      last = DateTime.now();
      while (DateTime.now().difference(last) < quiet) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      return seen;
    };
  }

  test('leaving a repository releases the folder for a move', () async {
    addTearDown(fixture.dispose);
    final root = fixture.path;
    final sub = IoRepoWatcher()
        .changes(RepoLocation(RepoId.newId(), root, 't'))
        .listen((_) {});
    await sub.cancel();
    final moved = await Directory(root).rename('$root-moved');
    await moved.rename(root);
  });

  // Linux cannot watch a whole tree, so the watcher follows the folders itself;
  // on Windows both ways can be tested.
  for (final recursive in [if (!Platform.isLinux) true, false]) {
    group(recursive ? 'recursive' : 'folder by folder', () {
      test(
        'external saves refresh Changes and ignored output does not',
        () async {
          final root = fixture.path;
          await File(p.join(root, '.gitignore')).writeAsString('*.tmp\nout/\n');
          final built = Directory(p.join(root, 'out', 'deep'));
          await built.create(recursive: true);
          final after = await watch(
            root,
            recursive: recursive,
            // Git is asked at most once a second.
            quiet: const Duration(milliseconds: 1500),
          );
          expect(
            await after(
              () => File(p.join(built.path, 'app.js')).writeAsString('x'),
            ),
            isEmpty,
          );
          final inner = File(p.join(root, 'late', 'inner', 'a.txt'));
          await after(() async {
            await inner.create(recursive: true);
          });
          expect(
            scopesForChange(await after(() => inner.writeAsString('x'))),
            {RepoRefreshScope.worktree},
          );
          final folder = Directory(p.join(root, 'new folder'));
          final file = File(p.join(folder.path, 'note.txt'));
          expect(
            scopesForChange(
              await after(() async {
                await folder.create();
                await file.writeAsString('one');
              }),
            ),
            {RepoRefreshScope.worktree},
          );
          expect(
            await after(
              () => File(p.join(folder.path, 'out.tmp')).writeAsString('x'),
            ),
            isEmpty,
          );
          expect(
            scopesForChange(await after(() => file.writeAsString('two'))),
            {RepoRefreshScope.worktree},
          );
          expect(
            scopesForChange(await after(file.delete)),
            {RepoRefreshScope.worktree},
          );
          if (recursive) await folder.rename(p.join(root, 'moved'));
        },
      );

      test(
        'branches and tags made in a terminal, nested too',
        () async {
          final path = fixture.path;
          final after = await watch(path, recursive: recursive);
          for (final args in [
            ['branch', 'plain'],
            ['branch', 'team/a/b/one'],
            ['branch', 'team/a/b/two'],
            ['tag', 'v1'],
            ['tag', 'rel/2026/v2'],
            ['branch', 'index'],
            ['branch', '-D', 'team/a/b/one'],
            ['branch', '-D', 'team/a/b/two'],
            ['branch', 'team/a/b/three'],
            ['pack-refs', '--all'],
          ]) {
            expect(
              await after(() => git(path, args)),
              contains(RepoChange.refs),
              reason: args.join(' '),
            );
          }
          // Git removes a folder left empty. Windows gives that to the watch of
          // the folder itself as "Access is denied", which can come before the
          // change in it: then the watcher only knows that something changed.
          // The app watches the whole tree there.
        },
        skip: !recursive && Platform.isWindows,
      );

      test('a git add made in a terminal', () async {
        final path = fixture.path;
        await File(p.join(path, 'new.txt')).writeAsString('x');
        final after = await watch(path, recursive: recursive);
        expect(await after(() => git(path, ['add', 'new.txt'])), {
          RepoChange.staged,
        });
      });

      test('a linked worktree sees its index and the shared refs', () async {
        final linked = p.join(fixture.path, 'linked');
        await git(fixture.path, ['worktree', 'add', '-b', 'side', linked]);
        await File(p.join(linked, 'new.txt')).writeAsString('x');
        final after = await watch(linked, recursive: recursive);
        expect(
          await after(() => git(linked, ['add', 'new.txt'])),
          contains(RepoChange.staged),
        );
        expect(
          await after(() => git(fixture.path, ['branch', 'deep/er/x'])),
          contains(RepoChange.refs),
        );
        expect(
          await after(() => git(linked, ['commit', '-m', 'c'])),
          contains(RepoChange.head),
        );
      });
    });
  }

  test('a change in the middle of a file, below a folder named logs', () async {
    final path = p.join(fixture.path, 'logs', 'repo');
    await Directory(path).create(recursive: true);
    await git(path, ['init', '-q']);
    final packed = File(p.join(path, '.git', 'packed-refs'));
    String refs(String first) =>
        '${first * 40} refs/heads/a\n${'c' * 40} refs/heads/a-longer-name\n';
    await packed.writeAsString(refs('a'));
    final after = await watch(path, recursive: !Platform.isLinux);
    expect(
      await after(() => packed.writeAsString(refs('b'))),
      contains(RepoChange.refs),
    );
  });

  test(
    'a rebase in a terminal ends while the app watches and is busy',
    () async {
      final path = fixture.path;
      Future<void> git(List<String> args) async {
        final result = await Process.run('git', args, workingDirectory: path);
        expect(result.exitCode, 0, reason: '$args ${result.stderr}');
      }

      Future<void> commit(String name) async {
        File(p.join(path, name)).writeAsStringSync(name);
        await git(['add', name]);
        await git(['commit', '-qm', name]);
      }

      await git(['checkout', '-qb', 'topic']);
      for (var i = 0; i < 40; i++) {
        await commit('topic$i');
      }
      await git(['checkout', '-q', '-']);
      await commit('base');
      await git(['branch', 'onto']);
      await git(['checkout', '-q', 'topic']);
      final after = await watch(path, recursive: !Platform.isLinux);
      await after(() async {
        var ended = false;
        final rebase = git(['rebase', 'onto']).whenComplete(() => ended = true);
        // A file left open between two steps of the app stays open this long.
        while (!ended) {
          sleep(const Duration(milliseconds: 100));
          await Future<void>.delayed(const Duration(milliseconds: 1));
        }
        await rebase;
      });
    },
    timeout: const Timeout(Duration(minutes: 2)),
    skip: Platform.isWindows
        ? false
        : 'Only Windows refuses to replace an open file.',
  );

  test("the app's own reads settle: they never keep it refreshing", () async {
    final path = fixture.path;
    final read = GitCliReadOperations(runner: GitProcessRunner());
    final repo = RepoLocation(RepoId.newId(), path, 't');
    final tracked = Directory(path).listSync().whereType<File>().first;
    // Same content, new date: git wants to rewrite the index while reading.
    await tracked.setLastModified(DateTime(2030));
    final after = await watch(path, recursive: !Platform.isLinux);
    Future<void> refresh() async {
      await read.getStatus(repo);
      await read.getDiffForFile(
        repo,
        const DiffSpecWorkingTreeVsIndex(),
        p.basename(tracked.path),
      );
      await read.getLocalBranches(repo);
      await read.getCommits(repo, const CommitQuery()).toList();
    }

    await after(refresh);
    expect(await after(refresh), isEmpty);
    // The same index written again is not a change.
    final index = File(p.join(path, '.git', 'index'));
    final bytes = await index.readAsBytes();
    expect(await after(() => index.writeAsBytes(bytes)), isEmpty);
  });
}
