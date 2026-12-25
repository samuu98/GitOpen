import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/branch_preview.dart';
import 'package:gitopen/application/git/branch_stack.dart';
import 'package:gitopen/ui/merge_preview/stack_card.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

import '../../_helpers/screenshot.dart';

void main() {
  setUpAll(loadAppFonts);

  late List<StackPlan> confirmed;
  late int closed;

  Future<void> pump(
    WidgetTester tester,
    AsyncValue<StackPreview> preview, {
    double height = 600,
  }) async {
    confirmed = [];
    closed = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          fontFamily: 'Overpass',
          extensions: [AppPalette.light()],
        ),
        home: Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: height),
            child: StackCard(
              branch: 'step-1',
              preview: preview,
              onConfirm: confirmed.add,
              onClose: () => closed++,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  StackPreview stack(int branches) {
    final steps = [
      for (var i = 1; i <= branches; i++)
        StackStep(
          branch: 'step-$i',
          parent: i == 1 ? 'main' : 'step-${i - 1}',
          base: 'a' * 40,
          tip: 'b' * 40,
        ),
    ];
    return StackPreview(
      StackPlan(branch: 'step-1', trunk: 'main', steps: steps),
      [
        for (final step in steps)
          StackStepPreview(step, conflicts: const NoConflicts()),
      ],
    );
  }

  testWidgets('the buttons of a tall stack stay in reach', (tester) async {
    await pump(tester, AsyncData(stack(8)), height: 400);
    expect(find.text('8. step-8'), findsOneWidget);
    await tester.tap(find.text('Update').hitTestable());
    expect(confirmed.single.steps, hasLength(8));
    await tester.tap(find.text('Cancel').hitTestable());
    expect(closed, 1);
  });

  testWidgets('with nothing to move it says so and cannot start', (
    tester,
  ) async {
    await pump(tester, AsyncData(stack(0)));
    expect(
      find.text('Every branch is already on the tip of its parent'),
      findsOneWidget,
    );
    await tester.tap(find.text('Update'));
    expect(confirmed, isEmpty);
  });

  testWidgets('a preview that fails says why', (tester) async {
    await pump(tester, const AsyncError('git is gone', StackTrace.empty));
    expect(
      find.text('This cannot be worked out: git is gone'),
      findsOneWidget,
    );
    await tester.tap(find.text('Update'));
    expect(confirmed, isEmpty);
  });
}
