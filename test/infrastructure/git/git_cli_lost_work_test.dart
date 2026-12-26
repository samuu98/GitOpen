@Timeout(Duration(minutes: 4))
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/lost_work.dart';
import 'package:gitopen/application/git/restore_points.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/git_cli_lost_work.dart';
import 'package:gitopen/infrastructure/git/git_cli_restore_points.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';
import 'package:path/path.dart' as p;

import '../../_helpers/git_sandbox.dart';

void main() {
  late Directory root;
  late String dir;
  late RepoLocation repo;
  final lost = GitCliLostWork(runner: GitProcessRunner());

  Future<void> commit(String path, String message) async {
    write(dir, path, '$message\n');
    await git(dir, ['add', '-A']);
    await git(dir, ['commit', '-qm', message]);
  }

  setUp(() async {
    root = Directory(
      Directory.systemTemp
          .createTempSync('gitopen-lost-')
          .resolveSymbolicLinksSync(),
    );
    dir = p.join(root.path, 'work');
    Directory(dir).createSync();
    await git(dir, ['init', '-q', '-b', 'main']);
    await identify(dir);
    await git(dir, ['config', 'core.autocrlf', 'false']);
    await git(dir, ['config', 'commit.gpgsign', 'false']);
    await commit('a.txt', 'First');
    repo = RepoLocation(const RepoId('work'), dir, 'work');
  });
  tearDown(() => root.deleteSync(recursive: true));

  Future<List<LostWork>> found() async => (await lost.find(repo).last).work;

  test('nothing is lost in a repository where all is on a branch', () async {
    await git(dir, ['switch', '-qc', 'next']);
    await commit('b.txt', 'Second');
    await git(dir, ['switch', '-q', 'main']);
    await git(dir, ['tag', 'here']);
    write(dir, 'a.txt', 'changed\n');
    await git(dir, ['stash', '-q']);
    write(dir, 'a.txt', 'again\n');
    await git(dir, ['stash', '-q']);
    expect(await found(), isEmpty);
  });

  test('an empty repository has nothing lost', () async {
    dir = p.join(root.path, 'empty');
    Directory(dir).createSync();
    await git(dir, ['init', '-q']);
    repo = RepoLocation(const RepoId('empty'), dir, 'empty');
    expect(await found(), isEmpty);
  });

  test('a deleted branch, with all its commits as one', () async {
    await git(dir, ['switch', '-qc', 'feature/x']);
    await commit('b.txt', 'Second');
    await commit('c d.txt', 'Third');
    final tip = await sha(dir, 'HEAD');
    await git(dir, ['switch', '-q', 'main']);
    await git(dir, ['branch', '-qD', 'feature/x']);
    final work = (await found()).single;
    expect(work.kind, LostKind.branch);
    expect(work.title, 'feature/x');
    expect(work.reason, 'Branch deleted');
    expect(work.sha!.value, tip);
    expect(work.commits, 2);
    expect(work.files, unorderedEquals(['b.txt', 'c d.txt']));
    expect(work.message, 'Third');
    expect(work.author, 'Test');
  });

  test('what a reset and an amend left behind, newest first', () async {
    await commit('b.txt', 'Second');
    await git(dir, ['commit', '-q', '--amend', '-m', 'Second, better']);
    // Reflogs count in seconds.
    await Future<void>.delayed(const Duration(milliseconds: 1100));
    await git(dir, ['reset', '-q', '--hard', 'HEAD~1']);
    expect(
      [for (final work in await found()) (work.title, work.reason)],
      [
        ('Second, better', 'Left behind by a reset'),
        ('Second', 'Replaced by an amend'),
      ],
    );
  });

  test('a dropped stash, which only fsck knows', () async {
    write(dir, 'a.txt', 'changed\n');
    write(dir, 'new.txt', 'untracked\n');
    await git(dir, ['stash', 'push', '-qu', '-m', 'half done']);
    await git(dir, ['stash', 'drop', '-q']);
    final steps = await lost.find(repo).toList();
    expect(steps.first.searching, isTrue);
    expect(steps.last.searching, isFalse);
    final work = steps.last.work.single;
    expect(work.kind, LostKind.stash);
    expect(work.title, 'On main: half done');
    expect(work.reason, 'Stash dropped');
    expect(work.files, unorderedEquals(['a.txt', 'new.txt']));

    expect(await lost.storeStash(repo, work), isA<GitSuccess<void>>());
    expect(
      await git(dir, ['stash', 'list', '--format=%gs']),
      'On main: half done\n',
    );
    expect(await found(), isEmpty);
  });

  test('what restore points know, and not what the app made', () async {
    final points = GitCliRestorePoints();
    Future<void> protected(
      String action,
      RestoreWriteSet writes,
      List<String> args,
    ) async {
      final saved = await points.capture(repo, action, writes);
      await git(dir, args);
      await points.complete(
        repo,
        (saved as GitSuccess<RestoreCapture>).value.id!,
      );
    }

    write(dir, 'a.txt', 'changed\n');
    await git(dir, ['stash', 'push', '-qm', 'half done']);
    await protected(
      'Drop stash "half done"',
      const RestoreWriteSet.stashDrop(),
      [
        'stash',
        'drop',
        '-q',
      ],
    );
    // Never checked out, so no reflog is left of it.
    final other = (await git(dir, [
      'commit-tree',
      '-p',
      'HEAD',
      '-m',
      'Alone',
      'HEAD^{tree}',
    ])).trim();
    await git(dir, ['branch', 'quiet', other]);
    await protected(
      'Delete quiet',
      const RestoreWriteSet(refs: {'refs/heads/quiet'}),
      ['branch', '-qD', 'quiet'],
    );
    write(dir, 'a.txt', 'mine\n');
    await protected('Discard a.txt', const RestoreWriteSet.files(['a.txt']), [
      'checkout',
      '-q',
      '--',
      'a.txt',
    ]);
    await git(dir, ['update-ref', 'refs/gitopen/pr/origin/7', other]);
    await git(dir, ['update-ref', '-d', 'refs/gitopen/pr/origin/7']);

    // Before fsck.
    final first = (await lost.find(repo).first).work;
    expect(
      {for (final work in first) (work.kind, work.title, work.reason)},
      {
        (LostKind.stash, 'On main: half done', 'Stash dropped'),
        (LostKind.branch, 'quiet', 'Branch deleted'),
        (
          LostKind.files,
          'Discard a.txt',
          'Changed or deleted by this action',
        ),
      },
    );
    final all = await found();
    expect(all, hasLength(3));
    final files = all.singleWhere((work) => work.kind == LostKind.files);
    expect(files.files, ['a.txt']);

    // Undone, they are not lost.
    for (final point in (await points.list(repo) as GitSuccess).value as List) {
      final id = (point as RestorePoint).id;
      expect(await points.restore(repo, id), isA<GitSuccess<String>>());
    }
    expect(await found(), isEmpty);
  });

  test('commits only a fetched pull request has are not lost', () async {
    final tree = await sha(dir, 'HEAD^{tree}');
    final fetched = (await git(dir, [
      'commit-tree',
      '-p',
      'HEAD',
      '-m',
      'From a pull request',
      tree,
    ])).trim();
    await git(dir, ['update-ref', 'refs/gitopen/pr/origin/7', fetched]);
    expect(await found(), isEmpty);
  });

  test('a commit only a preview needed is not lost work', () async {
    Future<void> make(String name, String date) async {
      await Process.run(
        'git',
        ['commit-tree', '-p', 'HEAD', '-m', 'squash', 'HEAD^{tree}'],
        workingDirectory: dir,
        environment: {
          for (final role in ['AUTHOR', 'COMMITTER']) ...{
            'GIT_${role}_NAME': name,
            'GIT_${role}_EMAIL': name,
            'GIT_${role}_DATE': date,
          },
        },
      );
    }

    await make('preview', '@0 +0000');
    expect(await found(), isEmpty);
    // A person can write the same message.
    await make('nora', '@1700000000 +0000');
    expect((await found()).single.author, 'nora');
  });

  test('a cancelled search ends', () async {
    final first = await lost.find(repo).first;
    expect(first.searching, isTrue);
  });

  group('freeBranchName', () {
    for (final (wanted, taken, expected) in [
      ('x', <String>{}, 'x'),
      ('x', {'x'}, 'x-2'),
      ('x', {'X', 'x-2'}, 'x-3'),
      ('x', {'x/y'}, 'x-2'),
      ('x/y', {'x'}, 'x-y'),
      ('x/y', {'x', 'x-y'}, 'x-y-2'),
      ('x/y', {'x/z'}, 'x/y'),
    ]) {
      test('$wanted next to $taken is $expected', () {
        expect(freeBranchName(wanted, taken), expected);
      });
    }
  });
}
