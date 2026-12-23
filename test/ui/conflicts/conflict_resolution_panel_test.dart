import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/git/repo_state_provider.dart';
import 'package:gitopen/application/git/stopped_operation.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/domain/status/repo_status.dart';
import 'package:gitopen/domain/status/working_file_entry.dart';
import 'package:gitopen/ui/conflicts/conflict_resolution_panel.dart';
import 'package:gitopen/ui/conflicts/operation_banner.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

import '../../_helpers/restore_points.dart';
import '../../_helpers/screenshot.dart';

const _conflictText = '<<<<<<< HEAD\n'
    'ours\n'
    '=======\n'
    'theirs\n'
    '>>>>>>> feature\n';

/// Read port that reports the given paths as conflicted and serves canned
/// working-tree content, keeping the panel off the `git` CLI and off disk.
class _FakeRead implements GitReadOperations {
  _FakeRead(this.conflictedPaths, this.fileContent);
  List<String> conflictedPaths;
  final String fileContent;
  UnmergedKind kind = UnmergedKind.bothModified;
  bool submodule = false;
  bool edited = false;
  Map<String, int?> markers = const {};
  int statusReads = 0;
  StoppedOperation stopped = StoppedOperation(
    op: InProgressOp.merge,
    commit: CommitSha('c' * 40),
    subject: 'Fix it',
    name: 'topic',
  );

  @override
  Future<StoppedOperation> getStoppedOperation(
    RepoLocation repo,
    InProgressOp op,
  ) async => stopped;

  @override
  Future<bool> isConflictEdited(RepoLocation repo, String path) async => edited;

  @override
  Future<int> conflictMarkerSize(RepoLocation repo, String path) async => 7;

  @override
  Future<Map<String, int?>> conflictMarkersLeft(
    RepoLocation repo,
    List<String> paths,
  ) async => {
    for (final path in paths)
      path: markers.containsKey(path) ? markers[path] : 0,
  };

  @override
  Future<RepoStatus> getStatus(RepoLocation repo) async {
    statusReads++;
    return RepoStatus(
      isDetached: false,
      isBare: false,
      currentBranch: 'main',
      entries: [
        for (final p in conflictedPaths)
          WorkingFileEntry(
            path: p,
            indexState: WorkingFileState.unmodified,
            workingTreeState: WorkingFileState.conflicted,
            unmerged: kind,
            isSubmodule: submodule,
          ),
      ],
    );
  }

  @override
  Future<Uint8List?> readWorkingFile(
    RepoLocation repo,
    String relativePath,
  ) async => utf8.encode(fileContent);

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} is not faked');
}

/// Records what the panel asks for.
class _FakeWrite implements GitWriteOperations {
  final calls = <String>[];

  Future<GitResult<void>> _call(String name) async {
    calls.add(name);
    return const GitSuccess(null);
  }

  @override
  Future<GitResult<void>> takeConflictSide(
    RepoLocation r,
    String path, {
    required bool ours,
  }) => _call('${ours ? 'ours' : 'theirs'} $path');

  @override
  Future<GitResult<void>> keepConflictedFile(RepoLocation r, String path) =>
      _call('keep $path');

  @override
  Future<GitResult<void>> stageFiles(RepoLocation r, List<String> paths) =>
      _call('add ${paths.join(' ')}');

  @override
  Future<GitResult<void>> mergeAbort(RepoLocation r) => _call('abort');

  @override
  Future<GitResult<List<String>?>> cherryPickSkip(RepoLocation r) async {
    calls.add('skip');
    return const GitSuccess(null);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} is not faked');
}

Widget _host(
  RepoLocation repo,
  _FakeRead read, {
  _FakeWrite? write,
  FakeRestorePoints? points,
  InProgressOp op = InProgressOp.merge,
  AppPalette? palette,
  bool banner = false,
}) {
  return ProviderScope(
    overrides: [
      repoStateProvider(repo).overrideWith((_) async => op),
      gitReadOperationsProvider.overrideWithValue(read),
      gitWriteOperationsProvider.overrideWithValue(write ?? _FakeWrite()),
      restorePointsProvider.overrideWithValue(points ?? FakeRestorePoints()),
    ],
    child: MaterialApp(
      theme: ThemeData(extensions: [palette ?? AppPalette.dark()]),
      home: Scaffold(
        body: banner
            ? OperationBanner(repo: repo)
            : SizedBox(
                width: 900,
                height: 600,
                child: ConflictResolutionPanel(repo: repo),
              ),
      ),
    ),
  );
}

Future<void> _pumpUntil(
  WidgetTester tester,
  Finder finder, {
  int maxFrames = 60,
}) async {
  for (var i = 0; i < maxFrames; i++) {
    await tester.pump(const Duration(milliseconds: 50));
    if (finder.evaluate().isNotEmpty) return;
  }
}

void main() {
  testWidgets('single conflict auto-expands to the inline 3-way editor',
      (tester) async {
    final repo = RepoLocation(RepoId.newId(), 'unused', 'repo');
    await tester.pumpWidget(
      _host(repo, _FakeRead(['lib/app.dart'], _conflictText)),
    );

    await _pumpUntil(tester, find.text('Merge in progress — 1 conflict'));
    expect(find.text('lib/app.dart'), findsOneWidget);

    // The lone conflict starts expanded, so the inline resolver — not just the
    // file row — is on screen.
    await _pumpUntil(tester, find.text('Use main'));
    expect(find.text('ours'), findsOneWidget);
    expect(find.text('theirs'), findsOneWidget);
    expect(find.text('Use main'), findsOneWidget);
    expect(find.text('Use topic'), findsOneWidget);
    expect(find.text('main (current branch)'), findsOneWidget);
    expect(find.text('topic (being merged)'), findsOneWidget);
  });

  testWidgets('multiple conflicts render collapsed cards', (tester) async {
    final repo = RepoLocation(RepoId.newId(), 'unused', 'repo');
    await tester.pumpWidget(
      _host(repo, _FakeRead(['a.dart', 'b.dart'], _conflictText)),
    );

    await _pumpUntil(tester, find.text('Merge in progress — 2 conflicts'));
    expect(find.text('a.dart'), findsOneWidget);
    expect(find.text('b.dart'), findsOneWidget);
    // Collapsed: no inline resolver content visible yet.
    expect(find.text('Use main'), findsNothing);
  });

  final repo = RepoLocation(RepoId.newId(), 'unused', 'repo');
  Finder button(String label) => find.widgetWithText(AppButton, label);
  final cancel = button('Cancel');

  /// Pumps until the panel or the banner of [read] is there.
  Future<void> show(
    WidgetTester tester,
    _FakeRead read, {
    _FakeWrite? write,
    FakeRestorePoints? points,
    InProgressOp op = InProgressOp.merge,
    bool banner = false,
  }) async {
    await tester.pumpWidget(
      _host(
        repo,
        read,
        write: write,
        points: points,
        op: op,
        banner: banner,
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('a side replaces a file as git left it, and asks for any other', (
    tester,
  ) async {
    final read = _FakeRead(['a.dart', 'b.dart'], _conflictText);
    final write = _FakeWrite();
    final points = FakeRestorePoints();
    await show(tester, read, write: write, points: points);
    await tester.tap(button('Take main').first);
    await tester.pumpAndSettle();
    expect(write.calls, ['ours a.dart']);
    expect(points.actions, isEmpty);

    read.edited = true;
    await tester.tap(button('Take topic').first);
    await tester.pumpAndSettle();
    expect(find.textContaining('version of topic replaces'), findsOneWidget);
    await tester.tap(cancel);
    await tester.pumpAndSettle();
    expect(write.calls, hasLength(1));

    await tester.tap(button('Take topic').first);
    await tester.pumpAndSettle();
    await tester.tap(button('Replace file'));
    await tester.pumpAndSettle();
    expect(write.calls.last, 'theirs a.dart');
    expect(points.actions, ['Resolve a.dart']);
  });

  testWidgets('Mark resolved says how many markers are left', (tester) async {
    final read = _FakeRead(['a.dart'], _conflictText)..markers = {'a.dart': 3};
    final write = _FakeWrite();
    await show(tester, read, write: write);
    await tester.tap(button('Mark resolved'));
    await tester.pumpAndSettle();
    expect(find.textContaining('a.dart: 3 conflict markers'), findsOneWidget);
    // Cancel has the focus.
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(cancel, findsNothing);
    expect(write.calls, isEmpty);

    read.markers = {};
    await tester.tap(button('Mark resolved'));
    await tester.pumpAndSettle();
    expect(write.calls, ['add a.dart']);
  });

  for (final (kind, text, delete) in [
    (UnmergedKind.deletedByUs, 'Deleted in main', 'ours'),
    (UnmergedKind.deletedByThem, 'Deleted in topic', 'theirs'),
    (UnmergedKind.addedByUs, 'Only main has a file', 'theirs'),
    (UnmergedKind.addedByThem, 'Only topic has a file', 'ours'),
    (UnmergedKind.bothDeleted, 'Deleted or renamed in both', 'theirs'),
  ]) {
    testWidgets('${kind.name}: the file is kept or deleted', (tester) async {
      final read = _FakeRead(['a.dart'], 'text\n')..kind = kind;
      final write = _FakeWrite();
      await show(tester, read, write: write);
      expect(find.textContaining(text), findsOneWidget);
      expect(button('Mark resolved'), findsNothing);
      await tester.tap(button('Keep file'));
      await tester.pumpAndSettle();
      await tester.tap(button('Delete file'));
      await tester.pumpAndSettle();
      expect(write.calls, ['keep a.dart', '$delete a.dart']);

      read.edited = true;
      await tester.tap(button('Delete file'));
      await tester.pumpAndSettle();
      expect(find.textContaining('deleted with your edits'), findsOneWidget);
      await tester.tap(cancel);
      await tester.pumpAndSettle();
      expect(write.calls, hasLength(2));
    });
  }

  testWidgets('a submodule says that its folder is not moved', (tester) async {
    await show(tester, _FakeRead(['sub'], '')..submodule = true);
    expect(find.textContaining('folder is not moved'), findsOneWidget);
    expect(find.text('Save resolution'), findsNothing);
  });

  testWidgets('without an operation there is nothing to continue or abort', (
    tester,
  ) async {
    await show(
      tester,
      _FakeRead(['a.dart'], _conflictText),
      op: InProgressOp.none,
    );
    expect(find.text('Changes to solve — 1 conflict'), findsOneWidget);
    expect(button('Continue'), findsNothing);
    expect(button('Abort'), findsNothing);
    // The labels git wrote.
    expect(button('Take HEAD'), findsOneWidget);
    expect(button('Take feature'), findsOneWidget);
  });

  testWidgets('abort says what is lost, then keeps a restore point', (
    tester,
  ) async {
    final read = _FakeRead(['a.dart'], _conflictText)
      ..stopped = const StoppedOperation(
        op: InProgressOp.merge,
        resolved: ['x.dart', 'y.dart'],
      );
    final write = _FakeWrite();
    final points = FakeRestorePoints()..uncovered = ['huge.bin'];
    await show(tester, read, write: write, points: points);
    expect(
      tester.widget<AppButton>(button('Continue')).onPressed,
      isNull,
      reason: 'a file is still in conflict',
    );
    await tester.tap(button('Abort'));
    await tester.pumpAndSettle();
    expect(find.text('Abort the merge?'), findsOneWidget);
    expect(
      find.textContaining(
        '2 files already resolved are lost: x.dart, y.dart.',
      ),
      findsOneWidget,
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(write.calls, isEmpty);

    await tester.tap(button('Abort'));
    await tester.pumpAndSettle();
    await tester.tap(button('Abort merge'));
    await tester.pumpAndSettle();
    // What the restore point cannot hold does not make it impossible.
    expect(find.textContaining('huge.bin'), findsOneWidget);
    await tester.tap(button('Continue').last);
    await tester.pumpAndSettle();
    expect(points.actions, ['Abort merge']);
    expect(points.completed, 1);
    expect(write.calls, ['abort']);
  });

  testWidgets('during a rebase no question promises an undo', (tester) async {
    final read = _FakeRead(['a.dart'], _conflictText)
      ..edited = true
      ..stopped = StoppedOperation(
        op: InProgressOp.rebase,
        commit: CommitSha('c' * 40),
        subject: 'Fix it',
        name: 'main',
        waiting: true,
      );
    await show(tester, read, op: InProgressOp.rebase);
    expect(find.text('Your commit (ccccccc Fix it)'), findsOneWidget);
    for (final label in ['Skip', 'Abort', 'Take your commit']) {
      await tester.tap(button(label));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('This cannot be undone.'),
        findsOneWidget,
        reason: label,
      );
      await tester.tap(cancel);
      await tester.pumpAndSettle();
    }
  });

  testWidgets('files resolved in a terminal leave the panel at the refresh', (
    tester,
  ) async {
    final read = _FakeRead(['a.dart', 'b.dart'], _conflictText);
    await show(tester, read);
    final reads = read.statusReads;
    read.conflictedPaths = ['b.dart'];
    ProviderScope.containerOf(
      tester.element(find.byType(ConflictResolutionPanel)),
    ).invalidate(repoStatusProvider(repo));
    await tester.pumpAndSettle();
    expect(find.text('a.dart'), findsNothing);
    expect(find.text('Merge in progress — 1 conflict'), findsOneWidget);
    expect(read.statusReads, reads + 1);
  });

  testWidgets('the banner carries the steps once nothing is in conflict', (
    tester,
  ) async {
    final read = _FakeRead([], '')
      ..stopped = StoppedOperation(
        op: InProgressOp.cherryPick,
        commit: CommitSha('c' * 40),
        subject: 'Fix it',
        waiting: true,
        empty: true,
        resolved: const ['x.dart'],
      );
    final write = _FakeWrite();
    final points = FakeRestorePoints();
    await show(
      tester,
      read,
      write: write,
      points: points,
      op: InProgressOp.cherryPick,
      banner: true,
    );
    expect(
      find.text(
        'Cherry-pick stopped at ccccccc Fix it: nothing is left to commit.',
      ),
      findsOneWidget,
    );
    expect(button('Continue'), findsNothing);
    expect(button('Commit it empty'), findsOneWidget);
    expect(button('Abort'), findsOneWidget);
    await tester.tap(button('Skip'));
    await tester.pumpAndSettle();
    expect(find.textContaining('ccccccc Fix it\nis left out'), findsOneWidget);
    expect(find.textContaining('x.dart'), findsOneWidget);
    await tester.tap(button('Skip commit'));
    await tester.pumpAndSettle();
    expect(points.actions, ['Skip ccccccc Fix it']);
    expect(write.calls, ['skip']);
  });

  testWidgets('the banner leaves the place to the panel', (tester) async {
    await show(tester, _FakeRead(['a.dart'], _conflictText), banner: true);
    expect(find.byType(AppButton), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await show(
      tester,
      _FakeRead([], ''),
      op: InProgressOp.none,
      banner: true,
    );
    expect(find.byType(AppButton), findsNothing);
  });

  setUpAll(loadAppFonts);

  for (final (theme, palette) in [
    ('dark', AppPalette.dark()),
    ('light', AppPalette.light()),
  ]) {
    testWidgets('fits a narrow window with large text, $theme', (tester) async {
      tester.view
        ..physicalSize = const Size(360, 640)
        ..devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.3;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final long = StoppedOperation(
        op: InProgressOp.rebase,
        commit: CommitSha('c' * 40),
        subject: 'A subject that is much longer than the window ' * 3,
        name: 'feature/a-branch-with-a-very-long-name-that-goes-on',
        waiting: true,
        empty: true,
      );
      for (final (paths, banner) in [
        (['lib/a/very/long/path/to/a/file/somewhere.dart'], false),
        (<String>[], true),
      ]) {
        await tester.pumpWidget(const SizedBox());
        await tester.pumpWidget(
          _host(
            repo,
            _FakeRead(paths, _conflictText)..stopped = long,
            op: InProgressOp.rebase,
            palette: palette,
            banner: banner,
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        for (final button in find.byType(AppButton).evaluate()) {
          final box = tester.getRect(find.byWidget(button.widget));
          expect(box.left >= 0 && box.right <= 360, isTrue, reason: '$box');
        }
      }
    });
  }
}
