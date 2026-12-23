import 'package:flutter/widgets.dart';

/// The icons of the window frame, drawn with the same thin line as the mark.
/// Each is made on a 20 by 20 grid.
enum LineIcons {
  history(_history),
  changes(_changes),
  pullRequests(_pullRequests),
  stashes(_stashes),
  branches(_branches),
  activity(_activity),
  lfs(_lfs),
  settings(_settings),
  search(_search),
  pull(_pull),
  push(_push);

  const LineIcons(this._draw);

  final void Function(Path path) _draw;

  static void _stop(Path path, double x, double y, [double radius = 2]) =>
      path.addOval(Rect.fromCircle(center: Offset(x, y), radius: radius));

  static void _line(Path path, double x1, double y1, double x2, double y2) =>
      path
        ..moveTo(x1, y1)
        ..lineTo(x2, y2);

  static void _history(Path path) {
    _stop(path, 6, 4);
    _stop(path, 6, 16);
    _stop(path, 15, 9);
    _line(path, 6, 6, 6, 14);
    path
      ..moveTo(15, 11)
      ..cubicTo(15, 14, 6, 12, 6, 14);
  }

  static void _changes(Path path) {
    path
      ..moveTo(4, 16)
      ..lineTo(5, 12)
      ..lineTo(13, 4)
      ..lineTo(16, 7)
      ..lineTo(8, 15)
      ..close();
    _line(path, 11, 6, 14, 9);
  }

  static void _pullRequests(Path path) {
    _stop(path, 5, 4);
    _stop(path, 5, 16);
    _stop(path, 15, 16);
    _line(path, 5, 6, 5, 14);
    path
      ..moveTo(15, 14)
      ..lineTo(15, 7)
      ..cubicTo(15, 5, 14, 4, 12, 4)
      ..lineTo(10, 4)
      ..moveTo(12, 2)
      ..lineTo(10, 4)
      ..lineTo(12, 6);
  }

  static void _stashes(Path path) {
    path
      ..addRect(const Rect.fromLTWH(3, 7, 14, 10))
      ..addRect(const Rect.fromLTWH(2, 3, 16, 4));
    _line(path, 8, 11, 12, 11);
  }

  /// A post with two road signs, as branches are signs in History.
  static void _branches(Path path) {
    _line(path, 10, 2, 10, 4);
    path
      ..moveTo(4, 4)
      ..lineTo(14, 4)
      ..lineTo(16.5, 6.5)
      ..lineTo(14, 9)
      ..lineTo(4, 9)
      ..close();
    _line(path, 10, 9, 10, 11);
    path
      ..moveTo(15, 11)
      ..lineTo(7, 11)
      ..lineTo(4.5, 13.5)
      ..lineTo(7, 16)
      ..lineTo(15, 16)
      ..close();
    _line(path, 10, 16, 10, 18);
  }

  static void _activity(Path path) {
    _stop(path, 10, 10, 7);
    path
      ..moveTo(10, 6)
      ..lineTo(10, 10)
      ..lineTo(13, 12);
  }

  static void _lfs(Path path) {
    path
      ..addOval(const Rect.fromLTWH(4, 2.5, 12, 5))
      ..moveTo(4, 5)
      ..lineTo(4, 15)
      ..cubicTo(4, 18.4, 16, 18.4, 16, 15)
      ..lineTo(16, 5)
      ..moveTo(4, 10)
      ..cubicTo(4, 13.4, 16, 13.4, 16, 10);
  }

  static void _settings(Path path) {
    _stop(path, 10, 10, 3);
    _line(path, 10, 2, 10, 5);
    _line(path, 10, 15, 10, 18);
    _line(path, 2, 10, 5, 10);
    _line(path, 15, 10, 18, 10);
    _line(path, 4.5, 4.5, 6.5, 6.5);
    _line(path, 13.5, 13.5, 15.5, 15.5);
    _line(path, 15.5, 4.5, 13.5, 6.5);
    _line(path, 6.5, 13.5, 4.5, 15.5);
  }

  static void _search(Path path) {
    _stop(path, 9, 9, 5);
    _line(path, 13, 13, 17, 17);
  }

  static void _pull(Path path) {
    _line(path, 10, 3, 10, 14);
    path
      ..moveTo(5, 10)
      ..lineTo(10, 15)
      ..lineTo(15, 10);
  }

  static void _push(Path path) {
    _line(path, 10, 17, 10, 6);
    path
      ..moveTo(5, 10)
      ..lineTo(10, 5)
      ..lineTo(15, 10);
  }
}

class LineIcon extends StatelessWidget {
  const LineIcon(
    this.icon, {
    required this.size,
    required this.color,
    super.key,
  });

  final LineIcons icon;
  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: Size.square(size),
    painter: _LineIconPainter(icon, color),
  );
}

class _LineIconPainter extends CustomPainter {
  _LineIconPainter(this.icon, this.color);

  final LineIcons icon;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final path = Path();
    icon._draw(path);
    canvas
      ..scale(size.width / 20)
      ..drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.6
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round
          ..color = color,
      );
  }

  @override
  bool shouldRepaint(_LineIconPainter old) =>
      old.icon != icon || old.color != color;
}
