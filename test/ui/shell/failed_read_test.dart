// The real window over a real repository whose reads begin to fail.
@Timeout(Duration(minutes: 4))
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/main_view_provider.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/ui/working_copy/working_copy_panel.dart';

import '../../_helpers/screenshot.dart';
import '../../_helpers/two_repos.dart';

void main() {
  setUpAll(loadAppFonts);

  testWidgets('a read that fails says so after one attempt', (tester) async {
    final git = CountingRunner();
    final repos = await TwoRepos.open(
      tester,
      overrides: [gitProcessRunnerProvider.overrideWithValue(git)],
    );
    final TwoRepos(:app, :a) = repos;
    app.container.read(mainViewProvider.notifier).state = MainView.changes;
    await app.waitFor(find.byType(WorkingCopyPanel));
    const status = '--porcelain=v2 --branch';
    git
      ..asked.clear()
      ..failing = '--porcelain=v2';
    app.container.invalidate(repoStatusProvider(a));
    await app.waitFor(find.textContaining('the disk is gone'));
    // Longer than the first waits of the automatic retries of Riverpod.
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(git.count(status), 1);

    git.failing = null;
    await app.tap(find.text('Retry'));
    await app.waitFor(find.byType(WorkingCopyPanel));
    expect(find.textContaining('the disk is gone'), findsNothing);
    await repos.close();
  });
}
