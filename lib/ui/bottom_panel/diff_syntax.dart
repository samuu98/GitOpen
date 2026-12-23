import 'package:flutter/material.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:highlight/highlight.dart' show Node, highlight;

/// Syntax-highlighting helpers for the diff views.
///
/// Everything here is additive and defensive: when a language is unknown or
/// the highlighter throws, callers receive a single plain [TextSpan] that
/// renders identically to the previous plain-monospace behaviour.

/// Maps a file [path] to a `highlight` package language id, or `null` when the
/// extension is unknown (in which case callers fall back to plain text).
///
/// Detection is purely extension-based and case-insensitive. Files without a
/// real extension (including dotfiles such as `.gitignore`) return `null`.
String? languageForPath(String path) {
  if (path.isEmpty) return null;

  // Take the segment after the last path separator (handles both / and \).
  var name = path;
  final slash = name.lastIndexOf('/');
  final backslash = name.lastIndexOf(r'\');
  final sep = slash > backslash ? slash : backslash;
  if (sep >= 0) name = name.substring(sep + 1);

  final dot = name.lastIndexOf('.');
  // No dot, or a leading dot only (dotfile with no further extension).
  if (dot <= 0) return null;

  final ext = name.substring(dot + 1).toLowerCase();
  return _extensionToLanguage[ext];
}

/// Extension (lower-case, without the dot) → `highlight` language id.
const Map<String, String> _extensionToLanguage = {
  'dart': 'dart',
  'yaml': 'yaml',
  'yml': 'yaml',
  'json': 'json',
  'js': 'javascript',
  'mjs': 'javascript',
  'cjs': 'javascript',
  'jsx': 'javascript',
  'ts': 'typescript',
  'tsx': 'typescript',
  'py': 'python',
  'pyw': 'python',
  'java': 'java',
  'c': 'c',
  'h': 'c',
  'cpp': 'cpp',
  'cc': 'cpp',
  'cxx': 'cpp',
  'hpp': 'cpp',
  'hh': 'cpp',
  'cs': 'cs',
  'go': 'go',
  'rs': 'rust',
  'sh': 'bash',
  'bash': 'bash',
  'zsh': 'bash',
  'html': 'xml',
  'htm': 'xml',
  'xhtml': 'xml',
  'xml': 'xml',
  'svg': 'xml',
  'css': 'css',
  'scss': 'scss',
  'less': 'less',
  'md': 'markdown',
  'markdown': 'markdown',
  'kt': 'kotlin',
  'kts': 'kotlin',
  'swift': 'swift',
  'rb': 'ruby',
  'php': 'php',
  'sql': 'sql',
  'go_mod': 'go',
  'lua': 'lua',
  'pl': 'perl',
  'pm': 'perl',
  'r': 'r',
  'scala': 'scala',
  'groovy': 'groovy',
  'gradle': 'groovy',
  'vue': 'vue',
  'ini': 'ini',
  'toml': 'ini',
  'dockerfile': 'dockerfile',
  'makefile': 'makefile',
  'mk': 'makefile',
  'ps1': 'powershell',
  'psm1': 'powershell',
  'bat': 'dos',
  'cmd': 'dos',
  'm': 'objectivec',
  'mm': 'objectivec',
  'ex': 'elixir',
  'exs': 'elixir',
  'erl': 'erlang',
  'hs': 'haskell',
  'clj': 'clojure',
  'cljs': 'clojure',
  'fs': 'fsharp',
  'fsx': 'fsharp',
  'jl': 'julia',
  'tex': 'tex',
};

/// The colour of a `highlight` className in the current theme, or null when the
/// token keeps the colour around it.
Color? _tokenColor(AppSyntaxColors colors, String? className) =>
    switch (className) {
      'keyword' ||
      'literal' ||
      'meta-keyword' ||
      'name' ||
      'variable.language' ||
      'link' => colors.keyword,
      'type' || 'class' || 'built_in' || 'builtin-name' => colors.type,
      'title' ||
      'title.function' ||
      'function' ||
      'section' ||
      'selector-tag' ||
      'selector-id' ||
      'selector-class' ||
      'selector-attr' ||
      'selector-pseudo' ||
      'bullet' => colors.function,
      'string' ||
      'meta-string' ||
      'emphasis' ||
      'strong' ||
      'regexp' ||
      'deletion' => colors.string,
      'number' || 'addition' || 'symbol' => colors.number,
      'meta' ||
      'attr' ||
      'attribute' ||
      'variable' ||
      'template-variable' ||
      'params' ||
      'property' => colors.property,
      'comment' || 'doctag' || 'quote' || 'tag' => colors.comment,
      _ => null,
    };

typedef _SpansKey = (String code, String language, Color, AppSyntaxColors);

/// Spans of the lines shown last, most recent at the end.
final Map<_SpansKey, List<TextSpan>> _spans = {};
const int _spansKept = 5000;

/// Builds the [TextSpan]s for a single diff line of source [code], once for
/// each line, language and theme while the line is in use.
///
/// When [language] is `null`, unrecognised, or the highlighter throws, a
/// single plain [TextSpan] using [baseColor] is returned so rendering is
/// byte-for-byte identical to the previous plain-monospace output. The
/// concatenation of every returned span's text always equals [code].
List<TextSpan> buildHighlightedSpans(
  String code,
  String? language, {
  required Color baseColor,
  required AppSyntaxColors colors,
}) {
  if (language == null || code.isEmpty) {
    return [
      TextSpan(
        text: code,
        style: TextStyle(color: baseColor),
      ),
    ];
  }
  final key = (code, language, baseColor, colors);
  final spans = _spans.remove(key) ??
      _highlight(code, language, baseColor: baseColor, colors: colors);
  if (_spans.length >= _spansKept) _spans.remove(_spans.keys.first);
  return _spans[key] = spans;
}

List<TextSpan> _highlight(
  String code,
  String language, {
  required Color baseColor,
  required AppSyntaxColors colors,
}) {
  try {
    final result = highlight.parse(code, language: language);
    final nodes = result.nodes;
    if (nodes == null || nodes.isEmpty) {
      return [
        TextSpan(
          text: code,
          style: TextStyle(color: baseColor),
        ),
      ];
    }

    final spans = <TextSpan>[];
    for (final node in nodes) {
      _appendNode(node, baseColor, colors, spans);
    }
    if (spans.isEmpty) {
      return [
        TextSpan(
          text: code,
          style: TextStyle(color: baseColor),
        ),
      ];
    }
    return spans;
  } on Object catch (_) {
    // Highlighter failed (unknown language id, parser edge case, …) — keep
    // the existing plain rendering rather than dropping the line.
    return [
      TextSpan(
        text: code,
        style: TextStyle(color: baseColor),
      ),
    ];
  }
}

/// Recursively flattens a highlight [node] into flat [TextSpan]s, resolving
/// each leaf's colour from its (or its ancestors') className.
void _appendNode(
  Node node,
  Color baseColor,
  AppSyntaxColors colors,
  List<TextSpan> out,
) {
  final color = _tokenColor(colors, node.className) ?? baseColor;

  final value = node.value;
  if (value != null && value.isNotEmpty) {
    out.add(
      TextSpan(
        text: value,
        style: TextStyle(color: color),
      ),
    );
  }

  final children = node.children;
  if (children != null) {
    for (final child in children) {
      // A child without its own className inherits this node's colour.
      _appendNode(child, color, colors, out);
    }
  }
}
