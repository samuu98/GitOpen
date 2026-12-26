import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/ui/common/app_context_menu.dart';
import 'package:gitopen/ui/common/app_select.dart';
import 'package:gitopen/ui/merge_preview/preview_card.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

const _entries = <AppContextMenuEntry<String>>[
  AppMenuItem(value: 'open', label: 'Open', icon: Icons.folder_open),
  AppMenuItem(value: 'rename', label: 'Rename…'),
  AppMenuDivider(),
  AppMenuItem(value: 'reset', label: 'Reset', enabled: false),
  AppMenuItem(value: 'delete', label: 'Delete…', danger: true),
];

/// A button at [alignment] that opens [entries], from itself or, with [at],
/// from the pointer. What was picked ends up in [picked].
Widget _host({
  required List<Object?> picked,
  List<AppContextMenuEntry<String>> entries = _entries,
  Alignment alignment = Alignment.topLeft,
  Offset? at,
  bool still = false,
}) => MaterialApp(
  theme: ThemeData(extensions: [AppPalette.dark()]),
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(context).copyWith(disableAnimations: still),
    child: child!,
  ),
  home: Scaffold(
    body: Align(
      alignment: alignment,
      child: Builder(
        builder: (context) => TextButton(
          autofocus: true,
          onPressed: () => unawaited(
            (at == null
                    ? AppContextMenu.showFor<String>(context, entries: entries)
                    : AppContextMenu.show<String>(
                        context,
                        globalPosition: at,
                        entries: entries,
                      ))
                .then(picked.add),
          ),
          child: const Text('Actions'),
        ),
      ),
    ),
  ),
);

final _menu = find.descendant(
  of: find.byType(Flow),
  matching: find.byType(IntrinsicWidth),
);

String? get _current => FocusManager.instance.primaryFocus?.debugLabel;

void main() {
  testWidgets('a preview reverses in place and leaves in 120 ms', (
    tester,
  ) async {
    Future<void> show(String? label, {bool still = false}) => tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: still),
          child: PreviewCardPlace(
            card: label == null ? null : Text(label),
            onTapElsewhere: () {},
          ),
        ),
      ),
    );
    double opacity() => tester
        .widget<Opacity>(
          find.descendant(
            of: find.byType(PreviewCardPlace),
            matching: find.byType(Opacity),
          ),
        )
        .opacity;

    await show(null);
    await show('first');
    await tester.pump(const Duration(milliseconds: 60));
    final opening = opacity();
    await show(null);
    expect(opacity(), opening);
    await tester.pump(const Duration(milliseconds: 60));
    final closing = opacity();
    expect(closing, inExclusiveRange(0, opening));
    await show('second');
    expect(find.text('first'), findsNothing);
    expect(opacity(), closing);
    await tester.pumpAndSettle();
    await show(null);
    await tester.pump(const Duration(milliseconds: 120));
    expect(find.text('second'), findsNothing);
    await show('still', still: true);
    expect(opacity(), 1);
    await show(null, still: true);
    expect(find.text('still'), findsNothing);
  });

  testWidgets('the arrows go around, Home and End to the edges, Enter picks', (
    tester,
  ) async {
    final picked = <Object?>[];
    await tester.pumpWidget(_host(picked: picked));
    await tester.pump();
    final opener = FocusManager.instance.primaryFocus;
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();

    for (final (key, on) in const [
      (LogicalKeyboardKey.arrowDown, 'Open'),
      (LogicalKeyboardKey.arrowUp, 'Delete…'),
      (LogicalKeyboardKey.arrowDown, 'Open'),
      (LogicalKeyboardKey.end, 'Delete…'),
      (LogicalKeyboardKey.home, 'Open'),
      (LogicalKeyboardKey.arrowDown, 'Rename…'),
    ]) {
      await tester.sendKeyEvent(key);
      await tester.pump();
      expect(_current, 'menu $on', reason: key.debugName);
    }
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(picked, ['rename']);
    expect(_menu, findsNothing);
    expect(FocusManager.instance.primaryFocus, opener);
  });

  testWidgets('typing goes to the entry that begins so', (tester) async {
    await tester.pumpWidget(_host(picked: []));
    await tester.tap(find.text('Actions'));
    await tester.pumpAndSettle();

    // The same letter again goes on, a longer word narrows.
    await tester.sendKeyEvent(LogicalKeyboardKey.keyR, character: 'r');
    await tester.pump();
    expect(_current, 'menu Rename…');
    await tester.sendKeyEvent(LogicalKeyboardKey.keyR, character: 'r');
    await tester.pump();
    expect(_current, 'menu Reset');
    await tester.sendKeyEvent(LogicalKeyboardKey.keyE, character: 'e');
    await tester.sendKeyEvent(LogicalKeyboardKey.keyN, character: 'n');
    await tester.pump();
    expect(_current, 'menu Rename…');
  });

  testWidgets('an entry that is off is read aloud and does nothing', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    final picked = <Object?>[];
    await tester.pumpWidget(_host(picked: picked));
    await tester.tap(find.text('Actions'));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.keyR, character: 'r');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(
      tester.getSemantics(find.bySemanticsLabel('Reset')),
      isSemantics(
        label: 'Reset',
        isButton: true,
        hasEnabledState: true,
        isEnabled: false,
        isFocusable: true,
        isFocused: true,
        hasSelectedState: true,
        isSelected: false,
      ),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.tap(find.text('Reset'));
    await tester.pumpAndSettle();
    expect(_menu, findsOneWidget);
    expect(picked, isEmpty);
    handle.dispose();
  });

  testWidgets('Esc and a click outside close it and pick nothing', (
    tester,
  ) async {
    final picked = <Object?>[];
    await tester.pumpWidget(_host(picked: picked));
    await tester.pump();
    final opener = FocusManager.instance.primaryFocus;
    for (final close in [
      () => tester.sendKeyEvent(LogicalKeyboardKey.escape),
      () => tester.tapAt(const Offset(700, 500)),
    ]) {
      await tester.tap(find.text('Actions'));
      await tester.pumpAndSettle();
      await close();
      await tester.pumpAndSettle();
      expect(_menu, findsNothing);
      expect(FocusManager.instance.primaryFocus, opener);
    }
    expect(picked, [null, null]);
  });

  testWidgets('it grows from the pointer, and closes faster than it opens', (
    tester,
  ) async {
    const pointer = Offset(200, 150);
    await tester.pumpWidget(_host(picked: [], at: pointer));
    await tester.tap(find.text('Actions'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 30));
    final small = tester.getRect(_menu);
    expect(small.topLeft, offsetMoreOrLessEquals(pointer, epsilon: 0.01));
    await tester.pump(const Duration(milliseconds: 100));
    final late = tester.getRect(_menu);
    await tester.pump(const Duration(milliseconds: 80));
    final full = tester.getRect(_menu);
    expect(full.topLeft, pointer);
    expect(late.width, lessThan(full.width));
    expect(small.width, lessThan(full.width));

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final closing = tester.getRect(_menu);
    expect(closing.topLeft, offsetMoreOrLessEquals(pointer, epsilon: 0.01));
    expect(closing.width, lessThan(full.width));
    await tester.pump(const Duration(milliseconds: 70));
    await tester.pump();
    expect(_menu, findsNothing);
  });

  testWidgets('near the edges it flips, and grows from that corner', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(picked: [], alignment: Alignment.bottomRight),
    );
    final button = tester.getRect(find.byType(TextButton));
    final corner = button.topRight - const Offset(0, 4);
    await tester.tap(find.text('Actions'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 30));
    final small = tester.getRect(_menu);
    await tester.pumpAndSettle();
    final full = tester.getRect(_menu);
    expect(small.width, lessThan(full.width));
    // Kept a little inside the window, where the button is on its edge.
    expect(full.right, moreOrLessEquals(800 - 8, epsilon: 0.5));
    expect(full.bottom, moreOrLessEquals(corner.dy, epsilon: 0.5));
    expect(small.right, moreOrLessEquals(full.right, epsilon: 0.01));
    expect(small.bottom, moreOrLessEquals(full.bottom, epsilon: 0.01));
  });

  testWidgets('taller than the window it scrolls, from the current entry', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        picked: [],
        entries: [
          for (var i = 0; i < 60; i++)
            AppMenuItem(value: '$i', label: 'Branch $i', selected: i == 40),
        ],
      ),
    );
    await tester.tap(find.text('Actions'));
    await tester.pumpAndSettle();
    final menu = tester.getRect(_menu);
    final button = tester.getRect(find.byType(TextButton));
    expect(menu.top, greaterThanOrEqualTo(button.bottom));
    expect(menu.bottom, lessThanOrEqualTo(600));
    expect(find.text('Branch 40').hitTestable(), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.home);
    await tester.pumpAndSettle();
    expect(find.text('Branch 0').hitTestable(), findsOneWidget);
  });

  testWidgets('with reduced motion it is there and gone at once', (
    tester,
  ) async {
    await tester.pumpWidget(_host(picked: [], still: true));
    await tester.tap(find.text('Actions'));
    await tester.pump();
    final first = tester.getRect(_menu);
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.getRect(_menu), first);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    await tester.pump();
    expect(_menu, findsNothing);
  });

  testWidgets('a select field marks the current value and gives the new one', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    var value = 'main';
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(extensions: [AppPalette.dark()]),
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 300,
              child: StatefulBuilder(
                builder: (context, setState) => AppSelect<String>(
                  label: 'Branch',
                  value: value,
                  options: const {
                    'main': 'main',
                    'dev': 'dev',
                    'wind': 'wind',
                  },
                  onChanged: (v) => setState(() => value = v),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(tester.getSize(_menu).width, 300);
    expect(
      tester.getSemantics(find.bySemanticsLabel('main')),
      isSemantics(isSelected: true, isFocused: true),
    );
    expect(find.byIcon(Icons.check), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.keyW, character: 'w');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(value, 'wind');
    expect(find.bySemanticsLabel('Branch: wind'), findsOneWidget);
    handle.dispose();
  });

  testWidgets('a row has the height of the token', (tester) async {
    await tester.pumpWidget(_host(picked: []));
    await tester.tap(find.text('Actions'));
    await tester.pumpAndSettle();
    expect(find.byType(AppContextMenuRow), findsNWidgets(4));
    expect(
      tester.getSize(find.byType(AppContextMenuRow).first).height,
      const AppSpacing.desktop().menuRowHeight,
    );
  });
}
