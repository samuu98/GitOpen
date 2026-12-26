import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/common/hold_button.dart';
import 'package:gitopen/ui/file_history/file_history_navigation.dart';
import 'package:gitopen/ui/working_copy/sheet_file.dart';
import 'package:gitopen/ui/working_copy/staging.dart';

import '../../_helpers/changes_window.dart';
import '../../_helpers/git_sandbox.dart' as sandbox;
import '../../_helpers/hold_button.dart';
import '../../_helpers/screenshot.dart' show loadAppFonts;

void main() {
  setUpAll(loadAppFonts);

  const question = 'These conflicts are not solved';

  /// The header of the file [name], a click on which takes it.
  Finder box(String name) => find.byWidgetPredicate(
    (widget) => widget is SheetFileHeader && widget.file.path == name,
  );

  /// Stopped in a merge: `both.txt` has markers, `gone.txt` was deleted by the
  /// other side. `notes.md` has markers as text and is in no conflict.
  Future<(ChangesWindow, RepoLocation)> show(WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 800));
    final repo = await throwawayRepo(tester, {
      'both.txt': 'one\n',
      'gone.txt': 'kept\n',
      'notes.md': 'notes\n',
    });
    final window = ChangesWindow.open(tester);
    await tester.runAsync(() async {
      Future<void> git(List<String> args) => sandbox.git(repo.path, args);
      await git(['checkout', '-q', '-b', 'other']);
      await git(['rm', '-q', 'gone.txt']);
      await sandbox.commit(repo.path, {'both.txt': 'theirs\n'}, 'Other');
      await git(['checkout', '-q', 'main']);
      await sandbox.commit(repo.path, {
        'both.txt': 'ours\n',
        'gone.txt': 'kept and changed\n',
      }, 'Ours');
      try {
        await git(['merge', '-q', 'other']);
      } on Object {
        // It stops in the conflicts.
      }
    });
    sandbox.write(repo.path, 'notes.md', '<<<<<<< a\n=======\n>>>>>>> b\n');
    await window.show(repo);
    await window.untilShown(box('both.txt'));
    await window.untilShown(find.text('<<<<<<< a'));
    return (window, repo);
  }

  Future<void> settle(ChangesWindow window, RepoLocation repo) => window.until(
    () => window.container.read(stagingProvider(repo)).held == null,
    'git to catch up',
  );

  Future<String> unmerged(ChangesWindow window, RepoLocation repo) =>
      window.git(repo, ['diff', '--name-only', '--diff-filter=U']);

  testWidgets('a conflict says what happened, and is taken only when the '
      'markers left are meant', (tester) async {
    final (window, repo) = await show(tester);
    expect(
      find.text('Changed in both your side and the other side.'),
      findsOneWidget,
    );
    expect(
      find.text('Deleted in the other side, changed or renamed in your side.'),
      findsOneWidget,
    );

    // Markers in a file with no conflict are text.
    await tester.tap(box('notes.md'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text(question), findsNothing);
    await settle(window, repo);
    expect(
      await window.git(repo, ['show', ':notes.md']),
      startsWith('<<<<<<< a'),
    );

    await tester.tap(box('both.txt'));
    await window.untilShown(find.text(question));
    await tester.tap(find.text('Cancel'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text(question), findsNothing);
    expect(await unmerged(window, repo), 'both.txt\ngone.txt\n');

    await tester.tap(box('both.txt'));
    await window.untilShown(find.text(question));
    await tester.tap(find.text('Take anyway'));
    await tester.pump(const Duration(milliseconds: 400));
    await settle(window, repo);
    expect(await unmerged(window, repo), 'gone.txt\n');
    expect(window.failures, isEmpty);
    await window.close();
  });

  testWidgets('solved ones are taken together with no question', (
    tester,
  ) async {
    final (window, repo) = await show(tester);
    await tester.tap(find.text('Take all'));
    await window.untilShown(find.text(question));
    expect(find.textContaining('both.txt: 3 conflict markers'), findsOneWidget);
    expect(find.textContaining('notes.md:'), findsNothing);
    await tester.tap(find.text('Cancel'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text(question), findsNothing);

    sandbox.write(repo.path, 'both.txt', 'solved\n');
    await tester.tap(find.text('Take all'));
    await tester.pump();
    await window.until(() {
      expect(find.text(question), findsNothing);
      return window.container.read(stagingProvider(repo)).held != null;
    }, 'the start');
    await settle(window, repo);
    expect(await unmerged(window, repo), isEmpty);
    expect(await window.git(repo, ['show', ':both.txt']), 'solved\n');
    await window.close();
  });

  testWidgets('a file has its history in its menu, and a discard is held', (
    tester,
  ) async {
    final (window, repo) = await show(tester);
    Future<void> choose(String name, String item) async {
      await tester.tap(box(name), buttons: kSecondaryButton);
      await window.untilShown(find.text(item));
      await tester.tap(find.text(item));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }

    await choose('notes.md', 'Discard changes');
    final hold = find.text(HoldButton.heldLabel('Discard'));
    await window.untilShown(hold);
    await tester.tap(hold);
    await tester.pump(const Duration(milliseconds: 400));
    expect(hold, findsOneWidget);
    expect(sandbox.read(repo.path, 'notes.md'), startsWith('<<<<<<< a'));
    await tester.tap(find.text('Cancel'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    await choose('both.txt', 'File history');
    final request = window.container.read(fileHistoryRequestProvider);
    expect(request?.path, 'both.txt');
    await window.close();
  });

  testWidgets('a file in conflict is neither stashed nor discarded, alone or '
      'with the others', (tester) async {
    final (window, repo) = await show(tester);
    Future<void> menuOf(String name) async {
      await tester.tap(box(name), buttons: kSecondaryButton);
      await window.untilShown(find.text('File history'));
    }

    await menuOf('both.txt');
    expect(find.text('Stash file…'), findsNothing);
    expect(find.text('Discard changes'), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump(const Duration(milliseconds: 400));
    await menuOf('notes.md');
    expect(find.text('Stash file…'), findsOneWidget);
    expect(find.text('Discard changes'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump(const Duration(milliseconds: 400));

    await tester.tap(find.byTooltip('More for all files'));
    await window.untilShown(find.text('Discard all…'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('Discard all…'));
    await window.untilShown(
      find.textContaining('The 2 files in conflict stay as they are.'),
    );
    expect(find.textContaining('The changes to 1 file go away.'), findsOne);
    await tester.pump(const Duration(milliseconds: 400));
    await holdToConfirm(tester, 'Discard all');
    await window.until(
      () => sandbox.read(repo.path, 'notes.md') == 'notes\n',
      'the discard',
    );
    expect(await unmerged(window, repo), 'both.txt\ngone.txt\n');
    expect(window.failures, isEmpty);
    await window.close();
  });
}
