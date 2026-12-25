/// Where git reads what to leave out, at the top of a worktree.
const ignoreFileName = '.gitignore';

/// What of a new file git can be told to leave out.
enum IgnoreTarget { file, ending, folder }

/// The ending of the file at [path] after its last dot, or null without one.
String? endingOf(String path) {
  final name = path.substring(path.lastIndexOf('/') + 1);
  final dot = name.lastIndexOf('.');
  return dot <= 0 || dot == name.length - 1 ? null : name.substring(dot + 1);
}

/// The line of [ignoreFileName] that leaves out [target] of the new file or
/// folder (ending in `/`) at [path]. Null when there is nothing of the kind, or
/// no line can say it.
String? ignorePattern(String path, IgnoreTarget target) {
  if (path.contains(RegExp(r'[\r\n]'))) return null;
  final isFolder = path.endsWith('/');
  switch (target) {
    case IgnoreTarget.file:
      return isFolder ? null : '/${_escaped(path)}';
    case IgnoreTarget.ending:
      final ending = isFolder ? null : endingOf(path);
      return ending == null ? null : '*.${_escaped(ending)}';
    case IgnoreTarget.folder:
      final folder = path.substring(0, path.lastIndexOf('/') + 1);
      return folder.isEmpty ? null : '/${_escaped(folder)}';
  }
}

/// [text] with no character left that a pattern reads as another. A `#` or `!`
/// counts only at the start of a line, where there is none of them.
String _escaped(String text) => text
    .replaceAllMapped(RegExp(r'[\\*?[]'), (m) => '\\${m[0]}')
    .replaceAllMapped(RegExp(r' +$'), (m) => r'\ ' * m[0]!.length);
