import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/ui/common/gliding_marker.dart';
import 'package:gitopen/ui/common/segmented_choice.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

Widget _app(Widget child, {bool still = false}) => MaterialApp(
  theme: ThemeData(extensions: [AppPalette.dark()]),
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(context).copyWith(disableAnimations: still),
    child: child!,
  ),
  home: Scaffold(body: Center(child: child)),
);

/// Three items of 100 in a row, or in a column.
Widget _group(int selected, {Axis axis = Axis.horizontal, bool still = false}) {
  final across = axis == Axis.horizontal;
  return _app(
    still: still,
    SizedBox(
      width: across ? 300 : 40,
      height: across ? 40 : 300,
      child: GlidingMarker(
        selected: selected,
        axis: axis,
        color: Colors.white,
        places: (size) => {
          for (var i = 0; i < 3; i++)
            i: across
                ? Rect.fromLTWH(i * 100, 0, 100, size.height)
                : Rect.fromLTWH(0, i * 100, size.width, 100),
        },
      ),
    ),
  );
}

/// Where the mark is drawn in this frame.
Rect _mark(WidgetTester tester) {
  final paint = find.descendant(
    of: find.byType(GlidingMarker),
    matching: find.byType(CustomPaint),
  );
  final canvas = TestRecordingCanvas();
  tester
      .widget<CustomPaint>(paint)
      .painter!
      .paint(canvas, tester.getSize(paint));
  final drawn = canvas.invocations.single.invocation;
  return (drawn.positionalArguments.first as RRect).outerRect;
}

Future<void> _step(WidgetTester tester, int milliseconds) =>
    tester.pump(Duration(milliseconds: milliseconds));

void main() {
  for (final axis in Axis.values) {
    (double, double) edges(Rect mark) => axis == Axis.horizontal
        ? (mark.left, mark.right)
        : (mark.top, mark.bottom);

    testWidgets('$axis: the leading edge goes first, the tail comes after', (
      tester,
    ) async {
      await tester.pumpWidget(_group(0, axis: axis));
      expect(edges(_mark(tester)), (0, 100));
      await tester.pumpWidget(_group(2, axis: axis));
      await _step(tester, 40);
      var (tail, lead) = edges(_mark(tester));
      expect(tail, 0);
      expect(lead, inExclusiveRange(200, 300));
      await _step(tester, 40);
      (tail, lead) = edges(_mark(tester));
      expect(tail, inExclusiveRange(0, 200));
      expect(lead, greaterThan(tail + 100));
      await _step(tester, 130);
      expect(edges(_mark(tester)), (200, 300));

      // Going back, the other edge leads.
      await tester.pumpWidget(_group(0, axis: axis));
      await _step(tester, 40);
      (lead, tail) = edges(_mark(tester));
      expect(lead, inExclusiveRange(0, 100));
      expect(tail, 300);
    });
  }

  testWidgets('a new choice on the way starts from where it is', (
    tester,
  ) async {
    await tester.pumpWidget(_group(0));
    await tester.pumpWidget(_group(2));
    await _step(tester, 80);
    final before = _mark(tester);
    await tester.pumpWidget(_group(1));
    expect(_mark(tester), before);
    await _step(tester, 40);
    // It turned back: now the left edge would lead, from where it was.
    final after = _mark(tester);
    expect(after.left, isNot(before.left));
    expect(after.right, lessThanOrEqualTo(before.right));
    await _step(tester, 170);
    expect(_mark(tester), const Rect.fromLTWH(100, 0, 100, 40));
  });

  testWidgets('with reduced motion it is there at once', (tester) async {
    await tester.pumpWidget(_group(0, still: true));
    await tester.pumpWidget(_group(2, still: true));
    expect(_mark(tester), const Rect.fromLTWH(200, 0, 100, 40));
    expect(tester.hasRunningAnimations, isFalse);
  });

  testWidgets('a choice is one stop of Tab, and the arrows choose', (
    tester,
  ) async {
    var value = 'dark';
    await tester.pumpWidget(
      _app(
        StatefulBuilder(
          builder: (context, setState) => SegmentedChoice<String>(
            label: 'Theme',
            options: const {'dark': 'Dark', 'light': 'Light', 'auto': 'System'},
            value: value,
            onChanged: (v) => setState(() => value = v),
          ),
        ),
      ),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    expect(FocusManager.instance.primaryFocus!.debugLabel, 'Dark');
    for (final (key, name) in const [
      (LogicalKeyboardKey.arrowRight, 'light'),
      (LogicalKeyboardKey.end, 'auto'),
      (LogicalKeyboardKey.arrowRight, 'dark'),
      (LogicalKeyboardKey.arrowLeft, 'auto'),
    ]) {
      await tester.sendKeyEvent(key);
      await tester.pumpAndSettle();
      expect(value, name);
    }
    expect(FocusManager.instance.primaryFocus!.debugLabel, 'System');

    await tester.tap(find.text('Light'));
    await tester.pumpAndSettle();
    expect(value, 'light');
    // The mark is behind the part it belongs to.
    final group = tester.getTopLeft(find.byType(GlidingMarker));
    expect(
      _mark(tester).shift(group).contains(tester.getCenter(find.text('Light'))),
      isTrue,
    );
  });
}
