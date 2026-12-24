import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/ui/common/magnetic.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/working_copy/flight.dart';
import 'package:gitopen/ui/working_copy/staging.dart';

import '../../_helpers/changes_window.dart';
import '../../_helpers/git_sandbox.dart' show write;
import '../../_helpers/screenshot.dart' show loadAppFonts;

void main() {
  setUpAll(loadAppFonts);

  /// The rows in the air.
  final flying = find.descendant(
    of: find.byType(FlightLayer),
    matching: find.byWidgetPredicate(
      (widget) => widget is Transform && widget.alignment == Alignment.topLeft,
    ),
  );

  testWidgets(
    'what is taken flies to the commit without holding up the write',
    (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      final repo = await throwawayRepo(tester, {
        'a.txt': 'a\n',
        'b.txt': 'b\n',
      });
      write(repo.path, 'a.txt', [for (var i = 0; i < 9; i++) 'a$i\n'].join());
      write(repo.path, 'b.txt', 'b\nmore\n');
      final window = ChangesWindow.open(tester);
      await window.show(repo);
      await window.untilShown(find.text('more'));

      await tester.tap(find.text('more'));
      expect(window.container.read(stagingProvider(repo)).held, isNotNull);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(flying, findsOneWidget);
      expect(find.text('1 line taken'), findsNothing);
      await tester.pump(FlightLayer.duration);
      await tester.pump();
      expect(flying, findsNothing);
      expect(find.text('1 line taken'), findsOneWidget);

      // A block goes as a handful.
      await tester.tap(find.text('Lines 1 to 9'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(flying, findsNWidgets(FlightLayer.atOnce));
      await tester.pump(FlightLayer.duration);
      await tester.pump();
      expect(find.text('11 lines taken'), findsOneWidget);
      await window.until(
        () => window.container.read(stagingProvider(repo)).held == null,
        'git',
      );

      await window.show(repo, reducedMotion: true);
      await tester.tap(find.text('more').first);
      await tester.pump();
      await tester.tap(find.text('more').first);
      await tester.pump();
      expect(flying, findsNothing);
      expect(find.text('11 lines taken'), findsOneWidget);
      await window.close();
    },
  );

  testWidgets('a magnetic control leans four pixels at most', (tester) async {
    Future<Offset> pulled({required bool disableAnimations}) async {
      var label = Offset.zero;
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(disableAnimations: disableAnimations),
            child: Theme(
              data: ThemeData(extensions: const [AppMotion.standard()]),
              child: Center(
                child: Magnetic(
                  builder: (context, shift) {
                    label = shift;
                    return const SizedBox(width: 100, height: 40);
                  },
                ),
              ),
            ),
          ),
        ),
      );
      final still = tester.getTopLeft(find.byType(SizedBox).last);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      final box = tester.getRect(find.byType(Magnetic));
      await mouse.moveTo(box.bottomRight - const Offset(1, 1));
      await tester.pumpAndSettle();
      final moved = tester.getTopLeft(find.byType(SizedBox).last) - still;
      expect(label.distance, closeTo(moved.distance / 2, .01));
      await mouse.removePointer();
      await tester.pumpAndSettle();
      return moved;
    }

    expect(
      (await pulled(disableAnimations: false)).distance,
      closeTo(Magnetic.reach, .01),
    );
    expect(await pulled(disableAnimations: true), Offset.zero);
  });
}
