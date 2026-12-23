import 'dart:convert';
import 'dart:io';

import 'package:logger/logger.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Append-only file logger, limited to [maxBytes] plus one older file.
///
/// Every message is opened, written and closed synchronously, which gives
/// hard guarantees at the volumes we log:
///   - no `IOSink` "bound to a stream" races between flush and write
///   - every line is with the system before the next instruction runs, so it
///     survives a crash of the app; only warnings and worse are also forced
///     to the disk, which would cost too much on every line
///   - safe to call from any zone, including PlatformDispatcher.onError
///
/// A previous IOSink-based implementation looped because flush errors
/// bubbled into the global error handler, which then tried to log the
/// error, which re-entered this output.
class FileLogOutput extends LogOutput {
  FileLogOutput({
    Future<Directory> Function() directory = getApplicationSupportDirectory,
    this.maxBytes = 5 * 1024 * 1024,
  }) : _directory = directory;

  final Future<Directory> Function() _directory;
  final int maxBytes;
  String? _path;
  int _size = 0;

  /// Guards the session-start marker so it is written exactly once per
  /// process. [init] is called twice on the same instance: once explicitly
  /// from `main()`, and again by the `Logger` constructor, which propagates
  /// `init()` to every output via `MultiOutput`. Without this guard each
  /// launch wrote two `--- session start ---` lines.
  bool _sessionMarked = false;

  /// Completes when a log that was already too large has been cut down.
  Future<void> reduced = Future.value();

  /// Where the log file lives.  Resolved lazily on first use.
  ///
  /// Returns `null` when the platform channel is unavailable — most
  /// commonly in unit tests, where the Flutter binding isn't initialized
  /// so `getApplicationSupportDirectory` throws. In that case the file
  /// sink stays disabled and only the console output remains active.
  Future<String?> resolvePath() async {
    if (_path != null) return _path!;
    try {
      final dir = await _directory();
      final path = p.join(dir.path, 'gitopen.log');
      final f = File(path);
      if (!f.existsSync()) f.createSync(recursive: true);
      return _path = path;
    } on Object catch (_) {
      return null;
    }
  }

  @override
  Future<void> init() async {
    final path = await resolvePath();
    if (path == null) return;
    if (_sessionMarked) return;
    _sessionMarked = true;
    try {
      _size = File(path).lengthSync();
      if (_size > maxBytes) {
        // Moving it is instant whatever its size; cutting it is not.
        _rotate(path);
        if (_size == 0) reduced = _cutToSize(File(_olderPath(path)));
      }
    } on FileSystemException {
      // Logging goes on in the file as it is.
    }
    _write('--- session start ${DateTime.now().toIso8601String()} ---\n');
  }

  @override
  void output(OutputEvent event) => _write(
    '${event.lines.join('\n')}\n',
    flush: event.level.value >= Level.warning.value,
  );

  void _write(String text, {bool flush = false}) {
    final path = _path;
    if (path == null) return; // init() not yet awaited; drop silently
    try {
      var bytes = utf8.encode(text);
      if (bytes.length > maxBytes) bytes = bytes.sublist(0, maxBytes);
      if (_size + bytes.length > maxBytes) _rotate(path);
      File(path).writeAsBytesSync(bytes, mode: FileMode.append, flush: flush);
      _size += bytes.length;
    } on Object catch (_) {
      // NEVER rethrow from a LogOutput.  A throw here would propagate
      // into our global error handlers, which call back into the logger,
      // which would re-throw — a feedback loop that quickly saturates
      // the microtask queue and makes the UI appear to hang.
    }
  }

  static String _olderPath(String path) =>
      p.join(p.dirname(path), 'gitopen.old.log');

  void _rotate(String path) {
    try {
      File(path).renameSync(_olderPath(path));
      _size = 0;
    } on FileSystemException {
      // Held open by another program: a line is worth more than the limit,
      // and the next one tries again.
    }
  }

  /// Keeps the last whole lines of [file] that fit in [maxBytes].
  Future<void> _cutToSize(File file) async {
    try {
      final start = await file.length() - maxBytes;
      final chunks = await file.openRead(start).toList();
      final tail = [for (final chunk in chunks) ...chunk];
      final firstLine = tail.indexOf(0x0a) + 1;
      final cut = File('${file.path}.tmp');
      await cut.writeAsBytes(tail.sublist(firstLine));
      await cut.rename(file.path);
    } on FileSystemException {
      // The older file stays large until the next rotation replaces it.
    }
  }

  /// Forces the last lines to the disk before the app exits.
  @override
  Future<void> destroy() async => _write('', flush: true);
}
