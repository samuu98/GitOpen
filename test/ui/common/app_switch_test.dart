import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/ui/common/app_switch.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

void main() {
  late List<bool> asked;

  Future<void> pump(WidgetTester tester, {bool reduced = false}) async {
    asked = [];
    var value = false;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(extensions: [AppPalette.light()]),
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: reduced),
          child: Scaffold(
            body: Center(
              child: StatefulBuilder(
                builder: (context, setState) => AppSwitch(
                  label: 'Reduce motion',
                  value: value,
                  onChanged: (v) {
                    asked.add(v);
                    setState(() => value = v);
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// The thumb as the painter draws it.
  Rect thumbOf(WidgetTester tester) {
    final recorded = <RRect>[];
    final paint = tester.renderObject<RenderCustomPaint>(
      find.descendant(
        of: find.byType(AppSwitch),
        matching: find.byType(CustomPaint),
      ),
    );
    paint.painter!.paint(_Recorder(recorded), paint.size);
    return recorded.last.outerRect;
  }

  testWidgets('a click, Space and Enter turn it', (tester) async {
    await pump(tester);
    await tester.tap(find.byType(AppSwitch));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(asked, [true, false, true]);
  });

  testWidgets('says what the switch of Material says, and its name', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await pump(tester);
    expect(
      tester.getSemantics(find.byType(AppSwitch)),
      matchesSemantics(
        label: 'Reduce motion',
        hasToggledState: true,
        hasEnabledState: true,
        isEnabled: true,
        isFocusable: true,
        hasTapAction: true,
        hasFocusAction: true,
      ),
    );
    semantics.dispose();
  });

  testWidgets('the thumb stretches on its way and arrives round', (
    tester,
  ) async {
    await pump(tester);
    final rest = thumbOf(tester);
    expect(rest.width, rest.height);

    await tester.tap(find.byType(AppSwitch));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    final going = thumbOf(tester);
    expect(going.width, greaterThan(rest.width + 2));
    expect(going.height, rest.height);

    await tester.pumpAndSettle();
    final there = thumbOf(tester);
    expect(there.width, there.height);
    expect(there.left, greaterThan(rest.right));
  });

  testWidgets('turned back on its way it goes on from where it is', (
    tester,
  ) async {
    await pump(tester);
    await tester.tap(find.byType(AppSwitch));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final before = thumbOf(tester);
    await tester.tap(find.byType(AppSwitch));
    await tester.pump();
    expect(thumbOf(tester).center.dx, moreOrLessEquals(before.center.dx));
    await tester.pumpAndSettle();
  });

  testWidgets('with reduced motion it is there at once', (tester) async {
    await pump(tester, reduced: true);
    final rest = thumbOf(tester);
    await tester.tap(find.byType(AppSwitch));
    await tester.pump();
    expect(thumbOf(tester).left, greaterThan(rest.right));
    expect(tester.hasRunningAnimations, isFalse);
  });
}

class _Recorder implements Canvas {
  _Recorder(this.drawn);
  final List<RRect> drawn;

  @override
  void drawRRect(RRect rrect, Paint paint) => drawn.add(rrect);

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}
