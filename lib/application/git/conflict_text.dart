import 'dart:convert';
import 'dart:typed_data';

import 'package:collection/collection.dart';

const _bom = '\uFEFF';

/// The text of a conflicted file, and the way back to its bytes: what the
/// editor leaves alone is written again exactly as it was.
final class ConflictText {
  const ConflictText._(this.text, this._encode);

  /// Decodes [bytes] as UTF-8, else as Latin-1, which gives every byte back.
  /// Throws a [FormatException] that says why the app cannot edit the file.
  factory ConflictText.decode(Uint8List bytes) {
    if (_isUtf16(bytes)) {
      throw const FormatException(
        'This file is UTF-16, which cannot be edited here.',
      );
    }
    if (bytes.contains(0)) {
      throw const FormatException('This is a binary file.');
    }
    try {
      // The decoder drops one byte-order mark.
      final text = utf8.decode(bytes);
      final mark = _hasUtf8Bom(bytes) ? _bom : '';
      return ConflictText._(text, (edited) => utf8.encode('$mark$edited'));
    } on FormatException {
      return ConflictText._(latin1.decode(bytes), _encodeLatin1);
    }
  }

  /// Without the byte-order mark.
  final String text;
  final Uint8List Function(String edited) _encode;

  /// Throws a [FormatException] that names a character the file cannot hold.
  Uint8List encode(String edited) => _encode(edited);
}

Uint8List _encodeLatin1(String edited) {
  var line = 1;
  for (final rune in edited.runes) {
    if (rune == 0x0A) line++;
    if (rune > 0xFF) {
      final code = rune.toRadixString(16).toUpperCase().padLeft(4, '0');
      throw FormatException(
        'Not saved: this file is not UTF-8, and it cannot hold the character '
        '"${String.fromCharCode(rune)}" (U+$code) on line $line of the result. '
        'Change it to save the file.',
      );
    }
  }
  return latin1.encode(edited);
}

/// [resolved], which ends with the lines of a side, without the line ending
/// git added to it when the file of that [side] ends without one.
Uint8List withoutAddedNewline(Uint8List resolved, Uint8List side) {
  if (side.isEmpty || side.last == 0x0A) return resolved;
  // Git adds a CR only to files that have it. The last byte of the side tells
  // whether one there is its own.
  for (final added in const [
    [0x0D, 0x0A],
    [0x0A],
  ]) {
    final end = resolved.length - added.length;
    if (end > 0 &&
        const ListEquality<int>().equals(resolved.sublist(end), added) &&
        resolved[end - 1] == side.last) {
      return resolved.sublist(0, end);
    }
  }
  return resolved;
}

/// How many lines of [bytes] are conflict markers of [size] characters, or of
/// one more, which git writes when both sides renamed the file. A line of `=`
/// counts only next to another marker: it can also underline a title.
int countConflictMarkers(Uint8List bytes, int size) {
  // Markers are ASCII, so in UTF-16 only the zero bytes hide them.
  final text = _isUtf16(bytes)
      ? Uint8List.fromList([
          for (final byte in bytes.skip(2))
            if (byte != 0) byte,
        ])
      : bytes;
  return _count(text, size) + _count(text, size + 1);
}

int _count(Uint8List text, int size) {
  var others = 0;
  var separators = 0;
  var start = _hasUtf8Bom(text) ? 3 : 0;
  while (start < text.length) {
    final newline = text.indexOf(0x0A, start);
    final end = newline < 0 ? text.length : newline;
    final char = text[start];
    if ('<|>='.codeUnits.contains(char)) {
      var i = start;
      while (i < end && text[i] == char) {
        i++;
      }
      if (i - start == size &&
          (i == end || text[i] == 0x20 || text[i] == 0x0D)) {
        char == 0x3D ? separators++ : others++;
      }
    }
    start = end + 1;
  }
  return others == 0 ? 0 : others + separators;
}

bool _hasUtf8Bom(Uint8List bytes) =>
    bytes.length >= 3 &&
    bytes[0] == 0xEF &&
    bytes[1] == 0xBB &&
    bytes[2] == 0xBF;

bool _isUtf16(Uint8List bytes) =>
    bytes.length >= 2 &&
    (bytes[0] == 0xFF && bytes[1] == 0xFE ||
        bytes[0] == 0xFE && bytes[1] == 0xFF);
