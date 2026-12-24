import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:gitopen/domain/diff/diff_line.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:gitopen/ui/working_copy/changes_sheet.dart';

/// A line on its way to the commit: its file, and the line, or null for the
/// file as a whole.
typedef InFlight = (String path, DiffLine? line);

/// Lets what was just taken fly over [builder]'s view, from its row to
/// [target]. It only shows what is already being written.
class FlightLayer extends StatefulWidget {
  const FlightLayer({required this.target, required this.builder, super.key});

  /// Where the lines land.
  final GlobalKey target;

  /// Is told what has not landed yet.
  final Widget Function(
    BuildContext context,
    Set<InFlight> inFlight,
    ValueChanged<TakenRows> onTaken,
  )
  builder;

  static const duration = Duration(milliseconds: 380);

  /// At most this many rows of one request.
  static const atOnce = 5;

  @override
  State<FlightLayer> createState() => _FlightLayerState();
}

class _Flight {
  _Flight(this.rows, this.carries);
  final List<({Rect from, String text, DiffLineKind kind})> rows;
  final Set<InFlight> carries;
}

class _FlightLayerState extends State<FlightLayer> {
  final List<_Flight> _flights = [];

  void _start(TakenRows taken) {
    if (AppMotion.of(context).normal == Duration.zero || taken.rows.isEmpty) {
      return;
    }
    final path = taken.file.path;
    final whole = taken.rows.first.line == null;
    final flight = _Flight(
      [
        for (final row in taken.rows.take(FlightLayer.atOnce))
          (
            from: row.rect,
            text: row.line?.line.content ?? path,
            kind: row.line?.line.kind ?? DiffLineKind.addition,
          ),
      ],
      {
        if (whole)
          (path, null)
        else
          for (final l in taken.lines) (path, l.line),
      },
    );
    setState(() => _flights.add(flight));
    unawaited(
      Future<void>.delayed(FlightLayer.duration, () {
        if (mounted) setState(() => _flights.remove(flight));
      }),
    );
  }

  @override
  Widget build(BuildContext context) => Stack(
    children: [
      Positioned.fill(
        child: widget.builder(
          context,
          {for (final flight in _flights) ...flight.carries},
          _start,
        ),
      ),
      for (final flight in _flights)
        Positioned.fill(
          key: ObjectKey(flight),
          child: IgnorePointer(
            child: ExcludeSemantics(
              child: _Flying(rows: flight.rows, target: widget.target),
            ),
          ),
        ),
    ],
  );
}

class _Flying extends StatelessWidget {
  const _Flying({required this.rows, required this.target});
  final List<({Rect from, String text, DiffLineKind kind})> rows;
  final GlobalKey target;

  static const _curve = Cubic(.3, .7, .2, 1);

  /// Up to the code of a row, past its number.
  static const _gutter = 40.0;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: FlightLayer.duration,
      curve: _curve,
      builder: (context, t, _) {
        final here = context.findRenderObject() as RenderBox?;
        final box = target.currentContext?.findRenderObject() as RenderBox?;
        if (here == null || !here.hasSize || box == null || !box.hasSize) {
          return const SizedBox.expand();
        }
        final to = here.globalToLocal(box.localToGlobal(Offset.zero));
        return Stack(
          clipBehavior: Clip.none,
          children: [
            for (final row in rows)
              if (here.globalToLocal(row.from.topLeft) case final from)
                Positioned(
                  left:
                      from.dx + _gutter + (to.dx + 14 - from.dx - _gutter) * t,
                  top: from.dy + (to.dy + box.size.height * .45 - from.dy) * t,
                  child: Opacity(
                    opacity: 1 - .1 * t,
                    child: Transform.scale(
                      scale: 1 - .14 * t,
                      alignment: Alignment.topLeft,
                      child: Container(
                        height: row.from.height,
                        constraints: BoxConstraints(
                          maxWidth: math.max(80, row.from.width - _gutter),
                        ),
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        decoration: BoxDecoration(
                          color: Color.alphaBlend(
                            row.kind == DiffLineKind.deletion
                                ? palette.removedBg
                                : palette.addedBg,
                            palette.bg1,
                          ),
                          borderRadius: AppRadii.of(context).controlRadius,
                          boxShadow: [
                            BoxShadow(
                              color: palette.shadow,
                              blurRadius: 14,
                              offset: const Offset(0, 6),
                            ),
                          ],
                        ),
                        child: Center(
                          widthFactor: 1,
                          child: Text(
                            row.text.isEmpty ? ' ' : row.text,
                            maxLines: 1,
                            softWrap: false,
                            overflow: TextOverflow.clip,
                            style: AppTypography.of(
                              context,
                            ).mono.copyWith(color: palette.fg0),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
          ],
        );
      },
    );
  }
}
