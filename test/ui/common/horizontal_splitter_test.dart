import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/ui/common/horizontal_splitter.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

void main() {
  const left = Key('left');

  Future<List<double>> pump(WidgetTester tester, {double width = 800}) async {
    final reported = <double>[];
    await tester.binding.setSurfaceSize(Size(width, 400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(extensions: [AppPalette.light()]),
        home: HorizontalSplitter(
          defaultLeft: 280,
          minLeft: 220,
          minRight: 360,
          onResized: reported.add,
          left: const SizedBox.expand(key: left),
          right: const SizedBox.expand(),
        ),
      ),
    );
    return reported;
  }

  double widthOf(WidgetTester tester) => tester.getSize(find.byKey(left)).width;

  testWidgets(
    'Tab reaches the edge and the arrows move it, inside its limits',
    (
      tester,
    ) async {
      final reported = await pump(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(widthOf(tester), greaterThan(280));
      expect(reported.single, widthOf(tester));

      for (var i = 0; i < 40; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      }
      await tester.pump();
      final widest = widthOf(tester);
      expect(widest, lessThanOrEqualTo(800 - 360));
      // One step back moves it at once: nothing was counted past the limit.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pump();
      expect(widthOf(tester), lessThan(widest));

      for (var i = 0; i < 40; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      }
      await tester.pump();
      expect(widthOf(tester), 220);
    },
  );

  testWidgets('a window too narrow for both sides is no error', (tester) async {
    await pump(tester, width: 500);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    await tester.dragFrom(const Offset(222, 200), const Offset(40, 0));
    await tester.pump(kDoubleTapTimeout);
    expect(tester.takeException(), isNull);
    expect(widthOf(tester), 220);
  });
}
