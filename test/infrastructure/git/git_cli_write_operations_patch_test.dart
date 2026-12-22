import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/diff/build_patch_for_selection.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/domain/diff/diff_line.dart';
import 'package:gitopen/domain/diff/diff_spec.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/git_cli_file_reader.dart';
import 'package:gitopen/infrastructure/git/git_cli_read_operations.dart';
import 'package:gitopen/infrastructure/git/git_cli_write_operations.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';
import 'package:path/path.dart' as p;
import '../../_helpers/repo_fixture.dart';

void main() {
  test('patch-like text inside a hunk has ordinary line numbers', () async {
    final f = await RepoFixture.empty();
    addTearDown(f.dispose);
    final file = File(p.join(f.path, 'f'));
    final repo = RepoLocation(RepoId.newId(), f.path, 't');
    await file.writeAsString('-- sql\nkeep\nold\n');
    await _git(f, ['add', 'f']);
    await _git(f, ['commit', '-qm', 'base']);
    await file.writeAsString('++i;\nkeep\nnew\n');

    final diff = await GitCliReadOperations().getDiffForFile(
      repo,
      const DiffSpecWorkingTreeVsIndex(),
      'f',
    );
    final parsed = diff.files.single;
    final changed = parsed.hunks.single.lines.where(
      (line) => line.kind != DiffLineKind.context,
    );
    expect(parsed.linesAdded, 2);
    expect(parsed.linesDeleted, 2);
    expect(changed.map((line) => (line.content, line.oldLine, line.newLine)), [
      ('-- sql', 1, null),
      ('++i;', null, 1),
      ('old', 3, null),
      ('new', null, 3),
    ]);
    final whole = await GitCliFileReader(GitProcessRunner()).getPatchDiff(
      repo,
      'f',
      staged: false,
    );
    final patch = buildSelectionPatch(whole!, changed.toSet());
    final result = await GitCliWriteOperations().stagePatch(repo, patch);
    expect(result, isA<GitSuccess<void>>());
    expect((await _git(f, ['show', ':f'])).stdout, '++i;\nkeep\nnew\n');
  });

  test('stagePatch applies a unified diff', () async {
    final f = await RepoFixture.withLinearHistory(1);
    try {
      // Modify file_0.txt: original is "content 0\n"
      File(p.join(f.path, 'file_0.txt'))
          .writeAsStringSync('content 0\nnew line\n');
      const patch = '''
diff --git a/file_0.txt b/file_0.txt
--- a/file_0.txt
+++ b/file_0.txt
@@ -1 +1,2 @@
 content 0
+new line
''';
      final sut = GitCliWriteOperations();
      final res = await sut.stagePatch(
        RepoLocation(RepoId.newId(), f.path, 't'),
        patch,
      );
      expect(res, isA<GitSuccess<void>>());
      final status = await Process.run(
        'git',
        ['diff', '--cached', '--name-only'],
        workingDirectory: f.path,
      );
      expect(status.stdout.toString(), contains('file_0.txt'));
    } finally {
      await f.dispose();
    }
  });
}

Future<ProcessResult> _git(RepoFixture f, List<String> args) async {
  final result = await Process.run('git', args, workingDirectory: f.path);
  expect(result.exitCode, 0, reason: '${result.stderr}');
  return result;
}
