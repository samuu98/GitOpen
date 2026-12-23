import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/domain/status/repo_status.dart';
import 'package:gitopen/domain/status/working_file_entry.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:gitopen/ui/toolbar/stash_dropdown.dart';
import 'package:gitopen/ui/working_copy/file_row_actions.dart';
import 'package:gitopen/ui/working_copy/working_copy_providers.dart';

import '../../_helpers/diff_view_harness.dart';

const _entry = WorkingFileEntry(
  path: 'file.txt',
  indexState: WorkingFileState.unmodified,
  workingTreeState: WorkingFileState.modified,
);

class _RecordingWrite implements GitWriteOperations {
  final stashes = <(String, List<String>)>[];

  @override
  Future<GitResult<void>> stashSave(
    RepoLocation repo,
    String message, {
    bool includeUntracked = false,
    bool stagedOnly = false,
    List<String> paths = const [],
  }) async {
    stashes.add((message, paths));
    return const GitSuccess(null);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

void main() {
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
        container
          ..listen(selectedFileProvider, (_, _) {})
          ..listen(workingCopyStatusProvider(repo), (_, _) {});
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
          container.read(selectedFileProvider.notifier).state = (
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
              find.text(allFiles ? 'Stash changes…' : 'Stash selected file…'),
            );
          } else {
            await tester.tap(find.text('Stash file'));
          }
          await tester.pumpAndSettle();
        }

        await openPrompt();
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
      },
    );
  }
}
