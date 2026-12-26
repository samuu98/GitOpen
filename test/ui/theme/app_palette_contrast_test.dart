import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/ui/common/author_avatar.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

double _linear(int channel) {
  final c = channel / 255.0;
  return c <= 0.03928
      ? c / 12.92
      : math.pow((c + 0.055) / 1.055, 2.4).toDouble();
}

int _channel(double value) => (value * 255).round().clamp(0, 255);

double _luminance(Color c) =>
    0.2126 * _linear(_channel(c.r)) +
    0.7152 * _linear(_channel(c.g)) +
    0.0722 * _linear(_channel(c.b));

double _contrast(Color a, Color b) {
  final l1 = _luminance(a);
  final l2 = _luminance(b);
  final high = l1 > l2 ? l1 : l2;
  final low = l1 > l2 ? l2 : l1;
  return (high + 0.05) / (low + 0.05);
}

void _expectAa(String label, Color fg, Color bg) {
  expect(
    _contrast(fg, bg),
    greaterThanOrEqualTo(4.5),
    reason: '$label should meet WCAG AA normal-text contrast',
  );
}

/// [color] as it shows laid with [opacity] on [ground].
Color _over(Color color, double opacity, Color ground) =>
    Color.alphaBlend(color.withValues(alpha: opacity), ground);

/// Every pair of text and ground the app draws.
Map<String, (Color, Color)> _pairs(AppPalette p) => {
  for (final (ground, color) in [
    ('content', p.bg1),
    ('chrome', p.bg2),
    ('control', p.bg3),
    ('selection', p.bgAccent),
    ('selection hover', p.interactionSelectedHover),
  ]) ...{
    'text on $ground': (p.fg0, color),
    'secondary text on $ground': (p.fg2, color),
  },
  for (final (name, color) in [
    ('action', p.accentCurrent),
    ('tag', p.accentTag),
    ('link', p.accentRemote),
    ('warning', p.accentWarn),
    ('error', p.accentErr),
    ('added', p.onAdded),
  ])
    '$name on content': (color, p.bg1),
  for (final (name, color) in [
    ('added', p.onAdded),
    ('link', p.accentRemote),
    ('warning', p.accentWarn),
    ('error', p.accentErr),
  ]) ...{
    '$name on chrome': (color, p.bg2),
    '$name on selection': (color, p.bgAccent),
  },
  'action button': (p.onAccentCurrent, p.accentCurrent),
  'link button': (p.onAccentRemote, p.accentRemote),
  'error button': (p.onAccentErr, p.accentErr),
  'added badge': (p.onAdded, p.addedBg),
  'removed badge': (p.accentErr, p.removedBg),
  'warning badge': (p.accentWarn, p.warnBg),
  'added line': (p.fg0, p.addedBg),
  'removed line': (p.fg0, p.removedBg),
  'line number of an added line': (p.fg2, p.addedBg),
  'line number of a removed line': (p.fg2, p.removedBg),
  'added words': (p.fg0, _over(p.accentCurrent, 0.35, p.addedBg)),
  'removed words': (p.fg0, _over(p.accentErr, 0.35, p.removedBg)),
  'tooltip': (p.fg0, p.bg5),
  'secondary text on a control under the pointer': (p.fg2, p.bg4),
  'tag sign': (p.onAccentCurrent, p.accentTag),
  for (final (i, line) in p.lanePalette.indexed) ...{
    'sign on line $i': (p.onAccentCurrent, line),
    'outlined sign of line $i': (line, p.bg1),
  },
  for (final (name, color) in [
    ('keyword', p.syntax.keyword),
    ('type', p.syntax.type),
    ('function', p.syntax.function),
    ('string', p.syntax.string),
    ('number', p.syntax.number),
    ('property', p.syntax.property),
    ('comment', p.syntax.comment),
  ]) ...{
    'code $name': (color, p.bg1),
    'code $name on an added line': (color, p.addedBg),
    'code $name on a removed line': (color, p.removedBg),
  },
};

/// How far apart two colours look (CIE76) to an eye without red (protan) or
/// green (deutan) cones: matrices by Machado, Oliveira and Fernandes, 2009.
double _colorBlindDistance(Color a, Color b, List<double> eye) {
  List<double> lab(Color color) {
    double linear(double v) =>
        v <= 0.04045 ? v / 12.92 : math.pow((v + 0.055) / 1.055, 2.4) as double;
    final rgb = [linear(color.r), linear(color.g), linear(color.b)];
    List<double> times(List<double> m, List<double> v) => [
      for (var r = 0; r < 3; r++)
        m[3 * r] * v[0] + m[3 * r + 1] * v[1] + m[3 * r + 2] * v[2],
    ];
    final seen = [for (final v in times(eye, rgb)) v.clamp(0.0, 1.0)];
    final xyz = times(const [
      0.4124, 0.3576, 0.1805, //
      0.2126, 0.7152, 0.0722,
      0.0193, 0.1192, 0.9505,
    ], seen);
    double f(double t) =>
        t > 0.008856 ? math.pow(t, 1 / 3) as double : 7.787 * t + 16 / 116;
    final (x, y, z) = (f(xyz[0] / 0.9505), f(xyz[1]), f(xyz[2] / 1.089));
    return [116 * y - 16, 500 * (x - y), 200 * (y - z)];
  }

  final (p, q) = (lab(a), lab(b));
  return math.sqrt(
    [
      for (var i = 0; i < 3; i++) (p[i] - q[i]) * (p[i] - q[i]),
    ].reduce((s, v) => s + v),
  );
}

const _colorBlindEyes = {
  'protan': [
    0.152286, 1.052583, -0.204868, //
    0.114503, 0.786281, 0.099216,
    -0.003882, -0.048116, 1.051998,
  ],
  'deutan': [
    0.367322, 0.860646, -0.227968, //
    0.280085, 0.672501, 0.047413,
    -0.011820, 0.042940, 0.968881,
  ],
};

void main() {
  for (final (theme, palette) in [
    ('dark', AppPalette.dark()),
    ('light', AppPalette.light()),
  ]) {
    test('$theme text, signs, badges and code reach 4.5:1', () {
      _pairs(palette).forEach((label, pair) {
        _expectAa('$theme $label', pair.$1, pair.$2);
      });
    });

    test('$theme icons and lines reach 3:1 on content', () {
      for (final color in [palette.fg3, ...palette.lanePalette]) {
        expect(_contrast(color, palette.bg1), greaterThanOrEqualTo(3));
      }
    });

    test('$theme neighbouring lines stay apart for colour-blind users', () {
      final lines = palette.lanePalette;
      for (final MapEntry(key: eye, value: matrix) in _colorBlindEyes.entries) {
        for (var i = 0; i < lines.length; i++) {
          final next = (i + 1) % lines.length;
          expect(
            _colorBlindDistance(lines[i], lines[next], matrix),
            greaterThan(15),
            reason: '$theme lines $i and $next, $eye',
          );
        }
      }
    });
  }

  test('avatars without a picture carry readable initials', () {
    for (var i = 0; i < 500; i++) {
      _expectAa('person $i', Colors.white, avatarColorFor('p$i@x.io'));
    }
  });
}
