@Timeout(Duration(minutes: 4))
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/diff/build_patch_for_selection.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/restore_points.dart';
import 'package:gitopen/domain/diff/diff_line.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/git_cli_file_reader.dart';
import 'package:gitopen/infrastructure/git/git_cli_restore_points.dart';
import 'package:gitopen/infrastructure/git/git_cli_write_operations.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';

import '../../_helpers/git_sandbox.dart';
import '../../_helpers/repo_fixture.dart';

/// Fails the removal from the worktree, after [first] had its way.
final class _FailRemoval extends GitProcessRunner {
  _FailRemoval(this.first);
  final Future<void> Function(Future<void> Function() remove) first;

  @override
  Future<String> runWithInput(
    String workingDir,
    List<String> args,
    List<int> input, {
    Map<String, String> environment = const {},
  }) async {
    Future<String> real() =>
        super.runWithInput(workingDir, args, input, environment: environment);
    if (args[0] != 'apply' || args[1] != '--reverse') return real();
    await first(real);
    throw GitProcessException(args, 1, 'disk full');
  }
}

void main() {
  late RepoFixture fixture;
  late String dir;
  late RepoLocation repo;

  setUp(() async {
    fixture = await RepoFixture.withLinearHistory(1);
    dir = fixture.path;
    repo = RepoLocation(const RepoId('test'), dir, 'test');
    await git(dir, ['config', 'core.autocrlf', 'false']);
    write(dir, 'file_0.txt', 'one\ntwo\n');
    await git(dir, ['commit', '-qam', 'two lines']);
    write(dir, 'file_0.txt', 'one\nselected\n');
  });
  tearDown(() => fixture.dispose());

  /// Stashes the whole edit under a restore point; the removal fails.
  Future<String> stash(
    Future<void> Function(Future<void> Function() remove) first,
  ) async {
    final whole = await GitCliFileReader(
      GitProcessRunner(),
    ).getPatchDiff(repo, 'file_0.txt', staged: false);
    final lines = {
      for (final line in whole!.hunks.single.lines)
        if (line.kind != DiffLineKind.context) line,
    };
    final result = await GitCliRestorePoints().protect(
      repo,
      'Stash selection',
      RestoreWriteSet.partialStash('file_0.txt'),
      () => GitCliWriteOperations(runner: _FailRemoval(first)).stashPatch(
        repo,
        [buildSelectionPatch(whole, lines)],
        'selected',
        worktreePatches: [buildSelectionPatch(whole, lines, reverse: true)],
      ),
    );
    expect(
      await git(dir, ['show', 'stash@{0}:file_0.txt']),
      'one\nselected\n',
      reason: 'the stash is kept',
    );
    return (result as GitFailure<void>).message;
  }

  test('nothing removed: the message says so', () async {
    expect(
      await stash((_) async {}),
      allOf(contains('saved in a new stash'), contains('Nothing was removed')),
    );
    expect(read(dir, 'file_0.txt'), 'one\nselected\n');
  });

  test('removed before the failure: the message says so', () async {
    expect(
      await stash((remove) => remove()),
      contains('It was removed from the file'),
    );
    expect(read(dir, 'file_0.txt'), 'one\ntwo\n');
  });

  test('half written: the restore point has the file as it was', () async {
    expect(
      await stash((_) async => write(dir, 'file_0.txt', 'on')),
      contains('may be partly changed'),
    );
    final points = GitCliRestorePoints();
    final id = switch (await points.list(repo)) {
      GitSuccess(:final value) => value.single.id,
      GitFailure(:final message) => fail(message),
    };
    expect(await points.restore(repo, id), isA<GitSuccess<String>>());
    expect(read(dir, 'file_0.txt'), 'one\nselected\n');
  });
}
