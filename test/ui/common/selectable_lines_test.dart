import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/ui/common/selectable_lines.dart';

void main() {
  testWidgets(
    'a copy has the lines that went out of view, and the empty ones',
    (
      tester,
    ) async {
      final lines = [for (var i = 0; i < 200; i++) i == 5 ? '' : 'line $i'];
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Material(
            child: SelectableLines(
              lines: lines,
              child: ListView.builder(
                controller: scroll,
                itemExtent: 20,
                itemCount: lines.length,
                itemBuilder: (_, i) =>
                    SelectableLine(index: i, child: Text(lines[i])),
              ),
            ),
          ),
        ),
      );
      // A list says what can be selected in it after its first frame.
      await tester.pumpAndSettle();
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied =
                (call.arguments as Map<Object?, Object?>)['text'] as String?;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      Future<void> press(LogicalKeyboardKey key) async {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(key);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pump();
      }

      final drag = await tester.startGesture(
        tester.getTopLeft(find.text('line 3')) + const Offset(1, 5),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump();
      await drag.moveTo(
        tester.getTopLeft(find.text('line 8')) + const Offset(30, 5),
      );
      await tester.pump();
      await drag.up();
      await tester.pump();
      await press(LogicalKeyboardKey.keyC);
      expect(copied, 'line 3\nline 4\n\nline 6\nline 7\nli');

      scroll.jumpTo(100 * 20);
      await tester.pumpAndSettle();
      expect(find.text('line 3'), findsNothing);
      await press(LogicalKeyboardKey.keyC);
      expect(copied, 'line 3\nline 4\n\nline 6\nline 7\nli');

      await press(LogicalKeyboardKey.keyA);
      await press(LogicalKeyboardKey.keyC);
      expect(copied, lines.join('\n'));
    },
  );
}
