@Timeout(Duration(minutes: 4))
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/stopped_operation.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/conflicts/inline_merge_resolver.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

import '../../_helpers/git_sandbox.dart';

const _ours = 'Use ours';
const _theirs = 'Use theirs';
const _both = 'Use both';
const _reversed = 'Both (theirs first)';

void main() {
  /// Merges a file that is [ours] here and [theirs] there, picks [choice] in
  /// the resolver, saves, and returns what is on disk.
  Future<String> resolve(
    WidgetTester tester,
    String choice, {
    required String ours,
    required String theirs,
    String base = 'x\nbase',
    bool autocrlf = false,
  }) async => (await tester.runAsync(() async {
    final root = Directory.systemTemp.createTempSync('gitopen-test-');
    addTearDown(() => root.deleteSync(recursive: true));
    final dir = root.path;
    await git(dir, ['init', '-q', '-b', 'main']);
    for (final MapEntry(:key, :value) in {
      'user.email': 'test@example.com',
      'user.name': 'Test',
      'commit.gpgsign': 'false',
      'core.autocrlf': '$autocrlf',
      'core.safecrlf': 'false',
      'gc.auto': '0',
    }.entries) {
      await git(dir, ['config', key, value]);
    }
    await commit(dir, {'a.txt': base});
    await git(dir, ['switch', '-q', '-c', 'topic']);
    await commit(dir, {'a.txt': theirs});
    await git(dir, ['switch', '-q', 'main']);
    await commit(dir, {'a.txt': ours});
    final merge = await Process.run('git', [
      'merge',
      'topic',
    ], workingDirectory: dir);
    expect(merge.exitCode, 1, reason: '${merge.stdout}${merge.stderr}');

    var saved = false;
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: ThemeData(extensions: [AppPalette.dark()]),
          home: Scaffold(
            body: InlineMergeResolver(
              repo: RepoLocation(const RepoId('t'), dir, 't'),
              relativePath: 'a.txt',
              sides: const (
                ours: ConflictSide('ours'),
                theirs: ConflictSide('theirs'),
              ),
              onResolved: () => saved = true,
              onOpenExternal: () {},
            ),
          ),
        ),
      ),
    );
    Future<void> until(bool Function() done) async {
      for (var i = 0; i < 600 && !done(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
        await tester.pump();
      }
      expect(done(), isTrue);
    }

    await until(() => find.text(choice).evaluate().isNotEmpty);
    await tester.tap(find.text(choice));
    await tester.pump();
    await tester.tap(find.text('Save resolution'));
    await until(() => saved);
    expect(await git(dir, ['ls-files', '--unmerged']), isEmpty);
    return read(dir, 'a.txt');
  }))!;

  for (final (name, eol) in [('LF', '\n'), ('CRLF', '\r\n')]) {
    for (final (choice, expected) in [
      (_ours, 'x${eol}A'),
      (_theirs, 'x${eol}B'),
      (_both, 'x${eol}A${eol}B'),
      (_reversed, 'x${eol}B${eol}A'),
    ]) {
      testWidgets('$name, $choice: no final newline comes in', (tester) async {
        expect(
          await resolve(
            tester,
            choice,
            base: 'x${eol}base',
            ours: 'x${eol}A',
            theirs: 'x${eol}B',
          ),
          expected,
        );
      });
    }

    for (final (choice, expected) in [
      (_ours, 'x${eol}A$eol'),
      (_theirs, 'x${eol}B'),
      (_both, 'x${eol}A${eol}B'),
      (_reversed, 'x${eol}B${eol}A$eol'),
    ]) {
      testWidgets('$name, $choice: each side ends as it did', (tester) async {
        expect(
          await resolve(
            tester,
            choice,
            base: 'x${eol}base$eol',
            ours: 'x${eol}A$eol',
            theirs: 'x${eol}B',
          ),
          expected,
        );
      });
    }
  }

  testWidgets('a side without lines there does not decide the end', (
    tester,
  ) async {
    expect(
      await resolve(tester, _both, ours: 'x\nA', theirs: 'x\n'),
      'x\nA',
    );
  });

  testWidgets('line endings Git converts do not hide the end', (tester) async {
    expect(
      await resolve(
        tester,
        _theirs,
        base: 'x\r\nbase',
        ours: 'x\r\nA',
        theirs: 'x\r\nB',
        autocrlf: true,
      ),
      'x\r\nB',
    );
  });

  testWidgets('a conflict before the end leaves the end alone', (tester) async {
    expect(
      await resolve(
        tester,
        _ours,
        base: 'base\n1\n2\n3\n4\nend',
        ours: 'A\n1\n2\n3\n4\nend',
        theirs: 'B\n1\n2\n3\n4\nend',
      ),
      'A\n1\n2\n3\n4\nend',
    );
  });
}
