import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/github/comment_markdown.dart';

List<CommentSpan> _spans(String body) =>
    (parseComment(body).single as CommentText).spans;

void main() {
  test('a suggestion is not a code block', () {
    final blocks = parseComment(
      'Try this:\r\n\r\n```suggestion\r\nfinal x = 1;\r\n\r\n```\r\n'
      '```dart\nprint(x);\n```\n````\n```\n````',
    );

    expect((blocks[0] as CommentText).spans.single.text, 'Try this:');
    expect((blocks[1] as CommentSuggestion).code, 'final x = 1;\n');
    expect((blocks[2] as CommentCode).language, 'dart');
    expect((blocks[2] as CommentCode).code, 'print(x);');
    expect((blocks[3] as CommentCode).code, '```');
  });

  test('an unclosed fence goes on to the end', () {
    expect((parseComment('```\na\nb').single as CommentCode).code, 'a\nb');
  });

  test('styles, code and links inside a line', () {
    final spans = _spans(
      'Use `a * b`, **very _much_** or [the page](https://example.org/a_b).',
    );

    expect(spans.map((s) => s.text), [
      'Use ',
      'a * b',
      ', ',
      'very ',
      'much',
      ' or ',
      'the page',
      '.',
    ]);
    expect(spans[1].isCode, isTrue);
    expect(spans[3].isBold, isTrue);
    expect(spans[4].isBold && spans[4].isItalic, isTrue);
    expect('${spans[6].link}', 'https://example.org/a_b');
  });

  test('only web addresses are links', () {
    for (final address in [
      'javascript:alert(1)',
      'file:///C:/Windows/System32/calc.exe',
      'ms-settings:privacy',
      '../secrets',
      'https:///nowhere',
    ]) {
      expect(
        _spans('[open]($address)').every((s) => s.link == null),
        isTrue,
        reason: address,
      );
    }
    final spans = _spans('See https://example.org/x_y_z?a=1, or not.');
    expect(spans[1].text, 'https://example.org/x_y_z?a=1');
    expect(spans[2].text, ', or not.');
  });

  test('an image is a link and not a picture', () {
    final span = _spans('![A chart](https://example.org/chart.png)').single;
    expect(span.text, 'Image: A chart');
    expect('${span.link}', 'https://example.org/chart.png');
  });

  test('lists, quotes, headings and line breaks', () {
    final blocks = parseComment(
      '## Title\nfirst\nsecond\n- a\n  1. b\n> said\n> again\nanswer',
    ).cast<CommentText>();

    expect(blocks.map((b) => b.spans.single.text), [
      'Title',
      'first\nsecond',
      'a',
      'b',
      'said\nagain',
      'answer',
    ]);
    expect(blocks[0].isHeading, isTrue);
    expect(blocks.map((b) => b.marker), [null, null, '•', '1.', null, null]);
    expect(blocks[3].indent, 1);
    expect(blocks.map((b) => b.isQuote), [
      false,
      false,
      false,
      false,
      true,
      false,
    ]);
  });

  test('markup goes, code in angle brackets stays', () {
    expect(
      _spans('<!-- bot --><b>List<String></b><br>a_b_c 2 * 3 * 4').single.text,
      'List<String>\na_b_c 2 * 3 * 4',
    );
    expect(parseComment('<!-- only a note -->'), isEmpty);
    expect(parseComment(''), isEmpty);
  });

  test('a very long line stays as it was written', () {
    final long = '**${'x' * 6000}**';
    expect(_spans(long).single.text, long);
  });
}
