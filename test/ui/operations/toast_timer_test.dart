import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/operations/operations_notifier.dart';
import 'package:gitopen/application/operations/running_operation.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/ui/operations/toast_overlay.dart';
import 'package:gitopen/ui/status_bar/status_bar.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

import '../../_helpers/operations.dart';

void main() {
  testWidgets('a success uses only the space between the words of the bar', (
    tester,
  ) async {
    final ops = OperationsNotifier(InMemoryActivityLog());
    final room = ValueNotifier(const Rect.fromLTWH(300, 0, 460, footHeight));
    addTearDown(room.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [operationsProvider.overrideWith((ref) => ops)],
        child: MaterialApp(
          theme: ThemeData(extensions: [AppPalette.dark()]),
          home: Scaffold(
            body: Stack(
              children: [
                ValueListenableBuilder(
                  valueListenable: room,
                  builder: (_, space, _) => ToastOverlay(freeSpace: space),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final id = ops.start(OpKind.other, 'Create tag');
    ops.finishSuccess(id);
    await tester.pump();
    final notice = find.ancestor(
      of: find.text('Create tag'),
      matching: find.byType(Material),
    ).first;
    final docked = tester.getRect(notice);
    expect(docked.left, greaterThanOrEqualTo(room.value.left));
    expect(docked.right, lessThanOrEqualTo(room.value.right));
    expect(docked.bottom, 600);
    final running = ops.start(OpKind.other, 'Reading');
    await tester.pump();
    expect(tester.getRect(notice), docked);
    expect(tester.getRect(find.text('Reading')).bottom, lessThan(docked.top));
    ops.finishFailure(running, 'Could not read');
    await tester.pump();
    expect(tester.getRect(notice), docked);
    expect(
      tester.getRect(find.text('Could not read')).bottom,
      lessThan(docked.top),
    );
    room.value = const Rect.fromLTWH(300, 0, 250, footHeight);
    await tester.pump();
    expect(tester.getRect(notice).bottom, lessThanOrEqualTo(600 - footHeight));
  });

  testWidgets('the window is drawn again for a notice that expires, and only '
      'then', (tester) async {
    late OperationsNotifier operations;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          operationsProvider.overrideWith(
            (ref) => operations = OperationsNotifier(InMemoryActivityLog()),
          ),
        ],
        child: MaterialApp(
          theme: ThemeData(extensions: [AppPalette.dark()]),
          home: const Scaffold(body: Stack(children: [ToastOverlay()])),
        ),
      ),
    );
    await tester.pumpAndSettle();

    Future<bool> drawnAfter(int seconds) async {
      await tester.binding.delayed(Duration(seconds: seconds));
      final drawn = tester.binding.hasScheduledFrame;
      await tester.pump();
      return drawn;
    }

    expect(await drawnAfter(5), isFalse, reason: 'nothing is on screen');

    final id = operations.start(OpKind.other, 'Create tag v1');
    operations.finishSuccess(id);
    await tester.pump();
    expect(await drawnAfter(9), isFalse);
    expect(await drawnAfter(1), isTrue);
  });
}
