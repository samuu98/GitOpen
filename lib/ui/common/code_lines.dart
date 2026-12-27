import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:gitopen/ui/common/diff_rows.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// Sizes of numbered code lines, all of one height.
@immutable
final class CodeMetrics {
  factory CodeMetrics.of(BuildContext context) {
    final cell = DiffMetrics.of(context).cell;
    final style = AppTypography.of(
      context,
    ).mono.copyWith(color: AppPalette.of(context).fg0);
    final strut = StrutStyle(
      fontFamily: style.fontFamily,
      fontSize: style.fontSize,
      height: _lineHeight,
      forceStrutHeight: true,
    );
    final painter = TextPainter(
      text: TextSpan(text: 'M', style: style),
      textDirection: TextDirection.ltr,
      textScaler: MediaQuery.textScalerOf(context),
      strutStyle: strut,
    )..layout();
    final height = painter.height;
    painter.dispose();
    return CodeMetrics._(style, strut, height, cell);
  }

  const CodeMetrics._(this.style, this.strut, this.rowHeight, this.cell);

  static const _lineHeight = 1.6;

  /// Between the number and the sign.
  static const double gap = 10;

  final TextStyle style;
  final StrutStyle strut;
  final double rowHeight;

  /// Width of one character.
  final double cell;

  double get gutter => 5 * cell + gap;
  double get sign => 2 * cell;

  /// Where the text starts.
  double get indent => gutter + sign;

  /// Room for [cells] characters, and the caret after them.
  double widthOf(int cells) => indent + (cells + 2) * cell;
}

/// One line of code with its number. An [added] line has the sign and the
/// ground of an addition.
class CodeRow extends StatelessWidget {
  const CodeRow({
    required this.metrics,
    required this.text,
    this.number,
    this.added = false,
    this.removed = false,
    super.key,
  });

  final CodeMetrics metrics;
  final String text;
  final int? number;
  final bool added;
  final bool removed;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    Widget words(String text, Color color, [TextAlign? align]) => Text(
      text,
      textAlign: align,
      maxLines: 1,
      softWrap: false,
      overflow: TextOverflow.visible,
      style: metrics.style.copyWith(color: color),
      strutStyle: metrics.strut,
    );
    return Container(
      height: metrics.rowHeight,
      color: added ? palette.addedBg : removed ? palette.removedBg : null,
      child: Row(
        children: [
          SizedBox(
            width: metrics.gutter - CodeMetrics.gap,
            child: number == null
                ? null
                : SelectionContainer.disabled(
                    child: words('$number', palette.fg2, TextAlign.right),
                  ),
          ),
          const SizedBox(width: CodeMetrics.gap),
          SizedBox(
            width: metrics.sign,
            child: added || removed
                ? SelectionContainer.disabled(
                    child: added
                        ? words('+', palette.onAdded)
                        : words('-', palette.accentErr),
                  )
                : null,
          ),
          Expanded(
            child: words(
              text.length > longDiffLine
                  ? '${text.substring(0, longDiffLine)}…'
                  : text,
              palette.fg0,
            ),
          ),
        ],
      ),
    );
  }
}

/// Scrolls code both ways, with the two scroll bars on the edges of the view.
class CodeScroll extends StatefulWidget {
  const CodeScroll({
    required this.width,
    required this.slivers,
    this.vertical,
    super.key,
  });

  /// Width of the content.
  final double width;
  final List<Widget> slivers;
  final ScrollController? vertical;

  @override
  State<CodeScroll> createState() => _CodeScrollState();
}

class _CodeScrollState extends State<CodeScroll> {
  final _horizontal = ScrollController();
  final _ownVertical = ScrollController();

  @override
  void dispose() {
    _horizontal.dispose();
    _ownVertical.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final vertical = widget.vertical ?? _ownVertical;
    return Scrollbar(
      controller: vertical,
      notificationPredicate: (notification) => notification.depth == 1,
      child: Scrollbar(
        controller: _horizontal,
        child: ScrollConfiguration(
          behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
          child: LayoutBuilder(
            builder: (context, constraints) => SingleChildScrollView(
              controller: _horizontal,
              scrollDirection: Axis.horizontal,
              child: SizedBox(
                width: math.max(constraints.maxWidth, widget.width),
                child: CustomScrollView(
                  controller: vertical,
                  slivers: widget.slivers,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
