import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'screenshot.dart';

Future<void> captureWindow(String name) async {
  final previous = goldenFileComparator;
  goldenFileComparator = PipelineScreenshotComparator('117-e');
  try {
    await expectLater(find.byType(MaterialApp), matchesGoldenFile('$name.png'));
  } finally {
    goldenFileComparator = previous;
  }
}
