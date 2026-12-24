import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/diff/build_patch_for_selection.dart';
import 'package:gitopen/application/git/git_result.dart';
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

import '../../_helpers/repo_fixture.dart';

const _path = 'caf\u00e9 source file';

void main() {
  late RepoFixture fixture;
  late RepoLocation repo;
  late File file;
  final read = GitCliReadOperations();
  final fileReader = GitCliFileReader(GitProcessRunner());
  final write = GitCliWriteOperations();

  Future<String> git(List<String> args) async {
    final result = await Process.run(
      'git',
      args,
      workingDirectory: fixture.path,
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    );
    expect(result.exitCode, 0, reason: 'git $args\n${result.stderr}');
    return result.stdout as String;
  }

  Future<void> setUpFile(String before, String after) async {
    await file.writeAsString(before);
    await git(['add', '--', _path]);
    await git(['commit', '-qm', 'base']);
    await file.writeAsString(after);
  }

  Future<FileDiff> diff({bool staged = false}) async {
    final result = await read.getDiffForFile(
      repo,
      staged ? const DiffSpecIndexVsHead() : const DiffSpecWorkingTreeVsIndex(),
      _path,
    );
    return result.files.single;
  }

  Future<FileDiff> whole(FileDiff shown, {bool staged = false}) async {
    final fresh = await fileReader.getPatchDiff(repo, _path, staged: staged);
    expect(matchesPatchDiff(shown, fresh!), isTrue);
    return fresh;
  }

  void expectSuccess(GitResult<void> result) {
    expect(
      result,
      isA<GitSuccess<void>>(),
      reason: result is GitFailure<void> ? result.message : null,
    );
  }

  setUp(() async {
    fixture = await RepoFixture.empty();
    addTearDown(fixture.dispose);
    repo = RepoLocation(RepoId.newId(), fixture.path, 'test');
    file = File(p.join(fixture.path, _path));
    await git(['config', 'core.autocrlf', 'false']);
    await git(['config', 'core.quotepath', 'true']);
  });

  test('a leading byte-order mark does not block selections', () async {
    const before = '\uFEFFone\ntwo\n';
    const after = '\uFEFFone\nTWO\n';
    const bom = [0xEF, 0xBB, 0xBF];
    await setUpFile(before, after);
    final shown = await diff();
    final selected = changedLines(shown).toSet();
    final fresh = await whole(shown);
    final stage = buildSelectionPatch(fresh, selected);
    final undo = buildSelectionPatch(fresh, selected, reverse: true);

    expectSuccess(await write.stagePatch(repo, stage));
    expect(await git(['diff', '--', _path]), isEmpty);
    expectSuccess(await write.unstagePatch(repo, undo));
    expect(await git(['diff', '--cached', '--', _path]), isEmpty);
    expectSuccess(
      await write.stashPatch(repo, [stage], 'bom', worktreePatches: [undo]),
    );
    expect(await file.readAsBytes(), [...bom, ...utf8.encode('one\ntwo\n')]);
    await git(['stash', 'pop']);
    expect(await file.readAsBytes(), [...bom, ...utf8.encode('one\nTWO\n')]);
    expectSuccess(await write.discardPatch(repo, undo));
    expect(await file.readAsBytes(), [...bom, ...utf8.encode('one\ntwo\n')]);
  });

  for (final zeroContext in [false, true]) {
    test(
      'later hunk affects the chosen identical block ($zeroContext)',
      () async {
        if (zeroContext) {
          await git(['config', 'diff.context', '0']);
          await git(['config', 'apply.whitespace', 'fix']);
        }
        const block = 'a\nb\nc\nd\n';
        const top = 'top  \nextra\nfour\nlines\n';
        final before = block * 12;
        final editedBlock = '${block * 7}a\nB  \nc\nd\n${block * 4}';
        final after = '$top$editedBlock';
        await setUpFile(before, after);

        final unstaged = await diff();
        expect(unstaged.hunks, hasLength(2));
        final selectedLines = unstaged.hunks[1].lines
            .where((line) => line.kind != DiffLineKind.context)
            .toSet();
        final wholeUnstaged = await whole(unstaged);
        final selected = buildSelectionPatch(wholeUnstaged, selectedLines);
        expectSuccess(await write.stagePatch(repo, selected));
        expect(await git(['show', ':$_path']), editedBlock);
        expect(await file.readAsString(), after);

        await git(['add', '--', _path]);
        final staged = await diff(staged: true);
        final reverse = buildSelectionPatch(
          await whole(staged, staged: true),
          selectedLines,
          reverse: true,
        );
        expectSuccess(await write.unstagePatch(repo, reverse));
        expect(await git(['show', ':$_path']), '$top$before');
        expect(await file.readAsString(), after);

        await git(['reset', '-q', '--', _path]);
        expectSuccess(
          await write.discardPatch(
            repo,
            buildSelectionPatch(wholeUnstaged, selectedLines, reverse: true),
          ),
        );
        expect(await file.readAsString(), '$top$before');
        expect(await git(['show', ':$_path']), before);
      },
    );
  }

  for (final kind in [DiffLineKind.deletion, DiffLineKind.addition]) {
    test('selecting only the ${kind.name} in a replacement', () async {
      const before = 'start\nold\nend\n';
      const after = 'start\nnew\nend\n';
      await setUpFile(before, after);
      final shown = await diff();
      final unstaged = await whole(shown);
      final lines = {
        changedLines(shown).singleWhere((line) => line.kind == kind),
      };
      final forward = buildSelectionPatch(unstaged, lines);
      final stageExpected = kind == DiffLineKind.deletion
          ? 'start\nend\n'
          : 'start\nold\nnew\nend\n';
      final reverseExpected = kind == DiffLineKind.addition
          ? 'start\nend\n'
          : 'start\nold\nnew\nend\n';
      expectSuccess(await write.stagePatch(repo, forward));
      expect(await git(['show', ':$_path']), stageExpected);
      expect(await file.readAsString(), after);

      await git(['add', '--', _path]);
      final staged = await whole(await diff(staged: true), staged: true);
      final reverse = buildSelectionPatch(staged, lines, reverse: true);
      expectSuccess(await write.unstagePatch(repo, reverse));
      expect(await git(['show', ':$_path']), reverseExpected);
      expect(await file.readAsString(), after);

      await git(['reset', '-q', '--', _path]);
      expectSuccess(await write.discardPatch(repo, reverse));
      expect(await file.readAsString(), reverseExpected);
      expect(await git(['show', ':$_path']), before);

      await file.writeAsString(after);
      expectSuccess(
        await write.stashPatch(
          repo,
          [forward],
          'selection',
          worktreePatches: [
            buildSelectionPatch(unstaged, lines, reverse: true),
          ],
        ),
      );
      expect(await git(['show', 'stash@{0}:$_path']), stageExpected);
      expect(await file.readAsString(), reverseExpected);
      expect(await git(['show', ':$_path']), before);
    });
  }

  for (final (oldEnding, newEnding) in [('', '\n'), ('\n', ''), ('', '')]) {
    test(
      'preserves EOF bytes (${'$oldEnding:$newEnding'.codeUnits})',
      () async {
        final before = 'start\nold$oldEnding';
        final after = 'start\nnew$newEnding';
        await setUpFile(before, after);
        final shown = await diff();
        final patch = buildSelectionPatch(
          await whole(shown),
          changedLines(shown).toSet(),
        );
        expectSuccess(await write.stagePatch(repo, patch));
        expect(await git(['show', ':$_path']), after);
        expect(await file.readAsBytes(), utf8.encode(after));
        final staged = await whole(await diff(staged: true), staged: true);
        expectSuccess(
          await write.unstagePatch(
            repo,
            buildSelectionPatch(
              staged,
              changedLines(staged).toSet(),
              reverse: true,
            ),
          ),
        );
        expect(await git(['show', ':$_path']), before);
        expect(await file.readAsBytes(), utf8.encode(after));
        expectSuccess(await write.discardPatch(repo, patch));
        expect(await file.readAsBytes(), utf8.encode(before));
      },
    );
  }

  test(
    'an intervening edit makes a previously read patch fail atomically',
    () async {
      final gap = 'unchanged\n' * 12;
      final before = 'old first\n${gap}old last\n';
      final after = 'new first\n${gap}new last\n';
      await setUpFile(before, after);
      final shown = await diff();
      expect(shown.hunks, hasLength(2));
      final patch = buildSelectionPatch(
        await whole(shown),
        {
          for (final line in changedLines(shown))
            if (line.kind == DiffLineKind.addition) line,
        },
        reverse: true,
      );
      final newer =
          'new first\n${'unchanged\n' * 6}external edit\n'
          '${'unchanged\n' * 6}new last\n';
      await file.writeAsString(newer);
      expect(
        await write.discardPatch(repo, patch),
        isA<GitFailure<void>>().having(
          (e) => e.message,
          'message',
          patchReviewMessage,
        ),
      );
      expect(await file.readAsString(), newer);
      expect(await git(['show', ':$_path']), before);
    },
  );

  test('partial stash refuses a file with staged changes', () async {
    final gap = 'unchanged\n' * 12;
    final before = 'old first\n${gap}old last\n';
    final staged = 'staged first\n${gap}old last\n';
    final working = 'staged first\n${gap}new last\n';
    await setUpFile(before, staged);
    await git(['add', '--', _path]);
    await file.writeAsString(working);
    final shown = await diff();
    final fresh = await whole(shown);
    final lines = changedLines(shown).toSet();
    final result = await write.stashPatch(
      repo,
      [buildSelectionPatch(fresh, lines)],
      'selection',
      worktreePatches: [buildSelectionPatch(fresh, lines, reverse: true)],
    );
    expect(
      result,
      isA<GitFailure<void>>().having(
        (error) => error.message,
        'message',
        'This file has staged changes: unstage them or stash the whole file',
      ),
    );
    expect(await git(['stash', 'list']), isEmpty);
    expect(await git(['show', ':$_path']), staged);
    expect(await file.readAsString(), working);
  });

  test('deletes the first repeated line with zero display context', () async {
    await git(['config', 'diff.context', '0']);
    await git(['config', 'apply.whitespace', 'fix']);
    const before = 'start\nrepeat  \nmiddle\nrepeat  \nend\n';
    const after = 'start\nmiddle\nrepeat  \nend\n';
    await setUpFile(before, after);
    final shown = await diff();
    final selected = changedLines(shown).single;
    expect(selected.oldLine, 2);
    final patch = buildSelectionPatch(await whole(shown), {selected});
    expectSuccess(await write.stagePatch(repo, patch));
    expect(await git(['show', ':$_path']), after);
    expect(await file.readAsString(), after);
    final staged = await diff(staged: true);
    final reverse = buildSelectionPatch(
      await whole(staged, staged: true),
      {selected},
      reverse: true,
    );
    expectSuccess(await write.unstagePatch(repo, reverse));
    expect(await git(['show', ':$_path']), before);
    expectSuccess(await write.discardPatch(repo, reverse));
    expect(await file.readAsString(), before);
  });

  test('unstage refuses an index entry changed since the re-read', () async {
    const before = 'start\nold\nend\n';
    const after = 'start\nnew\nend\n';
    await setUpFile(before, after);
    await git(['add', '--', _path]);
    final shown = await diff(staged: true);
    final patch = buildSelectionPatch(
      await whole(shown, staged: true),
      changedLines(shown).toSet(),
      reverse: true,
    );
    const external = 'start\nnew\nend\nexternal\n';
    await file.writeAsString(external);
    await git(['add', '--', _path]);
    final result = await write.unstagePatch(repo, patch);
    expect(
      result,
      isA<GitFailure<void>>().having(
        (e) => e.message,
        'message',
        patchReviewMessage,
      ),
    );
    expect(await git(['show', ':$_path']), external);
    expect(await file.readAsString(), external);
  });

  test('empty preimage cannot consume a newly staged line', () async {
    await setUpFile('', 'select me\n');
    final shown = await diff();
    final patch = buildSelectionPatch(
      await whole(shown),
      changedLines(shown).toSet(),
    );
    await file.writeAsString('external\n');
    await git(['add', '--', _path]);
    expect(await write.stagePatch(repo, patch), isA<GitFailure<void>>());
    expect(await git(['show', ':$_path']), 'external\n');
  });

  for (final staged in [false, true]) {
    test('Git apply rejects post-validation appends ($staged)', () async {
      const before = 'start\nold\nend\n';
      const after = 'start\nnew\nend\n';
      const external = '${after}external\n';
      await setUpFile(before, after);
      if (staged) await git(['add', '--', _path]);
      final shown = await diff(staged: staged);
      final patch = buildSelectionPatch(
        await whole(shown, staged: staged),
        changedLines(shown).toSet(),
        reverse: true,
      );
      final writer = GitCliWriteOperations(
        runner: _BeforeApplyRunner(() async {
          await file.writeAsString(external);
          if (staged) await git(['add', '--', _path]);
        }),
      );

      final result = await (staged
          ? writer.unstagePatch(repo, patch)
          : writer.discardPatch(repo, patch));

      expect(
        result,
        isA<GitFailure<void>>().having(
          (e) => e.message,
          'message',
          patchReviewMessage,
        ),
      );
      expect(await file.readAsString(), external);
      expect(await git(['show', ':$_path']), staged ? external : before);
    });
  }

  test('CRLF worktree bytes survive staging and discarding', () async {
    await git(['config', 'core.autocrlf', 'true']);
    const before = 'first\r\nsecond\r\nthird\r\n';
    const after = 'new\r\nfirst\r\nsecond\r\nthird\r\n';
    await setUpFile(before, after);
    final shown = await diff();
    final patch = buildSelectionPatch(
      await whole(shown),
      changedLines(shown).toSet(),
    );
    expectSuccess(await write.stagePatch(repo, patch));
    expect(await git(['show', ':$_path']), after.replaceAll('\r\n', '\n'));
    expect(await file.readAsBytes(), utf8.encode(after));
    await git(['reset', '-q', '--', _path]);
    expectSuccess(await write.discardPatch(repo, patch));
    expect(await file.readAsBytes(), utf8.encode(before));
  });

  test('unstage works before HEAD exists and preserves the worktree', () async {
    await file.writeAsString('initial content\n');
    await git(['add', '--', _path]);
    expectSuccess(await write.unstageFiles(repo, [_path]));
    expect(await git(['ls-files', '--', _path]), isEmpty);
    expect(await file.readAsString(), 'initial content\n');
  });
}

class _BeforeApplyRunner extends GitProcessRunner {
  _BeforeApplyRunner(this.beforeApply);

  final Future<void> Function() beforeApply;

  @override
  Future<String> runWithStdin(
    String workingDir,
    List<String> args,
    String input,
  ) async {
    if (args.first == 'apply') await beforeApply();
    return super.runWithStdin(workingDir, args, input);
  }
}
