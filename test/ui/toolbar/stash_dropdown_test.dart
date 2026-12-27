import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/git_actions_service.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/operations/operations_notifier.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/diff/diff_result.dart';
import 'package:gitopen/domain/refs/stash.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/domain/status/repo_status.dart';
import 'package:gitopen/domain/status/working_file_entry.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/git/git_actions_controller.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:gitopen/ui/toolbar/stash_dropdown.dart';
import 'package:gitopen/ui/working_copy/file_row_actions.dart';
import 'package:gitopen/ui/working_copy/working_copy_providers.dart';

import '../../_helpers/diff_view_harness.dart';
import '../../_helpers/hold_button.dart';
import '../../_helpers/operations.dart';

const _entry = WorkingFileEntry(
  path: 'file.txt',
  indexState: WorkingFileState.unmodified,
  workingTreeState: WorkingFileState.modified,
);

class _RecordingWrite implements GitWriteOperations {
  final stashes = <(String, List<String>)>[];
  final options = <(bool, bool)>[];

  @override
  Future<GitResult<void>> stashSave(
    RepoLocation repo,
    String message, {
    bool includeUntracked = false,
    bool stagedOnly = false,
    List<String> paths = const [],
  }) async {
    stashes.add((message, paths));
    options.add((includeUntracked, stagedOnly));
    return const GitSuccess(null);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

class _Stashes implements GitReadOperations {
  bool fails = false;
  List<Stash> left = [
    Stash(
      index: 0,
      sha: CommitSha('5' * 40),
      message: 'Half done',
      createdAt: DateTime(2026),
    ),
  ];

  @override
  Future<List<Stash>> getStashes(RepoLocation repo) async => fails
      ? throw const GitReadException(GitErrorKind.other, 'the disk is gone')
      : left;

  @override
  Future<DiffResult> getStashDiff(RepoLocation repo, CommitSha sha) async =>
      const DiffResult(files: []);

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

/// The drop works, and what comes after it cannot be read.
class _Drops implements GitActionsController {
  _Drops(this.read);
  final _Stashes read;

  @override
  Future<ActionResult> stashDrop(RepoLocation repo, Stash stash) async {
    read
      ..left = const []
      ..fails = true;
    return const ActionResult(ActionOutcome.success);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

void main() {
  testWidgets('counts new files and keeps the stash choices exclusive', (
    tester,
  ) async {
    final repo = testRepo();
    final write = _RecordingWrite();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          gitWriteOperationsProvider.overrideWithValue(write),
          repoStatusProvider(repo).overrideWith(
            (_) async => const RepoStatus(
              isDetached: false,
              isBare: false,
              entries: [
                _entry,
                WorkingFileEntry(
                  path: 'both',
                  indexState: WorkingFileState.modified,
                  workingTreeState: WorkingFileState.modified,
                ),
                WorkingFileEntry(
                  path: 'new/',
                  indexState: WorkingFileState.unmodified,
                  workingTreeState: WorkingFileState.untracked,
                ),
              ],
              untrackedFolders: {'new/': ['new/a', 'new/b']},
            ),
          ),
        ],
        child: MaterialApp(
          theme: ThemeData(extensions: [AppPalette.dark()]),
          home: Scaffold(body: StashDropdown(repo: repo)),
        ),
      ),
    );
    Future<void> tap(String label) async {
      await tester.tap(find.text(label).last);
      await tester.pumpAndSettle();
    }

    for (final option in [null, 'Include new files', 'Staged changes only']) {
      await tester.tap(find.byTooltip('Stash actions'));
      await tester.pumpAndSettle();
      await tap('Stash changes…');
      expect(find.textContaining('2 changed files and 2 new files'), findsOne);
      if (option != null) {
        await tap(option);
        expect(find.textContaining('2 new files stay'), findsOne);
        if (option == 'Staged changes only') {
          expect(find.textContaining('1 staged file'), findsOne);
        }
      }
      await tap('Stash');
    }
    expect(write.options, [(true, false), (false, false), (false, true)]);
  });

  for (final (source, toolbar, allFiles) in [
    ('row', false, false),
    ('menu selected file', true, false),
    ('menu all changes', true, true),
  ]) {
    testWidgets(
      '$source distinguishes Cancel from empty confirmation',
      (
        tester,
      ) async {
        final repo = testRepo();
        final write = _RecordingWrite();
        final container = ProviderContainer(
          overrides: [
            gitWriteOperationsProvider.overrideWithValue(write),
            repoStatusProvider(repo).overrideWith(
              (ref) async => const RepoStatus(
                isDetached: false,
                isBare: false,
                entries: [_entry],
              ),
            ),
          ],
        );
        addTearDown(container.dispose);
        // As the rail does while a repository is open.
        container.listen(workingCopyStatusProvider(repo), (_, _) {});
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: ThemeData(extensions: [AppPalette.dark()]),
              home: Scaffold(
                body: toolbar
                    ? StashDropdown(repo: repo)
                    : Consumer(
                        builder: (context, ref, _) => TextButton(
                          onPressed: () =>
                              FileRowActions(ref).stash(context, repo, _entry),
                          child: const Text('Stash file'),
                        ),
                      ),
              ),
            ),
          ),
        );
        if (toolbar && !allFiles) {
          container.read(selectedFileProvider(repo).notifier).state = (
            path: _entry.path,
            staged: false,
          );
        }
        await tester.pumpAndSettle();

        Future<void> openPrompt() async {
          if (toolbar) {
            await tester.tap(find.byTooltip('Stash actions'));
            await tester.pumpAndSettle();
            await tester.tap(
              find.text(
                allFiles ? 'Stash changes…' : 'Stash selected file (file.txt)…',
              ),
            );
          } else {
            await tester.tap(find.text('Stash file'));
          }
          await tester.pumpAndSettle();
        }

        await openPrompt();
        expect(find.text('Include new files'), findsNothing);
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(write.stashes, isEmpty);

        await openPrompt();
        await tester.tap(
          find.descendant(
            of: find.byType(AppDialog),
            matching: find.text(allFiles ? 'Stash' : 'OK'),
          ),
        );
        await tester.pumpAndSettle();
        expect(write.stashes, hasLength(1));
        expect(write.stashes.single.$1, isEmpty);
        expect(
          write.stashes.single.$2,
          allFiles ? const <String>[] : [_entry.path],
        );
        await openPrompt();
        await tester.enterText(find.byType(TextField), 'Draft');
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pumpAndSettle();
        expect(find.byType(AppDialog), findsNothing);
        expect(write.stashes.map((stash) => stash.$1), ['', 'Draft']);
      },
    );
  }

  group('View stashes', () {
    late _Stashes read;
    late ProviderContainer container;

    Future<void> view(WidgetTester tester) async {
      container = ProviderContainer(
        overrides: [
          gitReadOperationsProvider.overrideWithValue(read),
          gitActionsControllerProvider.overrideWithValue(_Drops(read)),
          operationsProvider.overrideWith(
            (ref) => OperationsNotifier(InMemoryActivityLog()),
          ),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: ThemeData(extensions: [AppPalette.dark()]),
            home: Scaffold(body: StashDropdown(repo: testRepo())),
          ),
        ),
      );
      await tester.tap(find.byTooltip('Stash actions'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('View stashes'));
      await tester.pumpAndSettle();
    }

    testWidgets('says why they cannot be read', (tester) async {
      read = _Stashes()..fails = true;
      await view(tester);
      expect(tester.takeException(), isNull);
      expect(find.byType(AppDialog), findsNothing);
      expect(
        container.read(operationsProvider).single.errorMessage,
        'Stash check failed: the disk is gone',
      );
    });

    testWidgets('never lists one that is gone', (tester) async {
      read = _Stashes();
      await view(tester);
      expect(find.textContaining('Half done'), findsOneWidget);
      await tester.tap(find.text('Drop'));
      await tester.pumpAndSettle();
      await holdToConfirm(tester, 'Drop');
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.textContaining('Half done'), findsNothing);
      expect(find.text('the disk is gone'), findsOneWidget);
      expect(find.text('No stashes.'), findsNothing);

      read.fails = false;
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(find.text('No stashes.'), findsOneWidget);
    });
  });
}
