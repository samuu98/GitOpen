import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/commits/co_authors.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/diff/diff_spec.dart';
import 'package:gitopen/domain/diff/file_diff.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/git_cli_read_operations.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';

void main() {
  final git = GitCliReadOperations();
  late RepoLocation repo;

  /// Runs [script] through `fast-import`, which takes names that Windows does
  /// not have in its file system.
  setUp(() async {
    final dir = await Directory.systemTemp.createTemp('commit_files_');
    addTearDown(() async {
      try {
        await dir.delete(recursive: true);
      } on Object {
        // Best effort: Windows may still hold a file.
      }
    });
    repo = RepoLocation(RepoId.newId(), dir.path, 'files');
    final init = await Process.run('git', [
      'init',
      '-q',
      '-b',
      'main',
    ], workingDirectory: dir.path);
    expect(init.exitCode, 0);
  });

  Future<CommitSha> import(String script) async {
    final process = await Process.start('git', [
      '-c',
      'core.protectNTFS=false',
      'fast-import',
      '--quiet',
      '--force',
    ], workingDirectory: repo.path);
    process.stdin.write(script);
    await process.stdin.close();
    expect(await process.exitCode, 0);
    final head = await Process.run('git', [
      'rev-parse',
      'main',
    ], workingDirectory: repo.path);
    return CommitSha((head.stdout as String).trim());
  }

  String commit(
    int mark,
    String body, {
    String message = 'c',
    String ref = 'main',
  }) =>
      'commit refs/heads/$ref\nmark :$mark\n'
      'committer Ada <ada@x.io> ${1700000000 + mark} +0000\n'
      'data ${message.length}\n$message\n$body\n';

  String file(String path, String text) =>
      'M 100644 inline $path\ndata ${text.length}\n$text\n';

  /// The list, checked against what the patch says of the same commit.
  Future<Map<String, FileDiff>> filesOf(CommitSha sha) async {
    final files = await git.getCommitFiles(repo, sha);
    final patch = await git.getDiff(repo, DiffSpecCommitVsParent(sha));
    Object? facts(FileDiff f) => (
      f.path,
      f.oldPath,
      f.changeKind,
      f.isBinary,
      f.linesAdded,
      f.linesDeleted,
    );
    expect(files.map(facts), patch.files.map(facts));
    expect(files.every((f) => f.hunks.isEmpty), isTrue);
    return {for (final f in files) f.path: f};
  }

  test('added, changed, deleted, renamed, binary and submodule', () async {
    final long = [for (var i = 0; i < 40; i++) 'line $i'].join('\n');
    final sha = await import(
      commit(
            1,
            '${file('keep.txt', 'a\nb\n')}${file('gone.txt', 'x\n')}'
            '${file('old name.txt', long)}',
          ) +
          commit(
            2,
            '${file('keep.txt', 'a\nc\nd\n')}D gone.txt\n'
            'R "old name.txt" dir/new.txt\n'
            '${file('image.bin', 'a\x00b')}'
            'M 160000 1234567890123456789012345678901234567890 sub\n',
          ),
    );
    final files = await filesOf(sha);
    expect(files, hasLength(5));
    expect(files['keep.txt']!.linesAdded, 2);
    expect(files['keep.txt']!.linesDeleted, 1);
    expect(files['gone.txt']!.changeKind, FileChangeKind.deleted);
    expect(files['dir/new.txt']!.changeKind, FileChangeKind.renamed);
    expect(files['dir/new.txt']!.oldPath, 'old name.txt');
    expect(files['image.bin']!.isBinary, isTrue);
    expect(files['sub']!.changeKind, FileChangeKind.added);
  });

  test('names with spaces, quotes, tabs, new lines and accents', () async {
    final sha = await import(
      commit(
        1,
        '${file('a b/c d.txt', '1\n')}'
        '${file(r'"say \"hi\".txt"', '1\n')}'
        '${file(r'"two\nlines.txt"', '1\n')}'
        '${file(r'"tab\there.txt"', '1\n')}'
        '${file(r'"caff\303\250.txt"', '1\n')}'
        '${file(':1 2 R', '1\n')}',
      ),
    );
    expect((await filesOf(sha)).keys, {
      'a b/c d.txt',
      'say "hi".txt',
      'two\nlines.txt',
      'tab\there.txt',
      'caffè.txt',
      ':1 2 R',
    });
  });

  test('a merge lists what it brought to its first parent', () async {
    final sha = await import(
      commit(1, file('base.txt', '1\n')) +
          commit(2, 'from :1\n${file('side.txt', '1\n')}', ref: 'side') +
          commit(3, 'from :1\n${file('main.txt', '1\n')}') +
          commit(4, 'from :3\nmerge :2\n${file('side.txt', '1\n')}'),
    );
    expect((await filesOf(sha)).keys, ['side.txt']);
  });

  test('a commit without changes has no files', () async {
    final sha = await import(
      commit(1, file('a.txt', '1\n')) + commit(2, ''),
    );
    expect(await filesOf(sha), isEmpty);
  });

  test('a commit that is not there fails', () async {
    await import(commit(1, file('a.txt', '1\n')));
    await expectLater(
      git.getCommitFiles(repo, CommitSha('1' * 40)),
      throwsA(isA<GitReadException>()),
    );
  });

  test('git stops when nobody waits any more', () async {
    final left = Completer<void>();
    // Reads its input for ever.
    final read = GitProcessRunner().run(repo.path, [
      'cat-file',
      '--batch',
    ], cancel: left.future);
    Timer(const Duration(milliseconds: 300), left.complete);
    await expectLater(read, throwsA(isA<GitProcessException>()));
  });

  test('the log brings the co-authors of a commit', () async {
    await import(
      commit(1, file('a.txt', '1\n'), message: 'Alone\n\nCo-authored-by: no') +
          commit(
            2,
            file('a.txt', '2\n'),
            message:
                'Together\n\nA body.\n\nco-authored-by: Bob <bob@x.io>\n'
                'Signed-off-by: Ada <ada@x.io>\n'
                'Co-Authored-By: Eve\n  <eve@x.io>\n',
          ),
    );
    final commits = await git.getCommits(repo, const CommitQuery()).toList();
    expect(parseCoAuthors(commits.first.message), [
      (name: 'Bob', email: 'bob@x.io'),
      (name: 'Eve', email: 'eve@x.io'),
    ]);
    expect(commits.first.summary, 'Together');
    expect(commits.first.message, isNot(contains('A body')));
    expect(parseCoAuthors(commits.last.message), isEmpty);
  });
}
