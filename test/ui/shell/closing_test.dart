import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/operations/operations_notifier.dart';
import 'package:gitopen/application/operations/running_operation.dart';
import 'package:gitopen/application/operations/unlisted_work.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/updates/app_release.dart';
import 'package:gitopen/application/updates/update_controller.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/operations/blocking_overlay.dart';
import 'package:gitopen/ui/services/app_quitter.dart';
import 'package:gitopen/ui/shell/closing.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

import '../../_helpers/in_memory_db.dart';
import '../../_helpers/operations.dart';

const _repo = RepoLocation(RepoId('repo'), 'unused', 'web-shop');
const _question = 'GitOpen is still working';

class _Updater implements AppUpdater {
  static const _asset = ReleaseAsset(
    name: 'setup.exe',
    downloadUrl: 'x',
    sizeBytes: 1,
    sha256: 'ab',
  );

  @override
  Future<AppRelease?> checkForUpdate(String currentVersion) async =>
      const AppRelease(version: '9.9.9', assets: [_asset]);

  @override
  ReleaseAsset? installerAssetFor(AppRelease release) => _asset;

  @override
  Future<void> downloadAndInstall(
    ReleaseAsset asset, {
    void Function(double progress)? onProgress,
    void Function(UpdatePhase phase)? onPhase,
  }) async {}
}

/// A window whose close button asks [closingProvider] as the app does.
class _Window {
  _Window(this.tester);

  final WidgetTester tester;
  late final ProviderContainer container;

  /// How often it closed.
  int closed = 0;

  Future<void> open() async {
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(newInMemoryDb()),
        operationsProvider.overrideWith(
          (_) => OperationsNotifier(InMemoryActivityLog()),
        ),
        updateControllerProvider.overrideWith(
          (ref) => UpdateController(
            updater: _Updater(),
            currentVersion: () async => '1.0.0',
            quit: () => ref.read(appQuitterProvider)(),
          ),
        ),
        appQuitterProvider.overrideWithValue(() async => close()),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          navigatorKey: container.read(windowNavigatorProvider),
          theme: ThemeData(extensions: [AppPalette.dark()]),
          builder: (_, child) =>
              Stack(children: [child!, const ClosingQuestion()]),
          home: const Scaffold(
            body: Stack(
              fit: StackFit.expand,
              children: [TextField(autofocus: true), BlockingOverlay()],
            ),
          ),
        ),
      ),
    );
  }

  void close() {
    if (container.read(closingProvider.notifier).mayClose()) closed++;
  }

  OperationsNotifier get operations =>
      container.read(operationsProvider.notifier);

  Future<void> pass(int milliseconds) async {
    for (var left = milliseconds; left > 0; left -= 50) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }
}

void main() {
  Future<_Window> window(WidgetTester tester) async {
    final window = _Window(tester);
    await window.open();
    return window;
  }

  testWidgets('with nothing to cut the window closes at once', (tester) async {
    final app = await window(tester);
    app.close();
    expect(app.closed, 1);
    expect(find.text(_question), findsNothing);
  });

  testWidgets('names what runs, waits by default and then closes', (
    tester,
  ) async {
    final app = await window(tester);
    final id = app.operations.start(OpKind.push, 'Pushing main', repo: _repo);
    app.close();
    await tester.pumpAndSettle();
    expect(app.closed, 0);
    expect(find.textContaining('Pushing main', findRichText: true), findsOne);
    expect(find.textContaining('web-shop', findRichText: true), findsOne);

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(find.text(_question), findsNothing);
    await app.pass(3000);
    expect(app.closed, 0);
    // The field that had the focus has it again.
    expect(
      FocusManager.instance.primaryFocus?.context
          ?.findAncestorWidgetOfExactType<TextField>(),
      isNotNull,
    );

    app.operations.finishSuccess(id);
    await app.pass(1000);
    expect(app.closed, 1);
  });

  testWidgets('closes when the work ends before the answer', (tester) async {
    final app = await window(tester);
    final id = app.operations.start(OpKind.push, 'Pushing main', repo: _repo);
    app.close();
    await tester.pumpAndSettle();
    app.operations.finishSuccess(id);
    await app.pass(1000);
    expect(find.text(_question), findsNothing);
    expect(app.closed, 1);
  });

  testWidgets('a command that hangs does not keep the window', (tester) async {
    final app = await window(tester);
    app.operations.start(OpKind.push, 'Pushing main', repo: _repo);
    app.close();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Wait'));
    await app.pass(3000);

    app.close();
    await tester.pumpAndSettle();
    expect(app.closed, 0);
    await tester.tap(find.text('Close anyway'));
    await tester.pump();
    expect(app.closed, 1);
    await app.pass(1000);
    expect(app.closed, 1);
  });

  testWidgets('what fails meanwhile keeps the window open', (tester) async {
    final app = await window(tester);
    final id = app.operations.start(OpKind.push, 'Pushing main', repo: _repo);
    app.close();
    await tester.pumpAndSettle();
    app.operations.finishFailure(id, 'rejected');
    await app.pass(2000);
    expect(app.closed, 0);
    expect(find.text(_question), findsNothing);
    app.close();
    expect(app.closed, 1);
  });

  testWidgets('Keep open calls off a close that waits', (tester) async {
    final app = await window(tester);
    final id = app.operations.start(OpKind.push, 'Pushing main', repo: _repo);
    app.close();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Wait'));
    await app.pass(1000);

    app.close();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Keep open'));
    await tester.pump();
    expect(find.text(_question), findsNothing);
    app.operations.finishSuccess(id);
    await app.pass(2000);
    expect(app.closed, 0);
    expect(app.container.read(updateControllerProvider).message, isNull);
    app.close();
    expect(app.closed, 1);
  });

  testWidgets('Escape keeps the window open, until it is asked again', (
    tester,
  ) async {
    final app = await window(tester);
    final id = app.operations.start(OpKind.push, 'Pushing main', repo: _repo);
    app.close();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(find.text(_question), findsNothing);

    app.close();
    await tester.pumpAndSettle();
    expect(find.text(_question), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    app.operations.finishSuccess(id);
    await app.pass(2000);
    expect(app.closed, 0);
  });

  testWidgets('the keyboard reaches the question over a shut window', (
    tester,
  ) async {
    final app = await window(tester);
    final busy = app.container.read(busyProvider.notifier)
      ..begin('repo/rebase', 'Rebasing…');
    await app.pass(500);
    app.close();
    await app.pass(200);
    expect(find.text('Rebasing'), findsOne);

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(app.closed, 1, reason: 'Tab goes from Wait to Close anyway');
    busy.end('repo/rebase');
    await app.pass(1000);
  });

  testWidgets('work that shows nowhere is waited for too', (tester) async {
    final app = await window(tester);
    final saved = Completer<void>();
    unawaited(
      app.container
          .read(unlistedWorkProvider)
          .during('Saving a.txt', _repo, () => saved.future),
    );
    app.close();
    await tester.pumpAndSettle();
    expect(find.textContaining('Saving a.txt', findRichText: true), findsOne);
    saved.complete();
    await app.pass(1000);
    expect(app.closed, 1);
  });

  group('an update', () {
    Future<_Window> updating(WidgetTester tester) async {
      final app = await window(tester);
      final updates = app.container.read(updateControllerProvider.notifier);
      await updates.check();
      await updates.install();
      expect(
        app.container.read(updateControllerProvider).phase,
        UpdatePhase.restarting,
      );
      return app;
    }

    testWidgets('closes the window with nothing to cut', (tester) async {
      final app = await updating(tester);
      await app.pass(1000);
      expect(find.text(_question), findsNothing);
      expect(app.closed, 1);
    });

    testWidgets('does not come between two steps of an action', (tester) async {
      final app = await updating(tester);
      await app.pass(250);
      final busy = app.container.read(busyProvider.notifier)
        ..begin('repo/push', 'Pushing…');
      await app.pass(3000);
      expect(app.closed, 0);
      busy.end('repo/push');
      await app.pass(1000);
      expect(app.closed, 1);
    });

    for (final (how, callOff) in [
      ('Keep open', (WidgetTester t, _) => t.tap(find.text('Keep open'))),
      (
        'a failure',
        (_, _Window app) async => app.operations.finishFailure(
          app.container.read(operationsProvider).single.id,
          'rejected',
        ),
      ),
    ]) {
      testWidgets('called off by $how is for later', (tester) async {
        final app = await window(tester);
        app.operations.start(OpKind.push, 'Pushing main', repo: _repo);
        final updates = app.container.read(updateControllerProvider.notifier);
        await updates.check();
        await updates.install();
        await tester.pumpAndSettle();
        String? said() => app.container.read(updateControllerProvider).message;
        expect(said(), startsWith('Restarting GitOpen'));

        await callOff(tester, app);
        await app.pass(1000);
        expect(find.text(_question), findsNothing);
        expect(said(), 'The update finishes when you close GitOpen.');
        // It is ready already.
        expect(app.container.read(updateControllerProvider).installing, isTrue);
        for (final op in app.container.read(operationsProvider)) {
          if (op.status == OperationStatus.running) {
            app.operations.finishSuccess(op.id);
          }
        }
        await app.pass(1000);
        expect(app.closed, 0);
        app.close();
        expect(app.closed, 1);
      });
    }

    testWidgets('waits for an open question', (tester) async {
      final app = await window(tester);
      unawaited(
        showDialog<void>(
          context: tester.element(find.byType(TextField)),
          builder: (_) => const AppDialog(title: 'Push?', content: Text('?')),
        ),
      );
      await tester.pumpAndSettle();
      final updates = app.container.read(updateControllerProvider.notifier);
      await updates.check();
      await updates.install();
      await app.pass(3000);
      expect(app.closed, 0);
      app.container.read(windowNavigatorProvider).currentState!.pop();
      await app.pass(1000);
      expect(app.closed, 1);
    });
  });
}
