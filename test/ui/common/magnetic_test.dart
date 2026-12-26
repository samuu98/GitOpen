import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/ui/common/magnetic.dart';

void main() {
  const label = Key('label');

  Future<TestGesture> pump(
    WidgetTester tester, {
    bool enabled = true,
    bool still = false,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: still),
          child: Center(
            child: Magnetic(
              enabled: enabled,
              child: const SizedBox(
                width: 200,
                height: 40,
                child: Center(
                  child: MagneticLabel(
                    child: SizedBox(key: label, width: 20, height: 10),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    return mouse;
  }

  testWidgets('leans towards the pointer and springs back', (tester) async {
    final mouse = await pump(tester);
    final rest = tester.getCenter(find.byKey(label));
    Offset moved() => tester.getCenter(find.byKey(label)) - rest;
    await mouse.moveTo(rest + const Offset(99, 0));
    await tester.pumpAndSettle();
    // 4 px of the button and 2 more of its label.
    expect(moved().dx, closeTo(6, 0.2));
    expect(moved().dy, closeTo(0, 0.1));

    await mouse.moveTo(rest + const Offset(99, 19));
    await tester.pumpAndSettle();
    expect(moved().distance, lessThanOrEqualTo(6.01));

    await mouse.moveTo(Offset.zero);
    await tester.pumpAndSettle();
    expect(moved().distance, lessThan(0.1));
    await mouse.removePointer();
  });

  testWidgets('stays still when off, and with reduced motion', (tester) async {
    for (final (enabled, still) in [(false, false), (true, true)]) {
      final mouse = await pump(tester, enabled: enabled, still: still);
      final rest = tester.getCenter(find.byKey(label));
      await mouse.moveTo(rest + const Offset(90, 10));
      await tester.pumpAndSettle();
      expect(tester.getCenter(find.byKey(label)), rest);
      await mouse.removePointer();
    }
  });
}
