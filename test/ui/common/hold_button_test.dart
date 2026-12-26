import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/ui/common/hold_button.dart';
import 'package:gitopen/ui/dialogs/confirm_dialog.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

void main() {
  /// The answers of the dialogs opened so far.
  late List<bool> answers;

  Future<void> open(WidgetTester tester, {bool reduced = false}) async {
    answers = [];
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(extensions: [AppPalette.light()]),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: reduced),
          child: child!,
        ),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async => answers.add(
              await ConfirmDialog.show(
                context,
                title: 'Drop stash?',
                body: 'It will be dropped.',
                confirmLabel: 'Drop',
                hold: true,
              ),
            ),
            child: const Text('Open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
  }

  final button = find.byType(HoldButton);

  Future<TestGesture> press(WidgetTester tester) => tester.startGesture(
    tester.getCenter(button),
    kind: PointerDeviceKind.mouse,
  );

  /// Lets go any time that is left, and checks nothing was confirmed.
  Future<void> expectStillAsking(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(seconds: 2));
    expect(answers, isEmpty);
    expect(find.text('Hold to drop'), findsOneWidget);
  }

  testWidgets('held for 0.9 s it confirms, once', (tester) async {
    await open(tester);
    final hold = await press(tester);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 890));
    expect(answers, isEmpty);
    await tester.pump(const Duration(milliseconds: 20));
    await hold.up();
    await tester.pumpAndSettle();
    expect(answers, [true]);
  });

  testWidgets('a click is not enough', (tester) async {
    await open(tester);
    await tester.tap(button);
    await expectStillAsking(tester);
  });

  testWidgets('let go early it drains in 0.2 s and runs nothing', (
    tester,
  ) async {
    await open(tester);
    final hold = await press(tester);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 800));
    await hold.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 210));
    expect(tester.hasRunningAnimations, isFalse);
    await expectStillAsking(tester);
  });

  testWidgets('leaving the button runs nothing, also when back on it', (
    tester,
  ) async {
    await open(tester);
    final hold = await press(tester);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await hold.moveBy(const Offset(0, 60));
    await tester.pump();
    await hold.moveBy(const Offset(0, -60));
    await expectStillAsking(tester);
    await hold.up();
    await expectStillAsking(tester);

    // The next key is a key, not the end of that press.
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(answers, [true]);
  });

  testWidgets('losing the window runs nothing', (tester) async {
    await open(tester);
    final hold = await press(tester);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await expectStillAsking(tester);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await hold.up();
  });

  testWidgets('the right button fills nothing', (tester) async {
    await open(tester);
    final hold = await tester.startGesture(
      tester.getCenter(button),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryButton,
    );
    await expectStillAsking(tester);
    await hold.up();
  });

  testWidgets('a dialog that is leaving is not confirmed', (tester) async {
    await open(tester);
    final hold = await press(tester);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 850));
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    await tester.pumpAndSettle();
    await hold.up();
    expect(answers, [false]);
    expect(find.text('Open'), findsOneWidget);
  });

  for (final key in [LogicalKeyboardKey.enter, LogicalKeyboardKey.space]) {
    testWidgets('${key.keyLabel.trim()} confirms at once', (tester) async {
      await open(tester);
      // The safe answer has the focus first.
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyEvent(key);
      await tester.pumpAndSettle();
      expect(answers, [true]);
    });
  }

  testWidgets('a screen reader has a plain button', (tester) async {
    final semantics = tester.ensureSemantics();
    await open(tester);
    tester.semantics.tap(find.semantics.byLabel('Drop'));
    await tester.pumpAndSettle();
    expect(answers, [true]);
    semantics.dispose();
  });

  testWidgets('with reduced motion a click confirms', (tester) async {
    await open(tester, reduced: true);
    await tester.tap(find.text('Drop'));
    await tester.pumpAndSettle();
    expect(answers, [true]);
  });
}
