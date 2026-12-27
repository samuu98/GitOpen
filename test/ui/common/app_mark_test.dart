import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/ui/common/app_mark.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

final _svg = File('assets/icon/app_icon.svg').readAsStringSync();
final _png = File('assets/icon/app_icon.png');
final _ico = File('windows/runner/resources/app_icon.ico');

const _pngSize = 256;
const _icoSizes = [16, 24, 32, 48, 64, 128, 256];

/// Draws the few SVG elements the icon uses, in its 100 x 100 units.
void _paintSvg(Canvas canvas) {
  for (final element in RegExp(r'<(\w+)\s([^>]*)/>').allMatches(_svg)) {
    final attributes = {
      for (final a in RegExp(r'([\w-]+)="([^"]*)"').allMatches(element[2]!))
        a[1]!: a[2]!,
    };
    double number(String name) => double.parse(attributes[name]!);
    Color color(String name) => Color(
      0xFF000000 | int.parse(attributes[name]!.substring(1), radix: 16),
    );
    final paint = Paint();
    if (attributes['fill'] != 'none') {
      paint.color = color('fill');
    } else {
      paint
        ..style = PaintingStyle.stroke
        ..color = color('stroke')
        ..strokeWidth = number('stroke-width');
    }
    switch (element[1]) {
      case 'rect':
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(0, 0, number('width'), number('height')),
            Radius.circular(number('rx')),
          ),
          paint,
        );
      case 'circle':
        canvas.drawCircle(
          Offset(number('cx'), number('cy')),
          number('r'),
          paint,
        );
      case 'path':
        canvas.drawPath(_path(attributes['d']!), paint);
      default:
        throw UnsupportedError('<${element[1]}> in the icon');
    }
  }
}

Path _path(String data) {
  final path = Path();
  var x = 0.0;
  for (final step in RegExp('([A-Z])([^A-Z]*)').allMatches(data)) {
    final n = step[2]!.trim().split(RegExp('[ ,]+')).map(double.parse).toList();
    switch (step[1]) {
      case 'M':
        path.moveTo(x = n[0], n[1]);
      case 'V':
        path.lineTo(x, n[0]);
      case 'C':
        path.cubicTo(n[0], n[1], n[2], n[3], x = n[4], n[5]);
      default:
        throw UnsupportedError('${step[1]} in the icon');
    }
  }
  return path;
}

Future<ui.Image> _render(int size, void Function(Canvas) paint) {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder)..scale(size / 100);
  paint(canvas);
  return recorder.endRecording().toImage(size, size);
}

Future<Uint8List> _bytes(ui.Image image, ui.ImageByteFormat format) async =>
    (await image.toByteData(format: format))!.buffer.asUint8List();

/// Mean difference per channel, from 0 to 255.
Future<double> _difference(ui.Image a, ui.Image b) async {
  final p = await _bytes(a, ui.ImageByteFormat.rawRgba);
  final q = await _bytes(b, ui.ImageByteFormat.rawRgba);
  expect(p.length, q.length);
  var sum = 0;
  for (var i = 0; i < p.length; i++) {
    sum += (p[i] - q[i]).abs();
  }
  return sum / p.length;
}

Future<ui.Image> _decode(Uint8List bytes) async =>
    (await (await ui.instantiateImageCodec(bytes)).getNextFrame()).image;

/// A Windows icon holding one PNG per size.
Uint8List _icoOf(Map<int, Uint8List> images) {
  final header = ByteData(6 + 16 * images.length)
    ..setUint16(2, 1, Endian.little)
    ..setUint16(4, images.length, Endian.little);
  var entry = 6;
  var offset = header.lengthInBytes;
  for (final MapEntry(key: size, value: png) in images.entries) {
    header
      ..setUint8(entry, size % 256)
      ..setUint8(entry + 1, size % 256)
      ..setUint16(entry + 4, 1, Endian.little)
      ..setUint16(entry + 6, 32, Endian.little)
      ..setUint32(entry + 8, png.length, Endian.little)
      ..setUint32(entry + 12, offset, Endian.little);
    entry += 16;
    offset += png.length;
  }
  return Uint8List.fromList([
    ...header.buffer.asUint8List(),
    for (final png in images.values) ...png,
  ]);
}

Map<int, Uint8List> _imagesIn(Uint8List ico) {
  final data = ByteData.sublistView(ico);
  return {
    for (var i = 0, at = 6; i < data.getUint16(4, Endian.little); i++, at += 16)
      if (data.getUint8(at) case final size)
        size == 0 ? 256 : size: Uint8List.sublistView(
          ico,
          data.getUint32(at + 12, Endian.little),
          data.getUint32(at + 12, Endian.little) +
              data.getUint32(at + 8, Endian.little),
        ),
  };
}

Widget _host(Widget child, {bool reduceMotion = false}) => MediaQuery(
  data: MediaQueryData(disableAnimations: reduceMotion),
  child: Theme(
    data: ThemeData(
      extensions: [AppPalette.dark(), const AppMotion.standard()],
    ),
    child: Center(child: child),
  ),
);

double _drawn(WidgetTester tester) =>
    (tester.widget<CustomPaint>(find.byType(CustomPaint)).painter!
            as AppMarkPainter)
        .drawn
        .value;

void main() {
  // After a change to the SVG, write the other files again with
  //   flutter test --update-goldens test/ui/common/app_mark_test.dart
  testWidgets('every icon file is the SVG', (tester) async {
    await tester.runAsync(() async {
      if (autoUpdateGoldenFiles) {
        Future<Uint8List> png(int size) async =>
            _bytes(await _render(size, _paintSvg), ui.ImageByteFormat.png);
        _png.writeAsBytesSync(await png(_pngSize));
        _ico.writeAsBytesSync(
          _icoOf({for (final size in _icoSizes) size: await png(size)}),
        );
      }
      expect(
        await _difference(
          await _decode(_png.readAsBytesSync()),
          await _render(_pngSize, _paintSvg),
        ),
        lessThan(1),
      );
      final images = _imagesIn(_ico.readAsBytesSync());
      expect(images.keys, _icoSizes);
      for (final MapEntry(key: size, value: png) in images.entries) {
        expect(
          await _difference(
            await _decode(png),
            await _render(size, _paintSvg),
          ),
          lessThan(4),
          reason: '$size px',
        );
      }
    });
  });

  testWidgets('the mark has the lines of the SVG', (tester) async {
    await tester.runAsync(() async {
      final icon = await _render(400, _paintSvg);
      final mark = await _render(400, (canvas) {
        final ground = Paint()..color = const Color(0xFF0A7E68);
        canvas
          ..drawRRect(
            RRect.fromRectAndRadius(
              const Rect.fromLTWH(0, 0, 100, 100),
              const Radius.circular(22),
            ),
            ground,
          )
          ..translate(AppMarkPainter.viewBox.left, AppMarkPainter.viewBox.top);
        AppMarkPainter(
          drawn: const AlwaysStoppedAnimation(1),
          line: Colors.white,
          branchStop: const Color(0xFFFFCF5C),
        ).paint(canvas, AppMarkPainter.viewBox.size);
      });
      expect(await _difference(icon, mark), lessThan(0.1));
    });
  });

  testWidgets('draws once when it appears, and again while working', (
    tester,
  ) async {
    await tester.pumpWidget(_host(const AppMark()));
    expect(_drawn(tester), 0);
    await tester.pump(const Duration(milliseconds: 160));
    expect(_drawn(tester), inExclusiveRange(0.5, 1));
    await tester.pump(const Duration(milliseconds: 160));
    expect(_drawn(tester), 1);

    await tester.pumpWidget(_host(const AppMark(working: true)));
    await tester.pump(const Duration(milliseconds: 1000));
    await tester.pump(const Duration(milliseconds: 100));
    expect(_drawn(tester), inExclusiveRange(0, 1));

    // Finishes the turn it is on, then rests.
    await tester.pumpWidget(_host(const AppMark()));
    await tester.pumpAndSettle();
    expect(_drawn(tester), 1);
  });

  testWidgets('stands still with reduced motion', (tester) async {
    await tester.pumpWidget(
      _host(const AppMark(working: true), reduceMotion: true),
    );
    expect(_drawn(tester), 1);
    expect(tester.hasRunningAnimations, isFalse);
  });
}
