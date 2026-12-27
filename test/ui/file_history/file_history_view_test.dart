import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/file_history/file_history_reader.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/main_view_provider.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/blame/blame_line.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/diff/file_diff.dart';
import 'package:gitopen/domain/files/file_content.dart';
import 'package:gitopen/domain/refs/branch.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/git_cli_file_history_reader.dart';
import 'package:gitopen/ui/common/diff_line_row.dart';
import 'package:gitopen/ui/file_history/blame_pane.dart';
import 'package:gitopen/ui/file_history/code_stage.dart';
import 'package:gitopen/ui/file_history/file_history_navigation.dart';
import 'package:gitopen/ui/file_history/file_history_view.dart';
import 'package:gitopen/ui/file_history/version_ruler.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// A history held in memory: the contents of the versions, null for a version
/// without the file.
class _Reader implements FileHistoryReader, BlobReader {
  _Reader(this.contents, {this.renamedAt});

  final List<List<int>?> contents;
  List<FileVersion>? history;

  /// The version that gave the file its name.
  final int? renamedAt;
  Exception? failure;

  /// Where it begins for the commit it was asked at.
  FileHistoryStart startsAt = FileHistoryStart.asked;

  /// Held back until completed.
  Completer<void>? versionsWait;
  Completer<void>? blobWait;
  String? slowBlob;
  Exception? blobFailure;

  FileVersion _version(int i) {
    final gone = contents[i] == null;
    return FileVersion(
      sha: CommitSha('${i + 1}'.padLeft(40, '0')),
      path: i < (renamedAt ?? 0) ? 'lib/old.txt' : 'lib/new.txt',
      previousPath: i == renamedAt ? 'lib/old.txt' : null,
      change: gone
          ? FileChangeKind.deleted
          : i == 0 || contents[i - 1] == null
          ? FileChangeKind.added
          : FileChangeKind.modified,
      summary: 'Change ${i + 1}',
      authorName: 'Nora Lindqvist',
      authorEmail: 'nora@example.org',
      when: DateTime.utc(2020, 1, 1 + i, 12),
      blob: gone ? null : '$i',
      parentBlob: i == 0 || contents[i - 1] == null ? null : '${i - 1}',
    );
  }

  @override
  Future<FileHistory> versions(
    RepoLocation repo,
    String path, {
    CommitSha? at,
    String? committedPath,
    Future<void>? cancel,
  }) async {
    await versionsWait?.future;
    if (failure case final failure?) throw failure;
    return FileHistory(
      path: 'lib/new.txt',
      versions:
          history ?? [for (var i = 0; i < contents.length; i++) _version(i)],
      start: math.max(0, (history ?? contents).length - 1),
      startsAt: startsAt,
    );
  }

  @override
  BlobReader openBlobs(RepoLocation repo) => this;

  @override
  Future<FileContent> read(String blob, {required int maxBytes}) async {
    if (blob == slowBlob) await blobWait!.future;
    if (blobFailure case final failure?) throw failure;
    final bytes = contents[int.parse(blob)]!;
    return FileContent(
      exists: true,
      sizeBytes: bytes.length,
      bytes: bytes.length > maxBytes ? null : Uint8List.fromList(bytes),
    );
  }

  @override
  void stop() {}

  @override
  void close() {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Git implements GitReadOperations {
  final List<CommitSha?> blamed = [];
  List<BlameLine> lines = const [];

  @override
  Future<List<BlameLine>> getBlame(
    RepoLocation repo,
    String path, {
    CommitSha? at,
  }) async {
    blamed.add(at);
    return lines;
  }

  @override
  Future<List<Branch>> getLocalBranches(RepoLocation repo) async => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

List<int> _text(Iterable<String> lines) => utf8.encode('${lines.join('\n')}\n');

Finder _line(String text) => find.byWidgetPredicate(
  (widget) => widget is DiffLineRow && widget.piece.text == text,
  description: 'the line "$text"',
);

Finder _position(int version, int count) =>
    find.text('Version $version of $count');

/// How far the label above the cursor is turned, in degrees.
double _tilt(WidgetTester tester) {
  final transform = tester.widget<Transform>(
    find
        .ancestor(
          of: find.textContaining(RegExp(r'^Version \d+ of \d+$')),
          matching: find.byType(Transform),
        )
        .first,
  );
  final matrix = transform.transform;
  return math.atan2(matrix.entry(1, 0), matrix.entry(0, 0)) * 180 / math.pi;
}

void main() {
  late ProviderContainer container;

  Future<void> open(
    WidgetTester tester,
    _Reader reader, {
    bool still = false,
    Size size = const Size(1000, 700),
    CommitSha? at,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final request = FileHistoryRequest(
      repo: const RepoLocation(
        RepoId('repo'),
        'C:/work/meridian',
        'meridian',
      ),
      path: 'lib/new.txt',
      at: at,
      back: MainView.changes,
    );
    container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        fileHistoryReaderProvider.overrideWithValue(reader),
        gitReadOperationsProvider.overrideWithValue(_Git()),
        fileHistoryRequestProvider.overrideWith((_) => request),
        mainViewProvider.overrideWith((_) => MainView.fileHistory),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: ThemeData(extensions: [AppPalette.dark()]),
          home: MediaQuery(
            data: MediaQueryData(size: size, disableAnimations: still),
            child: Scaffold(body: FileHistoryView(request: request)),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
  }

  Future<void> key(WidgetTester tester, LogicalKeyboardKey key) async {
    await tester.sendKeyEvent(key);
    await tester.pump();
  }

  Future<void> rest(WidgetTester tester) async {
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  testWidgets('a branch is compared with its own parent across a merge', (
    tester,
  ) async {
    final raw = [
      '\x01aaaaaaa\x00N\x00n@x.y\x001700000000\x00Base',
      '\n:000000 100644 0000000 0000001 A',
      'a.txt',
      '\x01bbbbbbb\x00N\x00n@x.y\x001700000001\x00Main',
      '\n:100644 100644 0000001 0000002 M',
      'a.txt',
      '\x01ccccccc\x00N\x00n@x.y\x001700000002\x00Side',
      '\n:100644 100644 0000001 0000003 M',
      'a.txt',
      '\x01ddddddd\x00N\x00n@x.y\x001700000003\x00Merge',
      '::100644 100644 100644 0000002 0000003 0000004 MM',
      'a.txt',
      'a.txt',
      'a.txt',
      '',
    ].join('\x00');
    final reader = _Reader([
      null,
      _text(['base']),
      _text(['base', 'main']),
      _text(['side', 'base']),
      _text(['side', 'base', 'main']),
    ])..history = parseFileVersions(raw);
    await open(tester, reader, still: true);
    await rest(tester);
    List<String>? before() =>
        tester.widget<CodeStage>(find.byType(CodeStage)).before;
    expect(before(), ['base', 'main']);
    await key(tester, LogicalKeyboardKey.arrowLeft);
    await rest(tester);
    expect(before(), ['base']);
    expect(find.text('1 line added'), findsOneWidget);
    expect(find.textContaining('removed'), findsNothing);
  });

  testWidgets('history shows the LFS object size instead of its pointer', (
    tester,
  ) async {
    await open(
      tester,
      _Reader([
        _text([
          'version https://git-lfs.github.com/spec/v1',
          'oid sha256:${'f' * 64}',
          'size 2097152',
        ]),
      ]),
    );
    await rest(tester);
    expect(find.text('Stored in Git LFS · 2.0 MB'), findsOneWidget);
    expect(find.byType(CodeStage), findsNothing);
  });

  final five = _Reader([
    for (var i = 0; i < 5; i++) _text(['first', 'version ${i + 1}', 'last']),
  ]);

  testWidgets('the keys move through the versions', (tester) async {
    await open(tester, five);
    expect(_position(5, 5), findsOneWidget);
    expect(_line('version 5'), findsOneWidget);

    for (final (press, version) in [
      (LogicalKeyboardKey.arrowLeft, 4),
      (LogicalKeyboardKey.arrowRight, 5),
      (LogicalKeyboardKey.arrowRight, 5),
      (LogicalKeyboardKey.home, 1),
      (LogicalKeyboardKey.arrowLeft, 1),
      (LogicalKeyboardKey.end, 5),
    ]) {
      await key(tester, press);
      expect(_position(version, 5), findsOneWidget);
      expect(_line('version $version'), findsOneWidget);
      expect(find.byType(DiffLineRow), findsNWidgets(3));
      expect(find.text('Change $version'), findsOneWidget);
    }
    expect(find.text('1 line added, 1 line removed'), findsOneWidget);
  });

  for (final (startsAt, says) in [
    (FileHistoryStart.asked, null),
    (
      FileHistoryStart.unchanged,
      'Commit abcdef1 did not change this file. This is the version it has.',
    ),
    (
      FileHistoryStart.missing,
      'The version of commit abcdef1 was not found. This is the newest one.',
    ),
  ]) {
    testWidgets('opened at a commit, ${startsAt.name}', (tester) async {
      await open(
        tester,
        _Reader([
          _text(['a']),
          _text(['b']),
        ])..startsAt = startsAt,
        at: CommitSha('abcdef1'.padRight(40, '0')),
      );
      await rest(tester);
      final note = find.textContaining('abcdef1');
      expect(note, says == null ? findsNothing : findsOneWidget);
      if (says != null) expect(find.text(says), findsOneWidget);
      // It is about where the history began.
      await key(tester, LogicalKeyboardKey.arrowLeft);
      await rest(tester);
      expect(note, findsNothing);
    });
  }

  testWidgets('manual jumps interrupt playback at the chosen text', (
    tester,
  ) async {
    await open(
      tester,
      _Reader([
        _text(['top', 'goes', 'end']),
        _text(['top', 'one', 'two', 'three', 'end']),
        _text(['top', 'end']),
      ]),
    );
    await key(tester, LogicalKeyboardKey.home);
    await rest(tester);
    final height = tester.getSize(_line('top')).height;
    double end() => tester.getTopLeft(_line('end')).dy;
    final top = tester.getTopLeft(_line('top')).dy;
    expect(end(), closeTo(top + 2 * height, 0.01));

    await key(tester, LogicalKeyboardKey.space);
    await tester.pump(const Duration(milliseconds: 900));
    await tester.pump(const Duration(milliseconds: 60));
    expect(_line('goes'), findsOneWidget, reason: 'it is still leaving');
    expect(_line('two'), findsOneWidget);
    final onTheWay = end();
    expect(onTheWay, greaterThan(top + 2 * height));
    expect(onTheWay, lessThan(top + 4 * height));

    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(_line('two'), findsNothing);
    expect(end(), closeTo(top + height, 0.01));
    expect(find.byType(DiffLineRow), findsNWidgets(2));
  });

  testWidgets('blame repeats a credit only at a new run or viewport', (
    tester,
  ) async {
    await open(tester, five);
    (container.read(gitReadOperationsProvider) as _Git).lines = [
      for (var i = 1; i <= 80; i++)
        BlameLine(
          lineNumber: i,
          content: 'code $i',
          sha: CommitSha((i == 3 ? 'b' : 'a') * 40),
          authorName: i == 3 ? 'Sam' : 'Kai',
          authorTime: DateTime(2001, 4, 12),
        ),
    ];
    await tester.tap(find.byType(Switch));
    await rest(tester);
    expect(find.text('Kai'), findsNWidgets(2));
    expect(find.text('Sam'), findsOneWidget);
    expect(find.text('12 Apr 2001'), findsNWidgets(3));
    final pane = find.byType(BlamePane);
    final row = tester.getSize(find.text('code 5')).height;
    tester.widget<BlamePane>(pane).scroll.jumpTo(row * 20.5);
    await tester.pump();
    expect(find.text('Kai').hitTestable(), findsOneWidget);
    expect(find.text('12 Apr 2001').hitTestable(), findsOneWidget);
    expect(find.text('Sam').hitTestable(), findsNothing);
    expect(
      tester.getTopLeft(find.text('Kai').hitTestable()).dy,
      inInclusiveRange(
        tester.getTopLeft(pane).dy,
        tester.getTopLeft(pane).dy + row * 2,
      ),
    );
  });

  testWidgets('Blame reads the version one stops at, not those gone past', (
    tester,
  ) async {
    await open(tester, five);
    await tester.tap(find.byType(Switch));
    await rest(tester);
    final git = container.read(gitReadOperationsProvider) as _Git;
    expect(git.blamed, hasLength(1));
    for (var i = 0; i < 3; i++) {
      await key(tester, LogicalKeyboardKey.arrowLeft);
      await tester.pump(const Duration(milliseconds: 30));
    }
    expect(_position(2, 5), findsOneWidget);
    await rest(tester);
    expect(git.blamed, hasLength(2));
  });

  testWidgets('with reduced motion a version is there at once', (tester) async {
    await open(tester, five, still: true);
    await key(tester, LogicalKeyboardKey.home);
    expect(_line('version 1'), findsOneWidget);
    expect(_line('version 5'), findsNothing);
    final ruler = tester.getRect(find.byType(VersionRuler));
    final gesture = await tester.startGesture(
      Offset(ruler.left + 200, ruler.bottom - 60),
    );
    await gesture.moveTo(Offset(ruler.right - 40, ruler.bottom - 60));
    await tester.pump(const Duration(milliseconds: 16));
    expect(_position(5, 5), findsOneWidget);
    expect(_tilt(tester), 0);
    await gesture.up();
  });

  testWidgets('dragging moves the cursor, whose label tilts and settles', (
    tester,
  ) async {
    await open(tester, five);
    final ruler = tester.getRect(find.byType(VersionRuler));
    final gesture = await tester.startGesture(
      Offset(ruler.left + 180, ruler.bottom - 60),
    );
    await tester.pump(const Duration(milliseconds: 16));
    expect(_position(1, 5), findsOneWidget);
    var widest = 0.0;
    for (var x = 180.0; x < ruler.width - 40; x += 60) {
      await gesture.moveTo(Offset(ruler.left + x, ruler.bottom - 60));
      await tester.pump(const Duration(milliseconds: 16));
      final tilt = _tilt(tester);
      expect(tilt.abs(), lessThanOrEqualTo(12.001));
      widest = math.min(widest, tilt);
    }
    expect(widest, lessThan(-6), reason: 'to the right, its top stays behind');
    expect(_position(5, 5), findsOneWidget);
    await gesture.up();
    await rest(tester);
    await rest(tester);
    expect(_tilt(tester), 0);
    expect(_line('version 5'), findsOneWidget);
    expect(tester.hasRunningAnimations, isFalse);
  });

  testWidgets('Space plays to the end and pauses', (tester) async {
    await open(tester, five);
    // From the end it starts again.
    await key(tester, LogicalKeyboardKey.space);
    expect(_position(1, 5), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 900));
    expect(_position(2, 5), findsOneWidget);
    await key(tester, LogicalKeyboardKey.space);
    await tester.pump(const Duration(seconds: 3));
    expect(_position(2, 5), findsOneWidget);
    await key(tester, LogicalKeyboardKey.space);
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 900));
    }
    expect(_position(5, 5), findsOneWidget);
    expect(find.byTooltip('Play the history'), findsOneWidget);
    await rest(tester);
  });

  testWidgets('Escape stops playback before leaving the history', (
    tester,
  ) async {
    await open(tester, five);
    await key(tester, LogicalKeyboardKey.space);
    await key(tester, LogicalKeyboardKey.escape);
    expect(container.read(mainViewProvider), MainView.fileHistory);
    await rest(tester);
    expect(_position(1, 5), findsOneWidget);
    await key(tester, LogicalKeyboardKey.escape);
    expect(container.read(mainViewProvider), MainView.changes);
  });

  testWidgets('the whole text can be copied', (tester) async {
    final lines = [for (var i = 0; i < 400; i++) 'line $i'];
    await open(tester, _Reader([_text(lines)]));
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      },
    );
    // Each scroll view tells the one around it of its text a frame later.
    await rest(tester);
    await tester.tap(_line('line 2'), kind: PointerDeviceKind.mouse);
    await tester.pump(const Duration(milliseconds: 500));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(copied, lines.join('\n'));
  });

  testWidgets('each version is told to a screen reader', (tester) async {
    final semantics = tester.ensureSemantics();
    await open(
      tester,
      _Reader([
        for (var i = 0; i < 3; i++) _text(['$i']),
      ]),
    );
    await key(tester, LogicalKeyboardKey.arrowLeft);
    final slider = tester.getSemantics(
      find.bySemanticsLabel('Versions of lib/new.txt'),
    );
    expect(
      slider,
      isSemantics(
        isSlider: true,
        value: 'Version 2 of 3, 2 Jan 2020, Nora Lindqvist, Change 2',
        hasIncreaseAction: true,
        hasDecreaseAction: true,
      ),
    );
    expect(
      tester.getSemantics(
        find.bySemanticsLabel(
          'Version 2 of 3, 2 Jan 2020, Nora Lindqvist, Change 2',
        ),
      ),
      isSemantics(isLiveRegion: true),
    );
    semantics.dispose();
  });

  testWidgets('a change out of view is brought into it, until one scrolls', (
    tester,
  ) async {
    final lines = [for (var i = 0; i < 500; i++) 'line $i'];
    await open(
      tester,
      _Reader([
        _text(lines),
        _text([...lines]..[400] = 'changed 400'),
        _text([...lines]..[20] = 'changed 20'),
      ]),
    );
    await rest(tester);
    expect(_line('changed 20'), findsOneWidget);
    await key(tester, LogicalKeyboardKey.arrowLeft);
    await rest(tester);
    await rest(tester);
    expect(_line('changed 400'), findsOneWidget);
    await key(tester, LogicalKeyboardKey.arrowUp);
    await rest(tester);
    await key(tester, LogicalKeyboardKey.arrowRight);
    await rest(tester);
    await rest(tester);
    expect(_line('changed 20'), findsNothing);
    expect(_line('line 395'), findsOneWidget);
  });

  group('says in words', () {
    Future<void> says(
      WidgetTester tester,
      _Reader reader,
      List<String> words,
    ) async {
      await open(tester, reader);
      await rest(tester);
      for (final text in words) {
        expect(find.textContaining(text), findsWidgets, reason: text);
      }
    }

    testWidgets('a deleted file, and one that came back', (tester) async {
      await says(
        tester,
        _Reader([
          _text(['a']),
          null,
          _text(['b']),
          null,
        ]),
        ['The file was deleted here', 'This commit deleted the file.'],
      );
      await key(tester, LogicalKeyboardKey.arrowLeft);
      await rest(tester);
      expect(_line('b'), findsOneWidget);
      expect(find.text('Added again after it was deleted.'), findsOneWidget);
    });

    testWidgets('a rename', (tester) async {
      await says(
        tester,
        _Reader([
          _text(['a']),
          _text(['a', 'b']),
        ], renamedAt: 1),
        ['Renamed from lib/old.txt.', '1 line added'],
      );
      await key(tester, LogicalKeyboardKey.arrowLeft);
      expect(find.text('lib/old.txt'), findsOneWidget);
    });

    testWidgets('a single version', (tester) async {
      await says(
        tester,
        _Reader([
          _text(['a']),
        ]),
        ['Version 1 of 1', 'The first version of the file.'],
      );
    });

    testWidgets('a file in no commit', (tester) async {
      await says(tester, _Reader([]), ['No versions yet']);
      await key(tester, LogicalKeyboardKey.escape);
      expect(container.read(mainViewProvider), MainView.changes);
    });

    testWidgets('a binary file', (tester) async {
      await says(
        tester,
        _Reader([
          [1, 0, 2],
        ]),
        ['A binary file', 'This version is 3 B'],
      );
    });

    testWidgets('a very large file', (tester) async {
      await says(tester, _Reader([List.filled(3 * 1024 * 1024, 0x61)]), [
        'Too large to show',
        '3.0 MB',
      ]);
    });

    testWidgets('an empty file', (tester) async {
      await says(tester, _Reader([[]]), ['The file is empty in this version']);
    });

    testWidgets('a missing newline at the end', (tester) async {
      await says(
        tester,
        _Reader([
          utf8.encode('a\nb\n'),
          utf8.encode('a\nb'),
        ]),
        [
          'Only the newline at the end changed.',
          'No newline at the end of the file.',
        ],
      );
    });

    testWidgets('a history that git could not read', (tester) async {
      final reader = _Reader([
        _text(['a']),
      ])..failure = const GitReadException(GitErrorKind.other, 'bad object');
      await says(tester, reader, [
        'Could not load the history of this file',
        'bad object',
      ]);
      reader.failure = null;
      await tester.tap(find.text('Retry'));
      await tester.pump();
      await rest(tester);
      expect(_line('a'), findsOneWidget);
    });

    testWidgets('a version that git could not read', (tester) async {
      final reader = _Reader([
        _text(['a']),
      ])..blobFailure = const GitReadException(GitErrorKind.other, 'gone');
      await says(tester, reader, ['Could not read version 1', 'gone']);
      reader.blobFailure = null;
      await tester.tap(find.text('Retry'));
      await tester.pump();
      await rest(tester);
      expect(_line('a'), findsOneWidget);
    });
  });

  testWidgets('waits for the history without blocking the way back', (
    tester,
  ) async {
    final reader = _Reader([
      _text(['a']),
    ])..versionsWait = Completer();
    await open(tester, reader);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byTooltip('Back (Esc)'), findsOneWidget);
    await key(tester, LogicalKeyboardKey.escape);
    expect(container.read(mainViewProvider), MainView.changes);
    reader.versionsWait!.complete();
    await rest(tester);
  });

  testWidgets('keeps the code on show while the next one is read', (
    tester,
  ) async {
    final late = _Reader(five.contents)
      ..slowBlob = '3'
      ..blobWait = Completer();
    await open(tester, late);
    await key(tester, LogicalKeyboardKey.arrowLeft);
    await rest(tester);
    expect(_position(4, 5), findsOneWidget);
    expect(_line('version 5'), findsOneWidget);
    expect(find.text('Reading version 4…'), findsOneWidget);
    late.blobWait!.complete();
    await rest(tester);
    expect(find.text('Reading version 4…'), findsNothing);
    expect(_line('version 4'), findsOneWidget);
  });

  testWidgets('a thousand versions fit and are all reached', (tester) async {
    await open(
      tester,
      _Reader([
        for (var i = 0; i < 1000; i++) _text(['version ${i + 1}']),
      ]),
    );
    final ruler = tester.getRect(find.byType(VersionRuler));
    Future<void> press(double x) async {
      await tester.tapAt(Offset(x, ruler.bottom - 60));
      await tester.pump();
    }

    await press(ruler.left + 158 + 14);
    expect(_position(1, 1000), findsOneWidget);
    await press(ruler.right - 14);
    expect(_position(1000, 1000), findsOneWidget);
    await key(tester, LogicalKeyboardKey.arrowLeft);
    expect(_position(999, 1000), findsOneWidget);
    await rest(tester);
    expect(_line('version 999'), findsOneWidget);
  });
}
