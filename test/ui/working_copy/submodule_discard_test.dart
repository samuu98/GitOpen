import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/operations/running_operation.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/ui/dialogs/confirm_dialog.dart';
import 'package:path/path.dart' as p;

import '../../_helpers/changes_window.dart';
import '../../_helpers/git_sandbox.dart';
import '../../_helpers/hold_button.dart';
import '../../_helpers/screenshot.dart';
import '../../_helpers/two_repos.dart';

void main() {
  setUpAll(loadAppFonts);

  testWidgets('a file became a repository while the question was open', (
    tester,
  ) async {
    final repo = await throwawayRepo(tester, {'a': 'a\n'});
    write(repo.path, 'fresh', 'new\n');
    final runner = CountingRunner();
    final window = ChangesWindow.open(
      tester,
      overrides: [gitProcessRunnerProvider.overrideWithValue(runner)],
    );
    try {
      await window.show(repo);
      final row = find.textContaining('fresh');
      await window.untilShown(row);
      await tester.tap(row.first, buttons: kSecondaryButton);
      await window.untilShown(find.text('More'));
      await tester.tap(find.text('More'));
      await window.untilShown(find.text('Delete file'));
      await tester.tap(find.text('Delete file'));
      await window.untilShown(find.byType(ConfirmDialog));
      File(p.join(repo.path, 'fresh')).renameSync(p.join(repo.path, 'saved'));
      await window.git(repo, ['init', '-q', 'fresh']);
      write(repo.path, 'fresh/inside', 'keep\n');
      await holdToConfirm(tester, 'Delete');
      await tester.pump(const Duration(milliseconds: 500));
      await window.until(
        () =>
            window.container.read(operationsProvider).isNotEmpty ||
            find.byType(ConfirmDialog).evaluate().isNotEmpty,
      );
      expect(window.failures.single, contains('fresh'));
      expect(runner.count('clean -f'), 0);
      expect(read(repo.path, 'fresh/inside'), 'keep\n');
    } finally {
      await window.close();
    }
  });

  for (final change in ['contents', 'commit', 'nested', 'mixed']) {
    testWidgets('discard leaves a repository alone ($change)', (tester) async {
      final repo = await throwawayRepo(tester, {'icons.txt': 'before\n'});
      final inner = await throwawayRepo(tester, {'art': 'original\n'});
      final dir = repo.path;
      final mixed = change == 'mixed';
      final nested = change == 'nested';
      await tester.runAsync(() async {
        if (!nested) {
          await git(dir, [
            '-c',
            'protocol.file.allow=always',
            'submodule',
            'add',
            '-q',
            inner.path,
            'icons',
          ]);
          await git(dir, ['commit', '-qm', 'icons']);
          if (change == 'commit') {
            final sub = p.join(dir, 'icons');
            await identify(sub);
            await commit(sub, {'art': 'another commit\n'});
          } else {
            write(dir, 'icons/art', 'local work\n');
          }
        }
        if (nested || mixed) {
          await git(dir, ['init', '-q', 'nested']);
          write(dir, 'nested/new', 'nested work\n');
        }
        if (mixed) write(dir, 'icons.txt', 'changed\n');
      });

      final runner = CountingRunner();
      final window = ChangesWindow.open(
        tester,
        overrides: [gitProcessRunnerProvider.overrideWithValue(runner)],
      );
      final name = nested ? 'nested' : 'icons';
      try {
        await window.show(repo);
        final row = find.textContaining(name);
        await window.untilShown(row);
        if (mixed) {
          await tester.tap(find.byTooltip('More for all files'));
          await window.untilShown(find.text('Discard all…'));
          await tester.tap(find.text('Discard all…'));
          await window.untilShown(find.byType(ConfirmDialog));
          final question = tester.widget<ConfirmDialog>(
            find.byType(ConfirmDialog),
          );
          expect(question.body, contains('icons'));
          expect(question.body, contains('nested/'));
          expect(question.body, contains('1 file'));
          await holdToConfirm(tester, question.confirmLabel!);
          await window.until(
            () => window.container
                .read(operationsProvider)
                .any(
                  (op) => op.status == OperationStatus.success,
                ),
            'discard ordinary file',
          );
          expect(read(dir, 'icons.txt'), 'before\n');
          expect(
            window.container.read(operationsProvider).single.label,
            'Discard icons.txt',
          );
        } else {
          await tester.tap(row.first, buttons: kSecondaryButton);
          await tester.pump();
          if (find.text('More').evaluate().isNotEmpty) {
            await tester.tap(find.text('More'));
          }
          final item = find.text(nested ? 'Delete file' : 'Discard changes');
          await window.untilShown(item);
          await tester.tap(item);
          await window.until(
            () =>
                window.failures.isNotEmpty ||
                find.byType(ConfirmDialog).evaluate().isNotEmpty,
          );
          expect(find.byType(ConfirmDialog), findsNothing);
          final reason = window.failures.single.toLowerCase();
          expect(reason, contains(name));
          expect(reason, contains('open'));
          if (change == 'commit') {
            expect(reason, contains('switch commits'));
            expect(reason, isNot(contains('discard changes')));
          } else {
            expect(reason, contains('discard changes'));
          }
        }
        if (!nested) {
          expect(
            read(dir, 'icons/art'),
            change == 'commit' ? 'another commit\n' : 'local work\n',
          );
        }
        if (nested || mixed) expect(read(dir, 'nested/new'), 'nested work\n');
        expect(runner.count('clean -f'), 0);
        expect(runner.count('checkout '), mixed ? 1 : 0);
      } finally {
        await window.close();
      }
    });
  }
}
