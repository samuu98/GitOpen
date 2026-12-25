import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/settings/key_combination_capture.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

void main() {
  final ctrlK = LogicalKeySet(
    LogicalKeyboardKey.controlLeft,
    LogicalKeyboardKey.keyK,
  );

  /// Opens the dialog; the list holds what it gave back.
  Future<List<LogicalKeySet?>> open(
    WidgetTester tester, {
    LogicalKeySet? initial,
  }) async {
    final results = <LogicalKeySet?>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(extensions: [AppPalette.dark()]),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async => results.add(
                await showDialog<LogicalKeySet>(
                  context: context,
                  builder: (context) => KeyCombinationCapture(
                    initial: initial,
                    onCaptured: (keys) => Navigator.pop(context, keys),
                    onCancel: () => Navigator.pop(context),
                  ),
                ),
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    return results;
  }

  Future<void> press(
    WidgetTester tester,
    LogicalKeyboardKey key, {
    LogicalKeyboardKey? holding,
  }) async {
    if (holding != null) await tester.sendKeyDownEvent(holding);
    await tester.sendKeyEvent(key);
    if (holding != null) await tester.sendKeyUpEvent(holding);
    await tester.pumpAndSettle();
  }

  testWidgets('key combination capture opens in AppDialog', (tester) async {
    await open(tester);
    expect(find.byType(AppDialog), findsOneWidget);
    expect(find.text('Press a key combination'), findsOneWidget);
  });

  testWidgets('Esc cancels', (tester) async {
    final results = await open(tester, initial: ctrlK);
    await press(tester, LogicalKeyboardKey.escape);
    expect(find.byType(KeyCombinationCapture), findsNothing);
    expect(results, [null]);
  });

  testWidgets('Enter confirms the combination pressed', (tester) async {
    final results = await open(tester);
    // There is nothing to confirm yet.
    await press(tester, LogicalKeyboardKey.enter);
    expect(find.byType(KeyCombinationCapture), findsOneWidget);

    await press(
      tester,
      LogicalKeyboardKey.keyK,
      holding: LogicalKeyboardKey.controlLeft,
    );
    expect(find.text('Ctrl+K'), findsOneWidget);
    await press(tester, LogicalKeyboardKey.enter);
    expect(results, [ctrlK]);
  });

  testWidgets('Tab goes to the buttons, and Enter presses them', (
    tester,
  ) async {
    final results = await open(tester, initial: ctrlK);
    await press(tester, LogicalKeyboardKey.tab);
    await press(tester, LogicalKeyboardKey.enter);
    // The first of the buttons is Cancel.
    expect(find.byType(KeyCombinationCapture), findsNothing);
    expect(results, [null]);
  });

  testWidgets('takes only Ctrl, Alt or Meta with a key, or a function key', (
    tester,
  ) async {
    await open(tester);
    final error = find.textContaining('function key');
    for (final (key, holding) in [
      (LogicalKeyboardKey.keyK, null),
      (LogicalKeyboardKey.space, null),
      (LogicalKeyboardKey.delete, null),
      (LogicalKeyboardKey.keyK, LogicalKeyboardKey.shiftLeft),
    ]) {
      await press(tester, key, holding: holding);
      expect(error, findsOneWidget, reason: '$holding $key');
      expect(find.text('Press the keys…'), findsOneWidget);
    }
    for (final (key, holding, label) in [
      (LogicalKeyboardKey.f6, null, 'F6'),
      (LogicalKeyboardKey.keyK, LogicalKeyboardKey.altLeft, 'Alt+K'),
      (LogicalKeyboardKey.enter, LogicalKeyboardKey.controlLeft, 'Ctrl+Enter'),
    ]) {
      await press(tester, key, holding: holding);
      expect(error, findsNothing, reason: label);
      expect(find.text(label), findsOneWidget);
    }
  });
}
