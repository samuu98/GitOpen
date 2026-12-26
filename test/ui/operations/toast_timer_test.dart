import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/operations/operations_notifier.dart';
import 'package:gitopen/application/operations/running_operation.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/ui/operations/toast_overlay.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

import '../../_helpers/operations.dart';

void main() {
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
