import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/diff/build_patch_for_selection.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/domain/diff/diff_hunk.dart';
import 'package:gitopen/domain/diff/diff_line.dart';
import 'package:gitopen/domain/diff/diff_spec.dart';
import 'package:gitopen/domain/diff/file_diff.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/git_cli_file_reader.dart';
import 'package:gitopen/infrastructure/git/git_cli_read_operations.dart';
import 'package:gitopen/infrastructure/git/git_cli_write_operations.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';
import 'package:path/path.dart' as p;
import '../../_helpers/git_sandbox.dart';
import '../../_helpers/repo_fixture.dart';

void main() {
  RepoLocation loc(RepoFixture f) => RepoLocation(RepoId.newId(), f.path, 't');

  for (final pop in [false, true]) {
    test('stash conflict names the files in Changes (pop $pop)', () async {
      final f = await RepoFixture.withLinearHistory(1);
      addTearDown(f.dispose);
      final repo = loc(f);
      final ops = GitCliWriteOperations();
      write(f.path, 'file_0.txt', 'local\n');
      await ops.stashSave(repo, 'work');
      final stash = await stashAt(f.path);
      await commit(f.path, {'file_0.txt': 'other\n'});
      final result = pop
          ? await ops.stashPop(repo, stash)
          : await ops.stashApply(repo, stash);
      expect((result as GitFailure<void>).message, contains('file_0.txt'));
      expect(result.message, contains('Changes'));
      expect((await stashAt(f.path)).sha, stash.sha);
    });
  }

  test('a new file comes back and empty saves leave its stash alone', () async {
    final f = await RepoFixture.withLinearHistory(1);
    addTearDown(f.dispose);
    final repo = loc(f);
    final ops = GitCliWriteOperations();
    write(f.path, 'new.txt', 'draft');
    expect(
      await ops.stashSave(repo, 'draft', includeUntracked: true),
      isA<GitSuccess<void>>(),
    );
    expect(exists(f.path, 'new.txt'), isFalse);
    final saved = await stashAt(f.path);
    for (final result in [
      await ops.stashSave(repo, 'all', includeUntracked: true),
      await ops.stashSave(repo, 'staged', stagedOnly: true),
      await ops.stashSave(repo, 'file', paths: ['file_0.txt']),
    ]) {
      expect(
        (result as GitFailure<void>).message,
        contains('Nothing was stashed'),
      );
      expect((await stashAt(f.path)).sha, saved.sha);
    }
    expect(await ops.stashPop(repo, saved), isA<GitSuccess<void>>());
    expect(read(f.path, 'new.txt'), 'draft');
  });

  test('stashSave + stashPop', () async {
    final f = await RepoFixture.withLinearHistory(1);
    try {
      File(p.join(f.path, 'file_0.txt')).writeAsStringSync('changed');
      final sut = GitCliWriteOperations();
      final saved = await sut.stashSave(loc(f), 'my stash');
      expect(saved, isA<GitSuccess<void>>());
      final list = await Process.run(
        'git',
        ['stash', 'list'],
        workingDirectory: f.path,
      );
      expect(list.stdout.toString(), contains('my stash'));
      final popped = await sut.stashPop(loc(f), await stashAt(f.path));
      expect(popped, isA<GitSuccess<void>>());
    } finally {
      await f.dispose();
    }
  });

  test('stashSave can scope the stash to selected paths', () async {
    final f = await RepoFixture.withLinearHistory(2);
    try {
      File(p.join(f.path, 'file_0.txt')).writeAsStringSync('changed 0\n');
      File(p.join(f.path, 'file_1.txt')).writeAsStringSync('changed 1\n');

      final sut = GitCliWriteOperations();
      final saved = await sut.stashSave(
        loc(f),
        'partial',
        paths: ['file_0.txt'],
      );

      expect(saved, isA<GitSuccess<void>>());
      expect(
        File(
          p.join(f.path, 'file_0.txt'),
        ).readAsStringSync().replaceAll('\r\n', '\n'),
        'content 0\n',
      );
      expect(
        File(p.join(f.path, 'file_1.txt')).readAsStringSync(),
        'changed 1\n',
      );

      final diff = await Process.run(
        'git',
        ['stash', 'show', '--name-only', 'stash@{0}'],
        workingDirectory: f.path,
      );
      final stdout = diff.stdout.toString();
      expect(stdout, contains('file_0.txt'));
      expect(stdout, isNot(contains('file_1.txt')));
    } finally {
      await f.dispose();
    }
  });

  test(
    'stashPatch stores one hunk without touching another or the index',
    () async {
      final f = await RepoFixture.withLinearHistory(2);
      try {
        final file = File(p.join(f.path, 'file_0.txt'));
        final middle = 'middle\n' * 12;
        await file.writeAsString(
          'changed first\n${middle}changed last\n',
        );
        await Process.run('git', [
          'add',
          'file_0.txt',
        ], workingDirectory: f.path);
        await Process.run('git', [
          'commit',
          '-m',
          'long file',
        ], workingDirectory: f.path);
        await file.writeAsString(
          'selected first\n${middle}other last\n',
        );
        final staged = File(p.join(f.path, 'file_1.txt'));
        await staged.writeAsString('staged only\n');
        await Process.run('git', [
          'add',
          'file_1.txt',
        ], workingDirectory: f.path);
        final untracked = File(p.join(f.path, 'untracked.txt'));
        await untracked.writeAsString('keep me\n');
        final shown = await GitCliReadOperations().getDiffForFile(
          loc(f),
          const DiffSpecWorkingTreeVsIndex(),
          'file_0.txt',
        );
        expect(shown.files.single.hunks, hasLength(2));
        final whole = await GitCliFileReader(GitProcessRunner()).getPatchDiff(
          loc(f),
          'file_0.txt',
          staged: false,
        );
        final selected = shown.files.single.hunks.first.lines
            .where((line) => line.kind != DiffLineKind.context)
            .toSet();
        final saved = await GitCliWriteOperations().stashPatch(
          loc(f),
          [buildSelectionPatch(whole!, selected)],
          'selected',
          worktreePatches: [
            buildSelectionPatch(whole, selected, reverse: true),
          ],
        );
        expect(saved, isA<GitSuccess<void>>());
        expect(
          (await file.readAsString()).replaceAll('\r\n', '\n'),
          'changed first\n${middle}other last\n',
        );
        expect(await staged.readAsString(), 'staged only\n');
        expect(await untracked.readAsString(), 'keep me\n');
        final cached = await Process.run('git', [
          'diff',
          '--cached',
          '--name-only',
        ], workingDirectory: f.path);
        expect(cached.stdout.toString().trim(), 'file_1.txt');
        final show = await Process.run('git', [
          'stash',
          'show',
          '--name-only',
        ], workingDirectory: f.path);
        expect(show.stdout.toString().trim(), 'file_0.txt');
        await Process.run('git', [
          'add',
          'file_0.txt',
        ], workingDirectory: f.path);
        final commit = await Process.run('git', [
          'commit',
          '-m',
          'keep other changes',
        ], workingDirectory: f.path);
        expect(commit.exitCode, 0, reason: commit.stderr.toString());
        final pop = await Process.run('git', [
          'stash',
          'pop',
        ], workingDirectory: f.path);
        expect(pop.exitCode, 0, reason: pop.stderr.toString());
        expect(
          (await file.readAsString()).replaceAll('\r\n', '\n'),
          'selected first\n${middle}other last\n',
        );
      } finally {
        await f.dispose();
      }
    },
  );

  test(
    'stashPatch failure preserves worktree, index, and stash list',
    () async {
      final f = await RepoFixture.withLinearHistory(1);
      try {
        final file = File(p.join(f.path, 'file_0.txt'));
        await file.writeAsString('local edit\n');
        final before = await Process.run('git', [
          'status',
          '--porcelain',
        ], workingDirectory: f.path);
        final result = await GitCliWriteOperations().stashPatch(loc(f), [
          'invalid patch',
        ], 'bad');
        expect(result, isA<GitFailure<void>>());
        expect(await file.readAsString(), 'local edit\n');
        final after = await Process.run('git', [
          'status',
          '--porcelain',
        ], workingDirectory: f.path);
        expect(after.stdout, before.stdout);
        final list = await Process.run('git', [
          'stash',
          'list',
        ], workingDirectory: f.path);
        expect(list.stdout.toString(), isEmpty);
      } finally {
        await f.dispose();
      }
    },
  );

  test('stashPatch stores one selected line beside another', () async {
    final f = await RepoFixture.withLinearHistory(1);
    try {
      final file = File(p.join(f.path, 'file_0.txt'));
      await file.writeAsString('content 0\nselected\nother\n');
      const hunk = DiffHunk(
        oldStart: 1,
        oldCount: 1,
        newStart: 1,
        newCount: 3,
        header: '@@ -1 +1,3 @@',
        lines: [
          DiffLine(kind: DiffLineKind.context, content: 'content 0'),
          DiffLine(kind: DiffLineKind.addition, content: 'selected'),
          DiffLine(kind: DiffLineKind.addition, content: 'other'),
        ],
      );
      const whole = FileDiff(
        path: 'file_0.txt',
        changeKind: FileChangeKind.modified,
        isBinary: false,
        linesAdded: 2,
        linesDeleted: 0,
        hunks: [hunk],
      );
      final selected = {hunk.lines[1]};
      final patch = buildSelectionPatch(whole, selected);
      final result = await GitCliWriteOperations().stashPatch(
        loc(f),
        [patch],
        'one line',
        worktreePatches: [
          buildSelectionPatch(whole, selected, reverse: true),
        ],
      );
      expect(
        result,
        isA<GitSuccess<void>>(),
        reason: result is GitFailure<void> ? result.message : null,
      );
      expect(
        (await file.readAsString()).replaceAll('\r\n', '\n'),
        'content 0\nother\n',
      );
      final diff = await Process.run(
        'git',
        ['stash', 'show', '-p'],
        workingDirectory: f.path,
      );
      expect(diff.stdout.toString(), contains('+selected'));
      expect(diff.stdout.toString(), isNot(contains('+other')));
    } finally {
      await f.dispose();
    }
  });

  test('stashSave staged only preserves unstaged changes', () async {
    final f = await RepoFixture.withLinearHistory(2);
    try {
      final staged = File(p.join(f.path, 'file_0.txt'));
      final unstaged = File(p.join(f.path, 'file_1.txt'));
      await staged.writeAsString('staged\n');
      await Process.run('git', ['add', 'file_0.txt'], workingDirectory: f.path);
      await unstaged.writeAsString('unstaged\n');
      final saved = await GitCliWriteOperations().stashSave(
        loc(f),
        'staged',
        stagedOnly: true,
      );
      expect(saved, isA<GitSuccess<void>>());
      expect(await unstaged.readAsString(), 'unstaged\n');
      final cached = await Process.run('git', [
        'diff',
        '--cached',
        '--name-only',
      ], workingDirectory: f.path);
      expect(cached.stdout.toString(), isEmpty);
      final show = await Process.run('git', [
        'stash',
        'show',
        '--name-only',
      ], workingDirectory: f.path);
      expect(show.stdout.toString().trim(), 'file_0.txt');
    } finally {
      await f.dispose();
    }
  });
}
