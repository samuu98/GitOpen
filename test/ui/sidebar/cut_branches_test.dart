import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/settings/app_settings.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';
import 'package:gitopen/ui/dialogs/confirm_dialog.dart';
import 'package:gitopen/ui/sidebar/sidebar.dart';
import 'package:gitopen/ui/sidebar/sidebar_shared.dart';
import 'package:gitopen/ui/toolbar/git_toolbar.dart';

import '../../_helpers/app_window.dart';
import '../../_helpers/preview_repo.dart';
import '../../_helpers/stack_repo.dart';
import '../../_helpers/stuck_git.dart';

const _said = 'Reading the server branches took too long';

/// Gives only `main` of the server in time.
Future<(StuckGit, GitProcessRunner)> _slowServer(PreviewRepo repo) async {
  final git = await StuckGit.create(
    says: [
      'refs/remotes/origin/main',
      repo.sha('origin/main'),
      ' ',
      '',
      '\n',
    ].join('\x00'),
  );
  return (
    git,
    git.only(
      (args) =>
          args.last == 'refs/remotes' &&
          args.any((arg) => arg.contains('%(upstream)')),
    ),
  );
}

void main() {
  setUpAll(loadWindowFonts);

  test('the server branches are read once for all the drawer shows, which '
      'says that they were cut', () async {
    final repo = StackRepo.create();
    addTearDown(repo.delete);
    final (git, runner) = await _slowServer(repo);
    addTearDown(git.dispose);
    final container = ProviderContainer(
      overrides: [gitProcessRunnerProvider.overrideWithValue(runner)],
    );
    addTearDown(container.dispose);

    final data = await git.hurried(
      () => container.read(
        sidebarDataProvider(
          RepoLocation(RepoId.newId(), repo.path, 'almanac'),
        ).future,
      ),
    );

    expect(git.runs, 1);
    expect(data.remotesCut, isTrue);
    expect(data.matching('main').remotesCut, isTrue);
    expect(data.remotes.single.name, 'origin');
    expect(data.remotes.single.branches.map((b) => b.name), ['origin/main']);
    expect(
      data.branches.where((b) => b.isRemote).map((b) => b.name),
      ['origin/main'],
    );
  });

  testWidgets('the drawer and the question of the push say that the list was '
      'cut', (tester) async {
    final repo = StackRepo.create()
      ..git(['switch', '-q', '-c', 'feature/tides'])
      ..commit('Ada Lind', 'Draw the tides', {'src/tides.ts': 'export {};\n'});
    addTearDown(repo.delete);
    final (git, runner) = (await tester.runAsync(() => _slowServer(repo)))!;
    final app = await AppWindow.open(
      tester,
      size: const Size(1280, 900),
      theme: AppTheme.light,
      repoPath: repo.path,
      overrides: [gitProcessRunnerProvider.overrideWithValue(runner)],
    );
    await app.press(LogicalKeyboardKey.keyB, control: true);
    await app.tap(find.textContaining('Remotes'));
    expect(find.textContaining(_said), findsOneWidget);
    await app.tap(find.byTooltip('Filter branches and tags'));
    for (final text in ['feature/alerts', 'nothing like it']) {
      await tester.enterText(
        find.descendant(
          of: find.byType(Sidebar),
          matching: find.byType(EditableText),
        ),
        text,
      );
      await app.settle();
      expect(find.textContaining(_said), findsOneWidget, reason: text);
    }
    await app.press(LogicalKeyboardKey.escape);
    await app.press(LogicalKeyboardKey.escape);

    await tester.tap(
      find.descendant(
        of: find.byType(GitToolbar),
        matching: find.textContaining('Push'),
      ),
    );
    await app.waitFor(find.byType(ConfirmDialog));
    expect(
      find.textContaining('$_said, so origin can have some of these commits'),
      findsOneWidget,
    );
    await app.tap(find.text('Cancel'));
    await app.close();
    await tester.runAsync(git.dispose);
  });
}
