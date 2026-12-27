import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/main_view_provider.dart';
import 'package:gitopen/application/operations/running_operation.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/settings/settings_open_provider.dart';
import 'package:gitopen/ui/common/progress_button.dart';
import 'package:gitopen/ui/git/git_actions_controller.dart';
import 'package:gitopen/ui/merge_preview/stack_update.dart';
import 'package:gitopen/ui/toolbar/toolbar_buttons.dart';

import '../../_helpers/hold_button.dart';
import '../../_helpers/screenshot.dart';
import '../../_helpers/send_screenshot.dart';
import '../../_helpers/sync_bar.dart';

final Finder _pull = find.byType(ProgressButton).first;
final Finder _push = find.byType(ProgressButton).last;

Finder _in(Finder button, Finder what) =>
    find.descendant(of: button, matching: what);

/// How much of [button] is filled, or null when no bar shows.
double? _filled(WidgetTester tester, Finder button) {
  final shown = _in(button, find.byType(AnimatedOpacity));
  if (shown.evaluate().isEmpty ||
      tester.widget<AnimatedOpacity>(shown).opacity == 0) {
    return null;
  }
  final scale = tester.widget<Transform>(
    _in(shown, find.byType(Transform)),
  );
  return scale.transform.storage[0];
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    // The cancelled stream of git ends outside the fake clock.
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  setUpAll(loadAppFonts);

  testWidgets('Push yields to the stack only in History', (tester) async {
    final bar = await SyncBar.pump(tester, ahead: 2);
    await tester.pumpAndSettle();
    bool strong() => tester
        .widget<ToolbarSplitButton>(
          _in(_push, find.byType(ToolbarSplitButton)),
        )
        .filled;
    expect(strong(), isTrue);
    bar.container.read(openStackProvider(SyncBar.repo.id).notifier).open('a');
    await tester.pump();
    expect(strong(), isFalse);
    bar.container.read(mainViewProvider.notifier).state = MainView.activity;
    await tester.pump();
    expect(strong(), isTrue);
  });

  testWidgets('a blocked pull asks before stashing', (tester) async {
    final bar = await SyncBar.pump(tester, textScale: 1.3);
    bar.git.dirty = true;
    await tester.tap(find.text('Pull'));
    await _settle(tester);
    bar.git.finish();
    await _settle(tester);
    expect(bar.git.runs, ['pull']);
    expect(find.textContaining('work.txt'), findsOneWidget);
    await tester.tap(find.text('Stash, pull and bring back'));
    await _settle(tester);
    expect(bar.git.runs, ['pull', 'stash and pull']);
  });

  testWidgets('a rewritten upstream asks before integration', (tester) async {
    final bar = await SyncBar.pump(tester, textScale: 1.3);
    bar.git.rewritten = 3;
    await tester.tap(find.text('Pull'));
    await _settle(tester);
    bar.git.finish();
    await _settle(tester);
    expect(bar.git.chosen, isNull);
    expect(find.textContaining('rewritten'), findsOneWidget);
    expect(find.textContaining('3 commits'), findsOneWidget);
    expect(find.textContaining('old versions'), findsOneWidget);
    expect(find.text('Merge'), findsOneWidget);
    await captureWindow('rewrite');
    await tester.tap(find.text('Rebase'));
    await _settle(tester);
    expect(bar.git.chosen, PullStrategy.rebase);
  });

  testWidgets('a known rejection offers Pull or the force push question', (
    tester,
  ) async {
    final bar = await SyncBar.pump(tester, textScale: 1.3);
    bar.git.behind = 2;
    await tester.tap(find.text('Push'));
    await _settle(tester);
    expect(bar.git.runs, isEmpty);
    expect(find.textContaining('2 commits'), findsOneWidget);
    expect(find.text('Pull').hitTestable(), findsOneWidget);
    await captureWindow('push');
    await tester.tap(find.text('Force push'));
    await _settle(tester);
    expect(find.text('Force push?'), findsOneWidget);
    expect(bar.git.runs, isEmpty);
  });

  testWidgets('push branch warns about the selected remote', (tester) async {
    final bar = await SyncBar.pump(tester);
    bar.git.behind = 1;
    final pushing = bar.container
        .read(gitActionsControllerProvider)
        .push(
          tester.element(_push),
          SyncBar.repo,
          remote: 'backup',
          branch: 'main',
        );
    await _settle(tester);
    expect(bar.git.runs, isEmpty);
    expect(find.textContaining('backup/main has 1 commit'), findsOneWidget);
    await tester.tap(find.text('Pull').hitTestable());
    await _settle(tester);
    expect(bar.git.runs, ['pull']);
    bar.git.fail('offline');
    await _settle(tester);
    await tester.tap(find.text('Retry'));
    await _settle(tester);
    expect(bar.git.runs, ['pull', 'pull']);
    for (final pull in bar.git.pulls) {
      expect(pull.remote, 'backup');
      expect(pull.source, 'refs/heads/main');
    }
    bar.git.finish();
    await _settle(tester);
    await pushing;
  });

  testWidgets('a surprise refusal refreshes the lease before force push', (
    tester,
  ) async {
    final bar = await SyncBar.pump(tester);
    await tester.tap(find.text('Push'));
    await _settle(tester);
    bar.git.fail(' ! [rejected] main -> main (fetch first)');
    await _settle(tester);
    await tester.tap(find.text('Force push'));
    await _settle(tester);
    expect(bar.git.runs, ['push', 'fetch origin']);
    expect(find.text('Force push?'), findsNothing);
    bar.git.behind = 2;
    bar.git.finish();
    await _settle(tester);
    expect(find.text('Force push?'), findsOneWidget);
    expect(find.textContaining('2222222'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await _settle(tester);
    expect(bar.git.runs, ['push', 'fetch origin']);
  });

  testWidgets('an unexpected rejection offers Pull and Force push', (
    tester,
  ) async {
    final bar = await SyncBar.pump(tester);
    await tester.tap(find.text('Push'));
    await _settle(tester);
    bar.git.fail(' ! [rejected] main -> main (non-fast-forward)');
    await _settle(tester);
    expect(find.textContaining('server refused'), findsWidgets);
    expect(find.text('Force push'), findsOneWidget);
    await tester.tap(find.text('Pull').hitTestable());
    await _settle(tester);
    expect(bar.git.runs, ['push', 'pull']);
    bar.git.finish();
    await _settle(tester);
  });

  testWidgets('a pull fills its button, says Done, and is Pull again', (
    tester,
  ) async {
    final bar = await SyncBar.pump(tester);
    final rest = tester.getRect(_pull);

    await tester.tap(find.text('Pull'));
    await _settle(tester);
    expect(_in(_pull, find.text('Pulling')), findsOneWidget);
    expect(_filled(tester, _pull), isNull, reason: 'git has not said yet');

    bar.git.say('Receiving objects', 0.45);
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(_filled(tester, _pull), inExclusiveRange(0, 0.45));
    await _settle(tester);
    expect(_in(_pull, find.text('45%')), findsOneWidget);
    expect(_filled(tester, _pull), closeTo(0.45, 0.001));
    expect(tester.getRect(_pull), rest);

    // Nothing else repeats it.
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.textContaining('Receiving'), findsNothing);

    bar.git.finish();
    await _settle(tester);
    expect(_in(_pull, find.text('Done')).hitTestable(), findsNothing);
    expect(_in(_pull, find.text('Done')), findsOneWidget);
    expect(tester.getRect(_pull), rest);

    await tester.pump(const Duration(seconds: 1));
    await _settle(tester);
    expect(find.text('Done'), findsNothing);
    expect(tester.getRect(_pull), rest);
    expect(bar.git.runs, ['pull']);
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('without a percentage the phase is written, with no bar', (
    tester,
  ) async {
    final bar = await SyncBar.pump(tester);
    await tester.tap(find.text('Push'));
    await _settle(tester);
    bar.git.say('Writing objects', 0.8);
    await _settle(tester);
    expect(_filled(tester, _push), closeTo(0.8, 0.001));

    bar.git.say('Resolving deltas');
    await _settle(tester);
    expect(_in(_push, find.text('Resolving')), findsOneWidget);
    expect(_filled(tester, _push), isNull);
    expect(
      tester.getSemantics(_in(_push, find.text('Resolving'))).label,
      'Pushing, Resolving deltas',
    );

    bar.git.finish();
    await tester.pump(const Duration(seconds: 12));
  });

  testWidgets('Done does not hold back a second click', (tester) async {
    final bar = await SyncBar.pump(tester);
    await tester.tap(find.text('Pull'));
    await _settle(tester);
    bar.git.finish();
    await _settle(tester);
    expect(find.text('Done'), findsOneWidget);

    await tester.tapAt(tester.getCenter(find.text('Done')));
    await _settle(tester);
    expect(bar.git.runs, ['pull', 'pull']);
    expect(find.text('Pulling'), findsOneWidget);
    bar.git.finish();
    await tester.pump(const Duration(seconds: 12));
  });

  testWidgets('Cancel stops it, by mouse', (tester) async {
    final bar = await SyncBar.pump(tester);
    await tester.tap(find.text('Pull'));
    await _settle(tester);
    await tester.tap(_in(_pull, find.byIcon(Icons.close)));
    await _settle(tester);
    await tester.pump(const Duration(milliseconds: 500));

    expect(
      [for (final op in bar.container.read(operationsProvider)) op.status],
      contains(OperationStatus.cancelled),
    );
    expect(find.text('Done'), findsNothing);
    expect(find.text('Retry'), findsNothing);
    expect(find.text('Pull').hitTestable(), findsOneWidget);
    await tester.pump(const Duration(seconds: 12));
  });

  testWidgets('Cancel stops it, by keyboard, and focus comes back', (
    tester,
  ) async {
    final bar = await SyncBar.pump(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await _settle(tester);
    expect(bar.git.runs, ['pull']);
    final opener = find.byType(ToolbarSplitButton).first;
    expect(
      Focus.of(tester.element(_in(_pull, find.text('Pulling')))).hasFocus,
      isTrue,
    );

    // A second Enter starts and stops nothing.
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await _settle(tester);
    expect(
      bar.container.read(operationsProvider).single.status,
      OperationStatus.running,
    );

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await _settle(tester);
    await tester.pump(const Duration(milliseconds: 500));
    expect(
      [for (final op in bar.container.read(operationsProvider)) op.status],
      contains(OperationStatus.cancelled),
    );
    expect(
      find.ancestor(
        of: find.byElementPredicate(
          (e) => e == FocusManager.instance.primaryFocus?.context,
        ),
        matching: opener,
      ),
      findsOneWidget,
    );

    // Esc is the short way.
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await _settle(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _settle(tester);
    expect(
      bar.container
          .read(operationsProvider)
          .where((op) => op.status == OperationStatus.cancelled),
      hasLength(2),
    );
    await tester.pump(const Duration(seconds: 12));
  });

  testWidgets('the focus is on the progress also after a confirmation', (
    tester,
  ) async {
    final bar = await SyncBar.pump(tester, asksFirst: true);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Pull').last);
    await _settle(tester);
    await _settle(tester);
    expect(bar.git.runs, ['pull']);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _settle(tester);
    expect(
      [for (final op in bar.container.read(operationsProvider)) op.status],
      contains(OperationStatus.cancelled),
    );
    await tester.pump(const Duration(seconds: 12));
  });

  testWidgets('an error gives the button back, with the reason and Retry', (
    tester,
  ) async {
    final bar = await SyncBar.pump(tester);
    await tester.tap(find.text('Push'));
    await _settle(tester);
    bar.git.fail('remote: the branch is protected');
    await _settle(tester);
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.text('Push failed'), findsOneWidget);
    expect(find.textContaining('the branch is protected'), findsOneWidget);
    expect(find.text('Push').hitTestable(), findsOneWidget);

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(tester.getCenter(find.byIcon(Icons.close)));
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('Dismiss'), findsOneWidget);
    await mouse.removePointer();
    await tester.pump(const Duration(seconds: 2));

    await tester.tap(find.text('Retry'));
    await _settle(tester);
    expect(bar.git.runs, ['push', 'push']);
    expect(find.text('Push failed'), findsNothing);
    expect(_in(_push, find.text('Pushing')), findsOneWidget);
    bar.git.finish();
    await _settle(tester);
    expect(_in(_push, find.text('Done')), findsOneWidget);
    await tester.pump(const Duration(seconds: 12));
  });

  testWidgets('a failure names the repository and expires into Activity', (
    tester,
  ) async {
    final bar = await SyncBar.pump(tester);
    await tester.tap(find.text('Push'));
    await _settle(tester);
    bar.git.fail('no route to host');
    await _settle(tester);
    expect(find.textContaining('In ${SyncBar.repo.displayName}'), findsOne);
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpAndSettle();
    expect(find.text('Push failed'), findsNothing);
    final entry = bar.container.read(operationsProvider).single;
    expect(entry.status, OperationStatus.failed);
    expect(entry.repo, SyncBar.repo);
  });

  testWidgets('a refused sign-in leads to account settings', (tester) async {
    final bar = await SyncBar.pump(tester);
    await tester.tap(find.text('Push'));
    await _settle(tester);
    bar.git.fail('fatal: Authentication failed for https://example.test/tide');
    await _settle(tester);
    expect(find.text('Push failed'), findsOneWidget);
    await tester.tap(find.text('Authentication'));
    await _settle(tester);
    expect(bar.container.read(settingsOpenProvider), isTrue);
    expect(bar.git.runs, ['push']);
  });

  testWidgets('a refresh that fails after git is not a failed command', (
    tester,
  ) async {
    final bar = await SyncBar.pump(tester);
    await tester.tap(find.text('Pull'));
    await _settle(tester);
    var retried = 0;
    bar.container
        .read(operationsProvider.notifier)
        .finishFailure(
          bar.container.read(operationsProvider).single.id,
          'The view could not refresh',
          onRetry: () => retried++,
        );
    await _settle(tester);
    expect(find.text('Retry'), findsNothing, reason: 'the action is not over');
    bar.container
        .read(busyProvider.notifier)
        .end('${SyncBar.repo.id.value}/pull');
    await tester.pump(const Duration(milliseconds: 500));
    await _settle(tester);
    expect(find.text('Pull failed'), findsNothing);
    await tester.tap(find.text('Refresh'));
    expect(retried, 1);
    expect(bar.git.runs, ['pull']);
    await tester.pump(const Duration(seconds: 12));
  });

  testWidgets('Retry repeats the same push', (tester) async {
    final bar = await SyncBar.pump(tester);
    await tester.tap(find.byTooltip('More push options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Push tags'));
    await _settle(tester);
    bar.git.fail('no route to host');
    await _settle(tester);
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.text('Retry'));
    await _settle(tester);
    expect(bar.git.runs, ['push upstream tags', 'push upstream tags']);
    bar.git.fail('no route to host');
    await _settle(tester);
    await tester.pump(const Duration(milliseconds: 500));

    await tester.tap(find.byTooltip('Dismiss'));
    await _settle(tester);
    expect(find.text('Push failed'), findsNothing);
    expect(find.textContaining('no route'), findsNothing);
    await tester.pump(const Duration(seconds: 12));
  });

  testWidgets('Retry of a force push asks again', (tester) async {
    final bar = await SyncBar.pump(tester);
    await tester.tap(find.byTooltip('More push options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Force push (--force-with-lease)'));
    await tester.pumpAndSettle();
    await holdToConfirm(tester, 'Force push');
    await _settle(tester);
    bar.git.fail('no route to host');
    await _settle(tester);
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.text('Retry'));
    await _settle(tester);
    expect(bar.git.runs, ['force push main']);
    await holdToConfirm(tester, 'Force push');
    await _settle(tester);
    expect(bar.git.runs, ['force push main', 'force push main']);
    bar.git.finish();
    await _settle(tester);
    await tester.pump(const Duration(seconds: 12));
  });

  testWidgets('what runs in the repository just left moves to the toast', (
    tester,
  ) async {
    final bar = await SyncBar.pump(tester);
    await tester.tap(find.byTooltip('Fetch (F5) and ways to pull'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Fetch'));
    await _settle(tester);
    bar.git.say('Receiving objects', 0.3);
    await _settle(tester);
    expect(_in(_pull, find.text('30%')), findsOneWidget);
    expect(find.text('Fetching origin'), findsNothing);

    bar.open(SyncBar.other);
    await _settle(tester);
    expect(_in(_pull, find.text('30%')), findsNothing);
    expect(find.text('Pull').hitTestable(), findsOneWidget);
    expect(find.text('Fetching origin'), findsOneWidget);

    // Coming back finds it where it is.
    bar.git.say('Receiving objects', 0.6);
    bar.open(SyncBar.repo);
    await _settle(tester);
    expect(_in(_pull, find.text('60%')), findsOneWidget);
    expect(find.text('Fetching origin'), findsNothing);
    bar.git.finish();
    await tester.pump(const Duration(seconds: 12));
  });

  testWidgets('a fetch that starts by itself leaves the button alone', (
    tester,
  ) async {
    final bar = await SyncBar.pump(tester);
    bar.container
        .read(operationsProvider.notifier)
        .start(OpKind.fetch, 'Fetching origin', repo: SyncBar.repo);
    await _settle(tester);
    expect(find.text('Pull').hitTestable(), findsOneWidget);
    expect(find.text('Fetching'), findsNothing);
    expect(find.text('Fetching origin'), findsOneWidget);
  });

  testWidgets('with reduced motion it changes at once', (tester) async {
    final bar = await SyncBar.pump(tester, reducedMotion: true);
    await tester.tap(find.text('Pull'));
    await tester.pump();
    await tester.pump();
    bar.git.say('Receiving objects', 0.5);
    await tester.pump();
    await tester.pump();
    expect(_filled(tester, _pull), 0.5);
    bar.git.fail('no');
    await _settle(tester);
    expect(find.text('50%'), findsNothing);
    expect(find.text('Pull failed'), findsOneWidget);
    await tester.pump(const Duration(seconds: 12));
  });

  testWidgets('its words fit at 130% text', (tester) async {
    final bar = await SyncBar.pump(tester, textScale: 1.3, ahead: 12);
    for (final (button, name) in [(_pull, 'Pull'), (_push, 'Push 12')]) {
      await tester.tap(find.text(name));
      await _settle(tester);
      for (final (phase, fraction, text) in [
        ('', null, name == 'Pull' ? 'Pulling' : 'Pushing'),
        ('Updating views…', null, 'Updating'),
        ('Receiving objects', 1.0, '100%'),
      ]) {
        bar.git.say(phase, fraction);
        await _settle(tester);
        final words = tester.renderObject<RenderBox>(
          _in(button, find.text(text)),
        );
        expect(
          words.getMaxIntrinsicWidth(double.infinity),
          lessThanOrEqualTo(words.size.width + 0.5),
          reason: text,
        );
      }
      bar.git.finish();
      await _settle(tester);
      await tester.pump(const Duration(seconds: 1));
      await _settle(tester);
    }
    await tester.pump(const Duration(seconds: 12));
  });
}
