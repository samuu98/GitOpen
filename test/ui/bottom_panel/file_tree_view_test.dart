import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/settings/app_settings_notifier.dart';
import 'package:gitopen/application/settings/settings_store.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/files/file_tree_entry.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/bottom_panel/file_tree_view.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

final class _FakeReadOps implements GitReadOperations {
  @override
  Future<List<FileTreeEntry>> getFileTree(
    RepoLocation repo,
    CommitSha sha,
    String path, {
    bool recursive = false,
  }) async {
    expect(recursive, isTrue);
    return const [
      FileTreeEntry(
        name: 'deep.txt',
        fullPath: 'dir/sub/deep.txt',
        kind: FileTreeKind.blob,
        sizeBytes: 2,
      ),
      FileTreeEntry(
        name: 'root.txt',
        fullPath: 'root.txt',
        kind: FileTreeKind.blob,
        sizeBytes: 2,
      ),
    ];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

final class _FakeSettingsStore implements SettingsStore {
  _FakeSettingsStore(this.seed);
  final Map<String, dynamic> seed;

  @override
  Future<Map<String, dynamic>> readAll() async => seed;

  @override
  Future<void> put(String key, dynamic value) async {}
}

/// A commit with 50 folders of 1,000 files.
final class _ManyFiles implements GitReadOperations {
  _ManyFiles([this.count = 50000]);
  final int count;

  @override
  Future<List<FileTreeEntry>> getFileTree(
    RepoLocation repo,
    CommitSha sha,
    String path, {
    bool recursive = false,
  }) async => [
    for (var i = 0; i < count; i++)
      FileTreeEntry(
        name: 'f$i.txt',
        fullPath: 'd${i ~/ 1000}/f$i.txt',
        kind: FileTreeKind.blob,
        sizeBytes: 1500000,
      ),
  ];

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

Future<void> _pump(
  WidgetTester tester, {
  required bool asTree,
  GitReadOperations? git,
}) async {
  final repo = RepoLocation(RepoId.newId(), 'unused', 'repo');
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        gitReadOperationsProvider.overrideWithValue(git ?? _FakeReadOps()),
        appSettingsProvider.overrideWith(
          (ref) => AppSettingsNotifier(
            _FakeSettingsStore({'file_lists_as_tree': asTree}),
          ),
        ),
      ],
      child: MaterialApp(
        theme: ThemeData(extensions: [AppPalette.dark()]),
        home: Scaffold(
          body: SizedBox(
            width: 520,
            height: 400,
            child: FileTreeViewWidget(repo: repo, sha: CommitSha('a' * 40)),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('tree mode folds the recursive listing', (tester) async {
    await _pump(tester, asTree: true);
    expect(find.text('dir/sub'), findsOneWidget); // compressed chain
    expect(find.text('deep.txt'), findsOneWidget);
    expect(find.text('root.txt'), findsOneWidget);
    expect(find.text('dir/sub/deep.txt'), findsNothing);
  });

  testWidgets('flat mode lists full paths', (tester) async {
    await _pump(tester, asTree: false);
    expect(find.text('dir/sub/deep.txt'), findsOneWidget);
    expect(find.text('root.txt'), findsOneWidget);
    expect(find.text('dir/sub'), findsNothing);
  });

  testWidgets('the file menu marks its row without shifting the file', (
    tester,
  ) async {
    await _pump(tester, asTree: true);
    final file = find.text('root.txt');
    final before = tester.getRect(file);
    await tester.tap(file, buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    expect(find.text('File history'), findsOneWidget);
    expect(tester.getRect(file), before);
  });

  testWidgets('sizes have a unit', (tester) async {
    await _pump(tester, asTree: true);
    expect(find.text('2 B'), findsNWidgets(2));
  });

  testWidgets('a folder of a commit with 50,000 files closes in a frame', (
    tester,
  ) async {
    for (final count in [2000, 50000]) {
      await tester.pumpWidget(const SizedBox());
      await _pump(tester, asTree: true, git: _ManyFiles(count));
      expect(find.text('f1.txt'), findsOneWidget);
      expect(find.text('1.4 MB'), findsWidgets);
      final files = find.byIcon(Icons.insert_drive_file_outlined);
      expect(files.evaluate().length, lessThan(60));

      final work = <int>[];
      for (var i = 0; i < 11; i++) {
        await tester.tap(find.text('d0'));
        final watch = Stopwatch()..start();
        await tester.pump();
        work.add(watch.elapsedMicroseconds);
        expect(find.text('f1.txt'), i.isEven ? findsNothing : findsOneWidget);
        await tester.pump(const Duration(seconds: 1));
      }
      work.sort();
      debugPrint('folder click, $count files: median ${work[5] / 1000} ms');
    }
  });

  testWidgets('hovering a file shows its history button in the same row', (
    tester,
  ) async {
    await _pump(tester, asTree: true);
    final before = tester.getRect(find.text('root.txt'));
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(before.center);
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.history), findsOneWidget);
    expect(tester.getRect(find.text('root.txt')).top, before.top);
    expect(tester.takeException(), isNull);
  });
}
