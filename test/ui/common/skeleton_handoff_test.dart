import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/ui/common/skeleton_handoff.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';

void main() {
  const skeleton = Placeholder();
  final shown = find.byType(Placeholder);

  Future<void> show(
    WidgetTester tester, {
    Widget? child,
    bool reduceMotion = false,
  }) => tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(extensions: const [AppMotion.standard()]),
      home: MediaQuery(
        data: MediaQueryData(disableAnimations: reduceMotion),
        child: Column(
          children: [
            ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 40),
              child: SkeletonHandoff(skeleton: skeleton, child: child),
            ),
            const Text('below'),
          ],
        ),
      ),
    ),
  );

  testWidgets('content that comes within 150 ms shows no skeleton', (
    tester,
  ) async {
    await show(tester);
    await tester.pump(const Duration(milliseconds: 149));
    expect(shown, findsNothing);
    await show(tester, child: const Text('content'));
    expect(find.text('content'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    expect(shown, findsNothing);
  });

  testWidgets('late content takes the place of the skeleton', (tester) async {
    await show(tester);
    await tester.pump(const Duration(milliseconds: 150));
    expect(shown, findsOneWidget);
    final below = tester.getTopLeft(find.text('below'));
    await show(tester, child: const SizedBox(height: 40));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 30));
      expect(tester.getTopLeft(find.text('below')), below);
    }
    expect(shown, findsNothing);
  });

  testWidgets('late content that is taller grows without a jump', (
    tester,
  ) async {
    await show(tester);
    await tester.pump(const Duration(milliseconds: 200));
    double below() => tester.getTopLeft(find.text('below')).dy;
    final before = below();
    await show(tester, child: const SizedBox(height: 100));
    expect(below(), before);
    await tester.pump(const Duration(milliseconds: 60));
    expect(below(), inExclusiveRange(before, before + 60));
    await tester.pumpAndSettle();
    expect(below(), before + 60);
  });

  testWidgets('with reduced motion the change is immediate', (tester) async {
    await show(tester, reduceMotion: true);
    await tester.pump(const Duration(milliseconds: 150));
    expect(shown, findsOneWidget);
    await show(tester, child: const Text('content'), reduceMotion: true);
    await tester.pump();
    expect(shown, findsNothing);
  });
}
