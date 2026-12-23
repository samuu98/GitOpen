import 'dart:convert';

import 'package:gitopen/domain/diff/diff_hunk.dart';
import 'package:gitopen/domain/diff/diff_line.dart';
import 'package:gitopen/domain/diff/diff_result.dart';
import 'package:gitopen/domain/diff/file_diff.dart';

const gitDiffConfig = [
  '-c',
  'diff.suppressBlankEmpty=false',
  '-c',
  'diff.mnemonicPrefix=false',
  '-c',
  'diff.noprefix=false',
];

const gitDiffOptions = [
  '--no-ext-diff',
  '--no-textconv',
  '--no-color',
  '--src-prefix=a/',
  '--dst-prefix=b/',
];

FileChangeKind _changeKind(String status) => switch (status) {
  'A' => FileChangeKind.added,
  'D' => FileChangeKind.deleted,
  'R' => FileChangeKind.renamed,
  'C' => FileChangeKind.copied,
  'T' => FileChangeKind.typeChanged,
  'U' => FileChangeKind.unmerged,
  _ => FileChangeKind.modified,
};

/// Parses `--raw --numstat -z`: every file with its line counts, no hunks.
/// A renamed file takes three fields there, any other file one.
List<FileDiff> parseChangedFiles(String stdout) {
  final fields = stdout.split('\x00');
  final status = <String, String>{};
  var i = 0;
  while (i + 1 < fields.length && fields[i].startsWith(':')) {
    final letter = fields[i++].split(' ').last[0];
    if (letter == 'R' || letter == 'C') i++;
    if (i < fields.length) status[fields[i++]] = letter;
  }
  final files = <FileDiff>[];
  while (i < fields.length) {
    final counts = _numstat.firstMatch(fields[i++]);
    if (counts == null) continue;
    var path = counts[3]!;
    String? oldPath;
    if (path.isEmpty) {
      if (i + 1 >= fields.length) break;
      oldPath = fields[i++];
      path = fields[i++];
    }
    files.add(
      FileDiff(
        path: path,
        oldPath: oldPath,
        changeKind: _changeKind(status[path] ?? 'M'),
        isBinary: counts[1] == '-',
        linesAdded: int.tryParse(counts[1]!) ?? 0,
        linesDeleted: int.tryParse(counts[2]!) ?? 0,
        hunks: const [],
      ),
    );
  }
  return files;
}

final _numstat = RegExp(r'^(\d+|-)\t(\d+|-)\t(.*)$', dotAll: true);

/// Parses Git's combined raw status and unified diff output.
class DiffParser {
  DiffParser(this._stdout);

  static final _hunkHeader = RegExp(
    r'^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@(?: |$)',
  );
  static final _pathSeparator = RegExp(' (?="b/|b/)');
  static final _quotedEscape = RegExp(r'\\([0-3][0-7]{2}|[abfnrtv"\\])');
  static const _escapeBytes = {
    'a': 7,
    'b': 8,
    'f': 12,
    'n': 10,
    'r': 13,
    't': 9,
    'v': 11,
    '"': 34,
    r'\': 92,
  };
  static const _noNewlineMarker = r'\ No newline at end of file';

  final String _stdout;

  DiffResult parse() {
    final lines = _stdout.split('\n');
    final files = <FileDiff>[];
    final rawByPath = <String, ({String status, String? oldPath})>{};
    var i = 0;
    while (i < lines.length && !lines[i].startsWith('diff --git ')) {
      final line = lines[i++];
      if (!line.startsWith(':')) continue;
      final parts = line.split('\t');
      final meta = parts.first.split(' ');
      if (parts.length < 2 || meta.length != 5 || meta.last.isEmpty) continue;
      final status = meta.last[0];
      final moved = (status == 'R' || status == 'C') && parts.length == 3;
      rawByPath[_unquotePath(parts[moved ? 2 : 1])] = (
        status: status,
        oldPath: moved ? _unquotePath(parts[1]) : null,
      );
    }

    while (i < lines.length) {
      final header = lines[i++];
      if (!header.startsWith('diff --git ')) continue;
      String? oldPath;
      String? newPath;
      var status = 'M';
      var isBinary = false;
      var incomplete = false;
      var added = 0;
      var deleted = 0;
      final hunks = <DiffHunk>[];
      while (i < lines.length && !lines[i].startsWith('diff --git ')) {
        final line = lines[i++];
        final hunk = _hunkHeader.firstMatch(line);
        if (hunk == null) {
          if (line.startsWith('--- ')) {
            oldPath = _prefixedPath(_unquotePath(line.substring(4)), 'a/');
          } else if (line.startsWith('+++ ')) {
            newPath = _prefixedPath(_unquotePath(line.substring(4)), 'b/');
          } else if (line.startsWith('rename from ')) {
            status = 'R';
            oldPath = _unquotePath(line.substring(12));
          } else if (line.startsWith('rename to ')) {
            newPath = _unquotePath(line.substring(10));
          } else if (line.startsWith('copy from ')) {
            status = 'C';
            oldPath = _unquotePath(line.substring(10));
          } else if (line.startsWith('copy to ')) {
            newPath = _unquotePath(line.substring(8));
          } else if (line.startsWith('new file mode ')) {
            status = 'A';
          } else if (line.startsWith('deleted file mode ')) {
            status = 'D';
          } else if (line.startsWith('Binary files ') ||
              line == 'GIT binary patch') {
            isBinary = true;
          } else if (line.startsWith('@@')) {
            incomplete = true;
          }
          continue;
        }

        final oldStart = int.tryParse(hunk[1]!);
        final oldCount = int.tryParse(hunk[2] ?? '1');
        final newStart = int.tryParse(hunk[3]!);
        final newCount = int.tryParse(hunk[4] ?? '1');
        if (oldStart == null ||
            oldCount == null ||
            newStart == null ||
            newCount == null ||
            oldCount > lines.length - i ||
            newCount > lines.length - i ||
            oldStart + oldCount < oldStart ||
            newStart + newCount < newStart) {
          incomplete = true;
          continue;
        }
        var oldLine = oldStart;
        var newLine = newStart;
        final oldEnd = oldStart + oldCount;
        final newEnd = newStart + newCount;
        final body = <DiffLine>[];
        while (i < lines.length && (oldLine < oldEnd || newLine < newEnd)) {
          final record = lines[i];
          final kind = switch (record.isEmpty ? '' : record[0]) {
            '+' when newLine < newEnd => DiffLineKind.addition,
            '-' when oldLine < oldEnd => DiffLineKind.deletion,
            ' ' || '' when oldLine < oldEnd && newLine < newEnd =>
              DiffLineKind.context,
            _ => null,
          };
          if (kind == null || i == lines.length - 1) break;
          i++;
          final noNewline = i < lines.length && lines[i] == _noNewlineMarker;
          if (noNewline) i++;
          body.add(
            DiffLine(
              kind: kind,
              content: record.isEmpty ? '' : record.substring(1),
              oldLine: kind == DiffLineKind.addition ? null : oldLine++,
              newLine: kind == DiffLineKind.deletion ? null : newLine++,
              noNewlineAtEof: noNewline,
            ),
          );
          if (kind == DiffLineKind.addition) added++;
          if (kind == DiffLineKind.deletion) deleted++;
        }
        incomplete |= oldLine != oldEnd || newLine != newEnd;
        hunks.add(
          DiffHunk(
            oldStart: oldStart,
            oldCount: oldCount,
            newStart: newStart,
            newCount: newCount,
            header: line,
            lines: body,
          ),
        );
      }

      final path = newPath ?? oldPath ?? _fallbackPath(header, rawByPath.keys);
      if (path == null) continue;
      final raw = rawByPath[path];
      final changeKind = _changeKind(raw?.status ?? status);
      files.add(
        FileDiff(
          path: path,
          oldPath:
              raw?.oldPath ??
              (changeKind == FileChangeKind.renamed ||
                      changeKind == FileChangeKind.copied
                  ? oldPath
                  : null),
          changeKind: changeKind,
          isBinary: isBinary,
          linesAdded: added,
          linesDeleted: deleted,
          hunks: hunks,
          truncated: incomplete,
        ),
      );
    }
    return DiffResult(files: files);
  }

  // An unquoted path can itself contain " b/". For header-only changes
  // prefer the split giving two equal paths, or use the raw status path.
  static String? _fallbackPath(String line, Iterable<String> rawPaths) {
    final pair = line.substring('diff --git '.length);
    String? fallback;
    for (final separator in _pathSeparator.allMatches(pair)) {
      final old = _prefixedPath(
        _unquotePath(pair.substring(0, separator.start)),
        'a/',
      );
      final path = _prefixedPath(
        _unquotePath(pair.substring(separator.end)),
        'b/',
      );
      if (path == null) continue;
      if (path == old || rawPaths.contains(path)) return path;
      fallback = path;
    }
    return fallback;
  }

  static String? _prefixedPath(String path, String prefix) =>
      path.startsWith(prefix) ? path.substring(prefix.length) : null;

  static String _unquotePath(String field) {
    // Git separates an unquoted patch path containing spaces from a possible
    // timestamp with a tab. An actual tab in a filename is always C-quoted.
    final path = field.split('\t').first;
    if (!path.startsWith('"') || !path.endsWith('"') || path.length < 2) {
      return path;
    }
    final quoted = path.substring(1, path.length - 1);
    final bytes = <int>[];
    var offset = 0;
    for (final match in _quotedEscape.allMatches(quoted)) {
      final escape = match[1]!;
      bytes
        ..addAll(utf8.encode(quoted.substring(offset, match.start)))
        ..add(_escapeBytes[escape] ?? int.parse(escape, radix: 8));
      offset = match.end;
    }
    bytes.addAll(utf8.encode(quoted.substring(offset)));
    return utf8.decode(bytes, allowMalformed: true);
  }
}
