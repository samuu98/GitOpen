import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:gitopen/application/diff/image_preview.dart';
import 'package:gitopen/application/file_history/file_history_reader.dart';
import 'package:gitopen/application/git/git_read_operations.dart'
    show kFilePreviewMaxBytes;
import 'package:gitopen/domain/files/file_content.dart';

/// Largest text shown here: longer ones take too long to compare on the way.
const int kFileHistoryMaxTextBytes = 1024 * 1024;

/// The contents of the versions around the cursor. It reads them ahead of it,
/// the nearest first, and keeps a bounded number of bytes.
final class VersionContents {
  VersionContents(
    this._reader,
    this._versions, {
    required this.onRead,
    this.keptBytes = 48 * 1024 * 1024,
  }) {
    final seen = <String, int>{};
    for (final (i, version) in _versions.indexed) {
      _parents.add(seen[version.parentBlob]);
      if (version.blob case final blob?) seen[blob] = i;
    }
  }

  static const _ahead = 32;
  static const _behind = 8;

  final BlobReader _reader;
  final List<FileVersion> _versions;
  final _parents = <int?>[];

  /// A version with the parent content, possibly far away on another branch.
  int? parentOf(int index) => _parents[index];

  /// Told the index of a version once it is read, or could not be.
  final void Function(int index) onRead;
  final int keptBytes;

  final Map<String, FileContent> _kept = {};
  final Map<String, Object> _errors = {};
  int _size = 0;

  /// Indexes still to read, in order.
  List<int> _wanted = const [];
  int _cursor = 0;
  String? _reading;
  bool _stopping = false;
  bool _closed = false;

  /// The content of the version at [index]: missing where the file was not
  /// there, null while it is not read.
  FileContent? operator [](int index) {
    final version = _versions[index];
    final blob = version.blob;
    return blob == null || version.kind == FileVersionKind.submodule
        ? FileContent.missing
        : _kept[blob];
  }

  /// Why the version at [index] could not be read.
  Object? errorAt(int index) => _errors[_versions[index].blob];

  /// Puts the cursor on [index], moving towards the newer versions or not.
  void lookAt(int index, {required bool forward}) {
    _cursor = index;
    final after = forward ? _ahead : _behind;
    final before = forward ? _behind : _ahead;
    _wanted = [
      for (final i in {
        index,
        // What the marks of this version are against.
        ?parentOf(index),
        index - 1,
        for (var step = 1; step <= math.max(after, before); step++) ...[
          if (step <= after) index + step,
          if (step <= before && step > 1) index - step,
        ],
      })
        if (i >= 0 && i < _versions.length) i,
    ];
    final reading = _reading;
    if (reading != null && !_stopping) {
      // The text and its comparison take priority over a read ahead.
      final needed = _wanted
          .take(parentOf(index) == null ? 1 : 2)
          .where(
            (i) => this[i] == null && errorAt(i) == null,
          )
          .firstOrNull;
      if (needed != null
          ? _versions[needed].blob != reading
          : !_wanted.any((i) => _versions[i].blob == reading)) {
        _stopping = true;
        _reader.stop();
      }
    }
    _next();
  }

  /// Reads the version at [index] again after an error.
  void retry(int index) {
    _errors.remove(_versions[index].blob);
    _next();
  }

  void _next() {
    if (_reading != null || _closed) return;
    for (final index in _wanted) {
      final blob = _versions[index].blob;
      if (this[index] != null || _errors.containsKey(blob)) continue;
      final needed = index == _cursor || index == parentOf(_cursor);
      if (!needed && !_makeRoom()) return;
      unawaited(_read(index, blob!));
      return;
    }
  }

  Future<void> _read(int index, String blob) async {
    _reading = blob;
    FileContent? content;
    Object? error;
    try {
      content = await _reader.read(
        blob,
        maxBytes: isImagePath(_versions[index].path)
            ? kFilePreviewMaxBytes
            : kFileHistoryMaxTextBytes,
      );
    } on Exception catch (e) {
      error = e;
    }
    _reading = null;
    if (_closed) return;
    if (_stopping) {
      // The cursor may already be back. Retry instead of caching a failure.
      _stopping = false;
      _next();
      return;
    }
    // A rename or revert can put the same blob at a new cursor position.
    final wanted = _wanted.where((i) => _versions[i].blob == blob).firstOrNull;
    if (content != null) {
      _kept[blob] = content;
      _size += content.bytes?.length ?? 0;
      _makeRoom();
    } else if (wanted != null) {
      _errors[blob] = error!;
    }
    if (wanted != null) onRead(wanted);
    _next();
  }

  /// Forgets contents far from the cursor while there are too many bytes.
  /// False when those near it already fill the room.
  bool _makeRoom() {
    if (_size < keptBytes) return true;
    final near = {for (final i in _wanted) _versions[i].blob};
    for (final blob in [..._kept.keys]) {
      if (_size < keptBytes) return true;
      if (near.contains(blob)) continue;
      _size -= _kept.remove(blob)!.bytes?.length ?? 0;
    }
    return _size < keptBytes;
  }

  void close() {
    _closed = true;
    _reader.close();
  }
}

/// How the lines of a text end.
enum LineEnding { none, lf, crlf, mixed }

/// The text of a version.
final class VersionText {
  const VersionText(this.lines, {required this.ending, required this.closed});

  /// Null for a content that is not text, by the rule of git: a zero byte in
  /// the first 8000.
  static VersionText? decode(Uint8List bytes) {
    for (var i = 0; i < math.min(bytes.length, 8000); i++) {
      if (bytes[i] == 0) return null;
    }
    String text;
    try {
      text = utf8.decode(bytes);
    } on FormatException {
      text = latin1.decode(bytes);
    }
    final lines = text.split('\n');
    final closed = lines.last.isEmpty;
    if (closed) lines.removeLast();
    final breaks = closed ? lines.length : lines.length - 1;
    var returns = 0;
    for (var i = 0; i < breaks; i++) {
      if (!lines[i].endsWith('\r')) continue;
      returns++;
      lines[i] = lines[i].substring(0, lines[i].length - 1);
    }
    return VersionText(
      lines,
      closed: closed,
      ending: breaks == 0
          ? LineEnding.none
          : returns == 0
          ? LineEnding.lf
          : returns == breaks
          ? LineEnding.crlf
          : LineEnding.mixed,
    );
  }

  final List<String> lines;
  final LineEnding ending;

  /// Whether the last line ends with a newline. True for no text at all.
  final bool closed;
}
