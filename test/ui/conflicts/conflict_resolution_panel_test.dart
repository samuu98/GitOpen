import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/auth/auth_spec.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/git/repo_state_provider.dart';
import 'package:gitopen/application/git/restore_points.dart';
import 'package:gitopen/application/git/stopped_operation.dart';
import 'package:gitopen/application/operations/operations_notifier.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/domain/status/repo_status.dart';
import 'package:gitopen/domain/status/working_file_entry.dart';
import 'package:gitopen/ui/commit_graph/ref_sign.dart';
import 'package:gitopen/ui/conflicts/conflict_draft.dart';
import 'package:gitopen/ui/conflicts/conflict_resolution_panel.dart';
import 'package:gitopen/ui/conflicts/conflict_side_card.dart';
import 'package:gitopen/ui/conflicts/operation_banner.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

import '../../_helpers/operations.dart';
import '../../_helpers/restore_points.dart';
import '../../_helpers/screenshot.dart';

const _conflictText =
    '<<<<<<< HEAD\n'
    'ours\n'
    '=======\n'
    'theirs\n'
    '>>>>>>> feature\n';

/// Read port that reports the given paths as conflicted and serves canned
/// working-tree content, keeping the panel off the `git` CLI and off disk.
class _FakeRead implements GitReadOperations {
  _FakeRead(this.conflictedPaths, this.fileContent);
  List<String> conflictedPaths;
  String fileContent;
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
  Future<Uint8List?> readConflictSide(
    RepoLocation repo,
    String path, {
    required bool ours,
  }) async => null;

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
  Future<GitResult<void>> rebaseAbort(
    RepoLocation r, {
    OnRebaseEnded? onEnded,
  }) => _call('abort');

  @override
  Future<GitResult<List<String>?>> rebaseSkip(
    RepoLocation r, {
    OnRebaseEnded? onEnded,
    AuthSpec? auth,
  }) async {
    calls.add('skip');
    return const GitSuccess(null);
  }

  @override
  Future<GitResult<List<String>?>> rebaseContinue(
    RepoLocation r, {
    OnRebaseEnded? onEnded,
    AuthSpec? auth,
  }) async {
    calls.add('continue');
    return const GitSuccess(null);
  }

  @override
  Future<GitResult<CommitSha>> mergeContinue(
    RepoLocation r, {
    AuthSpec? auth,
  }) async {
    calls.add('continue');
    return GitSuccess(CommitSha('d' * 40));
  }

  @override
  Future<GitResult<bool>> writeWorkingFile(
    RepoLocation r,
    String relativePath,
    Uint8List content, {
    required Uint8List? expected,
  }) async {
    calls.add('write $relativePath ${utf8.decode(content).trim()}');
    return const GitSuccess(true);
  }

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
      conflictDraftsProvider.overrideWithValue(ConflictDrafts()),
      operationsProvider.overrideWith(
        (ref) => OperationsNotifier(InMemoryActivityLog()),
      ),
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

void main() {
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

  Finder side(int index) => find.descendant(
    of: find.byType(ConflictSideCard).at(index),
    matching: find.byType(AppButton),
  );

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  /// Chooses [label] in the menu of the file.
  Future<void> choose(WidgetTester tester, String label) async {
    await tap(tester, find.byTooltip('More for this file'));
    await tap(tester, find.text(label));
  }

  testWidgets('one conflict is on screen, with both sides by name', (
    tester,
  ) async {
    await show(tester, _FakeRead(['lib/app.dart'], _conflictText));
    expect(find.text('lib/app.dart'), findsOneWidget);
    expect(find.text('File 1 of 1, conflict 1 of 1'), findsOneWidget);
    expect(find.text('ours'), findsOneWidget);
    expect(find.text('theirs'), findsOneWidget);
    expect(find.widgetWithText(RefSign, 'main'), findsOneWidget);
    expect(find.widgetWithText(RefSign, 'topic'), findsOneWidget);
    expect(find.text('Skip for now'), findsNothing);
  });

  testWidgets('only complete results count, including edits and other files', (
    tester,
  ) async {
    await show(tester, _FakeRead(['a.dart', 'b.dart'], _conflictText));
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ConflictResolutionPanel)),
    );
    final count = container.listen(readyConflictCountProvider(repo), (_, _) {});
    addTearDown(count.close);
    expect(count.read(), 0);
    await tap(tester, side(0));
    expect(count.read(), 1);
    await tap(tester, find.text('Skip for now'));
    await tap(tester, side(1));
    expect(count.read(), 2);
    await tap(tester, side(1));
    expect(count.read(), 1);
    await tap(tester, find.text('Edit'));
    await tester.enterText(find.byType(TextField), 'new result');
    await tester.pumpAndSettle();
    expect(count.read(), 2);
    await tester.enterText(find.byType(TextField), '<<<<<<< HEAD');
    await tester.pumpAndSettle();
    expect(count.read(), 1);
  });

  testWidgets('several files come one at a time, and can be left for later', (
    tester,
  ) async {
    final write = _FakeWrite();
    await show(
      tester,
      _FakeRead(['a.dart', 'b.dart'], _conflictText),
      write: write,
    );
    expect(
      find.text('File 1 of 2, conflict 1 of 1'),
      findsOneWidget,
    );
    expect(find.text('a.dart'), findsOneWidget);
    expect(find.text('b.dart'), findsNothing);
    await tap(tester, side(0));

    await tap(tester, find.text('Skip for now'));
    expect(find.text('a.dart'), findsNothing);
    expect(find.text('b.dart'), findsOneWidget);
    expect(find.text('File 2 of 2, conflict 1 of 1'), findsOneWidget);
    expect(find.text('Kept'), findsNothing);
    expect(write.calls, isEmpty);

    // The list of the files, and what was chosen in the first.
    await tap(tester, find.text('b.dart'));
    await tap(tester, find.text('a.dart'));
    expect(find.text('Kept'), findsOneWidget);
    await tap(tester, button('Next conflict'));
    expect(write.calls, ['write a.dart ours', 'add a.dart']);
  });

  testWidgets('the files already solved still count', (tester) async {
    final read = _FakeRead(['b.dart', 'c.dart'], _conflictText)
      ..stopped = const StoppedOperation(
        op: InProgressOp.merge,
        resolved: ['a.dart'],
      );
    await show(tester, read, write: _FakeWrite());
    expect(find.text('File 2 of 3, conflict 1 of 1'), findsOneWidget);
  });

  testWidgets('the last file makes the merge go on', (tester) async {
    final write = _FakeWrite();
    await show(tester, _FakeRead(['a.dart'], _conflictText), write: write);
    expect(tester.widget<AppButton>(button('Continue')).onPressed, isNull);
    await tap(tester, side(1));
    await tap(tester, button('Continue'));
    expect(write.calls, ['write a.dart theirs', 'add a.dart', 'continue']);
  });

  testWidgets('nothing left to commit is for the user to decide', (
    tester,
  ) async {
    final read = _FakeRead(['a.dart'], _conflictText)
      ..stopped = StoppedOperation(
        op: InProgressOp.rebase,
        commit: CommitSha('c' * 40),
        subject: 'Fix it',
        waiting: true,
      );
    final write = _FakeWrite();
    await show(tester, read, write: write, op: InProgressOp.rebase);
    await tap(tester, side(0));
    read.stopped = StoppedOperation(
      op: InProgressOp.rebase,
      commit: CommitSha('c' * 40),
      subject: 'Fix it',
      waiting: true,
      empty: true,
    );
    final reads = read.statusReads;
    await tap(tester, button('Continue'));
    // No `rebase --continue`, which would drop the commit without a word.
    expect(write.calls, ['write a.dart ours', 'add a.dart']);
    expect(read.statusReads, reads + 1);
  });

  StoppedOperation next({bool empty = false}) => StoppedOperation(
    op: InProgressOp.rebase,
    commit: CommitSha('e' * 40),
    subject: 'The next one',
    waiting: true,
    empty: empty,
  );
  StoppedOperation asked() => StoppedOperation(
    op: InProgressOp.rebase,
    commit: CommitSha('c' * 40),
    subject: 'Fix it',
    waiting: true,
  );
  String? told(WidgetTester tester) => ProviderScope.containerOf(
    tester.element(find.byType(Scaffold)),
  ).read(operationsProvider).firstOrNull?.errorMessage;

  for (final empty in [false, true]) {
    testWidgets('the last file does not make another stop go on, '
        '${empty ? 'one with nothing to commit' : 'one to commit'}', (
      tester,
    ) async {
      final read = _FakeRead(['a.dart'], _conflictText)..stopped = asked();
      final write = _FakeWrite();
      await show(tester, read, write: write, op: InProgressOp.rebase);
      await tap(tester, side(0));
      read.stopped = next(empty: empty);
      await tap(tester, button('Continue'));
      expect(write.calls, ['write a.dart ours', 'add a.dart']);
      expect(told(tester), contains('eeeeeee The next one'));
      expect(find.textContaining('The next one'), findsWidgets);
    });
  }

  for (final label in ['Skip commit', 'Abort rebase']) {
    testWidgets('$label asks about one stop and does not touch another', (
      tester,
    ) async {
      final read = _FakeRead([], '')..stopped = asked();
      final write = _FakeWrite();
      final points = FakeRestorePoints();
      await show(
        tester,
        read,
        write: write,
        points: points,
        op: InProgressOp.rebase,
        banner: true,
      );
      await tap(tester, button(label));
      read.stopped = next();
      await tap(tester, button(label).last);
      expect(write.calls, isEmpty);
      expect(points.actions, isEmpty);
      expect(told(tester), contains('eeeeeee The next one'));
      expect(
        find.textContaining('stopped at eeeeeee The next one'),
        findsOneWidget,
      );
    });
  }

  testWidgets('a side replaces a file as git left it, and asks for any other', (
    tester,
  ) async {
    final read = _FakeRead(['a.dart', 'b.dart'], _conflictText);
    final write = _FakeWrite();
    final points = FakeRestorePoints();
    await show(tester, read, write: write, points: points);
    await choose(tester, 'Take all of main');
    expect(write.calls, ['ours a.dart']);
    expect(points.actions, isEmpty);

    read.edited = true;
    await choose(tester, 'Take all of topic');
    expect(find.textContaining('version of topic replaces'), findsOneWidget);
    await tap(tester, cancel);
    expect(write.calls, hasLength(1));

    await choose(tester, 'Take all of topic');
    await tap(tester, button('Replace file'));
    expect(write.calls.last, 'theirs a.dart');
    expect(points.actions, ['Resolve a.dart']);
  });

  testWidgets('a file marked resolved says how many markers are left', (
    tester,
  ) async {
    final read = _FakeRead(['a.dart', 'b.dart'], _conflictText)
      ..markers = {'a.dart': 3};
    final write = _FakeWrite();
    await show(tester, read, write: write);
    await choose(tester, 'Mark resolved as it is on disk');
    expect(find.textContaining('a.dart: 3 conflict markers'), findsOneWidget);
    // Cancel has the focus.
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(cancel, findsNothing);
    expect(write.calls, isEmpty);

    read.markers = {};
    await choose(tester, 'Mark resolved as it is on disk');
    expect(write.calls, ['add a.dart']);
  });

  for (final (kind, text, delete, keepSide) in [
    (UnmergedKind.deletedByUs, 'Deleted in main', 'ours', 1),
    (UnmergedKind.deletedByThem, 'Deleted in topic', 'theirs', 0),
    (UnmergedKind.addedByUs, 'Only main has a file', 'theirs', 0),
    (UnmergedKind.addedByThem, 'Only topic has a file', 'ours', 1),
    (UnmergedKind.bothDeleted, 'Deleted or renamed in both', 'theirs', null),
  ]) {
    testWidgets('${kind.name}: the file is kept or deleted', (tester) async {
      final read = _FakeRead(['a.dart', 'b.dart'], 'text\n')..kind = kind;
      final write = _FakeWrite();
      await show(tester, read, write: write);
      expect(find.textContaining(text), findsOneWidget);
      final keep = keepSide == null ? button('Keep the file') : side(keepSide);
      final drop = side(keepSide == 0 ? 1 : 0);
      final next = button('Next conflict');
      await tap(tester, keep);
      await tap(tester, next);
      expect(write.calls, ['keep a.dart']);
      // The fake still has the file in conflict.
      await tap(tester, drop);
      expect(find.text('The file is deleted'), findsOneWidget);
      await tap(tester, next);
      expect(write.calls, ['keep a.dart', '$delete a.dart']);

      read.edited = true;
      await tap(tester, drop);
      await tap(tester, next);
      expect(find.textContaining('deleted with your edits'), findsOneWidget);
      await tap(tester, cancel);
      expect(write.calls, hasLength(2));
    });
  }

  testWidgets('a submodule says that its folder is not moved', (tester) async {
    await show(tester, _FakeRead(['sub'], '')..submodule = true);
    expect(find.textContaining('folder is not moved'), findsOneWidget);
    expect(find.text('Submodule'), findsNWidgets(2));
  });

  testWidgets('without an operation there is nothing to continue or abort', (
    tester,
  ) async {
    await show(
      tester,
      _FakeRead(['a.dart'], _conflictText),
      op: InProgressOp.none,
    );
    expect(button('Finish'), findsOneWidget);
    expect(button('Continue'), findsNothing);
    expect(find.textContaining('Abort'), findsNothing);
    // The labels git wrote.
    expect(find.text('HEAD'), findsOneWidget);
    expect(find.text('feature'), findsOneWidget);
  });

  testWidgets('a stash is called by its name', (tester) async {
    await show(
      tester,
      _FakeRead(
        ['a.dart'],
        _conflictText
            .replaceFirst('HEAD', 'Updated upstream')
            .replaceFirst('feature', 'Stashed changes'),
      ),
      op: InProgressOp.none,
    );
    expect(find.widgetWithText(RefSign, 'main'), findsOneWidget);
    expect(find.text('Stashed changes'), findsOneWidget);
  });

  for (final files in [1, 2]) {
    testWidgets('the point of a stash is settled with its last file, not with '
        'one of $files', (tester) async {
      final points = FakeRestorePoints();
      await show(
        tester,
        _FakeRead(['a.dart', if (files == 2) 'b.dart'], _conflictText),
        points: points,
        op: InProgressOp.none,
      );
      await tester.tap(find.byType(ConflictSideCard).first);
      await tester.tap(
        find
            .descendant(
              of: find.byType(ConflictSideCard).first,
              matching: find.byType(AppButton),
            )
            .first,
      );
      await tester.pump();
      await tester.tap(button(files == 1 ? 'Finish' : 'Next conflict'));
      await tester.pumpAndSettle();
      expect(points.settled, files == 1 ? 1 : 0);
    });
  }

  testWidgets('says that the branches are safe while their point waits', (
    tester,
  ) async {
    final safe = find.textContaining('A safety copy of both branches');
    final points = FakeRestorePoints();
    await show(tester, _FakeRead(['a.dart'], _conflictText), points: points);
    expect(safe, findsNothing);
    await tester.pumpWidget(const SizedBox());
    points.open = RestorePoint(
      id: 'point',
      action: 'Merge topic',
      createdAt: DateTime.utc(2026),
      complete: false,
    );
    await show(tester, _FakeRead(['a.dart'], _conflictText), points: points);
    expect(safe, findsOneWidget);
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
    await tester.tap(button('Abort merge'));
    await tester.pumpAndSettle();
    expect(find.text('Abort the merge?'), findsOneWidget);
    expect(
      find.textContaining('go back to how they were before the merge'),
      findsOneWidget,
    );
    expect(
      find.textContaining(
        '2 files already resolved are lost: x.dart, y.dart.',
      ),
      findsOneWidget,
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(write.calls, isEmpty);

    await tester.tap(button('Abort merge'));
    await tester.pumpAndSettle();
    await tester.tap(button('Abort merge').last);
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
    // Whose work each side is, and what each step does to the commit.
    final onto = find.widgetWithText(RefSign, 'main');
    // The colour the other branch has in a merge too.
    expect(
      tester.widget<RefSign>(onto).color,
      AppPalette.dark().lanePalette[0],
    );
    expect(find.text('what your commits are rebased onto'), findsOneWidget);
    expect(find.text('Your commit'), findsOneWidget);
    expect(find.text('ccccccc Fix it'), findsOneWidget);
    expect(
      find.text('ccccccc Fix it is left out, then the rebase goes on'),
      findsOneWidget,
    );
    expect(
      find.text(
        'Makes the commit again with these files, then the rebase goes on',
      ),
      findsOneWidget,
    );
    expect(
      find.text(
        'Abort puts your branch back to how it was before the rebase',
      ),
      findsOneWidget,
    );
    for (final label in ['Skip commit', 'Abort rebase', 'Take all']) {
      label == 'Take all'
          ? await choose(tester, 'Take all of your commit')
          : await tap(tester, button(label));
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
    expect(find.text('b.dart'), findsOneWidget);
    expect(find.text('File 1 of 1, conflict 1 of 1'), findsOneWidget);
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
    expect(button('Commit empty'), findsOneWidget);
    expect(
      find.text('Keeps the commit and its message, without changes'),
      findsOneWidget,
    );
    expect(find.text('ccccccc Fix it is left out'), findsOneWidget);
    expect(button('Abort cherry-pick'), findsOneWidget);
    await tester.tap(button('Skip commit'));
    await tester.pumpAndSettle();
    expect(find.textContaining('ccccccc Fix it\nis left out'), findsOneWidget);
    expect(find.textContaining('x.dart'), findsOneWidget);
    await tester.tap(button('Skip commit').last);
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
