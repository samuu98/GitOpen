import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/git/stopped_operation.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/conflicts/inline_merge_resolver.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// A single two-way conflict region: ours = `ours\n`, theirs = `theirs\n`.
const _conflictText = '<<<<<<< HEAD\n'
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
  }) async => null;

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

Widget _host(
  _FakeRead read,
  _FakeWrite write, {
  String path = 'conflict.txt',
  bool hasBothSides = true,
  VoidCallback? onResolved,
  VoidCallback? onOpenExternal,
}) {
  final repo = RepoLocation(RepoId.newId(), 'unused', 'test');
  return ProviderScope(
    overrides: [
      gitReadOperationsProvider.overrideWithValue(read),
      gitWriteOperationsProvider.overrideWithValue(write),
    ],
    child: MaterialApp(
      theme: ThemeData(extensions: [AppPalette.dark()]),
      home: Scaffold(
        body: InlineMergeResolver(
          repo: repo,
          relativePath: path,
          sides: const (
            ours: ConflictSide('ours', detail: 'mine'),
            theirs: ConflictSide('theirs', detail: 'incoming'),
          ),
          hasBothSides: hasBothSides,
          onResolved: onResolved ?? () {},
          onOpenExternal: onOpenExternal ?? () {},
        ),
      ),
    ),
  );
}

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
  testWidgets('a BOM before the first marker is kept on save', (tester) async {
    final write = _FakeWrite();
    await tester.pumpWidget(_host(_FakeRead('\uFEFF$_conflictText'), write));
    await _pumpUntil(tester, find.text('Use ours'));
    await tester.tap(find.text('Use ours'));
    await tester.pump();
    await tester.tap(find.text('Save resolution'));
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
    await tester.pumpWidget(_host(read, write));
    await _pumpUntil(tester, find.text('Open external editor'));
    expect(find.text('Open external editor'), findsOneWidget);
    expect(find.textContaining('Access is denied.'), findsOneWidget);
    expect(find.text('Save resolution'), findsNothing);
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
    await _pumpUntil(tester, find.text('Use ours'));
    await tester.tap(find.text('Use ours'));
    await tester.pump();
    read.bytes = utf8.encode('new contents\n');
    await tester.tap(find.text('Save resolution'));
    await tester.pumpAndSettle();
    expect(write.wrote, isNull);
    expect(write.stagedPaths, isNull);
    expect(resolved, isFalse);
    expect(find.textContaining('File changed on disk'), findsOneWidget);
    expect(find.textContaining('No conflict markers'), findsOneWidget);
  });

  testWidgets('a file edited outside is read again when the window is back, '
      'and the choices on conflicts that did not change stay', (tester) async {
    String conflict(String ours, String theirs) =>
        '<<<<<<< HEAD\n$ours\n=======\n$theirs\n>>>>>>> feature\n';
    final read = _FakeRead('${conflict('a', 'b')}mid\n${conflict('c', 'd')}');
    final write = _FakeWrite(read);
    await tester.pumpWidget(_host(read, write));
    await _pumpUntil(tester, find.text('Use ours'));
    await tester.tap(find.text('Use theirs').first);
    await tester.tap(find.text('Use theirs').last);
    await tester.pump();
    expect(find.text('2 of 2 conflicts resolved'), findsOneWidget);

    // Only the second conflict changes, and a line comes before the first.
    read.bytes = utf8.encode(
      'new\n${conflict('a', 'b')}mid\n${conflict('c', 'edited')}',
    );
    tester.binding
      ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
      ..handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.textContaining('File changed on disk'), findsOneWidget);
    expect(find.text('1 of 2 conflicts resolved'), findsOneWidget);

    await tester.tap(find.text('Use ours').last);
    await tester.pump();
    await tester.tap(find.text('Save resolution'));
    await tester.pumpAndSettle();
    expect(write.wroteContent, 'new\nb\nmid\nc\n');
  });

  testWidgets('coming back to an unchanged file says nothing', (tester) async {
    final read = _FakeRead(_conflictText);
    await tester.pumpWidget(_host(read, _FakeWrite(read)));
    await _pumpUntil(tester, find.text('Use ours'));
    await tester.tap(find.text('Use ours'));
    tester.binding
      ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
      ..handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.textContaining('File changed on disk'), findsNothing);
    expect(find.text('1 of 1 conflict resolved'), findsOneWidget);
  });

  testWidgets('Latin-1 and CRLF bytes outside the conflict are kept', (
    tester,
  ) async {
    Uint8List bytes(String text) => latin1.encode(text);
    final read = _FakeRead('')
      ..bytes = bytes('caf\u00E9\r\n${_conflictText}na\u00EFve\nend');
    final write = _FakeWrite(read);
    await tester.pumpWidget(_host(read, write));
    await _pumpUntil(tester, find.text('Use theirs'));
    await tester.tap(find.text('Use theirs'));
    await tester.pump();
    await tester.tap(find.text('Save resolution'));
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
    await _pumpUntil(tester, find.text('Open external editor'));
    expect(find.textContaining('UTF-16'), findsOneWidget);
    expect(find.text('Save resolution'), findsNothing);
  });

  testWidgets('longer markers are the conflict, shorter ones are text', (
    tester,
  ) async {
    final read = _FakeRead(
      '<<<<<<<<<< HEAD\n<<<<<<< text\n==========\nb\n>>>>>>>>>> x\n',
    )..markerSize = 10;
    final write = _FakeWrite(read);
    await tester.pumpWidget(_host(read, write));
    await _pumpUntil(tester, find.text('Use ours'));
    await tester.tap(find.text('Use ours'));
    await tester.pump();
    await tester.tap(find.text('Save resolution'));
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
      await _pumpUntil(tester, find.text('0 of 1 conflict resolved'));
      expect(write.stagedPaths, isNull);
      await tester.tap(find.text('Use ours'));
      await tester.pump();
      await tester.tap(find.text('Save resolution'));
      await tester.pumpAndSettle();
    }
    expect(write.wroteContent, 'in\n');
    expect(write.stagedPaths, ['conflict.txt']);
  });

  testWidgets('a file only one side has can be kept or deleted, not merged', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(_FakeRead('text\n'), _FakeWrite(), hasBothSides: false),
    );
    await _pumpUntil(tester, find.text('Open external editor'));
    expect(find.textContaining('or delete it'), findsOneWidget);
  });

  testWidgets('fits a narrow window with large text', (tester) async {
    tester.view
      ..physicalSize = const Size(360, 640)
      ..devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 1.3;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(_host(_FakeRead(_conflictText), _FakeWrite()));
    await _pumpUntil(tester, find.text('Use ours'));
    expect(tester.takeException(), isNull);
  });

  testWidgets('renders ours/theirs sides and choice buttons', (tester) async {
    await tester.pumpWidget(_host(_FakeRead(_conflictText), _FakeWrite()));
    await _pumpUntil(tester, find.text('Use ours'));

    expect(find.text('ours'), findsOneWidget);
    expect(find.text('theirs'), findsOneWidget);
    expect(find.text('Use ours'), findsOneWidget);
    expect(find.text('Use theirs'), findsOneWidget);
    expect(find.text('Use both'), findsOneWidget);
  });

  testWidgets('Save disabled until every conflict is chosen', (tester) async {
    await tester.pumpWidget(_host(_FakeRead(_conflictText), _FakeWrite()));
    await _pumpUntil(tester, find.text('0 of 1 conflict resolved'));

    expect(find.text('0 of 1 conflict resolved'), findsOneWidget);
    // Pick a side -> counter flips to resolved.
    await tester.tap(find.text('Use theirs'));
    await _pumpUntil(tester, find.text('1 of 1 conflict resolved'));
    expect(find.text('1 of 1 conflict resolved'), findsOneWidget);
  });

  testWidgets('saving writes the chosen side, stages, and fires onResolved',
      (tester) async {
    final write = _FakeWrite();
    var resolved = false;
    await tester.pumpWidget(
      _host(_FakeRead(_conflictText), write, onResolved: () => resolved = true),
    );
    await _pumpUntil(tester, find.text('Use theirs'));

    await tester.tap(find.text('Use theirs'));
    await tester.pump();
    await tester.tap(find.text('Save resolution'));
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

  testWidgets('offers external editor when no markers are present',
      (tester) async {
    var openedExternal = false;
    await tester.pumpWidget(
      _host(
        _FakeRead('just some text\n'),
        _FakeWrite(),
        path: 'plain.txt',
        onOpenExternal: () => openedExternal = true,
      ),
    );
    await _pumpUntil(tester, find.text('Open external editor'));

    expect(find.textContaining('No conflict markers'), findsOneWidget);
    expect(find.text('Open external editor'), findsOneWidget);

    await tester.tap(find.text('Open external editor'));
    await tester.pump();
    expect(openedExternal, isTrue);
  });
}
