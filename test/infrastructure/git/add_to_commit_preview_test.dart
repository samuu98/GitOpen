// Each test runs some thirty git processes.
@Timeout(Duration(minutes: 4))
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/branch_preview.dart';
import 'package:gitopen/application/git/git_actions_service.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/git_cli_branch_preview_reader.dart';
import 'package:gitopen/infrastructure/git/git_cli_read_operations.dart';
import 'package:gitopen/infrastructure/git/git_cli_restore_points.dart';
import 'package:gitopen/infrastructure/git/git_cli_write_operations.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';
import 'package:gitopen/infrastructure/git/io_git_dir_probe.dart';
import 'package:path/path.dart' as p;

import '../../_helpers/git_sandbox.dart';

const _nine = '1\n2\n3\n4\n5\n6\n7\n8\n9\n';

void main() {
  late Directory root;
  late String dir;
  late RepoLocation repo;
  late GitCliBranchPreviewReader reader;

  setUp(() async {
    root = Directory.systemTemp.createTempSync('preview_test_');
    dir = p.join(root.path, 'repo');
    Directory(dir).createSync();
    repo = RepoLocation(RepoId.newId(), dir, 'repo');
    reader = GitCliBranchPreviewReader(
      runner: GitProcessRunner(),
      reads: GitCliReadOperations(runner: GitProcessRunner()),
      probe: const IoGitDirProbe(),
      limit: const Duration(minutes: 2),
    );
    await git(dir, ['init', '-q', '-b', 'main']);
    await identify(dir);
    for (final MapEntry(:key, :value) in const {
      'commit.gpgsign': 'false',
      'core.autocrlf': 'false',
      'gc.auto': '0',
    }.entries) {
      await git(dir, ['config', key, value]);
    }
    await commit(dir, {'a.txt': _nine}, 'base');
  });

  tearDown(() => root.deleteSync(recursive: true));

  PreviewRequest request(String target) => PreviewRequest(
    action: PreviewAction.addTo,
    source: const PreviewEnd.head(),
    target: PreviewEnd.commit(CommitSha(target), name: 'the target'),
  );

  /// Every file of the git folder with its size, and what a user can see. Git
  /// touches the date of an object it would write again.
  Future<Object> everything() async => {
    ...await stateOf(dir),
    'git': [
      for (final file in Directory(
        p.join(dir, '.git'),
      ).listSync(recursive: true).whereType<File>())
        '${file.path} ${file.lengthSync()}',
    ]..sort(),
  };

  /// The preview, which leaves the repository as it was.
  Future<BranchPreview> foresee(String target) async {
    final before = await everything();
    final preview = await reader.foresee(repo, request(target)).last;
    expect(await everything(), before);
    return preview;
  }

  Future<ActionResult> really(String target) => GitActionsService(
    write: GitCliWriteOperations(),
    restorePoints: GitCliRestorePoints(),
    resolveProfile: (_) async => null,
    errorText: (e) => '$e',
  ).addToCommit(repo, CommitSha(target), sign: false);

  Future<void> stage(Map<String, String> files) async {
    for (final MapEntry(key: path, value: content) in files.entries) {
      write(dir, path, content);
      await git(dir, ['add', '--', path]);
    }
  }

  List<String> summaries(BranchPreview preview) => [
    for (final commit in preview.replayed) commit.summary,
  ];

  test('names the commits made again and the branches that stay', () async {
    final one = await commit(dir, {'b.txt': 'b\n'}, 'one');
    await git(dir, ['branch', 'stays']);
    await commit(dir, {'c.txt': 'c\n'}, 'two');
    await git(dir, ['branch', 'before', '$one^']);
    await git(dir, ['switch', '-q', '-c', 'away', one]);
    await commit(dir, {'d.txt': 'd\n'}, 'elsewhere');
    await git(dir, ['switch', '-q', 'main']);
    await stage({'a.txt': _nine.replaceFirst('5', 'five')});
    write(dir, 'a.txt', _nine.replaceFirst('5', 'five and more'));

    final preview = await foresee(one);

    expect(preview.canConfirm, isTrue, reason: preview.refusal);
    expect(preview.conflicts, isA<NoConflicts>());
    expect(summaries(preview), ['one', 'two']);
    expect(preview.staying, ['stays']);
    expect((await really(one)).outcome, ActionOutcome.success);
  });

  test('finds the conflict of the addition itself', () async {
    final one = await commit(dir, {
      'a.txt': _nine.replaceFirst('5', 'one'),
    }, 'one');
    await commit(dir, {'a.txt': _nine.replaceFirst('5', 'two')}, 'two');
    await commit(dir, {'c.txt': 'c\n'}, 'three');
    await stage({'a.txt': _nine.replaceFirst('5', 'mine')});

    final preview = await foresee(one);

    final found = preview.conflicts as ConflictsExpected;
    expect(found.paths, ['a.txt']);
    expect((found.at?.summary, found.later), ('one', 2));
    expect(preview.canConfirm, isTrue, reason: 'the user can go on');
    expect((await really(one)).outcome, ActionOutcome.conflict);
  });

  test('finds the conflict of a later commit', () async {
    final one = await commit(dir, {'b.txt': 'b\n'}, 'one');
    await commit(dir, {'a.txt': _nine.replaceFirst('5', 'two')}, 'two');
    await commit(dir, {'a.txt': _nine}, 'three');
    await stage({'a.txt': _nine.replaceFirst('5', 'mine')});

    final preview = await foresee(one);

    final found = preview.conflicts as ConflictsExpected;
    expect(found.paths, ['a.txt']);
    expect((found.at?.summary, found.later), ('two', 1));
    expect(summaries(preview), ['one', 'two', 'three']);
    expect((await really(one)).outcome, ActionOutcome.conflict);
  });

  test('works on the first commit', () async {
    final first = await sha(dir, 'HEAD');
    await commit(dir, {'b.txt': 'b\n'}, 'one');
    await stage({'c.txt': 'c\n'});

    final preview = await foresee(first);

    expect(preview.conflicts, isA<NoConflicts>());
    expect(summaries(preview), ['base', 'one']);
    expect(preview.commands.last.last, '--root');
  });

  test('refuses what the target already has and a later commit takes away, '
      'and so does the action', () async {
    final one = await commit(dir, {
      'a.txt': _nine.replaceFirst('5', 'five'),
    }, 'one');
    await commit(dir, {'a.txt': _nine}, 'back');
    await stage({'a.txt': _nine.replaceFirst('5', 'five')});

    final preview = await foresee(one);

    expect(preview.refusal, contains('would get lost'));
    final before = await stateOf(dir);
    final real = await really(one);
    expect(real.outcome, ActionOutcome.failed);
    expect(real.message, contains('would get lost'));
    expect(await stateOf(dir), before);
  });

  test('refuses an addition that leaves nothing of the target', () async {
    final one = await commit(dir, {'b.txt': 'b\n'}, 'one');
    await commit(dir, {'c.txt': 'c\n'}, 'two');
    await git(dir, ['rm', '-q', 'b.txt']);

    final preview = await foresee(one);

    expect(preview.refusal, contains('Nothing would be left'));
    expect((await really(one)).outcome, ActionOutcome.failed);
  });

  test('refuses a file of the user where a commit has one', () async {
    final one = await commit(dir, {'folder/b.txt': 'b\n'}, 'one');
    await git(dir, ['rm', '-q', 'folder/b.txt']);
    await git(dir, ['commit', '-q', '-m', 'two']);
    write(dir, 'folder/b.txt', 'mine\n');
    await stage({'c.txt': 'c\n'});

    final preview = await foresee(one);

    expect(preview.refusal, contains('folder/'));
    expect((await really(one)).outcome, ActionOutcome.failed);
  });

  test('refuses a pushed target, and nothing staged', () async {
    final one = await commit(dir, {'b.txt': 'b\n'}, 'one');
    expect((await foresee(one)).refusal, contains('Nothing is taken'));

    await git(dir, ['update-ref', 'refs/remotes/origin/main', one]);
    await stage({'c.txt': 'c\n'});
    expect((await foresee(one)).refusal, contains('already on origin/main'));
  });

  test('a program that merges a file is not run', () async {
    await git(dir, ['config', 'merge.own.driver', 'touch ../ran']);
    await commit(dir, {'.gitattributes': 'a.txt merge=own\n'}, 'attributes');
    final one = await commit(dir, {'b.txt': 'b\n'}, 'one');
    await commit(dir, {'a.txt': _nine.replaceFirst('9', 'nine')}, 'two');
    await stage({'a.txt': 'zero\n${_nine.replaceFirst('9', 'nine')}'});

    final preview = await foresee(one);

    expect(preview.conflicts, isA<ConflictsUnknown>());
    expect(File(p.join(root.path, 'ran')).existsSync(), isFalse);
  });

  test('its tips change with what is staged', () async {
    final one = await commit(dir, {'b.txt': 'b\n'}, 'one');
    await stage({'c.txt': 'c\n'});
    final before = await reader.tips(repo, request(one));
    expect(await reader.tips(repo, request(one)), before);
    await stage({'c.txt': 'other\n'});
    expect(await reader.tips(repo, request(one)), isNot(before));
  });
}
