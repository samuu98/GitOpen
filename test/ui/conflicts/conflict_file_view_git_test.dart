@Timeout(Duration(minutes: 4))
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/stopped_operation.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/domain/status/working_file_entry.dart';
import 'package:gitopen/infrastructure/git/git_dir_conflict_draft_store.dart';
import 'package:gitopen/ui/conflicts/conflict_file_view.dart';
import 'package:gitopen/ui/conflicts/conflict_side_card.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

import '../../_helpers/git_sandbox.dart';

/// The cards clicked, in this order.
const _ours = [0];
const _theirs = [1];
const _both = [0, 1];
const _reversed = [1, 0];

void main() {
  /// Merges a file that is [ours] here and [theirs] there, picks [choice] in
  /// the view, saves, and returns what is on disk. With [restart] the app is
  /// closed and started again before it is saved.
  Future<String> resolve(
    WidgetTester tester,
    List<int> choice, {
    required String ours,
    required String theirs,
    String base = 'x\nbase',
    bool autocrlf = false,
    bool restart = false,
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
    Future<void> start() => tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: ThemeData(extensions: [AppPalette.dark()]),
          home: Scaffold(
            body: ConflictFileView(
              repo: RepoLocation(const RepoId('t'), dir, 't'),
              entry: const WorkingFileEntry(
                path: 'a.txt',
                indexState: WorkingFileState.unmodified,
                workingTreeState: WorkingFileState.conflicted,
              ),
              ours: const SideLook(ConflictSide('ours'), lane: 1),
              theirs: const SideLook(ConflictSide('theirs'), lane: 0),
              onResolved: () async => saved = true,
              onOpenExternal: () {},
            ),
          ),
        ),
      ),
    );
    await start();
    Future<void> until(bool Function() done) async {
      for (var i = 0; i < 600 && !done(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
        await tester.pump();
      }
      expect(done(), isTrue);
    }

    final cards = find.byType(ConflictSideCard);
    await until(() => cards.evaluate().isNotEmpty);
    for (final side in choice) {
      await tester.tap(
        find.descendant(
          of: cards.at(side),
          matching: find.byType(AppButton),
        ),
      );
      await tester.pump();
    }
    final kept = File('$dir/.git/${GitDirConflictDraftStore.file}');
    if (restart) {
      await until(kept.existsSync);
      await tester.pumpWidget(const SizedBox());
      await start();
      await until(() => cards.evaluate().isNotEmpty);
    }
    await tester.tap(find.text('Finish'));
    await until(() => saved);
    await until(() => !kept.existsSync());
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

  testWidgets('what was chosen comes back at the next start', (tester) async {
    expect(
      await resolve(
        tester,
        _reversed,
        ours: 'x\nA\n',
        theirs: 'x\nB\n',
        restart: true,
      ),
      'x\nB\nA\n',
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
