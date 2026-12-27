import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:gitopen/application/git/branch_preview.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/ui/commit_graph/graph_lines_painter.dart';
import 'package:gitopen/ui/commit_graph/ref_decoration.dart';
import 'package:gitopen/ui/commit_graph/stack_mark.dart';
import 'package:gitopen/ui/common/app_interactive_surface.dart';
import 'package:gitopen/ui/merge_preview/sign_drag.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// A road sign with the name of a branch or tag, in the colour of its line.
/// Local branches and tags are filled; branches on the server are outlined,
/// and where a preview would move one the outline is dashed.
class RefSign extends StatelessWidget {
  const RefSign({
    required this.decoration,
    required this.color,
    super.key,
    this.server,
    this.markCurrent = false,
    this.onTap,
    this.onDoubleTap,
    this.commit,
  });

  final RefDecoration decoration;

  /// Colour of the line the commit is on. Tags have their own.
  final Color color;

  /// The server branch to show, when this is the second sign of a local
  /// branch that is level with it.
  final String? server;

  /// Adds a tick when the current branch shares its commit with others.
  final bool markCurrent;

  /// The commit it stands on, where it can be dragged from.
  final CommitSha? commit;

  static const double _border = 1.5;

  /// Its place in a stack is said once, on the local sign.
  StackMark? get _stack => server == null ? decoration.stack : null;

  /// Room the tick and the place in a stack take from the name.
  double besideName(BuildContext context) {
    final spacing = AppSpacing.of(context);
    final scale = MediaQuery.textScalerOf(context);
    return (markCurrent ? spacing.compactIconSize + spacing.xxs : 0) +
        (_stack?.step == null ? 0 : scale.scale(20)) +
        (_stack?.isBehind ?? false ? scale.scale(26) : 0);
  }

  /// Invoked when the user single-clicks the sign.
  final VoidCallback? onTap;

  /// Invoked when the user double-clicks the sign (typically: checkout).
  final VoidCallback? onDoubleTap;

  @override
  Widget build(BuildContext context) {
    final sign = _sign(context);
    final commit = this.commit;
    if (commit == null) return sign;
    final name = server ?? decoration.name;
    return DragHandle(
      place: DragPlace(
        end: server != null || decoration.isRemote
            ? PreviewEnd.remote(name)
            : PreviewEnd.local(name),
        sha: commit,
        isCurrent: decoration.isCurrent && server == null,
        isTag: decoration.isTag,
      ),
      color: decoration.isTag ? AppPalette.of(context).accentTag : color,
      child: sign,
    );
  }

  Widget _sign(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final radius = AppRadii.of(context).signRadius;
    final line = decoration.isTag ? palette.accentTag : color;
    final outlined =
        decoration.isRemote || decoration.isForecast || server != null;
    final ink = outlined ? line : palette.onAccentCurrent;
    final ground = outlined ? palette.bg1 : line;
    final padding = EdgeInsets.fromLTRB(
      spacing.sm - _border / 2,
      // Overpass sits high in its box.
      1,
      spacing.sm - _border / 2,
      0,
    );

    final stack = _stack;
    final style = AppTypography.of(context).sign.copyWith(color: ink);
    final content = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (markCurrent) ...[
          Icon(Icons.check, size: spacing.compactIconSize, color: ink),
          SizedBox(width: spacing.xxs),
        ],
        if (stack?.step case final step?) ...[
          Text('$step', style: style),
          Container(
            width: 1,
            height: spacing.graph.signHeight / 2,
            margin: EdgeInsets.fromLTRB(5, 0, 5, spacing.xxs / 2),
            color: ink,
          ),
        ],
        Flexible(child: _SignName(server ?? decoration.name, style)),
        if (stack != null && stack.isBehind)
          Text(' ↓${stack.missing ?? ''}', style: style),
      ],
    );

    if (decoration.isForecast) {
      return Tooltip(
        message: '${decoration.name} would move here. Nothing has moved yet.',
        child: CustomPaint(
          foregroundPainter: _DashedEdge(line, radius),
          child: Container(
            height: spacing.graph.signHeight,
            // The room a border takes.
            padding: padding + const EdgeInsets.all(_border),
            decoration: BoxDecoration(color: ground, borderRadius: radius),
            child: content,
          ),
        ),
      );
    }

    final isCurrent = decoration.isCurrent && server == null;
    if (onTap == null && onDoubleTap == null) {
      return Semantics(
        label: isCurrent ? 'Current branch' : null,
        child: Container(
          height: spacing.graph.signHeight,
          padding: padding,
          decoration: BoxDecoration(
            color: ground,
            borderRadius: radius,
            border: Border.all(color: line, width: _border),
          ),
          child: content,
        ),
      );
    }
    final kind = decoration.isTag
        ? 'tag'
        : decoration.isRemote
        ? 'remote branch'
        : isCurrent
        ? 'the current branch'
        : 'branch';
    final name = '$kind ${decoration.name}';
    final action = onDoubleTap == null
        ? 'Select $name'
        : onTap == null
        ? 'Double-click to check out $name'
        : 'Select $name · double-click to check out';
    final tooltip = stack == null ? action : '$action\n${stack.words}';
    return GestureDetector(
      onDoubleTap: onDoubleTap,
      child: AppInteractiveSurface(
        // A single click never runs the double-click action (checkout).
        onTap: onTap ?? () {},
        tooltip: tooltip,
        semanticLabel: tooltip,
        alignment: null,
        height: spacing.graph.signHeight,
        padding: padding,
        borderRadius: radius,
        borderWidth: _border,
        baseColor: ground,
        hoverColor: Color.lerp(ground, outlined ? line : palette.fg0, 0.12),
        borderColor: line,
        focusColor: palette.fg0,
        child: (context, visual) => content,
      ),
    );
  }
}

/// Reuse the full name laid out by the first pass of SignsAndMessage to
/// find the two cuts. No separate text measurement on the scrolling path.
class _SignName extends StatefulWidget {
  const _SignName(this.name, this.style);

  final String name;
  final TextStyle style;

  @override
  State<_SignName> createState() => _SignNameState();
}

class _SignNameState extends State<_SignName> {
  final _label = GlobalKey();

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final name = widget.name;
      var shown = name;
      final full = _label.currentContext?.findRenderObject();
      if (full is RenderParagraph &&
          full.hasSize &&
          full.size.width > constraints.maxWidth &&
          full.text.toPlainText() == name) {
        final em = MediaQuery.textScalerOf(
          context,
        ).scale(widget.style.fontSize!);
        final half = (constraints.maxWidth - em).clamp(0, double.infinity) / 2;
        final end = full.size.width - half;
        final left = full.getPositionForOffset(Offset(half, 0));
        final right = full.getPositionForOffset(Offset(end, 0));
        var prefix = name.substring(0, left.offset);
        var suffix = name.substring(right.offset);
        // A caret rounds to the nearest edge. Keep only whole glyphs
        // inside each half, or a second ellipsis can hide the ending.
        if (full.getOffsetForCaret(left, Rect.zero).dx > half) {
          prefix = prefix.characters.skipLast(1).toString();
        }
        if (full.getOffsetForCaret(right, Rect.zero).dx < end) {
          suffix = suffix.characters.skip(1).toString();
        }
        shown = '$prefix…$suffix';
      }
      return Text(
        shown,
        key: _label,
        semanticsLabel: shown == name ? null : name,
        maxLines: 1,
        softWrap: false,
        overflow: TextOverflow.ellipsis,
        style: widget.style,
      );
    },
  );
}

/// The edge of a sign that is not there yet, dashed like the ring of a stop
/// that is not there yet.
class _DashedEdge extends CustomPainter {
  const _DashedEdge(this.color, this.radius);

  final Color color;
  final BorderRadius radius;

  @override
  void paint(Canvas canvas, Size size) => canvas.drawPath(
    GraphLinesPainter.dashes(
      Path()..addRRect(
        radius.toRRect(Offset.zero & size).deflate(RefSign._border / 2),
      ),
      GraphLinesPainter.stopDash,
      GraphLinesPainter.stopDash,
    ),
    Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = RefSign._border
      ..color = color,
  );

  @override
  bool shouldRepaint(_DashedEdge old) =>
      old.color != color || old.radius != radius;
}

/// Stands for the signs that do not fit: "+3" opens the full list.
class MoreSigns extends StatelessWidget {
  const MoreSigns({
    required this.count,
    required this.names,
    required this.onOpen,
    super.key,
  });

  final int count;

  /// The complete count, including the padding and focus border.
  static double width(BuildContext context, int count) {
    final painter = TextPainter(
      text: TextSpan(text: '+$count', style: AppTypography.of(context).sign),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    )..layout();
    final width = painter.width.ceilToDouble();
    painter.dispose();
    return width + 2 * AppSpacing.of(context).sm + 3;
  }

  /// Every name on the commit, for the tooltip.
  final List<String> names;

  /// Receives the button the list opens from.
  final void Function(BuildContext button) onOpen;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    return AppInteractiveSurface(
      onTap: () => onOpen(context),
      tooltip: names.join('\n'),
      semanticLabel: '$count more: show all branches and tags of this commit',
      alignment: null,
      height: spacing.graph.signHeight,
      hitPadding: EdgeInsets.symmetric(
        vertical: (spacing.graph.rowHeight - spacing.graph.signHeight) / 2,
      ),
      padding: EdgeInsets.fromLTRB(spacing.sm, 1, spacing.sm, 0),
      borderRadius: AppRadii.of(context).signRadius,
      baseColor: palette.bg3,
      hoverColor: palette.bg4,
      child: (context, visual) => FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(
          '+$count',
          maxLines: 1,
          style: AppTypography.of(
            context,
          ).sign.copyWith(color: visual.foreground),
        ),
      ),
    );
  }
}
