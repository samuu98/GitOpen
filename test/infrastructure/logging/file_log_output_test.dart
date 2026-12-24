import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/infrastructure/logging/app_logger.dart';
import 'package:gitopen/infrastructure/logging/file_log_output.dart';
import 'package:logger/logger.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory dir;
  late File log;
  late File old;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('gitopen_log_');
    addTearDown(() => dir.delete(recursive: true));
    log = File(p.join(dir.path, 'gitopen.log'));
    old = File(p.join(dir.path, 'gitopen.old.log'));
  });

  Future<(FileLogOutput, Logger)> open({int maxBytes = 5 * 1024 * 1024}) async {
    final output = FileLogOutput(
      directory: () async => dir,
      maxBytes: maxBytes,
    );
    await output.init();
    final logger = Logger(
      filter: ProductionFilter(),
      printer: OneLinePrinter(),
      output: output,
    );
    await logger.init;
    return (output, logger);
  }

  test('every message is one line with date and time, at once', () async {
    final (_, logger) = await open();
    logger
      ..i('plain')
      ..e(
        'two\r\nlines',
        error: 'bad\nthing',
        stackTrace: StackTrace.fromString('#0 a\n#1 b\n'),
      );
    // Nothing is closed or flushed here: a crash now keeps both lines.
    final lines = await log.readAsLines();
    expect(lines, hasLength(3), reason: 'the session marker and two messages');
    final date = RegExp(r'^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d+ ');
    expect(lines[1], matches(date));
    expect(lines[1], endsWith('[info] plain'));
    expect(lines[2], matches(date));
    expect(
      lines[2],
      endsWith('[error] two | lines | bad | thing | #0 a | #1 b'),
    );
  });

  test('the log keeps its size limit and one older file', () async {
    final (_, logger) = await open(maxBytes: 2000);
    for (var i = 0; i < 200; i++) {
      logger.i('message $i è');
      expect(log.lengthSync(), lessThanOrEqualTo(2000));
    }
    logger.i('x' * 5000);
    expect(log.lengthSync(), lessThanOrEqualTo(2000));
    logger.i('last');
    expect(old.lengthSync(), lessThanOrEqualTo(2000));
    expect(dir.listSync(), hasLength(2));
    expect((await log.readAsLines()).last, endsWith('last'));
  });

  test('an oversized log is reduced at the first start', () async {
    final sink = log.openWrite();
    for (var i = 0; i < 2000; i++) {
      sink.writeln('old line $i');
    }
    await sink.close();
    final (output, _) = await open(maxBytes: 2000);
    // The start does not wait for the reduction.
    expect(log.lengthSync(), lessThan(200));
    await output.reduced;
    expect(old.lengthSync(), lessThanOrEqualTo(2000));
    final kept = await old.readAsLines();
    expect(kept.last, 'old line 1999');
    expect(kept.first, matches(RegExp(r'^old line \d+$')));
    expect(dir.listSync(), hasLength(2));
  });
}
