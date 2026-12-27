import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/application/operations/running_operation.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/commit_graph/commit_graph_providers.dart';
import 'package:gitopen/ui/working_copy/commit_action.dart';
import 'package:gitopen/ui/working_copy/commit_chain.dart';
import 'package:gitopen/ui/working_copy/staging.dart';
import 'package:gitopen/ui/working_copy/taken_lines.dart';

import '../../_helpers/changes_window.dart';
import '../../_helpers/git_sandbox.dart' show write;
import '../../_helpers/in_memory_db.dart';
import '../../_helpers/screenshot.dart' show loadAppFonts;
import '../../_helpers/send_screenshot.dart';

Future<RepoLocation> _withStagedLine(WidgetTester tester) async {
  final repo = await throwawayRepo(tester, {'rose.ts': 'one\n'});
  write(repo.path, 'rose.ts', 'one\ntwo\n');
  final window = ChangesWindow.open(tester);
  await window.git(repo, ['add', '.']);
  return repo;
}

bool _isOn(WidgetTester tester, String option) => tester
    .widgetList<Semantics>(
      find.ancestor(of: find.text(option), matching: find.byType(Semantics)),
    )
    .any((semantics) => semantics.properties.selected ?? false);

void main() {
  setUpAll(loadAppFonts);

  const surface = Size(1280, 800);
  final commit = find.text('Commit');
  final taken = find.text('1 line taken');

  testWidgets('a long title leaves three taken lines in a small window', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(800, 500));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final repo = await _withStagedLine(tester);
    final window = ChangesWindow.open(tester);
    write(repo.path, 'rose.ts', 'one\na\nb\nc\nd\ne\nf\n');
    await window.git(repo, ['add', '.']);
    await window.show(repo, textScale: 1.3);
    await window.untilShown(find.text('+  c'));
    await tester.enterText(window.messageField, 'A long title ' * 30);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(window.messageField).maxLines, 4);
    expect(find.byType(CommitChain), findsNothing);
    final view = tester.getRect(find.byType(TakenLines));
    expect(
      tester.getBottomLeft(find.text('+  c')).dy,
      lessThanOrEqualTo(view.bottom),
    );
    await tester.drag(find.byType(TakenLines), const Offset(0, -180));
    await tester.pumpAndSettle();
    expect(find.text('+  f').hitTestable(), findsOneWidget);
    await window.close();
  });

  testWidgets('Amend warns about a commit on a remote branch', (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 500));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final repo = await _withStagedLine(tester);
    final window = ChangesWindow.open(tester);
    await window.git(repo, ['update-ref', 'refs/remotes/origin/rose', 'HEAD']);
    await window.show(repo, textScale: 1.3);
    await window.untilShown(find.text('Amend'));
    expect(find.textContaining('force push'), findsNothing);
    await tester.tap(find.text('Amend'));
    await tester.pump();
    window.container.read(triggerCommitProvider.notifier).state++;
    await window.untilShown(find.textContaining('force push'));
    expect(find.textContaining('commit is on origin/rose'), findsOneWidget);
    expect(find.textContaining('force push'), findsOneWidget);
    expect(window.container.read(commitActionProvider), isEmpty);
    expect(window.container.read(operationsProvider), isEmpty);
    await captureWindow('amend');
    await window.close();
  });

  testWidgets('a draft survives another view, repository and a restart', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(surface);
    final repo = await _withStagedLine(tester);
    final other = await _withStagedLine(tester);
    final db = newInMemoryDb();
    var window = ChangesWindow.open(tester, db: db);
    await window.show(repo);
    await window.untilShown(find.byType(TextField));
    await tester.enterText(window.messageField, 'Half a thought');
    await tester.tap(find.text('Amend'));
    await tester.tap(find.text('Sign-off'));
    await tester.pump();

    await window.show(null);
    await window.show(repo);
    await window.untilShown(find.byType(TextField));
    expect(window.message, 'Half a thought');
    expect(_isOn(tester, 'Amend'), isTrue);
    expect(_isOn(tester, 'Sign-off'), isTrue);

    await window.show(other);
    await window.untilShown(find.byType(TextField));
    expect(window.message, isEmpty);
    expect(_isOn(tester, 'Amend'), isFalse);
    await tester.enterText(window.messageField, 'Something else');
    await window.show(repo);
    await window.untilShown(find.byType(TextField));
    expect(window.message, 'Half a thought');

    // The database outlives the container, as the file does the app.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    window = ChangesWindow.open(tester, db: db);
    await window.show(repo);
    await window.untilShown(find.byType(TextField));
    await window.until(() => window.message.isNotEmpty, 'the saved draft');
    expect(window.message, 'Half a thought');
    expect(_isOn(tester, 'Amend'), isTrue);
    expect(_isOn(tester, 'Sign-off'), isTrue);
    await window.close();
  });

  testWidgets('only a successful commit clears the draft, and sign-off goes '
      'back to Settings', (tester) async {
    await tester.binding.setSurfaceSize(surface);
    final repo = await _withStagedLine(tester);
    final window = ChangesWindow.open(tester);
    await tester.runAsync(() async {
      final settings = window.container.read(appSettingsProvider.notifier);
      await settings.loaded;
      await settings.setCommitSignoffDefault(true);
    });
    write(repo.path, '.git/hooks/pre-commit', '#!/bin/sh\necho no >&2\nexit 1');
    await window.show(repo);
    await window.untilShown(taken);
    expect(_isOn(tester, 'Sign-off'), isTrue);
    await tester.enterText(window.messageField, 'Count sixteen sectors');
    await tester.pump();
    await tester.tap(commit);
    await window.until(() => window.failures.isNotEmpty, 'the refusal');
    expect(window.failures.first, contains('no'));
    await window.untilShown(commit);
    expect(window.message, 'Count sixteen sectors');

    write(repo.path, '.git/hooks/pre-commit', '#!/bin/sh\nexit 0');
    await tester.tap(find.text('Sign-off'));
    await tester.pump();
    expect(_isOn(tester, 'Sign-off'), isFalse);
    await tester.tap(commit);
    await window.untilShown(find.text('There are no changes to commit.'));
    expect(
      await window.git(repo, ['log', '-1', '--format=%B']),
      'Count sixteen sectors\n\n',
    );
    write(repo.path, 'rose.ts', 'another change\n');
    await window.reload(repo);
    await window.untilShown(find.text('Sign-off'));
    expect(window.message, isEmpty);
    expect(_isOn(tester, 'Sign-off'), isTrue);
    await window.close();
  });

  testWidgets('a refused commit keeps the older lines until Take file', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(800, 500));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final repo = await _withStagedLine(tester);
    final window = ChangesWindow.open(tester);
    write(repo.path, '.git/hooks/pre-commit', '#!/bin/sh\nexit 1\n');
    await window.show(repo, textScale: 1.3);
    await window.untilShown(taken);
    await tester.enterText(window.messageField, 'Count again');
    await tester.pump();
    await tester.tap(commit);
    await window.until(() => window.failures.isNotEmpty, 'the refusal');
    final older = find.textContaining('older than the file on disk');
    expect(older, findsNothing);
    write(repo.path, 'rose.ts', 'one\ntwo\nextra\n');
    await window.reload(repo);
    await window.untilShown(find.textContaining('extra', findRichText: true));
    expect(older, findsOneWidget);
    write(repo.path, 'rose.ts', 'one\nthree\n');
    await window.reload(repo);
    await window.untilShown(find.textContaining('three', findRichText: true));
    expect(older, findsOneWidget);
    expect(await window.git(repo, ['show', ':rose.ts']), 'one\ntwo\n');
    await tester.tap(find.text('Take file').last);
    await window.until(
      () => window.container.read(stagingProvider(repo)).held == null,
      'the new lines',
    );
    expect(older, findsNothing);
    expect(await window.git(repo, ['show', ':rose.ts']), 'one\nthree\n');
    await window.close();
  });

  testWidgets('amending with no message keeps the one of the commit', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(surface);
    final repo = await _withStagedLine(tester);
    final window = ChangesWindow.open(tester);
    const message = 'Draw the rose\n\n# A line git could take for a comment\n';
    await window.git(repo, ['commit', '-q', '--amend', '-m', message]);
    write(repo.path, 'rose.ts', 'one\ntwo\nthree\n');
    await window.git(repo, ['add', '.']);
    final before = await window.git(repo, ['log', '-1', '--format=%B']);
    await window.show(repo);
    await window.untilShown(taken);
    await tester.tap(find.text('Amend'));
    await tester.pump(const Duration(milliseconds: 300));
    window.container.read(triggerCommitProvider.notifier).state++;
    await window.until(
      () => window.container.read(operationsProvider).isNotEmpty,
      'the end of the commit',
    );
    expect(window.failures, isEmpty);
    expect(await window.git(repo, ['log', '-1', '--format=%B']), before);
    expect(
      await window.git(repo, ['show', 'HEAD:rose.ts']),
      'one\ntwo\nthree\n',
    );
    await window.close();
  });

  testWidgets('a commit that cannot be made says why', (tester) async {
    await tester.binding.setSurfaceSize(surface);
    final repo = await _withStagedLine(tester);
    final window = ChangesWindow.open(tester);
    await window.show(repo);
    await window.untilShown(taken);
    void ask() => window.container.read(triggerCommitProvider.notifier).state++;
    ask();
    await tester.pump();
    final error = find.text('Write a message before committing.');
    expect(error, findsOneWidget);
    expect(window.failures, isEmpty);
    expect(
      tester.widget<TextField>(window.messageField).focusNode!.hasFocus,
      isTrue,
    );
    await tester.enterText(window.messageField, '  ');
    await tester.pump();
    expect(error, findsNothing);
    await tester.tap(commit);
    await tester.pump();
    expect(error, findsOneWidget);
    expect(window.failures, isEmpty);

    await window.git(repo, ['reset', '-q']);
    await window.reload(repo);
    await window.untilShown(find.text('Nothing taken yet'));
    await tester.enterText(window.messageField, 'Too early');
    await tester.pump();
    expect(error, findsNothing);
    ask();
    await tester.pump();
    expect(window.failures.first, startsWith('Nothing taken yet: '));
    expect(await window.git(repo, ['log', '--format=%s']), 'Start\n');
    await window.close();
  });

  testWidgets('the template of the repository is there to be edited', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(surface);
    final repo = await _withStagedLine(tester);
    final window = ChangesWindow.open(tester);
    write(repo.path, '.git/template', 'Subject\n\nWhy:\n');
    await window.git(repo, ['config', 'commit.template', '.git/template']);
    await window.show(repo);
    await window.untilShown(taken);
    await window.until(() => window.message.isNotEmpty, 'the template');
    expect(window.message, startsWith('Subject\n\nWhy:'));
    await tester.tap(commit);
    await window.untilShown(
      find.text('Edit the commit template before committing.'),
    );
    expect(window.failures, isEmpty);
    expect(await window.git(repo, ['log', '--format=%s']), 'Start\n');
    await window.close();
  });

  testWidgets('cancelling the first remote keeps the commit without a push', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(surface);
    final repo = await _withStagedLine(tester);
    final window = ChangesWindow.open(tester);
    await window.show(repo);
    await window.untilShown(taken);
    await tester.enterText(window.messageField, 'Keep me');
    await tester.pump();
    window.container.read(triggerCommitAndPushProvider.notifier).state++;
    final add = find.text('Add remote');
    await window.until(
      () => add.evaluate().isNotEmpty ||
          window.container.read(operationsProvider).any(
            (op) => op.status == OperationStatus.failed,
          ),
    );
    expect(add, findsOne);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    final subject = await window.git(repo, ['log', '-1', '--format=%s']);
    expect(subject.trim(), 'Keep me');
    expect(await window.git(repo, ['remote']), isEmpty);
    for (final op in window.container.read(operationsProvider)) {
      expect(op.kind, isNot(OpKind.push));
      expect(op.status, isNot(OperationStatus.failed));
    }
    await window.close();
  });

  testWidgets('commit and push pushes although a view could not reload', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(surface);
    final repo = await _withStagedLine(tester);
    var reloads = 0;
    final window = ChangesWindow.open(
      tester,
      overrides: [
        commitGraphDataProvider(repo).overrideWith((ref) {
          if (reloads++ == 0) {
            return GraphData(const [], const {}, 0, hasMore: false);
          }
          throw StateError('git log failed');
        }),
      ],
    );
    final server = '${repo.path}/server.git';
    await window.git(repo, ['init', '-q', '--bare', server]);
    await window.git(repo, ['remote', 'add', 'origin', server]);
    await window.git(repo, ['push', '-q', '-u', 'origin', 'main']);
    window.container.listen(commitGraphDataProvider(repo), (_, _) {});
    await window.show(repo);
    await window.untilShown(taken);
    await tester.enterText(window.messageField, 'Send me');
    await tester.pump();
    window.container.read(triggerCommitAndPushProvider.notifier).state++;
    await window.until(() => window.message.isEmpty, 'the commit');
    String? onServer;
    for (var i = 0; i < 40 && onServer != 'Send me'; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      onServer = (await window.git(repo, [
        '--git-dir=$server',
        'log',
        '-1',
        '--format=%s',
        'main',
      ])).trim();
    }
    expect(onServer, 'Send me');
    await window.until(
      () => !window.container.read(busyProvider).isBusy,
      'the end of the push',
    );
    await window.close();
  });

  for (final fails in [false, true]) {
    testWidgets(
      fails
          ? 'a commit whose refresh fails is made, says so and is over'
          : 'a commit is busy until the graph and the status are read again',
      (tester) async {
        await tester.binding.setSurfaceSize(surface);
        final repo = await _withStagedLine(tester);
        Completer<void>? graph;
        Completer<void>? status;
        final window = ChangesWindow.open(
          tester,
          overrides: [
            commitGraphDataProvider(repo).overrideWith((ref) async {
              await graph?.future;
              return GraphData(const [], const {}, 0, hasMore: false);
            }),
            repoStatusProvider(repo).overrideWith((ref) async {
              final gate = status;
              await gate?.future;
              if (fails && gate != null) throw StateError('git status failed');
              return ref.read(gitReadOperationsProvider).getStatus(repo);
            }),
          ],
        );
        window.container.listen(commitGraphDataProvider(repo), (_, _) {});
        await window.show(repo);
        await window.untilShown(taken);
        await tester.enterText(window.messageField, 'Count to two');
        await tester.pump();
        graph = Completer();
        status = Completer();
        await tester.tap(commit);
        await tester.pump();
        bool busy() =>
            window.container.read(commitActionProvider).contains(repo.id);
        for (var i = 0; i < 80; i++) {
          await tester.pump(const Duration(milliseconds: 20));
          final log = await window.git(repo, ['log', '-1', '--format=%s']);
          if (log == 'Count to two\n') break;
        }
        expect(
          await window.git(repo, ['log', '-1', '--format=%s']),
          'Count to two\n',
        );
        // A second click makes no second commit.
        expect(busy(), isTrue);
        window.container.read(triggerCommitProvider.notifier).state++;
        await tester.pump(const Duration(milliseconds: 100));

        graph.complete();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump(const Duration(milliseconds: 100));
        expect(busy(), isTrue);
        status.complete();
        await window.until(() => !busy(), 'the end of the commit');
        expect(
          await window.git(repo, ['log', '--format=%s']),
          'Count to two\nStart\n',
        );
        if (fails) {
          expect(
            window.failures.single,
            'The command completed, but the view could not refresh.',
          );
        } else {
          expect(window.failures, isEmpty);
          await window.untilShown(find.text('There are no changes to commit.'));
        }
        await window.close();
      },
    );
  }
}
