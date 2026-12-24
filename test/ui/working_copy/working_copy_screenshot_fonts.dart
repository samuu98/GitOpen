import 'package:flutter/services.dart';

import '../../_helpers/screenshot.dart';

Future<void> loadWorkingCopyFonts() async {
  await loadAppFonts();
  final file = materialFont('roboto-regular.ttf');
  if (file == null) return;
  final bytes = file.readAsBytesSync();
  await (FontLoader(
    'monospace',
  )..addFont(Future.value(ByteData.view(bytes.buffer)))).load();
}
