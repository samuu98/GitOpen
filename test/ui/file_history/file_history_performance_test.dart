// Drags the cursor across 200 versions of a file of 2,000 lines, and writes the
// time each frame takes to build, lay out and paint to
// build/pipeline/file_history/frame_times.txt.
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/file_history/file_history_reader.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/main_view_provider.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/diff/file_diff.dart';
import 'package:gitopen/domain/files/file_content.dart';
import 'package:gitopen/domain/refs/branch.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/common/diff_line_row.dart';
import 'package:gitopen/ui/file_history/file_history_navigation.dart';
import 'package:gitopen/ui/file_history/file_history_view.dart';
import 'package:gitopen/ui/file_history/version_ruler.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

const _versions = 200;
const _lines = 2000;

class _Reader implements FileHistoryReader, BlobReader {
  int asked = 0;

  /// Each version changes, adds and removes lines at a few places.
  Uint8List _content(int version) {
    final random = math.Random(7);
    final changed = {
      for (var v = 0; v <= version; v++)
        for (var i = 0; i < 12; i++) random.nextInt(_lines): v,
    };
    return utf8.encode(
      [
        for (var i = 0; i < _lines; i++)
          if (changed[i] case final v?) ...[
            if (v % 5 > 0) '  final value$i = compute($i, revision: $v);\n',
            if (v % 3 == 0) '  // Noted in revision $v.\n',
          ] else
            '  return items.where((item) => item.id == $i).toList();\n',
      ].join(),
    );
  }

  @override
  Future<FileHistory> versions(
    RepoLocation repo,
    String path, {
    CommitSha? at,
    String? committedPath,
    Future<void>? cancel,
  }) async => FileHistory(
    path: path,
    versions: [
      for (var i = 0; i < _versions; i++)
        FileVersion(
          sha: CommitSha('$i'.padLeft(40, '0')),
          path: path,
          change: FileChangeKind.modified,
          summary: 'Change $i',
          authorName: 'Nora Lindqvist',
          authorEmail: 'nora@example.org',
          when: DateTime.utc(2020, 1, 1 + i),
          blob: '$i',
        ),
    ],
  );

  @override
  BlobReader openBlobs(RepoLocation repo) => this;

  @override
  Future<FileContent> read(String blob, {required int maxBytes}) async {
    asked++;
    final bytes = _contents[int.parse(blob)];
    return FileContent(exists: true, sizeBytes: bytes.length, bytes: bytes);
  }

  late final _contents = [
    for (var i = 0; i < _versions; i++) _content(i),
  ];

  @override
  void stop() {}

  @override
  void close() {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Git implements GitReadOperations {
  @override
  Future<List<Branch>> getLocalBranches(RepoLocation repo) async => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets('a drag across 200 versions of 2,000 lines', (tester) async {
    tester.view.physicalSize = const Size(1000, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const request = FileHistoryRequest(
      repo: RepoLocation(RepoId('repo'), 'C:/work/meridian', 'meridian'),
      path: 'lib/items.dart',
      back: MainView.graph,
    );
    final reader = _Reader().._contents;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          fileHistoryReaderProvider.overrideWithValue(reader),
          gitReadOperationsProvider.overrideWithValue(_Git()),
        ],
        child: MaterialApp(
          theme: ThemeData(extensions: [AppPalette.dark()]),
          home: const Scaffold(body: FileHistoryView(request: request)),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    final ruler = tester.getRect(find.byType(VersionRuler));
    final y = ruler.bottom - 60;
    final from = ruler.left + 158 + 15;
    final to = ruler.right - 15;

    // Forward and back, one version and more each frame.
    Future<List<int>> drag(int frames) async {
      final times = <int>[];
      final gesture = await tester.startGesture(Offset(from, y));
      for (var i = 0; i <= frames; i++) {
        final there = i * 2 <= frames ? i * 2 / frames : 2 - i * 2 / frames;
        await gesture.moveTo(Offset(from + (to - from) * there, y));
        final watch = Stopwatch()..start();
        await tester.pump(const Duration(microseconds: 16667));
        times.add(watch.elapsedMicroseconds);
        expect(
          tester.widgetList(find.byType(DiffLineRow)).length,
          lessThan(250),
          reason: 'only what is in view is built',
        );
      }
      await gesture.up();
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      return times;
    }

    await drag(100);
    final times = (await drag(400))..sort();
    String at(double part) =>
        (times[(times.length - 1) * part ~/ 1] / 1000).toStringAsFixed(1);
    final report =
        'frames ${times.length}, versions $_versions, lines $_lines\n'
        'median ${at(0.5)} ms, 90% ${at(0.9)} ms, 99% ${at(0.99)} ms, '
        'longest ${at(1)} ms\n'
        'over 16.7 ms: ${times.where((t) => t > 16667).length}\n'
        'contents read: ${reader.asked}\n'
        'debug build, flutter test, no screen reader, without rasterizing\n';
    File('build/pipeline/file_history/frame_times.txt')
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(report);
    debugPrint(report);
    expect(find.text('Version 1 of 200'), findsOneWidget);
  }, semanticsEnabled: false);
}
