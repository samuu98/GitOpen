import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/application/operations/activity_log_store.dart';
import 'package:gitopen/application/operations/operations_notifier.dart';
import 'package:gitopen/application/operations/running_operation.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/ui/merge_preview/open_preview.dart';
import 'package:gitopen/ui/operations/blocking_overlay.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// In-memory activity log so the overlay's `operationsProvider` watch does not
/// pull in the real database in a widget test.
class _FakeLogStore implements ActivityLogStore {
  @override
  Future<void> upsert(RunningOperation op) async {}
  @override
  Future<List<RunningOperation>> recent({int limit = 50}) async => const [];
  @override
  Future<void> clearCompleted() async {}
}

void main() {
  testWidgets('hidden when idle, shown + blocks taps when busy', (
    tester,
  ) async {
    var tapped = false;
    final container = ProviderContainer(
      overrides: [
        operationsProvider.overrideWith(
          (ref) => OperationsNotifier(_FakeLogStore()),
        ),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: ThemeData(extensions: [AppPalette.dark()]),
          home: Scaffold(
            body: Stack(
              children: [
                Center(
                  child: GestureDetector(
                    onTap: () => tapped = true,
                    child: const Text('hit me'),
                  ),
                ),
                const BlockingOverlay(),
              ],
            ),
          ),
        ),
      ),
    );

    // Idle: overlay absent, tap passes through.
    expect(find.text('Fetching'), findsNothing);
    await tester.tap(find.text('hit me'));
    expect(tapped, isTrue);

    // Busy: nothing for the first frames (no flicker), then the overlay shows
    // its label and absorbs the tap.
    tapped = false;
    container.read(busyProvider.notifier).begin('fetch', 'Fetching');
    await tester.pump();
    expect(find.text('Fetching'), findsNothing);
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('Fetching'), findsOneWidget);
    await tester.tap(find.text('hit me'), warnIfMissed: false);
    expect(tapped, isFalse);

    // Idle again: held for the minimum window, then gone.
    container.read(busyProvider.notifier).end('fetch');
    await tester.pump();
    expect(find.text('Fetching'), findsOneWidget);
    await tester.tap(find.text('hit me'));
    expect(tapped, isTrue);
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('Fetching'), findsNothing);
  });

  testWidgets('keeps the window shut, but uncovered, while a preview lands', (
    tester,
  ) async {
    final repo = RepoId.newId();
    final container = ProviderContainer(
      overrides: [
        operationsProvider.overrideWith(
          (ref) => OperationsNotifier(_FakeLogStore()),
        ),
      ],
    );
    addTearDown(container.dispose);
    container.read(activeWorkspaceIdProvider.notifier).state = repo;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: ThemeData(extensions: [AppPalette.dark()]),
          home: const Scaffold(body: Stack(children: [BlockingOverlay()])),
        ),
      ),
    );
    final barrier = find.descendant(
      of: find.byType(BlockingOverlay),
      matching: find.byType(ModalBarrier),
    );
    container.read(busyProvider.notifier).begin('merge', 'Merging');
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('Merging'), findsOneWidget);

    container.read(previewLandingProvider(repo).notifier).start();
    await tester.pump();
    expect(find.text('Merging'), findsNothing);
    expect(tester.widget<ModalBarrier>(barrier).color, isNull);

    container.read(busyProvider.notifier).end('merge');
    await tester.pump();
    expect(barrier, findsNothing);
    expect(find.text('Merging'), findsNothing);
    expect(container.read(previewLandingProvider(repo)), isFalse);
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    expect(barrier, findsNothing);
    expect(container.read(previewLandingProvider(repo)), isFalse);
  });

  group('keyboard', () {
    late ProviderContainer container;
    late List<String> done;
    late TextEditingController text;
    late FocusNode button;
    late BuildContext page;
    final repo = RepoId.newId();

    /// A button with the focus, a field and a shortcut, under the overlay.
    Future<void> pump(WidgetTester tester) async {
      done = [];
      text = TextEditingController();
      button = FocusNode();
      container = ProviderContainer(
        overrides: [
          operationsProvider.overrideWith(
            (ref) => OperationsNotifier(_FakeLogStore()),
          ),
        ],
      );
      addTearDown(container.dispose);
      addTearDown(text.dispose);
      addTearDown(button.dispose);
      container.read(activeWorkspaceIdProvider.notifier).state = repo;
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: ThemeData(extensions: [AppPalette.dark()]),
            home: CallbackShortcuts(
              bindings: {
                const SingleActivator(LogicalKeyboardKey.f5): () =>
                    done.add('shortcut'),
              },
              child: Scaffold(
                body: Builder(
                  builder: (context) {
                    page = context;
                    return Stack(
                      children: [
                        Column(
                          children: [
                            TextButton(
                              focusNode: button,
                              onPressed: () => done.add('button'),
                              child: const Text('Do it'),
                            ),
                            TextField(controller: text),
                          ],
                        ),
                        const BlockingOverlay(),
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      );
      button.requestFocus();
      await tester.pump();
    }

    Future<List<String>> pressAll(WidgetTester tester) async {
      done.clear();
      for (final key in [
        LogicalKeyboardKey.enter,
        LogicalKeyboardKey.space,
        LogicalKeyboardKey.f5,
      ]) {
        await tester.sendKeyEvent(key);
        await tester.pump();
      }
      return done;
    }

    const all = ['button', 'button', 'shortcut'];
    const delay = Duration(milliseconds: 200);

    testWidgets('neither button nor shortcut acts from the first moment', (
      tester,
    ) async {
      await pump(tester);
      expect(await pressAll(tester), all);

      container.read(busyProvider.notifier).begin('${repo.value}/merge', 'M');
      expect(await pressAll(tester), isEmpty, reason: 'before it shows');
      await tester.pump(delay);
      expect(await pressAll(tester), isEmpty, reason: 'while it shows');

      container.read(busyProvider.notifier).end('${repo.value}/merge');
      expect(await pressAll(tester), all);
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();
      expect(await pressAll(tester), all);
    });

    testWidgets('a fetch leaves them alone, a pull does not', (tester) async {
      await pump(tester);
      final busy = container.read(busyProvider.notifier)
        ..begin('${repo.value}/fetch');
      expect(await pressAll(tester), all);
      busy
        ..end('${repo.value}/fetch')
        ..begin('${repo.value}/pull');
      expect(await pressAll(tester), isEmpty);
      await tester.pump(delay);
      expect(await pressAll(tester), isEmpty);
      busy.end('${repo.value}/pull');
      expect(await pressAll(tester), all);
      expect(
        find.descendant(
          of: find.byType(BlockingOverlay),
          matching: find.byType(ModalBarrier),
        ),
        findsNothing,
      );
      await tester.pump(const Duration(milliseconds: 500));
    });

    testWidgets('what asks a question over the window keeps its keys', (
      tester,
    ) async {
      await pump(tester);
      container.read(busyProvider.notifier).begin('${repo.value}/push-x');
      await tester.pump(delay);
      var answered = false;
      showDialog<void>(
        context: page,
        builder: (context) => TextButton(
          autofocus: true,
          onPressed: () => answered = true,
          child: const Text('Answer'),
        ),
      ).ignore();
      await tester.pump(delay);
      await tester.pump(delay);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      expect(answered, isTrue);
      container.read(busyProvider.notifier).end('${repo.value}/push-x');
      await tester.pump(const Duration(milliseconds: 500));
    });

    testWidgets('Tab goes to Cancel, and the focus comes back after', (
      tester,
    ) async {
      await pump(tester);
      container
          .read(operationsProvider.notifier)
          .start(OpKind.other, 'Cloning', onCancel: () => done.add('cancel'));
      container.read(busyProvider.notifier).begin('clone', 'Cloning');
      await tester.pump(delay);
      await tester.pump();
      expect(find.text('Cancel'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      // Cancelled once, there is nothing left to cancel.
      expect(await pressAll(tester), ['cancel']);

      container.read(busyProvider.notifier).end('clone');
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();
      expect(find.text('Cancel'), findsNothing);
      expect(button.hasPrimaryFocus, isTrue);
    });
  });
}
