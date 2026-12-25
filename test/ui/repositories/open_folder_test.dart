// The real window over throwaway folders.
@Timeout(Duration(minutes: 4))
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/launcher/folder_picker.dart';
import 'package:gitopen/application/main_view_provider.dart';
import 'package:gitopen/application/operations/running_operation.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/settings/app_settings.dart';
import 'package:gitopen/ui/shell/repo_selector.dart';
import 'package:path/path.dart' as p;

import '../../_helpers/app_window.dart';
import '../../_helpers/screenshot.dart';

class _Picker implements FolderPicker {
  final answers = <String>[];
  @override
  Future<String?> pickFolder(String title) async =>
      answers.isEmpty ? null : answers.removeAt(0);
}

void main() {
  late Directory root;
  late _Picker picker;

  setUpAll(loadAppFonts);
  setUp(() {
    root = Directory.systemTemp.createTempSync('gitopen_demo');
    picker = _Picker();
  });
  tearDown(() => deleteWhenFree(root));

  String folder(String name, {int files = 0}) {
    final path = p.join(root.path, name);
    Directory(path).createSync(recursive: true);
    for (var i = 1; i <= files; i++) {
      File(p.join(path, 'page $i.txt')).writeAsStringSync('Page $i\n');
    }
    return path;
  }

  Future<AppWindow> open(WidgetTester tester, {String? repoPath}) =>
      AppWindow.open(
        tester,
        size: const Size(1200, 800),
        theme: AppTheme.light,
        repoPath: repoPath,
        overrides: [folderPickerProvider.overrideWithValue(picker)],
      );

  testWidgets('a folder without history can become a repository', (
    tester,
  ) async {
    picker.answers.addAll([folder('empty'), folder('site', files: 3)]);
    final app = await open(tester);
    await app.tap(find.text('Open repository'));
    await app.waitFor(find.text('This folder has no history yet'));
    expect(find.textContaining('Git repository'), findsNothing);
    expect(find.text('Retry'), findsNothing);

    await app.tap(find.text('Choose another folder'));
    await app.waitFor(find.text(p.join(root.path, 'site')));
    expect(find.text('This folder has no history yet'), findsOneWidget);
    await app.tap(find.text('Start a repository here'));
    await app.waitFor(find.text('See the 3 files here'));
    expect(Directory(p.join(root.path, 'site', '.git')).existsSync(), isTrue);
    expect(Directory(p.join(root.path, 'empty', '.git')).existsSync(), isFalse);

    await app.tap(find.text('See the 3 files here'));
    expect(app.container.read(mainViewProvider), MainView.changes);
    await app.close();
  });

  testWidgets('the empty history of an empty folder says what to do', (
    tester,
  ) async {
    picker.answers.add(folder('site'));
    final app = await open(tester);
    await app.tap(find.text('Create'));
    await app.waitFor(find.text('No commits in this repository'));
    expect(find.textContaining('Put files in its folder'), findsOneWidget);
    expect(find.textContaining('See the'), findsNothing);
    await app.close();
  });

  testWidgets('files inside a folder are not counted as one', (tester) async {
    folder('site/photos', files: 2);
    picker.answers.add(folder('site', files: 1));
    final app = await open(tester);
    await app.tap(find.text('Create'));
    await app.waitFor(find.text('See the files here'));
    await app.close();
  });

  testWidgets('a missing folder keeps its message and Retry', (tester) async {
    picker.answers.add(p.join(root.path, 'gone'));
    final app = await open(tester);
    await app.tap(find.text('Open repository'));
    await app.waitFor(find.text('Retry'));
    expect(find.textContaining('no longer exists'), findsWidgets);
    expect(find.text('This folder has no history yet'), findsNothing);
    await app.close();
  });

  testWidgets('the menu of repositories offers the same', (tester) async {
    final open_ = folder('site');
    Process.runSync('git', ['init', '-q'], workingDirectory: open_);
    picker.answers.addAll([
      folder('site/pages', files: 1),
      folder('book', files: 1),
    ]);
    final app = await open(tester, repoPath: open_);
    await app.tap(find.byType(RepoSelector));
    await app.tap(find.text('Open repository…'));
    // A repository inside another one is not what they are after.
    await app.waitFor(find.text('This folder is inside a repository'));
    expect(find.text('Start a repository here'), findsNothing);
    expect(
      find.text('It belongs to the repository in $open_'),
      findsOneWidget,
    );
    await app.tap(find.text('Choose another folder'));
    await app.waitFor(find.text('This folder has no history yet'));
    // Said once: no toast beside it.
    expect(find.text('Open repository'), findsNothing);
    await app.tap(find.text('Start a repository here'));
    await app.waitFor(find.text('See the file here'));
    expect(
      app.container
          .read(operationsProvider)
          .where((op) => op.status == OperationStatus.failed)
          .map((op) => op.quiet),
      [true, true],
    );
    // What the first repository was still reading ends too.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(seconds: 1)),
    );
    await app.settle();
    await app.close();
  });
}
