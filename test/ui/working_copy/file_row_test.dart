import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/diff/build_patch_for_selection.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/operations/operations_notifier.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/diff/diff_hunk.dart';
import 'package:gitopen/domain/diff/diff_line.dart';
import 'package:gitopen/domain/diff/file_diff.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/domain/status/repo_status.dart';
import 'package:gitopen/domain/status/working_file_entry.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:gitopen/ui/working_copy/file_row.dart';
import 'package:gitopen/ui/working_copy/file_row_actions.dart';
import 'package:gitopen/ui/working_copy/state_badge.dart';
import 'package:gitopen/ui/working_copy/working_copy_providers.dart';

import '../../_helpers/hold_button.dart';
import '../../_helpers/operations.dart';
import '../../_helpers/restore_points.dart';

class _FakeWrite implements GitWriteOperations {
  final staged = <String>[];
  final unstaged = <String>[];
  final stagedPatches = <String>[];
  final unstagedPatches = <String>[];
  final discardedPatches = <String>[];
  bool failPatch = false;

  @override
  Future<GitResult<void>> stageFiles(RepoLocation r, List<String> paths) async {
    staged.addAll(paths);
    return const GitSuccess(null);
  }

  @override
  Future<GitResult<void>> unstageFiles(
    RepoLocation r,
    List<String> paths,
  ) async {
    unstaged.addAll(paths);
    return const GitSuccess(null);
  }

  @override
  Future<GitResult<void>> stagePatch(RepoLocation r, String unifiedDiff) async {
    stagedPatches.add(unifiedDiff);
    if (failPatch) {
      return const GitFailure(GitErrorKind.other, 'patch rejected');
    }
    return const GitSuccess(null);
  }

  @override
  Future<GitResult<void>> unstagePatch(
    RepoLocation r,
    String unifiedDiff,
  ) async {
    unstagedPatches.add(unifiedDiff);
    return const GitSuccess(null);
  }

  @override
  Future<GitResult<void>> discardPatch(
    RepoLocation r,
    String unifiedDiff,
  ) async {
    discardedPatches.add(unifiedDiff);
    return const GitSuccess(null);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} not faked');
}

const _stagedDiff = FileDiff(
  path: 'lib/app.dart',
  changeKind: FileChangeKind.modified,
  isBinary: false,
  linesAdded: 1,
  linesDeleted: 1,
  hunks: [
    DiffHunk(
      oldStart: 1,
      oldCount: 1,
      newStart: 1,
      newCount: 1,
      header: '@@ -1,1 +1,1 @@',
      lines: [
        DiffLine(kind: DiffLineKind.deletion, content: 'old', oldLine: 1),
        DiffLine(kind: DiffLineKind.addition, content: 'new', newLine: 1),
      ],
    ),
  ],
);

const _modified = WorkingFileEntry(
  path: 'lib/app.dart',
  indexState: WorkingFileState.unmodified,
  workingTreeState: WorkingFileState.modified,
);

const _secondHunk = DiffHunk(
  oldStart: 10,
  oldCount: 1,
  newStart: 10,
  newCount: 1,
  header: '@@ -10 +10 @@',
  lines: [
    DiffLine(kind: DiffLineKind.deletion, content: 'before', oldLine: 10),
    DiffLine(kind: DiffLineKind.addition, content: 'after', newLine: 10),
  ],
);

final _twoHunks = FileDiff(
  path: _stagedDiff.path,
  changeKind: FileChangeKind.modified,
  isBinary: false,
  linesAdded: 2,
  linesDeleted: 2,
  hunks: [..._stagedDiff.hunks, _secondHunk],
);

final _wholeTwoHunks = FileDiff(
  path: _stagedDiff.path,
  changeKind: FileChangeKind.modified,
  isBinary: false,
  linesAdded: 2,
  linesDeleted: 2,
  hunks: [
    DiffHunk(
      oldStart: 1,
      oldCount: 10,
      newStart: 1,
      newCount: 10,
      header: '@@ -1,10 +1,10 @@',
      lines: [
        ..._stagedDiff.hunks.single.lines,
        for (var i = 2; i < 10; i++)
          DiffLine(
            kind: DiffLineKind.context,
            content: 'context $i',
            oldLine: i,
            newLine: i,
          ),
        ..._secondHunk.lines,
      ],
    ),
  ],
);

Widget _host(_FakeWrite write, {required bool isStaged}) => ProviderScope(
  overrides: [
    gitWriteOperationsProvider.overrideWithValue(write),
    restorePointsProvider.overrideWithValue(FakeRestorePoints()),
  ],
  child: MaterialApp(
    theme: ThemeData(extensions: [AppPalette.dark()]),
    home: Scaffold(
      body: FileRow(
        repo: RepoLocation(RepoId.newId(), 'unused', 't'),
        entry: _modified,
        isStaged: isStaged,
      ),
    ),
  ),
);

void main() {
  testWidgets('discarding an inline hunk clears a different checked hunk', (
    tester,
  ) async {
    final repo = RepoLocation(RepoId.newId(), 'unused', 't');
    final write = _FakeWrite();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          gitWriteOperationsProvider.overrideWithValue(write),
          restorePointsProvider.overrideWithValue(FakeRestorePoints()),
          workingCopyPatchReaderProvider.overrideWithValue(
            (_, _, {required staged}) async => _wholeTwoHunks,
          ),
          unstagedFileDiffProvider(
            (repo, _twoHunks.path),
          ).overrideWith((ref) async => _twoHunks),
        ],
        child: MaterialApp(
          theme: ThemeData(extensions: [AppPalette.dark()]),
          home: Scaffold(
            body: FileRow(repo: repo, entry: _modified, isStaged: false),
          ),
        ),
      ),
    );
    await tester.tap(find.byIcon(Icons.chevron_right));
    await tester.pumpAndSettle();
    await tester.tap(find.text(_secondHunk.header));
    await tester.pumpAndSettle();
    expect(find.text('Stage selected hunks'), findsOneWidget);
    await tester.tap(find.byTooltip('Discard hunk 1'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await holdToConfirm(tester, 'Discard hunk');
    await tester.pumpAndSettle();
    expect(write.discardedPatches, hasLength(1));
    expect(find.text('Stage selected hunks'), findsNothing);
  });

  testWidgets('unstaging a rename passes both paths', (tester) async {
    final write = _FakeWrite();
    final repo = RepoLocation(RepoId.newId(), 'unused', 't');
    const renamed = WorkingFileEntry(
      path: 'new.dart',
      oldPath: 'old.dart',
      indexState: WorkingFileState.renamed,
      workingTreeState: WorkingFileState.unmodified,
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          gitWriteOperationsProvider.overrideWithValue(write),
          restorePointsProvider.overrideWithValue(FakeRestorePoints()),
        ],
        child: MaterialApp(
          theme: ThemeData(extensions: [AppPalette.dark()]),
          home: Scaffold(
            body: FileRow(repo: repo, entry: renamed, isStaged: true),
          ),
        ),
      ),
    );
    await tester.tap(find.byIcon(Icons.check_box));
    await tester.pumpAndSettle();
    expect(write.unstaged, unorderedEquals(['old.dart', 'new.dart']));
  });

  testWidgets(
    'stage stays disabled through status refresh and ignores repeats',
    (
      tester,
    ) async {
      final write = _FakeWrite();
      final repo = RepoLocation(RepoId.newId(), 'unused', 't');
      final refreshed = Completer<RepoStatus>();
      var loads = 0;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            gitWriteOperationsProvider.overrideWithValue(write),
            restorePointsProvider.overrideWithValue(FakeRestorePoints()),
            repoStatusProvider(repo).overrideWith((ref) {
              loads++;
              if (loads > 1) return refreshed.future;
              return Future.value(
                const RepoStatus(
                  isDetached: false,
                  isBare: false,
                  entries: [_modified],
                ),
              );
            }),
          ],
          child: MaterialApp(
            theme: ThemeData(extensions: [AppPalette.dark()]),
            home: Scaffold(
              body: Consumer(
                builder: (context, ref, _) {
                  ref.watch(repoStatusProvider(repo));
                  return FileRow(repo: repo, entry: _modified, isStaged: false);
                },
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.tap(find.byIcon(Icons.check_box_outline_blank));
      await tester.pump();
      expect(write.staged, ['lib/app.dart']);
      await tester.tap(find.byIcon(Icons.check_box_outline_blank));
      await tester.pump();
      expect(write.staged, ['lib/app.dart']);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      refreshed.complete(
        const RepoStatus(
          isDetached: false,
          isBare: false,
          entries: [],
        ),
      );
      await tester.pump();
      expect(find.byType(LinearProgressIndicator), findsNothing);
    },
  );

  testWidgets('a failed patch for lines in two hunks reports the error', (
    tester,
  ) async {
    final write = _FakeWrite()..failPatch = true;
    final repo = RepoLocation(RepoId.newId(), 'unused', 't');
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          gitWriteOperationsProvider.overrideWithValue(write),
          restorePointsProvider.overrideWithValue(FakeRestorePoints()),
          workingCopyPatchReaderProvider.overrideWithValue(
            (_, _, {required staged}) async => _wholeTwoHunks,
          ),
          operationsProvider.overrideWith(
            (ref) => OperationsNotifier(InMemoryActivityLog()),
          ),
        ],
        child: MaterialApp(
          theme: ThemeData(extensions: [AppPalette.dark()]),
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) => TextButton(
                onPressed: () => FileRowActions(ref).applySelection(
                  context,
                  repo,
                  _twoHunks,
                  {_stagedDiff.hunks.single.lines[1], _secondHunk.lines[1]},
                  PatchAction.stage,
                  byLines: true,
                ),
                child: const Text('Stage selected lines'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Stage selected lines'));
    await tester.pump();

    expect(write.stagedPatches, hasLength(1));
    expect(write.stagedPatches.single, contains('+new\n'));
    expect(write.stagedPatches.single, contains('+after\n'));
    final container = ProviderScope.containerOf(
      tester.element(find.text('Stage selected lines')),
    );
    expect(
      container.read(operationsProvider).last.errorMessage,
      'Stage failed: patch rejected',
    );
  });

  for (final action in PatchAction.values) {
    testWidgets('${action.label} refuses a stale selection and refreshes', (
      tester,
    ) async {
      final write = _FakeWrite();
      final repo = RepoLocation(RepoId.newId(), 'unused', 't');
      const status = RepoStatus(
        isDetached: false,
        isBare: false,
        entries: [_modified],
      );
      var loads = 0;
      var reads = 0;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            gitWriteOperationsProvider.overrideWithValue(write),
            restorePointsProvider.overrideWithValue(FakeRestorePoints()),
            operationsProvider.overrideWith(
              (ref) => OperationsNotifier(InMemoryActivityLog()),
            ),
            repoStatusProvider(repo).overrideWith((ref) async {
              loads++;
              return status;
            }),
            workingCopyPatchReaderProvider.overrideWithValue(
              (_, _, {required staged}) async {
                expect(staged, action == PatchAction.unstage);
                reads++;
                if (action == PatchAction.stage && reads == 1) {
                  return _wholeTwoHunks;
                }
                return _stagedDiff;
              },
            ),
          ],
          child: MaterialApp(
            theme: ThemeData(extensions: [AppPalette.dark()]),
            home: Scaffold(
              body: Consumer(
                builder: (context, ref, _) {
                  ref.watch(repoStatusProvider(repo));
                  return TextButton(
                    onPressed: () => FileRowActions(ref).applySelection(
                      context,
                      repo,
                      _twoHunks,
                      {_secondHunk.lines.last},
                      action,
                    ),
                    child: const Text('Apply selection'),
                  );
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Apply selection'));
      await tester.pumpAndSettle();
      if (action == PatchAction.discard) {
        await holdToConfirm(tester, 'Discard');
        await tester.pumpAndSettle();
      }
      expect(write.stagedPatches, isEmpty);
      expect(write.unstagedPatches, isEmpty);
      expect(write.discardedPatches, isEmpty);
      expect(loads, 2);
      final container = ProviderScope.containerOf(
        tester.element(find.text('Apply selection')),
      );
      expect(
        container.read(operationsProvider).last.errorMessage,
        '${action.label} failed: $patchReviewMessage',
      );
    });
  }

  for (final (kind, content) in [
    (FileChangeKind.typeChanged, 'new'),
    (FileChangeKind.modified, '\uFFFD'),
  ]) {
    testWidgets(
      'shows only file actions for unsupported hunks ($kind/$content)',
      (
        tester,
      ) async {
        final repo = RepoLocation(RepoId.newId(), 'unused', 't');
        final write = _FakeWrite();
        final diff = FileDiff(
          path: _modified.path,
          changeKind: kind,
          isBinary: false,
          linesAdded: 1,
          linesDeleted: 0,
          hunks: [
            DiffHunk(
              oldStart: 0,
              oldCount: 0,
              newStart: 1,
              newCount: 1,
              header: '@@ -0,0 +1 @@',
              lines: [
                DiffLine(
                  kind: DiffLineKind.addition,
                  content: content,
                  newLine: 1,
                ),
              ],
            ),
          ],
        );
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              gitWriteOperationsProvider.overrideWithValue(write),
              restorePointsProvider.overrideWithValue(FakeRestorePoints()),
              unstagedFileDiffProvider(
                (repo, diff.path),
              ).overrideWith((ref) async => diff),
            ],
            child: MaterialApp(
              theme: ThemeData(extensions: [AppPalette.dark()]),
              home: Scaffold(
                body: FileRow(repo: repo, entry: _modified, isStaged: false),
              ),
            ),
          ),
        );
        await tester.tap(find.byIcon(Icons.chevron_right));
        await tester.pumpAndSettle();
        expect(find.text(diff.hunks.single.header), findsOneWidget);
        expect(find.byTooltip('Select hunk 1'), findsNothing);
        expect(find.byTooltip('Select addition line'), findsNothing);
        expect(find.byTooltip('Discard hunk 1'), findsNothing);
        expect(find.byTooltip('Stash hunk 1'), findsNothing);
        await tester.tap(find.byIcon(Icons.check_box_outline_blank));
        await tester.pumpAndSettle();
        expect(write.staged, [diff.path]);
      },
    );
  }

  for (final state in [WorkingFileState.added, WorkingFileState.deleted]) {
    testWidgets('$state has a preview and allows only file actions', (
      tester,
    ) async {
      final write = _FakeWrite();
      final repo = RepoLocation(RepoId.newId(), 'unused', 't');
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            gitWriteOperationsProvider.overrideWithValue(write),
            restorePointsProvider.overrideWithValue(FakeRestorePoints()),
            stagedFileDiffProvider(
              (repo, 'file.txt'),
            ).overrideWith((_) async => _twoHunks),
          ],
          child: MaterialApp(
            theme: ThemeData(extensions: [AppPalette.dark()]),
            home: Scaffold(
              body: FileRow(
                repo: repo,
                entry: WorkingFileEntry(
                  path: 'file.txt',
                  indexState: state,
                  workingTreeState: WorkingFileState.unmodified,
                ),
                isStaged: true,
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byIcon(Icons.chevron_right));
      await tester.pumpAndSettle();
      expect(find.text(_twoHunks.hunks.first.header), findsOneWidget);
      expect(find.byTooltip('Select hunk 1'), findsNothing);
      expect(find.byTooltip('Unstage hunk 1'), findsNothing);
      expect(find.byTooltip('Select addition line'), findsNothing);
      await tester.tap(find.byIcon(Icons.check_box));
      await tester.pumpAndSettle();
      expect(write.unstaged, ['file.txt']);
    });
  }

  for (final (name, palette) in [
    ('dark', AppPalette.dark()),
    ('light', AppPalette.light()),
  ]) {
    testWidgets('$name narrow row stages checked hunks and lines together', (
      tester,
    ) async {
      final repo = RepoLocation(RepoId.newId(), 'unused', 't');
      final write = _FakeWrite();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            gitWriteOperationsProvider.overrideWithValue(write),
            restorePointsProvider.overrideWithValue(FakeRestorePoints()),
            workingCopyPatchReaderProvider.overrideWithValue(
              (_, _, {required staged}) async => _wholeTwoHunks,
            ),
            unstagedFileDiffProvider(
              (repo, _twoHunks.path),
            ).overrideWith((ref) async => _twoHunks),
          ],
          child: MaterialApp(
            theme: ThemeData(extensions: [palette]),
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 360,
                  child: MediaQuery(
                    data: const MediaQueryData(
                      textScaler: TextScaler.linear(1.3),
                    ),
                    child: FileRow(
                      repo: repo,
                      entry: _modified,
                      isStaged: false,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byIcon(Icons.chevron_right));
      await tester.pumpAndSettle();
      await tester.tap(find.text(_stagedDiff.hunks.single.header));
      await tester.pumpAndSettle();
      await tester.tap(find.text('after'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Stage selected lines'));
      await tester.pumpAndSettle();
      final patch = write.stagedPatches.single;
      expect(patch, contains('-old\n+new\n'));
      expect(patch, contains(' before\n+after\n'));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('renders the path and the expand chevron for unstaged rows', (
    tester,
  ) async {
    await tester.pumpWidget(_host(_FakeWrite(), isStaged: false));
    expect(find.text('lib/app.dart'), findsOneWidget);
    expect(find.byIcon(Icons.chevron_right), findsOneWidget);
    expect(find.byIcon(Icons.check_box_outline_blank), findsOneWidget);
  });

  testWidgets('checkbox stages the file on an unstaged row', (tester) async {
    final write = _FakeWrite();
    await tester.pumpWidget(_host(write, isStaged: false));
    await tester.tap(find.byIcon(Icons.check_box_outline_blank));
    await tester.pumpAndSettle();
    expect(write.staged, ['lib/app.dart']);
    expect(write.unstaged, isEmpty);
  });

  testWidgets('checkbox unstages the file on a staged row', (tester) async {
    final write = _FakeWrite();
    await tester.pumpWidget(_host(write, isStaged: true));
    // Staged rows show a filled checkbox and no expand chevron.
    expect(find.byIcon(Icons.chevron_right), findsNothing);
    await tester.tap(find.byIcon(Icons.check_box));
    await tester.pumpAndSettle();
    expect(write.unstaged, ['lib/app.dart']);
    expect(write.staged, isEmpty);
  });

  testWidgets('discard action keeps its tooltip and button semantics', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(extensions: [AppPalette.dark()]),
        home: Scaffold(
          body: DiscardIconButton(isSelected: false, onPressed: () {}),
        ),
      ),
    );

    expect(find.byTooltip('Discard changes'), findsOneWidget);
    final semantics = tester.getSemantics(
      find.bySemanticsLabel('Discard changes'),
    );
    expect(semantics.flagsCollection.isButton, isTrue);
  });

  testWidgets('staged row expands and unstages a hunk via the inline action', (
    tester,
  ) async {
    final write = _FakeWrite();
    final repo = RepoLocation(RepoId.newId(), 'unused', 't');
    const stagedEntry = WorkingFileEntry(
      path: 'lib/app.dart',
      indexState: WorkingFileState.modified,
      workingTreeState: WorkingFileState.unmodified,
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          gitWriteOperationsProvider.overrideWithValue(write),
          restorePointsProvider.overrideWithValue(FakeRestorePoints()),
          workingCopyPatchReaderProvider.overrideWithValue(
            (_, _, {required staged}) async => _stagedDiff,
          ),
          stagedFileDiffProvider(
            (repo, 'lib/app.dart'),
          ).overrideWith((ref) async => _stagedDiff),
        ],
        child: MaterialApp(
          theme: ThemeData(extensions: [AppPalette.dark()]),
          home: Scaffold(
            body: FileRow(repo: repo, entry: stagedEntry, isStaged: true),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // A staged, modified row is now expandable.
    expect(find.byIcon(Icons.chevron_right), findsOneWidget);
    await tester.tap(find.byIcon(Icons.chevron_right));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Unstage hunk 1'));
    await tester.pumpAndSettle();

    expect(write.unstagedPatches, hasLength(1));
    expect(write.unstagedPatches.single, contains('-old'));
    expect(write.unstaged, isEmpty); // whole-file unstage was NOT used
  });

  testWidgets('unstaged row offers Stage and Discard for a selected hunk', (
    tester,
  ) async {
    final write = _FakeWrite();
    final repo = RepoLocation(RepoId.newId(), 'unused', 't');
    const entry = WorkingFileEntry(
      path: 'lib/app.dart',
      indexState: WorkingFileState.unmodified,
      workingTreeState: WorkingFileState.modified,
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          gitWriteOperationsProvider.overrideWithValue(write),
          restorePointsProvider.overrideWithValue(FakeRestorePoints()),
          unstagedFileDiffProvider(
            (repo, 'lib/app.dart'),
          ).overrideWith((ref) async => _stagedDiff),
        ],
        child: MaterialApp(
          theme: ThemeData(extensions: [AppPalette.dark()]),
          home: Scaffold(
            body: FileRow(repo: repo, entry: entry, isStaged: false),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.chevron_right));
    await tester.pumpAndSettle();
    // Tapping the hunk header selects the whole hunk.
    await tester.tap(find.text('@@ -1,1 +1,1 @@'));
    await tester.pumpAndSettle();

    expect(find.text('Stage selected hunks'), findsOneWidget);
    expect(find.text('Discard selected hunks'), findsOneWidget);
  });
}
