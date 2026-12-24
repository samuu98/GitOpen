import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/diff/diff_line.dart';
import 'package:gitopen/domain/diff/diff_result.dart';
import 'package:gitopen/domain/diff/diff_spec.dart';
import 'package:gitopen/domain/diff/file_diff.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/domain/status/repo_status.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:gitopen/ui/working_copy/diff_preview_pane.dart';
import 'package:gitopen/ui/working_copy/working_copy_providers.dart';

import '../../_helpers/diff_view_harness.dart';
import '../../_helpers/repo_fixture.dart';

const _emptyStatus = RepoStatus(isDetached: false, isBare: false, entries: []);

class _EditableDiffReader implements GitReadOperations {
  FileDiff file = _fixture('initial full line');

  static FileDiff _fixture(String text) => fileDiffFixture(
    'file.txt',
    lines: [DiffLine(kind: DiffLineKind.addition, content: text, newLine: 1)],
  );

  void edit() => file = _fixture('updated full line');

  @override
  Future<DiffResult> getDiffForFile(
    RepoLocation repo,
    DiffSpec spec,
    String path, {
    bool ignoreWhitespace = false,
  }) async => diffOf([file]);

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

void main() {
  testWidgets('Load full diff refetches when status refresh is equal', (
    tester,
  ) async {
    final repo = testRepo();
    final git = _EditableDiffReader();
    final status = repoStatusProvider(repo);
    final container = ProviderContainer(
      overrides: [
        gitReadOperationsProvider.overrideWithValue(git),
        status.overrideWith((ref) async => _emptyStatus),
        unstagedFileDiffProvider((repo, 'file.txt')).overrideWith(
          (ref) async => const FileDiff(
            path: 'file.txt',
            changeKind: FileChangeKind.modified,
            isBinary: false,
            linesAdded: 1,
            linesDeleted: 0,
            hunks: [],
            truncated: true,
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: ThemeData(extensions: [AppPalette.dark()]),
          home: Scaffold(body: DiffPreviewPane(repo: repo)),
        ),
      ),
    );
    container.read(selectedFileProvider.notifier).state = (
      path: 'file.txt',
      staged: false,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Load full diff'));
    await tester.pumpAndSettle();
    expect(find.text('initial full line', findRichText: true), findsOneWidget);

    git.edit();
    container.invalidate(status);
    await tester.pumpAndSettle();
    expect(find.text('updated full line', findRichText: true), findsOneWidget);
    expect(find.text('initial full line', findRichText: true), findsNothing);
  });

  test(
    'equal Git status still refreshes both working-copy diff sides',
    () async {
      final fixture = await RepoFixture.withLinearHistory(1);
      addTearDown(fixture.dispose);
      final repo = RepoLocation(RepoId.newId(), fixture.path, 'test');
      final file = File.fromUri(
        Uri.directory(fixture.path).resolve('file_0.txt'),
      );
      Future<void> edit(String index, String worktree) async {
        await file.writeAsString('$index\n');
        final add = await Process.run(
          'git',
          ['add', '--', 'file_0.txt'],
          workingDirectory: fixture.path,
        );
        expect(add.exitCode, 0, reason: '${add.stderr}');
        await file.writeAsString('$worktree\n');
      }

      await edit('first index edit', 'first worktree edit');
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final status = repoStatusProvider(repo);
      final staged = stagedFileDiffProvider((repo, 'file_0.txt'));
      final unstaged = unstagedFileDiffProvider((repo, 'file_0.txt'));
      final statusSubscription = container.listen(status, (_, _) {});
      final stagedSubscription = container.listen(staged, (_, _) {});
      final unstagedSubscription = container.listen(unstaged, (_, _) {});
      final before = await container.read(status.future);
      await container.read(staged.future);
      await container.read(unstaged.future);

      await edit('second index edit', 'second worktree edit');
      expect(await container.refresh(status.future), before);
      final refreshedStage = await container.read(staged.future);
      final refreshedWorktree = await container.read(unstaged.future);
      expect(
        refreshedStage?.hunks.single.lines.last.content,
        'second index edit',
      );
      expect(
        refreshedWorktree?.hunks.single.lines.last.content,
        'second worktree edit',
      );
      statusSubscription.close();
      stagedSubscription.close();
      unstagedSubscription.close();
    },
  );

  test('file preview asks git only for the selected file', () async {
    final repo = testRepo();
    final fake = FakeDiffReadOps(
      diffOf([
        fileDiffFixture('first.dart'),
        fileDiffFixture('second.dart'),
      ]),
    );
    final container = ProviderContainer(
      overrides: [
        gitReadOperationsProvider.overrideWithValue(fake),
        repoStatusProvider(repo).overrideWith(
          (ref) async => _emptyStatus,
        ),
      ],
    );
    addTearDown(container.dispose);

    final file = await container.read(
      unstagedFileDiffProvider((repo, 'second.dart')).future,
    );

    expect(file?.path, 'second.dart');
    expect(fake.getDiffForFileCalls, 1);
    expect(fake.getDiffCalls, 0);
  });
}
