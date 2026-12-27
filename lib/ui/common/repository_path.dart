import 'package:flutter/material.dart';

/// Keep both the root and the folder that distinguishes similar checkouts.
class RepositoryPath extends StatelessWidget {
  const RepositoryPath(this.path, {required this.style, super.key});

  final String path;
  final TextStyle style;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final painter = TextPainter(
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        maxLines: 1,
      );
      bool fits(String text) {
        painter
          ..text = TextSpan(text: text, style: style)
          ..layout();
        return painter.width <= box.maxWidth;
      }

      var shown = path;
      if (!fits(path)) {
        final chars = path.characters.toList();
        String shorten(int keep) => [
          ...chars.take(keep ~/ 2),
          '…',
          ...chars.skip(chars.length - (keep + 1) ~/ 2),
        ].join();
        var low = 0;
        var high = chars.length;
        while (high - low > 1) {
          final middle = (low + high) ~/ 2;
          if (fits(shorten(middle))) {
            low = middle;
          } else {
            high = middle;
          }
        }
        shown = shorten(low);
      }
      painter.dispose();
      return Text(shown, maxLines: 1, style: style, semanticsLabel: path);
    },
  );
}
