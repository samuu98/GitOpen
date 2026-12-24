// Each test runs some fifty git processes.
@Timeout(Duration(minutes: 4))
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/branch_deletion_flow.dart';
import 'package:gitopen/application/launcher/folder_picker.dart';
import 'package:gitopen/application/operations/operations_notifier.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/dialogs/restore_point_list_provider.dart';
import 'package:gitopen/ui/dialogs/restore_points_dialog.dart';
import 'package:gitopen/ui/git/git_actions_controller.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:gitopen/ui/working_copy/discard_changes.dart';
import 'package:path/path.dart' as p;

import '../../_helpers/git_sandbox.dart';
import '../../_helpers/operations.dart';
import '../../_helpers/repo_fixture.dart';

class _Picker implements FolderPicker {
  _Picker(this.folder);
  final String folder;

  @override
  Future<String?> pickFolder(String title) async => folder;
}

/// The restore points screen over a real repository.
void main() {
  late RepoFixture fixture;
  late Directory copies;
  late RepoLocation repo;
  late BuildContext context;
  late WidgetRef ref;

  /// Shows what the app's views show: changed files and local branches.
  Future<void> pumpApp(WidgetTester tester) async {
    await tester.runAsync(() async {
      fixture = await RepoFixture.withLinearHistory(1);
      await git(fixture.path, ['config', 'core.autocrlf', 'false']);
      copies = await Directory.systemTemp.createTemp('gitopen-copies-');
    });
    addTearDown(() async {
      await fixture.dispose();
      await copies.delete(recursive: true);
    });
    repo = RepoLocation(RepoId.newId(), fixture.path, 'app');
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          folderPickerProvider.overrideWithValue(_Picker(copies.path)),
          operationsProvider.overrideWith(
            (ref) => OperationsNotifier(InMemoryActivityLog()),
          ),
        ],
        child: MaterialApp(
          theme: ThemeData(extensions: [AppPalette.dark()]),
          home: Scaffold(
            body: Consumer(
              builder: (c, r, _) {
                context = c;
                ref = r;
                final status = r.watch(repoStatusProvider(repo)).value;
                final branches = r.watch(localBranchesProvider(repo)).value;
                return Column(
                  children: [
                    Text(
                      'changed: '
                      '${status?.entries.map((e) => e.path).join(' ')}',
                    ),
                    Text(
                      'branches: ${branches?.map((b) => b.name).join(' ')}',
                    ),
                    TextButton(
                      onPressed: () => RestorePointsDialog.show(c, repo),
                      child: const Text('open'),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  /// Lets git run until [finder] shows and the open list has reloaded.
  Future<void> until(WidgetTester tester, Finder finder) async {
    final watch = Stopwatch()..start();
    final list = restorePointListProvider(repo);
    while (finder.evaluate().isEmpty ||
        (ref.exists(list) && ref.read(list).isLoading)) {
      if (watch.elapsed > const Duration(seconds: 90)) {
        fail('Never shown: $finder');
      }
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pump(const Duration(milliseconds: 500));
  }

  Future<void> discard(WidgetTester tester) async {
    await until(tester, find.text('changed: file_0.txt'));
    final entries = ref.read(repoStatusProvider(repo)).value!.entries;
    await tester.runAsync(() => discardEntries(context, ref, repo, entries));
    expect(read(repo.path, 'file_0.txt'), 'content 0\n');
    await until(tester, find.text('changed: '));
  }

  Future<void> restore(WidgetTester tester, String action) async {
    await tester.tap(find.text('open'));
    await until(tester, find.text(action));
    await tester.tap(find.widgetWithText(AppButton, 'Restore'));
    await until(tester, find.text('Undo this action?'));
    await tester.tap(find.widgetWithText(AppButton, 'Restore').last);
    await tester.pump();
  }

  testWidgets('a discarded file comes back', (tester) async {
    await pumpApp(tester);
    write(repo.path, 'file_0.txt', 'my edit\n');
    await discard(tester);

    await restore(tester, 'Discard file_0.txt');

    await until(tester, find.text('changed: file_0.txt'));
    await tester.pumpAndSettle();
    expect(read(repo.path, 'file_0.txt'), 'my edit\n');
    expect(find.text('Restore points'), findsNothing);

    await tester.tap(find.text('open'));
    await until(tester, find.text('Undo Discard file_0.txt'));
  });

  testWidgets('a deleted unmerged branch comes back', (tester) async {
    await pumpApp(tester);
    late String tip;
    await tester.runAsync(() async {
      await git(repo.path, ['checkout', '-q', '-b', 'feature']);
      tip = await commit(repo.path, {'feature.txt': 'only here\n'});
      await git(repo.path, ['checkout', '-q', 'master']);
      ref.invalidate(gitReadOperationsProvider);
    });
    await until(tester, find.text('branches: feature master'));
    await tester.runAsync(
      () => ref.read(gitActionsControllerProvider).deleteBranches(
        context,
        repo,
        [
          BranchDeleteRequest(
            'feature',
            sha: tip,
            lostCommits: 1,
            forceBranch: true,
          ),
        ],
      ),
    );
    await until(tester, find.text('branches: master'));

    await restore(tester, 'Delete feature');

    await until(tester, find.text('branches: feature master'));
    expect(await tester.runAsync(() => sha(repo.path, 'feature')), tip);
    await tester.pumpAndSettle();
    await tester.tap(find.text('open'));
    await until(tester, find.text('Undo Delete feature'));
  });

  testWidgets('a refused restore is copied to a new folder instead', (
    tester,
  ) async {
    await pumpApp(tester);
    write(repo.path, 'file_0.txt', 'my edit\n');
    await discard(tester);
    write(repo.path, 'file_0.txt', 'newer edit\n');

    await restore(tester, 'Discard file_0.txt');
    await until(tester, find.textContaining('Nothing was restored'));
    expect(find.textContaining('file_0.txt.'), findsOneWidget);
    expect(read(repo.path, 'file_0.txt'), 'newer edit\n');

    final before = await tester.runAsync(() => stateOf(repo.path));
    await tester.tap(find.text('Copy to a new folder…').first);
    await until(tester, find.textContaining('New folder: '));

    final folder = copies.listSync().single.path;
    expect(find.textContaining(folder), findsOneWidget);
    expect(p.basename(folder), startsWith('gitopen-copy-'));
    expect(read(folder, 'file_0.txt'), 'my edit\n');
    expect(await tester.runAsync(() => stateOf(repo.path)), before);
  });
}
