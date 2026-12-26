import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/ui/common/app_interactive_surface.dart';
import 'package:gitopen/ui/common/line_icon.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:gitopen/ui/toolbar/toolbar_buttons.dart';

Widget _host({
  VoidCallback? onTap,
  VoidCallback? onMenu,
  int count = 0,
  bool filled = false,
}) => MaterialApp(
  theme: ThemeData(
    extensions: [
      AppPalette.dark(),
      const AppSpacing.desktop(),
      const AppRadii.desktop(),
      const AppTypography.desktop(),
    ],
  ),
  home: Scaffold(
    body: Center(
      child: ToolbarSplitButton(
        icon: LineIcons.push,
        label: 'Push',
        count: count,
        semanticLabel: count == 0 ? 'Push' : 'Push, 3 commits',
        tooltip: 'Push (Ctrl+Shift+P)',
        onTap: onTap,
        menuTooltip: 'More ways to push',
        onMenu: (_) => onMenu?.call(),
        filled: filled,
      ),
    ),
  ),
);

void main() {
  BoxDecoration decorationOf(WidgetTester tester, Finder button) =>
      tester
              .widget<AnimatedContainer>(
                find.descendant(
                  of: button,
                  matching: find.byType(AnimatedContainer),
                ),
              )
              .decoration!
          as BoxDecoration;

  testWidgets('without a repository neither part answers, tooltips stay', (
    tester,
  ) async {
    await tester.pumpWidget(_host());
    for (final surface in tester.widgetList<AppInteractiveSurface>(
      find.byType(AppInteractiveSurface),
    )) {
      expect(surface.onTap, isNull);
      expect(surface.height, 28);
    }
    expect(find.byTooltip('Push (Ctrl+Shift+P)'), findsOneWidget);
    expect(find.byTooltip('More ways to push'), findsOneWidget);
  });

  testWidgets('hover and keyboard focus show on both parts', (tester) async {
    await tester.pumpWidget(_host(onTap: () {}));
    final palette = AppPalette.dark();
    final parts = find.byType(AppInteractiveSurface);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer();
    for (var i = 0; i < 2; i++) {
      await mouse.moveTo(tester.getCenter(parts.at(i)));
      await tester.pumpAndSettle();
      expect(decorationOf(tester, parts.at(i)).color, palette.bg4);
    }
    await mouse.removePointer();
    for (var i = 0; i < 2; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      expect(
        decorationOf(tester, parts.at(i)).border!.top.color,
        palette.interactionFocusRing,
      );
    }
  });

  testWidgets('the button and its caret do different things', (tester) async {
    final done = <String>[];
    await tester.pumpWidget(
      _host(onTap: () => done.add('push'), onMenu: () => done.add('menu')),
    );
    await tester.tap(find.text('Push'));
    final caret = tester.getRect(find.byTooltip('More ways to push'));
    expect(caret.width, greaterThanOrEqualTo(28));
    await tester.tapAt(caret.centerRight - const Offset(1, 0));
    expect(done, ['push', 'menu']);
  });

  testWidgets('a change of emphasis switches the ink and ground together', (
    tester,
  ) async {
    await tester.pumpWidget(_host(onTap: () {}));
    await tester.pumpWidget(_host(onTap: () {}, filled: true));
    for (final part in tester.widgetList<AnimatedContainer>(
      find.descendant(
        of: find.byType(ToolbarSplitButton),
        matching: find.byType(AnimatedContainer),
      ),
    )) {
      expect(part.duration, Duration.zero);
    }
  });

  testWidgets('filled, it shows its count in the accent', (tester) async {
    await tester.pumpWidget(_host(onTap: () {}, count: 3, filled: true));
    expect(find.text('Push 3'), findsOneWidget);
    expect(find.bySemanticsLabel('Push, 3 commits'), findsOneWidget);
    expect(
      decorationOf(tester, find.byType(AppInteractiveSurface).first).color,
      AppPalette.dark().accentCurrent,
    );
  });
}
