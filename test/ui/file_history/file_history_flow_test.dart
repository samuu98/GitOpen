import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/main_view_provider.dart';
import 'package:gitopen/application/operations/running_operation.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/settings/app_settings.dart';
import 'package:gitopen/ui/bottom_panel/file_tree_view.dart';
import 'package:gitopen/ui/bottom_panel/opened_commit.dart';
import 'package:gitopen/ui/commit_graph/graph_map.dart';
import 'package:gitopen/ui/file_history/file_history_view.dart';
import 'package:gitopen/ui/file_history/version_ruler.dart';
import 'package:gitopen/ui/working_copy/commit_action.dart';
import 'package:gitopen/ui/working_copy/commit_box.dart';
import 'package:gitopen/ui/working_copy/sheet_file.dart';

import '../../_helpers/app_window.dart';
import '../../_helpers/git_sandbox.dart';
import '../../_helpers/repo_fixture.dart';
import '../../_helpers/screenshot.dart';

/// The history of a file from the real window, over a throwaway repository.
void main() {
  late RepoFixture repo;

  setUpAll(loadAppFonts);
  setUp(() async {
    repo = await RepoFixture.empty();
    await git(repo.path, ['config', 'core.autocrlf', 'false']);
    for (var i = 1; i <= 3; i++) {
      await commit(repo.path, {
        'src/notes.txt': 'top\nnote $i\n',
        'other.txt': '$i\n',
      }, 'Write note $i');
    }
    await commit(repo.path, {'other.txt': 'last\n'}, 'Something else');
  });
  tearDown(() => repo.dispose());

  void window(String description, Future<void> Function(AppWindow app) run) {
    testWidgets(description, (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      try {
        final app = await AppWindow.open(
          tester,
          size: const Size(1280, 860),
          theme: AppTheme.dark,
          repoPath: repo.path,
        );
        await app.waitFor(find.byType(GraphMap));
        await run(app);
        await app.close();
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    }, timeout: const Timeout(Duration(minutes: 3)));
  }

  Finder within(Type type, String text) => find.descendant(
    of: find.byType(type),
    matching: find.textContaining(text),
  );

  /// F5 also fetches: leaving the graph before that ends would keep it waiting.
  Future<void> refresh(AppWindow app) async {
    await app.press(LogicalKeyboardKey.f5);
    for (var i = 0; i < 20; i++) {
      await app.waitFor(find.byType(GraphMap));
      if (app.container
          .read(operationsProvider)
          .every((o) => o.status != OperationStatus.running)) {
        return;
      }
    }
    fail('the refresh did not end');
  }

  window('opens from every list of files and goes back there', (app) async {
    Future<void> expectVersion(int version) async {
      await app.waitFor(find.byType(VersionRuler));
      await app.waitFor(find.text('Version $version of 3'));
      expect(find.byType(Dialog), findsNothing);
      expect(app.container.read(mainViewProvider), MainView.fileHistory);
    }

    // An opened commit: it begins at the version of that commit.
    await app.tap(find.text('Write note 2'));
    await app.waitFor(find.byTooltip('Copy full SHA'));
    await app.rightClick(within(OpenedCommit, 'notes.txt'));
    await app.tap(find.text('File history'));
    await expectVersion(2);
    await app.press(LogicalKeyboardKey.escape);
    expect(find.byType(FileHistoryView), findsNothing);
    expect(app.container.read(mainViewProvider), MainView.graph);
    expect(find.byTooltip('Copy full SHA'), findsOneWidget);

    // Its files as a tree.
    await app.tap(find.byTooltip('All files'));
    await app.rightClick(within(FileTreeViewWidget, 'notes.txt'));
    await app.tap(find.text('File history'));
    await expectVersion(2);
    await app.press(LogicalKeyboardKey.escape);
    expect(within(FileTreeViewWidget, 'notes.txt'), findsOneWidget);

    // Changes, and the command palette for the file selected there.
    write(repo.path, 'src/notes.txt', 'top\nmine\n');
    await refresh(app);
    await app.press(LogicalKeyboardKey.digit2, control: true);
    await app.rightClick(within(SheetFileHeader, 'notes.txt'));
    await app.tap(find.text('File history'));
    await expectVersion(3);
    await app.press(LogicalKeyboardKey.escape);
    expect(app.container.read(mainViewProvider), MainView.changes);
    await app.press(LogicalKeyboardKey.keyP, control: true);
    await app.tester.enterText(find.byType(TextField).last, 'file history');
    await app.tap(find.text('File history of src/notes.txt'));
    await expectVersion(3);
    // The rail leads out of it too.
    await app.press(LogicalKeyboardKey.digit1, control: true);
    expect(find.byType(FileHistoryView), findsNothing);
    await app.waitFor(find.byType(GraphMap));
  });

  window('keeps the keys of the commit off a draft it covers', (app) async {
    Future<String> subjects() async => (await app.tester.runAsync(
      () => git(repo.path, ['log', '-2', '--format=%s']),
    ))!;
    write(repo.path, 'src/notes.txt', 'top\nmine\n');
    await app.tester.runAsync(() => git(repo.path, ['add', '.']));
    await refresh(app);
    await app.press(LogicalKeyboardKey.digit2, control: true);
    await app.waitFor(find.byType(CommitBox));
    final message = within(CommitBox, 'What does this commit do?');
    await app.tap(message);
    await app.tester.enterText(
      find.descendant(
        of: find.byType(CommitBox),
        matching: find.byType(TextField),
      ),
      'Half a thought',
    );
    await app.settle();
    await app.rightClick(within(SheetFileHeader, 'notes.txt'));
    await app.tap(find.text('File history'));
    await app.waitFor(find.text('Version 3 of 3'));
    final before = await subjects();
    await app.press(LogicalKeyboardKey.enter, control: true);
    await app.press(LogicalKeyboardKey.enter, control: true, shift: true);
    for (var i = 0; i < 20; i++) {
      await app.waitFor(find.byType(FileHistoryView));
    }
    expect(await subjects(), before);
    expect(app.container.read(commitActionProvider), isEmpty);

    await app.press(LogicalKeyboardKey.escape);
    expect(find.text('Half a thought'), findsOneWidget);
    // The focus is not in the message, and the keys work again.
    await app.press(LogicalKeyboardKey.enter, control: true);
    await app.waitFor(message);
    expect(await subjects(), 'Half a thought\nSomething else\n');
  });

  window('brings a version back as a change to commit', (app) async {
    write(repo.path, 'src/notes.txt', 'top\nmine\n');
    await refresh(app);
    await app.press(LogicalKeyboardKey.digit2, control: true);
    await app.rightClick(within(SheetFileHeader, 'notes.txt'));
    await app.tap(find.text('File history'));
    await app.waitFor(find.text('Version 3 of 3'));
    await app.press(LogicalKeyboardKey.home);
    await app.waitFor(find.text('Version 1 of 3'));
    final before = (await app.tester.runAsync(() => stateOf(repo.path)))!;

    // It asks first, and nothing happens without a yes.
    await app.tap(find.text('Bring this version back'));
    await app.waitFor(
      find.textContaining('"src/notes.txt" has changes that are in no commit'),
    );
    await app.tap(find.text('Cancel'));
    expect(read(repo.path, 'src/notes.txt'), 'top\nmine\n');

    await app.tap(find.text('Bring this version back'));
    await app.tap(find.text('Bring back version 1'));
    await app.waitFor(find.textContaining('Commit it to keep the change.'));
    expect(read(repo.path, 'src/notes.txt'), 'top\nnote 1\n');
    final after = (await app.tester.runAsync(() => stateOf(repo.path)))!;
    for (final part in ['refs', 'head', 'index']) {
      expect(after[part], before[part], reason: part);
    }
    final kept = await app.tester.runAsync(
      () => git(repo.path, ['for-each-ref', 'refs/gitopen/keep']),
    );
    expect(kept, isNotEmpty, reason: 'a restore point holds what was replaced');

    // What is on disk now is the first version.
    await app.tap(find.text('Compare with now'));
    await app.waitFor(find.text('No difference'));
  });
}
