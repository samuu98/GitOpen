import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/domain/diff/diff_line.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:gitopen/ui/working_copy/changes_sheet.dart';
import 'package:gitopen/ui/working_copy/staging.dart';

/// Lets what was just taken fly over [builder]'s view, from its row to
/// [target]. It only shows what is already being written.
class FlightLayer extends ConsumerStatefulWidget {
  const FlightLayer({
    required this.repo,
    required this.target,
    required this.builder,
    super.key,
  });

  final RepoLocation repo;

  /// Where the lines land.
  final GlobalKey target;

  final Widget Function(
    BuildContext context,
    ValueChanged<TakenRows> onTaken,
  )
  builder;

  static const duration = Duration(milliseconds: 380);

  /// At most this many rows of one request.
  static const atOnce = 5;

  @override
  ConsumerState<FlightLayer> createState() => _FlightLayerState();
}

class _FlightLayerState extends ConsumerState<FlightLayer> {
  final List<TakenRows> _flights = [];

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addEarlyKeyEventHandler(_escape);
  }

  @override
  void dispose() {
    FocusManager.instance.removeEarlyKeyEventHandler(_escape);
    super.dispose();
  }

  KeyEventResult _escape(KeyEvent event) {
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.escape &&
        _flights.isNotEmpty) {
      setState(_flights.clear);
    }
    return KeyEventResult.ignored;
  }

  void _start(TakenRows taken) {
    if (AppMotion.of(context).normal == Duration.zero || taken.rows.isEmpty) {
      return;
    }
    setState(
      () => _flights.add((
        file: taken.file,
        rows: taken.rows.take(FlightLayer.atOnce).toList(),
      )),
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(stagingProvider(widget.repo), (_, staging) {
      if (_flights.isEmpty || staging.asked.isEmpty) return;
      setState(() {
        for (final flight in _flights) {
          final asked = staging.asked[flight.file.path];
          if (asked == null) continue;
          flight.rows.removeWhere((row) {
            final line = row.line;
            if (line == null) {
              return asked.whole != true || asked.lines.containsValue(false);
            }
            // A reread can replace the SheetLine while the copy still flies.
            final taken =
                asked.lines[line] ??
                asked.lines.entries
                    .where((e) => e.key.line == line.line)
                    .firstOrNull
                    ?.value;
            return (taken ?? asked.whole) == false;
          });
        }
        _flights.removeWhere((flight) => flight.rows.isEmpty);
      });
    });
    return Stack(
      children: [
        Positioned.fill(
          child: widget.builder(context, _start),
        ),
        for (final flight in _flights)
          Positioned.fill(
            key: ObjectKey(flight.rows),
            child: IgnorePointer(
              child: ExcludeSemantics(
                child: _Flying(
                  rows: [
                    for (final row in flight.rows)
                      (
                        from: row.rect,
                        text: row.line?.line.content ?? flight.file.path,
                        kind: row.line?.line.kind ?? DiffLineKind.addition,
                      ),
                  ],
                  target: widget.target,
                  onEnd: () => setState(() => _flights.remove(flight)),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _Flying extends StatelessWidget {
  const _Flying({
    required this.rows,
    required this.target,
    required this.onEnd,
  });
  final VoidCallback onEnd;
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
      onEnd: onEnd,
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
