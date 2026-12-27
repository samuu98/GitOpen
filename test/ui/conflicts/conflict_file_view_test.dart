import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/conflict_draft_store.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/git/stopped_operation.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/domain/status/working_file_entry.dart';
import 'package:gitopen/ui/conflicts/conflict_draft.dart';
import 'package:gitopen/ui/conflicts/conflict_file_view.dart';
import 'package:gitopen/ui/conflicts/conflict_side_card.dart';
import 'package:gitopen/ui/conflicts/result_editor.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

const _path = 'conflict.txt';

/// A single two-way conflict region: ours = `ours\n`, theirs = `theirs\n`.
const _conflictText =
    '<<<<<<< HEAD\n'
    'ours\n'
    '=======\n'
    'theirs\n'
    '>>>>>>> feature\n';

/// Read port returning canned working-tree [bytes] with no real I/O.
///
/// The resolver only reads the file via `readWorkingFile`; everything else is
/// unused and routed to a throwing [noSuchMethod] so an accidental call is
/// loud rather than silent. Using a fake keeps the widget test off the `git`
/// CLI and off disk — real async never completes under the `testWidgets`
/// fake-async clock.
class _FakeRead implements GitReadOperations {
  _FakeRead(String content) : bytes = utf8.encode(content);
  Uint8List? bytes;
  int markerSize = 7;
  GitReadException? error;
  GitReadException? sideError;

  @override
  Future<Uint8List?> readWorkingFile(
    RepoLocation repo,
    String relativePath,
  ) async {
    if (error case final GitReadException error) throw error;
    return bytes;
  }

  /// As when the stages of the index cannot be read.
  @override
  Future<Uint8List?> readConflictSide(
    RepoLocation repo,
    String path, {
    required bool ours,
  }) async {
    if (sideError case final GitReadException error) throw error;
    return null;
  }

  @override
  Future<int> conflictMarkerSize(RepoLocation repo, String path) async =>
      markerSize;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} is not faked');
}

/// Write port that records what the resolver asked it to write/stage, so the
/// test asserts behaviour without running git. Like the real one, it writes
/// only over the bytes it is told to expect, when it knows the file in [disk].
class _FakeWrite implements GitWriteOperations {
  _FakeWrite([this.disk]);
  final _FakeRead? disk;
  Uint8List? wrote;
  String? get wroteContent => switch (wrote) {
    final bytes? => const Utf8Codec().decode(bytes),
    null => null,
  };
  List<String>? stagedPaths;
  GitResult<void> stageResult = const GitSuccess<void>(null);

  @override
  Future<GitResult<bool>> writeWorkingFile(
    RepoLocation r,
    String relativePath,
    Uint8List content, {
    required Uint8List? expected,
  }) async {
    if (disk case final disk? when !listEquals(disk.bytes, expected)) {
      return const GitSuccess(false);
    }
    wrote = content;
    disk?.bytes = content;
    return const GitSuccess(true);
  }

  @override
  Future<GitResult<void>> stageFiles(RepoLocation r, List<String> paths) async {
    stagedPaths = List.of(paths);
    return stageResult;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} is not faked');
}

final class _Store implements ConflictDraftStore {
  KeptDraft? kept;

  @override
  Future<({String? versions, KeptDraft? draft})> read(
    RepoLocation repo,
    String path,
  ) async => (versions: 'same', draft: kept);

  @override
  Future<void> write(
    RepoLocation repo,
    String path,
    String versions,
    KeptDraft? draft,
  ) async => kept = draft;

  @override
  Future<void> clear(RepoLocation repo) async => kept = null;
}

Widget _host(
  _FakeRead read,
  _FakeWrite write, {
  String path = _path,
  UnmergedKind kind = UnmergedKind.bothModified,
  ConflictDrafts? drafts,
  VoidCallback? onResolved,
  VoidCallback? onOpenExternal,
}) {
  const repo = RepoLocation(RepoId('t'), 'unused', 'test');
  return ProviderScope(
    overrides: [
      gitReadOperationsProvider.overrideWithValue(read),
      gitWriteOperationsProvider.overrideWithValue(write),
      conflictDraftsProvider.overrideWithValue(drafts ?? ConflictDrafts()),
    ],
    child: MaterialApp(
      theme: ThemeData(extensions: [AppPalette.dark()]),
      home: Scaffold(
        body: ConflictFileView(
          repo: repo,
          entry: WorkingFileEntry(
            path: path,
            indexState: WorkingFileState.unmodified,
            workingTreeState: WorkingFileState.conflicted,
            unmerged: kind,
          ),
          ours: const SideLook(ConflictSide('ours', detail: 'mine'), lane: 1),
          theirs: const SideLook(
            ConflictSide('theirs', detail: 'incoming'),
            lane: 0,
          ),
          onResolved: () async => onResolved?.call(),
          onOpenExternal: onOpenExternal ?? () {},
        ),
      ),
    ),
  );
}

/// The button of a side: "Keep this", or "Kept".
Finder _side(int index) => find.descendant(
  of: find.byType(ConflictSideCard).at(index),
  matching: find.byType(AppButton),
);
final _keepOurs = _side(0);
final _keepTheirs = _side(1);
final _finish = find.widgetWithText(AppButton, 'Finish');

bool _enabled(WidgetTester tester, Finder button) =>
    tester.widget<AppButton>(button).onPressed != null;

/// Opens the menu of the file and chooses the external editor.
Future<void> _openExternal(WidgetTester tester) async {
  await tester.tap(find.byTooltip('More for this file'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Open external editor'));
  await tester.pumpAndSettle();
}

/// The window loses the focus and has it again.
Future<void> _comeBack(WidgetTester tester) async {
  tester.binding
    ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
    ..handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  await tester.pumpAndSettle();
}

String _conflict(String ours, String theirs) =>
    '<<<<<<< HEAD\n$ours\n=======\n$theirs\n>>>>>>> feature\n';

/// Pumps frames (bounded) until [finder] matches, instead of `pumpAndSettle`.
///
/// The transient loading state shows a [CircularProgressIndicator] whose
/// animation never quiesces, so `pumpAndSettle` would spin until the test
/// timeout. This pumps a fixed cadence until the target widget appears.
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
  testWidgets('a short result grows with its text and keeps Finish close', (
    tester,
  ) async {
    final read = _FakeRead(_conflict('first\nsecond', 'other'));
    await tester.pumpWidget(_host(read, _FakeWrite()));
    await _pumpUntil(tester, _keepOurs);
    final result = find.byType(ResultEditor);
    final initial = tester.getSize(result).height;
    final placeholder = find.descendant(
      of: result,
      matching: find.textContaining('Conflict 1:'),
    );
    expect(initial, lessThan(tester.getSize(placeholder).height * 2));
    await tester.tap(_keepOurs);
    await tester.pumpAndSettle();
    expect(tester.getSize(result).height, greaterThan(initial));
    final last = find.descendant(of: result, matching: find.text('second'));
    expect(
      tester.getTopLeft(_finish).dy - tester.getBottomLeft(last).dy,
      lessThan(initial * 2),
    );
  });

  testWidgets('the comparison marks only changes from a known base', (
    tester,
  ) async {
    final read = _FakeRead(
      '<<<<<<< HEAD\nsame\nours\n||||||| base\nsame\nold\n'
      '=======\nsame\ntheirs\n>>>>>>> topic\n',
    );
    await tester.pumpWidget(_host(read, _FakeWrite()));
    await _pumpUntil(tester, _keepOurs);
    expect(find.text('+'), findsNWidgets(2));
    expect(find.text('-'), findsOneWidget);
  });

  testWidgets('line endings alone are explained above the current conflict', (
    tester,
  ) async {
    final read = _FakeRead(
      '${_conflict('one\r\ntwo\r', 'one\ntwo')}middle\n$_conflictText',
    );
    await tester.pumpWidget(_host(read, _FakeWrite()));
    await _pumpUntil(tester, _keepOurs);
    final notice = find.text('Only line endings changed: CRLF to LF');
    expect(notice, findsOneWidget);
    await tester.tap(find.byTooltip('Following conflict (Alt+Down)'));
    await tester.pumpAndSettle();
    expect(notice, findsNothing);
  });

  testWidgets('next conflict jumps even when already scrolled', (tester) async {
    final lines = 'plain\n' * 50;
    final read = _FakeRead('$lines$_conflictText$lines$_conflictText$lines');
    await tester.pumpWidget(_host(read, _FakeWrite(read)));
    await _pumpUntil(tester, _keepOurs);
    await tester.pump();
    final scroll = tester
        .stateList<ScrollableState>(
          find.descendant(
            of: find.byType(ResultEditor),
            matching: find.byType(Scrollable),
          ),
        )
        .firstWhere((s) => s.position.axis == Axis.vertical)
        .position;
    final before = scroll.pixels;
    expect(before, greaterThan(0));
    await tester.tap(find.byTooltip('Following conflict (Alt+Down)'));
    await tester.pump();
    expect(scroll.pixels, greaterThan(before + scroll.viewportDimension));
    expect(scroll.isScrollingNotifier.value, isFalse);
  });

  testWidgets('a conflict on the last lines leaves no room under the file', (
    tester,
  ) async {
    final lines = 'plain\n' * 50;
    final read = _FakeRead('$lines$_conflictText$lines$_conflictText');
    await tester.pumpWidget(_host(read, _FakeWrite(read)));
    await _pumpUntil(tester, _keepOurs);
    await tester.pump();
    final scroll = tester
        .stateList<ScrollableState>(
          find.descendant(
            of: find.byType(ResultEditor),
            matching: find.byType(Scrollable),
          ),
        )
        .firstWhere((s) => s.position.axis == Axis.vertical)
        .position;
    await tester.tap(find.byTooltip('Following conflict (Alt+Down)'));
    await tester.pump();
    expect(scroll.pixels, scroll.maxScrollExtent);
  });

  testWidgets('a BOM before the first marker is kept on save', (tester) async {
    final write = _FakeWrite();
    await tester.pumpWidget(_host(_FakeRead('\uFEFF$_conflictText'), write));
    await _pumpUntil(tester, _keepOurs);
    await tester.tap(_keepOurs);
    await tester.pump();
    await tester.tap(_finish);
    await tester.pumpAndSettle();
    // A decoder drops the mark, so look at the bytes.
    expect(write.wrote, [0xEF, 0xBB, 0xBF, ...utf8.encode('ours\n')]);
  });

  testWidgets('an unreadable file offers the external editor', (
    tester,
  ) async {
    final read = _FakeRead(_conflictText)
      ..error = const GitReadException(
        GitErrorKind.invalidArgument,
        'Access is denied.',
      );
    final write = _FakeWrite();
    var opened = false;
    await tester.pumpWidget(
      _host(read, write, onOpenExternal: () => opened = true),
    );
    await _pumpUntil(tester, find.textContaining('Access is denied.'));
    expect(find.textContaining('Access is denied.'), findsOneWidget);
    expect(_enabled(tester, _finish), isFalse);
    await _openExternal(tester);
    expect(opened, isTrue);
    expect(write.wroteContent, isNull);
  });

  testWidgets('saving checks that the file still matches the loaded conflict', (
    tester,
  ) async {
    final read = _FakeRead(_conflictText);
    final write = _FakeWrite(read);
    var resolved = false;
    await tester.pumpWidget(
      _host(read, write, onResolved: () => resolved = true),
    );
    await _pumpUntil(tester, _keepOurs);
    await tester.tap(_keepOurs);
    await tester.pump();
    read.bytes = utf8.encode('new contents\n');
    await tester.tap(_finish);
    await tester.pumpAndSettle();
    expect(write.wrote, isNull);
    expect(write.stagedPaths, isNull);
    expect(resolved, isFalse);
    expect(find.textContaining('File changed on disk'), findsOneWidget);
    expect(find.textContaining('No conflict markers'), findsOneWidget);
  });

  testWidgets('a file edited outside is read again when the window is back, '
      'and the choices on conflicts that did not change stay', (tester) async {
    final read = _FakeRead('${_conflict('a', 'b')}mid\n${_conflict('c', 'd')}');
    final write = _FakeWrite(read);
    await tester.pumpWidget(_host(read, write));
    await _pumpUntil(tester, _keepOurs);
    await tester.tap(_keepTheirs);
    await tester.pump();
    await tester.tap(find.text('Next conflict'));
    await tester.pumpAndSettle();
    expect(find.text('File 1 of 1, conflict 2 of 2'), findsOneWidget);
    await tester.tap(_keepTheirs);
    await tester.pump();
    expect(_enabled(tester, _finish), isTrue);

    // Only the second conflict changes, and a line comes before the first.
    read.bytes = utf8.encode(
      'new\n${_conflict('a', 'b')}mid\n${_conflict('c', 'edited')}',
    );
    await _comeBack(tester);
    expect(find.textContaining('File changed on disk'), findsOneWidget);
    expect(find.text('File 1 of 1, conflict 2 of 2'), findsOneWidget);
    expect(_enabled(tester, _finish), isFalse);

    await tester.tap(_keepOurs);
    await tester.pump();
    await tester.tap(_finish);
    await tester.pumpAndSettle();
    expect(write.wroteContent, 'new\nb\nmid\nc\n');
  });

  testWidgets('coming back to an unchanged file says nothing', (tester) async {
    final read = _FakeRead(_conflictText);
    await tester.pumpWidget(_host(read, _FakeWrite(read)));
    await _pumpUntil(tester, _keepOurs);
    await tester.tap(_keepOurs);
    await _comeBack(tester);
    expect(find.textContaining('File changed on disk'), findsNothing);
    expect(_enabled(tester, _finish), isTrue);
  });

  testWidgets('Latin-1 and CRLF bytes outside the conflict are kept', (
    tester,
  ) async {
    Uint8List bytes(String text) => latin1.encode(text);
    final read = _FakeRead('')
      ..bytes = bytes('caf\u00E9\r\n${_conflictText}na\u00EFve\nend');
    final write = _FakeWrite(read);
    await tester.pumpWidget(_host(read, write));
    await _pumpUntil(tester, _keepTheirs);
    await tester.tap(_keepTheirs);
    await tester.pump();
    await tester.tap(_finish);
    await tester.pumpAndSettle();
    expect(write.wrote, bytes('caf\u00E9\r\ntheirs\nna\u00EFve\nend'));
  });

  testWidgets('a UTF-16 file is not edited here, and the card says why', (
    tester,
  ) async {
    final read = _FakeRead('')
      ..bytes = Uint8List.fromList([
        0xFF,
        0xFE,
        for (final unit in _conflictText.codeUnits) ...[unit, 0],
      ]);
    await tester.pumpWidget(_host(read, _FakeWrite(read)));
    await _pumpUntil(tester, find.textContaining('UTF-16'));
    expect(find.textContaining('UTF-16'), findsOneWidget);
    expect(find.text('File 1 of 1, conflict 1 of 1'), findsNothing);
  });

  testWidgets('longer markers are the conflict, shorter ones are text', (
    tester,
  ) async {
    final read = _FakeRead(
      '<<<<<<<<<< HEAD\n<<<<<<< text\n==========\nb\n>>>>>>>>>> x\n',
    )..markerSize = 10;
    final write = _FakeWrite(read);
    await tester.pumpWidget(_host(read, write));
    await _pumpUntil(tester, _keepOurs);
    await tester.tap(_keepOurs);
    await tester.pump();
    await tester.tap(_finish);
    await tester.pumpAndSettle();
    expect(write.wroteContent, '<<<<<<< text\n');
  });

  testWidgets('a conflict inside the chosen side comes next', (tester) async {
    final read = _FakeRead(
      '<<<<<<< HEAD\n<<<<<<<< a\nin\n========\nx\n>>>>>>>> b\n'
      '=======\ny\n>>>>>>> topic\n',
    );
    final write = _FakeWrite(read);
    await tester.pumpWidget(_host(read, write));
    for (var i = 0; i < 2; i++) {
      await _pumpUntil(tester, find.text('File 1 of 1, conflict 1 of 1'));
      expect(_enabled(tester, _finish), isFalse);
      expect(write.stagedPaths, isNull);
      await tester.tap(_keepOurs);
      await tester.pump();
      await tester.tap(_finish);
      await tester.pumpAndSettle();
    }
    expect(write.wroteContent, 'in\n');
    expect(write.stagedPaths, ['conflict.txt']);
  });

  testWidgets('a file only one side has can be kept or deleted, not merged', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        _FakeRead('text\n'),
        _FakeWrite(),
        kind: UnmergedKind.deletedByThem,
      ),
    );
    await _pumpUntil(tester, find.text('Deleted here'));
    expect(
      find.textContaining('Deleted in theirs, changed or renamed in ours'),
      findsOneWidget,
    );
    await tester.tap(_keepOurs);
    await tester.pump();
    expect(find.text('The file stays, as it is on disk'), findsOneWidget);
    await tester.tap(_keepTheirs);
    await tester.pump();
    expect(find.text('The file is deleted'), findsOneWidget);
  });

  testWidgets('fits a narrow window with large text', (tester) async {
    tester.view
      ..physicalSize = const Size(360, 640)
      ..devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 1.3;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(_host(_FakeRead(_conflictText), _FakeWrite()));
    await _pumpUntil(tester, _keepOurs);
    expect(tester.takeException(), isNull);
  });

  testWidgets('shows both sides, each with its button', (tester) async {
    await tester.pumpWidget(_host(_FakeRead(_conflictText), _FakeWrite()));
    await _pumpUntil(tester, _keepOurs);

    expect(find.text('incoming'), findsOneWidget);
    expect(find.text('Keep this'), findsNWidgets(2));
    // The title of the card and the line of the side.
    expect(find.text('ours'), findsNWidgets(2));
    expect(find.text('theirs'), findsNWidgets(2));
  });

  testWidgets('going on waits until every conflict is solved', (tester) async {
    await tester.pumpWidget(_host(_FakeRead(_conflictText), _FakeWrite()));
    await _pumpUntil(tester, _keepOurs);
    expect(_enabled(tester, _finish), isFalse);
    await tester.tap(_keepTheirs);
    await tester.pump();
    expect(find.text('Kept'), findsOneWidget);
    final kept = tester.widget<AppButton>(_keepTheirs);
    expect(kept.selected, isTrue);
    expect(kept.kind, AppButtonKind.secondary);
    expect(_enabled(tester, _finish), isTrue);
    // A second click lets go of it.
    await tester.tap(_keepTheirs);
    await tester.pump();
    expect(_enabled(tester, _finish), isFalse);
  });

  for (final (first, second, result) in [
    (_keepOurs, _keepTheirs, 'ours\ntheirs\n'),
    (_keepTheirs, _keepOurs, 'theirs\nours\n'),
  ]) {
    testWidgets('both sides are kept in the order chosen: '
        '${result.replaceAll('\n', ' ')}', (tester) async {
      final write = _FakeWrite();
      await tester.pumpWidget(_host(_FakeRead(_conflictText), write));
      await _pumpUntil(tester, _keepOurs);
      await tester.tap(first);
      await tester.pump();
      await tester.tap(second);
      await tester.pump();
      expect(find.text('Kept'), findsNWidgets(2));
      await tester.tap(_finish);
      await tester.pumpAndSettle();
      expect(write.wroteContent, result);
    });
  }

  testWidgets('the keyboard keeps, edits and goes on', (tester) async {
    final write = _FakeWrite();
    await tester.pumpWidget(_host(_FakeRead(_conflictText), write));
    await _pumpUntil(tester, _keepOurs);
    Future<void> press(LogicalKeyboardKey modifier, LogicalKeyboardKey key) =>
        simulateKeyDownEvent(modifier)
            .then((_) => tester.sendKeyEvent(key))
            .then((_) => simulateKeyUpEvent(modifier))
            .then((_) => tester.pumpAndSettle());
    await press(LogicalKeyboardKey.altLeft, LogicalKeyboardKey.digit2);
    expect(find.text('Kept'), findsOneWidget);
    await press(LogicalKeyboardKey.altLeft, LogicalKeyboardKey.digit1);
    expect(find.text('Kept'), findsNWidgets(2));
    await press(LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.enter);
    expect(write.wroteContent, 'theirs\nours\n');
  });

  testWidgets('neither side can be kept', (tester) async {
    final write = _FakeWrite();
    await tester.pumpWidget(_host(_FakeRead('a\n${_conflictText}b\n'), write));
    await _pumpUntil(tester, _keepOurs);
    await tester.tap(find.text('Keep neither'));
    await tester.pumpAndSettle();
    await tester.tap(_finish);
    await tester.pumpAndSettle();
    expect(write.wroteContent, 'a\nb\n');
  });

  /// Opens the conflict for typing and replaces its text with [text].
  Future<void> type(WidgetTester tester, String text) async {
    await tester.tap(find.text('Edit'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), text);
    await tester.pumpAndSettle();
  }

  testWidgets(
    'a mouse click in an empty whole-file result starts typing',
    (
      tester,
    ) async {
      await tester.pumpWidget(_host(_FakeRead(_conflictText), _FakeWrite()));
      await _pumpUntil(tester, _keepOurs);
      final result = find.byType(ResultEditor);
      await tester.tap(
        find.descendant(
          of: result,
          matching: find.textContaining('Conflict 1:'),
        ),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
      final field = tester.widget<TextField>(find.byType(TextField));
      expect(field.focusNode!.hasFocus, isTrue);
      expect(
        field.controller!.selection,
        const TextSelection.collapsed(offset: 0),
      );
    },
    variant: TargetPlatformVariant.desktop(),
  );

  testWidgets(
    'a whole-file result keeps the caret on the clicked line',
    (
      tester,
    ) async {
      final read = _FakeRead(_conflict('first\nsecond\nlast', 'other'));
      await tester.pumpWidget(_host(read, _FakeWrite()));
      await _pumpUntil(tester, _keepOurs);
      await tester.tap(_keepOurs, kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      final second = find.descendant(
        of: find.byType(ResultEditor),
        matching: find.text('second'),
      );
      await tester.tapAt(
        tester.getTopLeft(second) + const Offset(1, 5),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
      final field = tester.widget<TextField>(find.byType(TextField));
      expect(field.focusNode!.hasFocus, isTrue);
      expect(
        field.controller!.selection,
        const TextSelection.collapsed(offset: 6),
      );
    },
    variant: TargetPlatformVariant.desktop(),
  );

  testWidgets('a click at the end of the last result line opens it', (
    tester,
  ) async {
    final read = _FakeRead(_conflict('first\nsecond', 'other'));
    await tester.pumpWidget(_host(read, _FakeWrite()));
    await _pumpUntil(tester, _keepOurs);
    await tester.tap(_keepOurs);
    await tester.pumpAndSettle();
    await tester.tapAt(
      tester.getBottomRight(find.byType(ResultEditor)) - const Offset(30, 5),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.focusNode!.hasFocus, isTrue);
    expect(
      field.controller!.selection,
      const TextSelection.collapsed(offset: 12),
    );
  });

  testWidgets('a click on the number of an open result line moves the caret', (
    tester,
  ) async {
    final read = _FakeRead(_conflict('first\nsecond', 'other'));
    await tester.pumpWidget(_host(read, _FakeWrite()));
    await _pumpUntil(tester, _keepOurs);
    await tester.tap(_keepOurs);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Edit'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(of: find.byType(ResultEditor), matching: find.text('2')),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.focusNode!.hasFocus, isTrue);
    expect(
      field.controller!.selection,
      const TextSelection.collapsed(offset: 6),
    );
  });

  testWidgets('a click on a line opens it, and what is typed is saved', (
    tester,
  ) async {
    final write = _FakeWrite();
    await tester.pumpWidget(
      _host(_FakeRead('first\n${_conflictText}last\n'), write),
    );
    await _pumpUntil(tester, _keepOurs);
    await type(tester, 'typed\nand more');
    expect(find.textContaining('Written by you'), findsOneWidget);
    // The lines around the conflict can be edited as well.
    await tester.tap(find.text('last'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      'last',
    );
    await tester.enterText(find.byType(TextField), 'end');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    await tester.tap(_finish);
    await tester.pumpAndSettle();
    expect(write.wroteContent, 'first\ntyped\nand more\nend\n');
  });

  testWidgets('a side takes the place of typed text only after asking', (
    tester,
  ) async {
    await tester.pumpWidget(_host(_FakeRead(_conflictText), _FakeWrite()));
    await _pumpUntil(tester, _keepOurs);
    await type(tester, 'typed');
    await tester.tap(_keepOurs);
    await tester.pumpAndSettle();
    expect(find.text('Replace what you wrote?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('typed'), findsWidgets);
    expect(find.text('Kept'), findsNothing);

    await tester.tap(_keepOurs);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Replace it'));
    await tester.pumpAndSettle();
    expect(find.text('Kept'), findsOneWidget);
    expect(find.text('typed'), findsNothing);
  });

  for (final (name, before, side, result) in [
    ('the side kept before', [0], 0, 'ours\n'),
    ('the other side', [0], 1, 'theirs\n'),
    ('one side after both', [0, 1], 1, 'theirs\n'),
  ]) {
    testWidgets('$name replaces what was typed over a kept side', (
      tester,
    ) async {
      final write = _FakeWrite();
      await tester.pumpWidget(_host(_FakeRead(_conflictText), write));
      await _pumpUntil(tester, _keepOurs);
      for (final kept in before) {
        await tester.tap(_side(kept));
        await tester.pump();
      }
      await type(tester, 'typed');
      await tester.tap(_side(side));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Replace it'));
      await tester.pumpAndSettle();
      expect(find.text('Kept'), findsOneWidget);
      await tester.tap(_finish);
      await tester.pumpAndSettle();
      expect(write.wroteContent, result);
    });
  }

  testWidgets('a character the file cannot hold is named, and can be changed', (
    tester,
  ) async {
    final read = _FakeRead('')
      ..bytes = latin1.encode('caf\u00E9\n$_conflictText');
    final write = _FakeWrite(read);
    await tester.pumpWidget(_host(read, write));
    await _pumpUntil(tester, _keepOurs);
    await type(tester, 'na\u00EFve\n5 \u20AC');
    await tester.tap(_finish);
    await tester.pumpAndSettle();
    expect(write.wrote, isNull);
    expect(tester.takeException(), isNull);
    expect(
      find.textContaining('"\u20AC" (U+20AC) on line 3'),
      findsOneWidget,
    );
    expect(find.textContaining('not UTF-8'), findsOneWidget);
    expect(_enabled(tester, _finish), isTrue);

    await tester.enterText(find.byType(TextField), 'na\u00EFve\n5 EUR');
    await tester.pumpAndSettle();
    await tester.tap(_finish);
    await tester.pumpAndSettle();
    expect(write.wrote, latin1.encode('caf\u00E9\nna\u00EFve\n5 EUR\n'));
  });

  testWidgets('a save that fails for any reason says it', (tester) async {
    final read = _FakeRead(_conflictText)
      ..sideError = const GitReadException(GitErrorKind.other, 'no index');
    final write = _FakeWrite(read);
    await tester.pumpWidget(_host(read, write));
    await _pumpUntil(tester, _keepOurs);
    await tester.tap(_keepOurs);
    await tester.pump();
    await tester.tap(_finish);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.textContaining('no index'), findsOneWidget);
    expect(write.wrote, isNull);
    expect(_enabled(tester, _finish), isTrue);
  });

  group('pasted text', () {
    Future<void> press(WidgetTester tester, LogicalKeyboardKey key) async {
      await simulateKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(key);
      await simulateKeyUpEvent(LogicalKeyboardKey.controlLeft);
      // Undo takes in what was there for a while.
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
    }

    TextEditingController field(WidgetTester tester) =>
        tester.widget<TextField>(find.byType(TextField)).controller!;

    /// Opens the conflict of [text] with our side kept, and pastes [pasted] at
    /// [caret], or over all of it.
    Future<_FakeWrite> paste(
      WidgetTester tester,
      String text,
      String pasted, {
      int? caret,
    }) async {
      final messenger = tester.binding.defaultBinaryMessenger
        ..setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async =>
              call.method == 'Clipboard.getData' ? {'text': pasted} : null,
        );
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      final write = _FakeWrite();
      await tester.pumpWidget(_host(_FakeRead(text), write));
      await _pumpUntil(tester, _keepOurs);
      await tester.tap(_keepOurs);
      await tester.pump();
      await tester.tap(find.text('Edit'));
      await tester.pumpAndSettle();
      final controller = field(tester);
      controller.selection = TextSelection(
        baseOffset: caret ?? 0,
        extentOffset: caret ?? controller.text.length,
      );
      await tester.pump(const Duration(seconds: 1));
      await press(tester, LogicalKeyboardKey.keyV);
      return write;
    }

    Future<void> finish(WidgetTester tester) async {
      await tester.tap(_finish);
      await tester.pumpAndSettle();
    }

    for (final (name, eol) in [('LF', '\n'), ('CRLF', '\r\n')]) {
      for (final (from, pasted) in [
        ('CRLF', '1\r\n2\r\n3'),
        ('LF', '1\n2\n3'),
        ('CR', '1\r2\r3'),
      ]) {
        testWidgets('with $from takes the line ending of a $name file', (
          tester,
        ) async {
          final write = await paste(
            tester,
            'top\n${_conflict('a', 'b')}end\n'.replaceAll('\n', eol),
            pasted,
          );
          expect(field(tester).text, '1\n2\n3');
          expect(field(tester).selection.baseOffset, 5);
          await finish(tester);
          expect(
            write.wroteContent,
            ['top', '1', '2', '3', 'end', ''].join(eol),
          );
        });
      }

      testWidgets('with only another line end changes nothing, $name', (
        tester,
      ) async {
        final write = await paste(
          tester,
          _conflict('a\nc', 'b').replaceAll('\n', eol),
          'a\r\nc',
        );
        expect(field(tester).text, 'a\nc');
        await finish(tester);
        expect(write.wroteContent, ['a', 'c', ''].join(eol));
      });

      testWidgets('leaves a lone CR of the file alone, $name', (tester) async {
        final write = await paste(
          tester,
          _conflict('a\rb\nc', 'x').replaceAll('\n', eol),
          '1\r\n2',
          caret: 3,
        );
        expect(field(tester).text, 'a\rb1\n2\nc');
        await finish(tester);
        expect(write.wroteContent, ['a\rb1', '2', 'c', ''].join(eol));
      });
    }

    testWidgets('leaves a CR before a line ending alone', (tester) async {
      final write = await paste(
        tester,
        _conflict('a\r\nc', 'x').replaceAll('\n', '\r\n'),
        '1\r\n2',
        caret: 4,
      );
      await finish(tester);
      expect(write.wroteContent, 'a\r\r\nc1\r\n2\r\n');
    });

    testWidgets('undone gives back a lone CR of the file', (tester) async {
      final write = await paste(tester, _conflict('a\rb', 'x'), '1\r\n2');
      expect(field(tester).text, '1\n2');
      await press(tester, LogicalKeyboardKey.keyZ);
      expect(field(tester).text, 'a\rb');
      await finish(tester);
      expect(write.wroteContent, 'a\rb\n');
    });

    testWidgets('that comes without a selection is the same', (tester) async {
      final write = _FakeWrite();
      await tester.pumpWidget(
        _host(_FakeRead(_conflict('a\rb\nc', 'x')), write),
      );
      await _pumpUntil(tester, _keepOurs);
      await tester.tap(_keepOurs);
      await tester.pump();
      await type(tester, 'a\rb\r\nc\r\nd');
      await finish(tester);
      expect(write.wroteContent, 'a\rb\nc\nd\n');
    });
  });

  testWidgets('what is typed is there when the view comes back', (
    tester,
  ) async {
    final drafts = ConflictDrafts();
    final read = _FakeRead(_conflictText);
    final write = _FakeWrite(read);
    await tester.pumpWidget(_host(read, write, drafts: drafts));
    await _pumpUntil(tester, _keepOurs);
    await type(tester, 'typed');
    await tester.pumpWidget(const SizedBox());

    await tester.pumpWidget(_host(read, write, drafts: drafts));
    await _pumpUntil(tester, find.text('typed'));
    expect(find.text('typed'), findsOneWidget);
    await tester.tap(_finish);
    await tester.pumpAndSettle();
    expect(write.wroteContent, 'typed\n');
    expect(
      drafts.of(const RepoLocation(RepoId('t'), '', ''), _path, null),
      isNull,
    );
  });

  testWidgets('what is written comes back at the next start', (tester) async {
    final store = _Store();
    final read = _FakeRead('top\n$_conflictText');
    final write = _FakeWrite(read);
    Future<void> start() async {
      await tester.pumpWidget(const SizedBox());
      final drafts = ConflictDrafts(store: store);
      addTearDown(drafts.dispose);
      await tester.pumpWidget(_host(read, write, drafts: drafts));
    }

    await start();
    await _pumpUntil(tester, _keepOurs);
    expect(store.kept, isNull);
    await tester.tap(_keepOurs);
    await tester.pump(const Duration(seconds: 1));
    expect(store.kept!.choices, hasLength(1));
    await type(tester, 'typed');
    await tester.pump(const Duration(seconds: 1));

    await start();
    await _pumpUntil(tester, find.text('typed'));
    expect(find.text('typed'), findsOneWidget);

    // Something else changed the file while the app was closed.
    read.bytes = utf8.encode('new\n$_conflictText');
    await start();
    await _pumpUntil(tester, find.textContaining('changed on disk after'));
    await tester.tap(find.text('Keep what I wrote'));
    await tester.pump(const Duration(seconds: 1));
    await start();
    await _pumpUntil(tester, find.text('typed'));
    expect(find.textContaining('changed on disk after'), findsNothing);

    await tester.tap(_finish);
    await tester.pumpAndSettle();
    expect(write.wroteContent, contains('typed\n'));
    expect(store.kept, isNull);
  });

  testWidgets('what was kept for another text is left alone', (tester) async {
    final store = _Store()
      ..kept = (
        source: utf8.encode(_conflictText),
        disk: utf8.encode(_conflictText),
        markerSize: 7,
        current: 0,
        choices: const {},
        typed: const {
          40: ['typed\n'],
        },
      );
    final drafts = ConflictDrafts(store: store);
    addTearDown(drafts.dispose);
    final read = _FakeRead(_conflictText);
    await tester.pumpWidget(_host(read, _FakeWrite(read), drafts: drafts));
    await _pumpUntil(tester, _keepOurs);
    expect(find.text('typed'), findsNothing);
    await tester.pump(const Duration(seconds: 1));
  });

  for (final keep in [true, false]) {
    testWidgets('a file changed on disk is written over only when the user '
        'says so: $keep', (tester) async {
      final read = _FakeRead(_conflictText);
      final write = _FakeWrite(read);
      await tester.pumpWidget(_host(read, write));
      await _pumpUntil(tester, _keepOurs);
      await type(tester, 'typed');
      read.bytes = utf8.encode('new\n$_conflictText');
      await tester.tap(_finish);
      await tester.pumpAndSettle();
      expect(write.wrote, isNull);
      expect(find.textContaining('changed on disk after'), findsOneWidget);
      expect(_enabled(tester, _finish), isFalse);

      await tester.tap(
        find.text(keep ? 'Keep what I wrote' : 'Use the file on disk'),
      );
      await tester.pumpAndSettle();
      if (!keep) {
        expect(find.text('typed'), findsNothing);
        expect(find.text('new'), findsWidgets);
        expect(_enabled(tester, _finish), isFalse);
        await tester.tap(_keepTheirs);
        await tester.pump();
      }
      await tester.tap(_finish);
      await tester.pumpAndSettle();
      expect(write.wroteContent, keep ? 'typed\n' : 'new\ntheirs\n');
    });
  }

  testWidgets('a file deleted on disk does not take typed text with it', (
    tester,
  ) async {
    final read = _FakeRead(_conflictText);
    final write = _FakeWrite(read);
    await tester.pumpWidget(_host(read, write));
    await _pumpUntil(tester, _keepOurs);
    await type(tester, 'typed');
    read.bytes = null;
    await _comeBack(tester);
    expect(find.textContaining('was deleted on disk after'), findsOneWidget);
    expect(_enabled(tester, _finish), isFalse);
    await tester.tap(find.text('Keep what I wrote'));
    await tester.pumpAndSettle();
    await tester.tap(_finish);
    await tester.pumpAndSettle();
    expect(write.wroteContent, 'typed\n');
  });

  testWidgets('saving writes the chosen side, stages, and fires onResolved', (
    tester,
  ) async {
    final write = _FakeWrite();
    var resolved = false;
    await tester.pumpWidget(
      _host(_FakeRead(_conflictText), write, onResolved: () => resolved = true),
    );
    await _pumpUntil(tester, _keepTheirs);

    await tester.tap(_keepTheirs);
    await tester.pump();
    await tester.tap(_finish);
    // Allow the async write+stage to complete.
    for (var i = 0; i < 60 && !resolved; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    // The resolver assembled the chosen side, wrote it back, staged the path,
    // and notified the host.
    expect(write.wroteContent, 'theirs\n');
    expect(write.wroteContent, isNot(contains('<<<<<<<')));
    expect(write.stagedPaths, ['conflict.txt']);
    expect(resolved, isTrue);
  });

  testWidgets('offers external editor when no markers are present', (
    tester,
  ) async {
    var openedExternal = false;
    await tester.pumpWidget(
      _host(
        _FakeRead('just some text\n'),
        _FakeWrite(),
        path: 'plain.txt',
        onOpenExternal: () => openedExternal = true,
      ),
    );
    await _pumpUntil(tester, find.textContaining('No conflict markers'));

    expect(find.textContaining('No conflict markers'), findsOneWidget);
    await _openExternal(tester);
    expect(openedExternal, isTrue);
  });
}
