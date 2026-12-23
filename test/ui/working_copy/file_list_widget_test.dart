import 'dart:async';
import 'dart:ui' show Tristate;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/settings/app_settings_notifier.dart';
import 'package:gitopen/application/settings/settings_store.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/domain/status/working_file_entry.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:gitopen/ui/working_copy/file_list.dart';
import 'package:gitopen/ui/working_copy/file_row.dart';
import 'package:gitopen/ui/working_copy/working_copy_providers.dart';

/// FileList watches [appSettingsProvider]; the default chain would build
/// the real drift database, so tests always override it with this store.
final class _FakeSettingsStore implements SettingsStore {
  _FakeSettingsStore({this.seed = const {}});
  final Map<String, dynamic> seed;

  @override
  Future<Map<String, dynamic>> readAll() async => seed;

  @override
  Future<void> put(String key, dynamic value) async {}
}

Widget _host(
  Widget child, {
  Map<String, dynamic> settings = const {},
  GitWriteOperations? write,
  GitReadOperations? read,
  double width = 520,
}) {
  return ProviderScope(
    overrides: [
      appSettingsProvider.overrideWith(
        (ref) => AppSettingsNotifier(_FakeSettingsStore(seed: settings)),
      ),
      if (write != null) gitWriteOperationsProvider.overrideWithValue(write),
      if (read != null) gitReadOperationsProvider.overrideWithValue(read),
    ],
    child: MaterialApp(
      theme: ThemeData(extensions: [AppPalette.dark()]),
      home: Scaffold(
        body: SizedBox(width: width, height: 360, child: child),
      ),
    ),
  );
}

void main() {
  testWidgets('Unstage all sends both sides of a staged rename', (
    tester,
  ) async {
    final repo = RepoLocation(RepoId.newId(), 'unused', 'repo');
    final write = _FailingWrite();
    const renamed = WorkingFileEntry(
      path: 'new.txt',
      oldPath: 'old.txt',
      indexState: WorkingFileState.renamed,
      workingTreeState: WorkingFileState.unmodified,
    );
    await tester.pumpWidget(
      _host(
        FileList(repo: repo, unstaged: const [], staged: const [renamed]),
        write: write,
      ),
    );
    await tester.tap(find.text('Unstage all'));
    await tester.pumpAndSettle();
    expect(write.unstaged, unorderedEquals(['old.txt', 'new.txt']));
  });

  testWidgets('stage all reports failure and disables repeat submission', (
    tester,
  ) async {
    final repo = RepoLocation(RepoId.newId(), 'unused', 'repo');
    final write = _FailingWrite();
    const entry = WorkingFileEntry(
      path: 'a.txt',
      indexState: WorkingFileState.unmodified,
      workingTreeState: WorkingFileState.modified,
    );
    await tester.pumpWidget(
      _host(
        FileList(repo: repo, unstaged: const [entry], staged: const []),
        write: write,
      ),
    );

    await tester.tap(find.text('Stage all'));
    await tester.pump();
    expect(
      tester
          .widget<AppButton>(find.widgetWithText(AppButton, 'Stage all'))
          .onPressed,
      isNull,
    );
    expect(write.calls, 1);
    write.finish();
    await tester.pump();
    final container = ProviderScope.containerOf(
      tester.element(find.text('Stage all')),
    );
    expect(
      container.read(operationsProvider).last.errorMessage,
      'Stage failed: locked index',
    );
    expect(write.calls, 1);
  });

  testWidgets('staging asks about the markers of files in conflict only', (
    tester,
  ) async {
    final repo = RepoLocation(RepoId.newId(), 'unused', 'repo');
    final write = _FailingWrite();
    final read = _MarkersRead();
    // A file with markers as text, and one in conflict.
    const normal = WorkingFileEntry(
      path: 'notes.md',
      indexState: WorkingFileState.unmodified,
      workingTreeState: WorkingFileState.modified,
    );
    const conflicted = WorkingFileEntry(
      path: 'a.txt',
      indexState: WorkingFileState.unmodified,
      workingTreeState: WorkingFileState.conflicted,
      unmerged: UnmergedKind.bothModified,
    );
    Future<void> show(List<WorkingFileEntry> unstaged) => tester.pumpWidget(
      _host(
        FileList(repo: repo, unstaged: unstaged, staged: const []),
        write: write,
        read: read,
      ),
    );
    // The row shows a spinner while it asks, which never settles.
    Future<void> settle() async {
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
    }

    await show([normal, conflicted]);
    for (final target in [
      find.text('Stage all'),
      find.byIcon(Icons.check_box_outline_blank).last,
    ]) {
      await tester.tap(target);
      await settle();
      expect(read.asked, ['a.txt']);
      expect(find.textContaining('a.txt: 3 conflict markers'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await settle();
      expect(write.calls, 0);
    }

    // Nothing is left: no question.
    read.left = 0;
    await tester.tap(find.byIcon(Icons.check_box_outline_blank).last);
    await tester.pump();
    expect(find.text('Cancel'), findsNothing);
    expect(write.calls, 1);
    write.finish();
    await settle();

    read.asked = const [];
    await tester.tap(find.byIcon(Icons.check_box_outline_blank).first);
    await tester.pump();
    expect(read.asked, isEmpty);
    expect(write.calls, 2);
  });

  testWidgets('FileList renders staged and unstaged rows with semantics', (
    tester,
  ) async {
    final repo = RepoLocation(RepoId.newId(), 'unused', 'repo');
    const unstaged = WorkingFileEntry(
      path: 'lib/app.dart',
      indexState: WorkingFileState.unmodified,
      workingTreeState: WorkingFileState.modified,
    );
    const staged = WorkingFileEntry(
      path: 'README.md',
      indexState: WorkingFileState.added,
      workingTreeState: WorkingFileState.unmodified,
    );
    final semantics = tester.ensureSemantics();

    await tester.pumpWidget(
      _host(
        Column(
          children: [
            Expanded(
              child: FileList(
                repo: repo,
                unstaged: const [unstaged],
                staged: const [staged],
              ),
            ),
            Consumer(
              builder: (_, ref, _) {
                final selected = ref.watch(selectedFileProvider);
                return Text('selected:${selected?.path ?? 'none'}');
              },
            ),
          ],
        ),
      ),
    );

    expect(find.text('Unstaged (1)'), findsOneWidget);
    expect(find.text('Staged (1)'), findsOneWidget);
    expect(find.text('lib/app.dart'), findsOneWidget);
    expect(find.text('README.md'), findsOneWidget);
    final unstagedNode = tester.getSemantics(
      find.bySemanticsLabel('Unstaged modified file lib/app.dart'),
    );
    final stagedNode = tester.getSemantics(
      find.bySemanticsLabel('Staged added file README.md'),
    );
    expect(unstagedNode.flagsCollection.isButton, isTrue);
    expect(stagedNode.flagsCollection.isButton, isTrue);

    await tester.tap(find.text('lib/app.dart'));
    await tester.pump();

    expect(find.text('selected:lib/app.dart'), findsOneWidget);
    final selectedNode = tester.getSemantics(
      find.bySemanticsLabel('Unstaged modified file lib/app.dart'),
    );
    expect(selectedNode.flagsCollection.isButton, isTrue);
    expect(selectedNode.flagsCollection.isSelected, Tristate.isTrue);
    semantics.dispose();
  });

  testWidgets('tree mode folds paths and collapses folders', (tester) async {
    final repo = RepoLocation(RepoId.newId(), 'unused', 'repo');
    const a = WorkingFileEntry(
      path: 'src/app/a.dart',
      indexState: WorkingFileState.unmodified,
      workingTreeState: WorkingFileState.modified,
    );
    const b = WorkingFileEntry(
      path: 'src/app/b.dart',
      indexState: WorkingFileState.unmodified,
      workingTreeState: WorkingFileState.modified,
    );
    await tester.pumpWidget(
      _host(
        FileList(repo: repo, unstaged: const [a, b], staged: const []),
        settings: const {'file_lists_as_tree': true},
      ),
    );
    await tester.pumpAndSettle(); // settings _load

    // Compressed chain folder + leaf names (not full paths).
    expect(find.text('src/app'), findsOneWidget);
    expect(find.text('a.dart'), findsOneWidget);
    expect(find.text('src/app/a.dart'), findsNothing);

    // Collapsing the folder hides its leaves.
    await tester.tap(find.text('src/app'));
    await tester.pump();
    expect(find.text('a.dart'), findsNothing);
    expect(find.text('b.dart'), findsNothing);
  });

  testWidgets('2000 changed files build only visible rows', (tester) async {
    final repo = RepoLocation(RepoId.newId(), 'unused', 'repo');
    final unstaged = List.generate(
      1000,
      (i) => WorkingFileEntry(
        path: 'unstaged/$i.txt',
        indexState: WorkingFileState.unmodified,
        workingTreeState: WorkingFileState.modified,
      ),
    );
    final staged = List.generate(
      1000,
      (i) => WorkingFileEntry(
        path: 'staged/$i.txt',
        indexState: WorkingFileState.added,
        workingTreeState: WorkingFileState.unmodified,
      ),
    );
    await tester.pumpWidget(
      _host(
        FileList(repo: repo, unstaged: unstaged, staged: staged),
        width: 700,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Unstaged (1000)'), findsOneWidget);
    expect(
      tester.widget<ListView>(find.byType(ListView)).childrenDelegate,
      isA<SliverChildBuilderDelegate>(),
    );
    expect(find.byType(FileRow).evaluate().length, lessThan(50));
  });
}

final class _MarkersRead implements GitReadOperations {
  List<String> asked = const [];
  int left = 3;

  @override
  Future<Map<String, int?>> conflictMarkersLeft(
    RepoLocation repo,
    List<String> paths,
  ) async {
    asked = paths;
    return {for (final path in paths) path: left};
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} not faked');
}

final class _FailingWrite implements GitWriteOperations {
  final _done = Completer<GitResult<void>>();
  int calls = 0;
  final unstaged = <String>[];

  void finish() => _done.complete(
    const GitFailure(GitErrorKind.other, 'locked index'),
  );

  @override
  Future<GitResult<void>> stageFiles(RepoLocation repo, List<String> paths) {
    calls++;
    return _done.future;
  }

  @override
  Future<GitResult<void>> unstageFiles(
    RepoLocation repo,
    List<String> paths,
  ) async {
    unstaged.addAll(paths);
    return const GitSuccess(null);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} not faked');
}
