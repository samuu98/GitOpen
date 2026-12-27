// The real window over throwaway folders.
@Timeout(Duration(minutes: 4))
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/application/launcher/folder_picker.dart';
import 'package:gitopen/application/launcher/repo_folder_scanner.dart';
import 'package:gitopen/application/main_view_provider.dart';
import 'package:gitopen/application/operations/running_operation.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/settings/app_settings.dart';
import 'package:gitopen/ui/operations/toast_overlay.dart';
import 'package:gitopen/ui/repositories/repos_folder.dart';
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

/// Ends when told to.
class _SlowScanner implements RepoFolderScanner {
  _SlowScanner({required this.found});
  List<String> found;
  int asked = 0;
  bool Function()? isStopped;
  Completer<void> _ended = Completer();

  void end() => _ended.complete();

  @override
  Future<List<String>> findRepositories(
    String parentPath, {
    bool Function()? isStopped,
    void Function(int count, String path)? onProgress,
  }) async {
    asked++;
    this.isStopped = isStopped;
    onProgress?.call(3, 'work/harbour');
    _ended = Completer();
    await _ended.future;
    return found;
  }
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

  Future<AppWindow> open(
    WidgetTester tester, {
    String? repoPath,
    RepoFolderScanner? scanner,
  }) => AppWindow.open(
    tester,
    size: const Size(1200, 800),
    theme: AppTheme.light,
    repoPath: repoPath,
    overrides: [
      folderPickerProvider.overrideWithValue(picker),
      if (scanner != null) repoFolderScannerProvider.overrideWithValue(scanner),
    ],
  );

  testWidgets('a lost recent folder can be found or forgotten', (tester) async {
    final app = await open(tester);
    final manager = app.container.read(workspaceManagerProvider.notifier);
    try {
      await tester.runAsync(() async {
        await app.container.read(repositoryRegistryProvider).add(
          p.join(root.path, 'lost'),
        );
        await manager.loadAll();
      });
      await app.waitFor(find.text('lost'));
      expect(find.text('Pull'), findsNothing);
      expect(find.text('Push'), findsNothing);
      await app.tap(find.text('lost'));
      await app.waitFor(find.textContaining('no longer exists'));
      expect(find.text('Find the folder…'), findsOneWidget);
      await app.tap(find.text('Find the folder…'));
      expect(app.container.read(workspaceManagerProvider), hasLength(1));
      await app.tap(find.text('Remove from the list'));
      await app.waitFor(find.text('Welcome to GitOpen'));
      expect(app.container.read(workspaceManagerProvider), isEmpty);
    } finally {
      await app.close();
    }
  });

  testWidgets('a relocated repository replaces its missing entry', (
    tester,
  ) async {
    final path = folder('station');
    Process.runSync('git', ['init', '-q', '-b', 'main', path]);
    picker.answers.add(path);
    final app = await open(tester);
    try {
      await tester.runAsync(() async {
        await app.container.read(repositoryRegistryProvider).add(
          p.join(root.path, 'lost'),
        );
        await app.container.read(workspaceManagerProvider.notifier).loadAll();
      });
      await app.tap(find.text('lost'));
      await app.tap(find.text('Find the folder…'));
      await app.waitFor(find.text('No commits in this repository'));
      final opened = app.container.read(workspaceManagerProvider).single;
      expect(opened.location.displayName, 'station');
      expect(app.container.read(activeWorkspaceIdProvider), opened.location.id);
    } finally {
      await app.close();
    }
  });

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
    final failure = app.container.read(operationsProvider).first;
    expect(failure.title, contains(p.join(root.path, 'gone')));
    expect(find.text('This folder has no history yet'), findsNothing);
    await app.close();
  });

  /// What the first repository was still reading ends too.
  Future<void> closeOnceRead(AppWindow app) async {
    await app.tester.runAsync(
      () => Future<void>.delayed(const Duration(seconds: 1)),
    );
    await app.settle();
    await app.close();
  }

  void repository(String name) => Process.runSync('git', [
    'init',
    '-q',
  ], workingDirectory: folder(name));

  Iterable<String> listed(AppWindow app) => app.container
      .read(workspaceManagerProvider)
      .map((w) => w.location.displayName);

  Future<void> opened(AppWindow app, String label) async {
    await app.waitFor(
      find.byWidgetPredicate(
        (w) => w is ToastOverlay && app.container.read(operationsProvider).any(
          (op) => op.title == label && op.status == OperationStatus.success,
        ),
      ),
    );
    expect(find.text(label), findsNothing);
  }

  testWidgets('a folder that holds repositories offers to open them', (
    tester,
  ) async {
    repository('work/api');
    repository('work/more/site');
    picker.answers.add(p.join(root.path, 'work'));
    final app = await open(tester);
    await app.tap(find.text('Open repository'));
    await app.waitFor(find.text('Open the repositories in it (2)'));
    expect(find.text('There are 2 repositories in it.'), findsOneWidget);
    // It has the focus, not the one that would start a repository.
    await app.press(LogicalKeyboardKey.enter);
    await opened(app, 'Opened 2 repositories');
    expect(listed(app), unorderedEquals(['api', 'site']));
    expect(
      app.container.read(activeWorkspaceIdProvider),
      isNotNull,
      reason: 'none was open',
    );
    expect(Directory(p.join(root.path, 'work', '.git')).existsSync(), isFalse);
    await closeOnceRead(app);
  });

  testWidgets('the search in the dialog shows, and can be stopped', (
    tester,
  ) async {
    picker.answers.add(folder('work'));
    final scanner = _SlowScanner(found: ['somewhere']);
    final app = await open(tester, scanner: scanner);
    await app.tap(find.text('Open repository'));
    await app.waitFor(
      find.textContaining('3 found'),
      brief: true,
    );
    await tester.tap(find.text('Stop'));
    await tester.pump();
    expect(scanner.isStopped!(), isTrue);
    scanner.end();
    await app.waitFor(find.text('Stopped with 1 found.'));
    expect(find.text('Stop'), findsNothing);
    await app.tap(find.text('Cancel'));
    await app.close();
  });

  testWidgets('a folder of repositories is looked through once, and stays '
      'behind the repository opened meanwhile', (tester) async {
    repository('work/api');
    repository('mine');
    final work = p.join(root.path, 'work');
    picker.answers.addAll([
      p.join(root.path, 'gone'),
      work,
      p.join(root.path, 'mine'),
    ]);
    final scanner = _SlowScanner(found: const []);
    final app = await open(tester, scanner: scanner);
    final folders = app.container.read(reposFolderProvider);

    // Nothing in the first one, which is an error on screen.
    unawaited(folders.pick());
    await tester.pump();
    scanner.end();
    await app.waitFor(find.textContaining('No git repositories found'));

    scanner.found = [p.join(work, 'api')];
    unawaited(folders.pick());
    await app.waitFor(find.byTooltip('Cancel'), brief: true);
    expect(find.text('3 found'), findsOneWidget);
    expect(find.textContaining('work/harbour'), findsOneWidget);
    app.container.read(mainViewProvider.notifier).state = MainView.activity;
    await app.settle();
    expect(find.textContaining('3 found'), findsNWidgets(2));
    app.container.read(mainViewProvider.notifier).state = MainView.graph;
    await app.settle();
    expect(find.textContaining('No git repositories found'), findsNothing);
    expect(find.byTooltip('Cancel'), findsOneWidget);
    await folders.pick();
    expect(scanner.asked, 2);
    expect(picker.answers, hasLength(1));

    await tester.tap(find.text('Open repository'));
    await app.waitFor(
      find.text('No commits in this repository'),
      brief: true,
    );
    final mine = app.container.read(activeWorkspaceIdProvider);
    scanner.end();
    await opened(app, 'Opened 1 repository');
    expect(find.text('Opened mine'), findsNothing);
    expect(listed(app), unorderedEquals(['api', 'mine']));
    expect(app.container.read(activeWorkspaceIdProvider), mine);
    await closeOnceRead(app);
  });

  testWidgets('a stopped search opens nothing', (tester) async {
    repository('work/api');
    picker.answers.add(p.join(root.path, 'work'));
    final scanner = _SlowScanner(found: [p.join(root.path, 'work', 'api')]);
    final app = await open(tester, scanner: scanner);
    unawaited(app.container.read(reposFolderProvider).pick());
    await app.waitFor(find.byTooltip('Cancel'), brief: true);
    await tester.tap(find.byTooltip('Cancel'));
    scanner.end();
    await app.settle();
    expect(listed(app), isEmpty);
    expect(
      app.container.read(operationsProvider).single.status,
      OperationStatus.cancelled,
    );
    expect(app.container.read(openingReposFolderProvider), isFalse);
    await app.close();
  });

  testWidgets('a folder of repositories opens from the first page', (
    tester,
  ) async {
    repository('work/api');
    repository('work/site');
    picker.answers.add(p.join(root.path, 'work'));
    final app = await open(tester);
    await app.tap(find.text('Open folder of repos'));
    await opened(app, 'Opened 2 repositories');
    expect(listed(app), unorderedEquals(['api', 'site']));
    await closeOnceRead(app);
  });

  testWidgets('a folder inside a repository leads to it, to one of its own '
      'and to those in it', (tester) async {
    repository('atlas');
    final maps = folder('atlas/maps', files: 1);
    final parts = folder('atlas/parts');
    repository('atlas/parts/compass');
    picker.answers.addAll([maps, maps, parts]);
    final app = await open(tester);
    final inside = find.text('This folder is inside a repository');
    final atlas = p.join(root.path, 'atlas');

    await app.tap(find.text('Open repository'));
    await app.waitFor(find.text('Open atlas'));
    expect(inside, findsOneWidget);
    expect(find.text('It belongs to the repository in $atlas'), findsOneWidget);
    expect(find.text('There are no repositories in it.'), findsOneWidget);
    // The repository around it has the focus.
    await app.press(LogicalKeyboardKey.enter);
    await app.waitFor(find.text('No commits in this repository'));
    expect(listed(app), ['atlas']);

    Future<void> ask() async {
      await app.tap(find.byType(RepoSelector));
      await app.tap(find.text('Open repository…'));
      await app.waitFor(find.text('Open atlas'));
    }

    await ask();
    await app.tap(find.text('Start a repository here'));
    await app.waitFor(find.text('See the file here'));
    expect(Directory(p.join(maps, '.git')).existsSync(), isTrue);
    expect(listed(app), unorderedEquals(['atlas', 'maps']));

    await ask();
    expect(find.text('There is 1 repository in it.'), findsOneWidget);
    await app.press(LogicalKeyboardKey.enter);
    await opened(app, 'Opened 1 repository');
    expect(listed(app), unorderedEquals(['atlas', 'maps', 'compass']));
    await closeOnceRead(app);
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
    await app.waitFor(find.text('This folder is inside a repository'));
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
    await closeOnceRead(app);
  });
}
