import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/ui/common/expanding_search.dart';
import 'package:gitopen/ui/common/search_box.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

void main() {
  final field = find.byType(SearchBox);
  final lens = find.byTooltip('Filter files');

  Future<TextEditingController> pump(
    WidgetTester tester, {
    List<String>? filters,
    bool reducedMotion = false,
  }) async {
    final controller = TextEditingController();
    final lensFocus = FocusNode();
    addTearDown(controller.dispose);
    addTearDown(lensFocus.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          extensions: [
            AppPalette.dark(),
            const AppSpacing.desktop(),
            const AppRadii.desktop(),
            const AppTypography.desktop(),
            const AppMotion.standard(),
          ],
        ),
        builder: (context, app) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(disableAnimations: reducedMotion),
          child: app!,
        ),
        home: Scaffold(
          body: ExpandingSearch(
            title: 'Files',
            hint: 'Filter files',
            controller: controller,
            lensFocus: lensFocus,
            onChanged: (text) => filters?.add(text),
            onSubmitted: () {},
            builder: (context, search) => Column(
              children: [
                Row(
                  children: [
                    SizedBox(width: 260, child: search),
                    TextButton(onPressed: () {}, child: const Text('row')),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
    return controller;
  }

  bool writing(WidgetTester tester) =>
      tester.widget<SearchBox>(field).focusNode.hasFocus;

  testWidgets('the lens opens into the field, with the caret in it', (
    tester,
  ) async {
    await pump(tester);
    expect(field, findsNothing);
    final start = tester.getCenter(lens);

    await tester.tap(lens);
    await tester.pump();
    expect(writing(tester), isTrue);
    final places = [tester.getTopLeft(field).dx];
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      places.add(tester.getTopLeft(field).dx);
    }
    // It leaves from under the lens and goes one way to the left end.
    expect(
      places.first,
      closeTo(start.dx - SearchBox.lensLeft - SearchBox.lensSize / 2, 0.5),
    );
    expect(places.reversed, [...places]..sort());
    expect(places[1], inExclusiveRange(0, places.first));
    expect(places.last, 0);
    expect(tester.getSize(field).width, 260);
  });

  testWidgets('Esc clears it, closes it and leaves the focus on the lens', (
    tester,
  ) async {
    final filters = <String>[];
    final text = await pump(tester, filters: filters);
    await tester.tap(lens);
    await tester.pumpAndSettle();
    await tester.enterText(field, 'main');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(field, findsNothing);
    expect(text.text, isEmpty);
    expect(filters, ['main', '']);

    // Enter on the lens opens it again.
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(writing(tester), isTrue);
  });

  testWidgets('it closes when left empty and stays with a text', (
    tester,
  ) async {
    final text = await pump(tester);
    await tester.tap(lens);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    expect(field, findsNothing);

    await tester.tap(lens);
    await tester.pumpAndSettle();
    await tester.enterText(field, 'main');
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    expect(writing(tester), isFalse);
    expect(field, findsOneWidget);

    // Its owner cleared it: another repository.
    text.clear();
    await tester.pumpAndSettle();
    expect(field, findsNothing);
  });

  testWidgets(
    'the window losing the focus does not close it',
    (tester) async {
      await pump(tester);
      await tester.tap(lens);
      await tester.pumpAndSettle();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(writing(tester), isTrue);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    'typing in the panel opens it with what was typed',
    (
      tester,
    ) async {
      final filters = <String>[];
      final text = await pump(tester, filters: filters);
      Focus.of(tester.element(find.text('row'))).requestFocus();
      await tester.pump();

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      expect(field, findsNothing);

      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      await tester.pump();
      expect(writing(tester), isTrue);
      expect(text.text, 'f');
      expect(text.selection, const TextSelection.collapsed(offset: 1));
      expect(filters, ['f']);
      await tester.pumpAndSettle();
      expect(text.selection, const TextSelection.collapsed(offset: 1));
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets('with reduced motion it opens and closes at once', (
    tester,
  ) async {
    await pump(tester, reducedMotion: true);
    await tester.tap(lens);
    await tester.pump();
    expect(tester.getTopLeft(field).dx, 0);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(field, findsNothing);
  });
}
