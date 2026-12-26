import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/ui/common/hold_button.dart';

/// Holds the button of the confirmation on screen, whose action is [label],
/// for as long as it asks.
Future<void> holdToConfirm(WidgetTester tester, String label) async {
  final hold = await tester.startGesture(
    tester.getCenter(find.text(HoldButton.heldLabel(label))),
  );
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
  await hold.up();
  await tester.pump();
}
