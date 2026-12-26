/// A piece of a comment's text in one style.
final class CommentSpan {
  const CommentSpan(
    this.text, {
    this.isBold = false,
    this.isItalic = false,
    this.isStruck = false,
    this.isCode = false,
    this.link,
  });

  final String text;
  final bool isBold;
  final bool isItalic;
  final bool isStruck;
  final bool isCode;

  /// A web address, never anything else.
  final Uri? link;
}

/// A part of a comment, top to bottom.
sealed class CommentBlock {
  const CommentBlock();
}

final class CommentText extends CommentBlock {
  const CommentText(
    this.spans, {
    this.isHeading = false,
    this.isQuote = false,
    this.marker,
    this.indent = 0,
  });

  final List<CommentSpan> spans;
  final bool isHeading;
  final bool isQuote;

  /// In front of an item of a list.
  final String? marker;

  /// How deep the item is.
  final int indent;
}

final class CommentCode extends CommentBlock {
  const CommentCode(this.code, {this.language});

  final String code;
  final String? language;
}

/// A change proposed for the lines the comment is on.
final class CommentSuggestion extends CommentBlock {
  const CommentSuggestion(this.code);

  final String code;
}

final _fence = RegExp(r'^ {0,3}(`{3,}|~{3,})\s*([^\s`]*)[^`]*$');
final _heading = RegExp(r'^ {0,3}#{1,6}\s+(.*?)\s*#*$');
final _quote = RegExp(r'^ {0,3}> ?(.*)$');
final _item = RegExp(r'^(\s*)([-*+]|\d{1,9}[.)])\s+(.*)$');
final _comment = RegExp('<!--.*?-->', dotAll: true);

/// The tags GitHub lets through; anything else in angle brackets may be code.
final _tag = RegExp(
  '</?(?:a|b|blockquote|code|del|details|div|em|h[1-6]|hr|i|img|kbd|li|ol|p|'
  'picture|pre|s|source|span|strong|sub|summary|sup|table|tbody|td|th|thead|'
  r'tr|ul)(?:\s[^<>]*)?/?>',
  caseSensitive: false,
);
final _break = RegExp(r'<br\s*/?>', caseSensitive: false);

/// The parts of a comment. It covers what review comments use; what it does
/// not know stays as it was written. Images become links: nothing loads until
/// it is asked for.
List<CommentBlock> parseComment(String body) {
  final blocks = <CommentBlock>[];
  final paragraph = <String>[];
  var inQuote = false;
  void endText() {
    if (paragraph.isEmpty) return;
    blocks.add(CommentText(_spansOf(paragraph.join('\n')), isQuote: inQuote));
    paragraph.clear();
  }

  final lines = body.replaceAll('\r\n', '\n').split('\n');
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    if (_fence.firstMatch(line) case final open?) {
      endText();
      final fence = open[1]!;
      final code = <String>[];
      for (i++; i < lines.length; i++) {
        final end = lines[i].trim();
        if (end.length >= fence.length && end == fence[0] * end.length) break;
        code.add(lines[i]);
      }
      final language = open[2]!.toLowerCase();
      blocks.add(
        language == 'suggestion'
            ? CommentSuggestion(code.join('\n'))
            : CommentCode(
                code.join('\n'),
                language: language.isEmpty ? null : language,
              ),
      );
      continue;
    }
    if (line.trim().isEmpty) {
      endText();
    } else if (_heading.firstMatch(line) case final heading?) {
      endText();
      blocks.add(CommentText(_spansOf(heading[1]!), isHeading: true));
    } else if (_item.firstMatch(line) case final item?) {
      endText();
      final marker = item[2]!;
      blocks.add(
        CommentText(
          _spansOf(item[3]!),
          marker: marker.length == 1 ? '•' : marker,
          indent: item[1]!.length ~/ 2,
        ),
      );
    } else {
      final quote = _quote.firstMatch(line);
      if (inQuote != (quote != null)) endText();
      inQuote = quote != null;
      paragraph.add(quote?[1] ?? line);
    }
  }
  endText();
  return [
    for (final block in blocks)
      if (block is! CommentText || block.spans.isNotEmpty) block,
  ];
}

/// Longer than this, a paragraph is shown as it was written: looking for its
/// styles takes time by its length.
const _longText = 5000;

final _inline = RegExp(
  r'(?<ticks>`+)(?<code>.+?)(?<!`)\k<ticks>(?!`)'
  r'|!\[(?<alt>[^\]]*)\]\((?<image>[^()\s]+)[^()]*\)'
  r'|\[(?<label>[^\[\]]+)\]\((?<to>[^()\s]+)[^()]*\)'
  r'|<(?<auto>https?://[^<>\s]+)>'
  r'|(?<bare>https?://[^\s<>`]+)'
  r'|\*\*(?<bold>\S(?:.*?\S)?)\*\*'
  r'|~~(?<struck>\S(?:.*?\S)?)~~'
  r'|(?<![\w*])\*(?<star>[^\s*](?:[^*]*[^\s*])?)\*(?![\w*])'
  r'|(?<!\w)_(?<under>[^\s_](?:[^_]*[^\s_])?)_(?!\w)',
);

List<CommentSpan> _spansOf(String source) {
  if (source.length > _longText) return [CommentSpan(source)];
  final text = source
      .replaceAll(_comment, '')
      .replaceAll(_break, '\n')
      .replaceAll(_tag, '');
  final spans = <CommentSpan>[];
  _addSpans(spans, text.trim(), const CommentSpan(''));
  return spans;
}

void _addSpans(List<CommentSpan> spans, String text, CommentSpan style) {
  void add(String text, {bool isCode = false, Uri? link}) {
    if (text.isEmpty) return;
    spans.add(
      CommentSpan(
        text,
        isBold: style.isBold,
        isItalic: style.isItalic,
        isStruck: style.isStruck,
        isCode: isCode,
        link: link,
      ),
    );
  }

  void styled(String text, {bool b = false, bool i = false, bool s = false}) =>
      _addSpans(
        spans,
        text,
        CommentSpan(
          '',
          isBold: b || style.isBold,
          isItalic: i || style.isItalic,
          isStruck: s || style.isStruck,
        ),
      );

  var at = 0;
  for (final match in _inline.allMatches(text)) {
    // A bare address leaves out what ends the sentence around it.
    final bare = match.namedGroup('bare')?.replaceFirst(
      RegExp(r'''[.,;:!?'"*_~)\]]+$'''),
      '',
    );
    add(text.substring(at, match.start));
    at = bare == null ? match.end : match.start + bare.length;
    if (match.namedGroup('code') case final code?) {
      add(code.length > 2 ? code.trim() : code, isCode: true);
    } else if (match.namedGroup('image') case final image?) {
      final alt = match.namedGroup('alt')!;
      add('Image: ${alt.isEmpty ? image : alt}', link: _webAddress(image));
    } else if (match.namedGroup('to') case final to?) {
      add(match.namedGroup('label')!, link: _webAddress(to));
    } else if (match.namedGroup('auto') ?? bare case final address?) {
      add(address, link: _webAddress(address));
    } else if (match.namedGroup('bold') case final bold?) {
      styled(bold, b: true);
    } else if (match.namedGroup('struck') case final struck?) {
      styled(struck, s: true);
    } else {
      styled(match.namedGroup('star') ?? match.namedGroup('under')!, i: true);
    }
  }
  add(text.substring(at));
}

/// [address] when it opens a web page, and null for anything that could do
/// more: a file, a script, another app.
Uri? _webAddress(String address) {
  final uri = Uri.tryParse(address);
  return uri != null &&
          (uri.isScheme('https') || uri.isScheme('http')) &&
          uri.host.isNotEmpty
      ? uri
      : null;
}
