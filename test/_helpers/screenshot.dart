import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:path/path.dart' as p;

/// Shared app shell for every screenshot gallery: turns the debug banner off
/// so it never shows up in a captured PNG (the GitHub gallery leaked it into
/// the public verification screenshots once).
Widget screenshotApp({required ThemeData theme, required Widget home}) =>
    MaterialApp(debugShowCheckedModeBanner: false, theme: theme, home: home);

/// Pumps until [spinner] is on screen and visibly drawn, for a pending-state
/// capture whose spinner runs an endless animation — `pumpAndSettle` would
/// never return for it, and a fixed-duration pump can fire before the frame
/// that first builds the spinner lands.
Future<void> pumpUntilPending(
  WidgetTester tester,
  Finder spinner, {
  Duration step = const Duration(milliseconds: 50),
  int maxPumps = 40,
}) async {
  for (var i = 0; i < maxPumps && spinner.evaluate().isEmpty; i++) {
    await tester.pump(step);
  }
  if (spinner.evaluate().isEmpty) {
    throw TestFailure('Pending spinner never painted: $spinner');
  }
  // An indeterminate indicator starts from a zero-length arc (a dot); let it
  // grow so the capture shows a spinner, not a speck.
  await tester.pump(const Duration(milliseconds: 400));
}

/// Loads the bundled fonts, and Roboto and Material Icons from the Flutter
/// SDK, so screenshots show real glyphs instead of the Ahem test font.
/// Without `FLUTTER_ROOT` (set by `flutter test`) only the bundled ones load.
Future<void> loadAppFonts() async {
  for (final (family, file) in [
    (AppTypography.family, 'Overpass.ttf'),
    (AppTypography.monoFamily, 'OverpassMono.ttf'),
  ]) {
    final bytes = File('assets/fonts/$file').readAsBytesSync();
    await (FontLoader(
      family,
    )..addFont(Future.value(ByteData.view(bytes.buffer)))).load();
  }
  for (final (family, files) in [
    ('Roboto', ['roboto-regular.ttf', 'roboto-medium.ttf']),
    ('MaterialIcons', ['materialicons-regular.otf']),
  ]) {
    final loader = FontLoader(family);
    var added = false;
    for (final name in files) {
      final file = materialFont(name);
      if (file == null) continue;
      final bytes = file.readAsBytesSync();
      loader.addFont(Future.value(ByteData.view(bytes.buffer)));
      added = true;
    }
    if (added) await loader.load();
  }
}

/// A font of the Flutter SDK by its lower-case file name: the real name has
/// capitals, which matter on Linux.
File? materialFont(String name) {
  final root = Platform.environment['FLUTTER_ROOT'];
  if (root == null) return null;
  final folder = Directory('$root/bin/cache/artifacts/material_fonts');
  if (!folder.existsSync()) return null;
  return folder
      .listSync()
      .whereType<File>()
      .where((file) => p.basename(file.path).toLowerCase() == name)
      .firstOrNull;
}

/// Golden comparator that writes every rendered image under
/// `build/pipeline/<dir>/` and never fails: the PNGs are review evidence,
/// the tests assert behaviour separately.
class PipelineScreenshotComparator extends GoldenFileComparator {
  PipelineScreenshotComparator(this.dir);

  final String dir;

  @override
  Future<bool> compare(Uint8List imageBytes, Uri golden) async {
    await update(golden, imageBytes);
    return true;
  }

  @override
  Future<void> update(Uri golden, Uint8List imageBytes) async {
    fileFor(golden.pathSegments.last)
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(imageBytes);
  }

  File fileFor(String name) => File('build/pipeline/$dir/$name');
}
