import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:gitopen/application/file_history/file_history_reader.dart';
import 'package:gitopen/domain/diff/file_diff.dart';
import 'package:gitopen/ui/common/app_icon_button.dart';
import 'package:gitopen/ui/common/diff_rows.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:intl/intl.dart' hide TextDirection;

/// The day of a version, with its year when it is another one.
String versionDay(DateTime when) {
  final day = when.toLocal();
  return DateFormat(
    day.year == DateTime.now().year ? 'd MMM' : 'd MMM y',
  ).format(day);
}

/// What a version is, in one sentence.
String describeVersion(List<FileVersion> versions, int index) {
  final version = versions[index];
  return [
    'Version ${index + 1} of ${versions.length}',
    versionDay(version.when),
    version.authorName,
    version.summary,
    if (version.previousPath case final from?) 'renamed from $from',
    if (version.change == FileChangeKind.deleted) 'file deleted',
  ].join(', ');
}

String _nameOf(String path) => path.substring(path.lastIndexOf('/') + 1);

/// The time of a file: one clip for each version, all of them in the width
/// there is, and the cursor that is dragged across them.
class VersionRuler extends StatefulWidget {
  const VersionRuler({
    required this.versions,
    required this.index,
    required this.path,
    required this.onChanged,
    required this.playing,
    required this.onPlay,
    required this.focusNode,
    required this.showFocus,
    super.key,
  });

  /// At least one, oldest first.
  final List<FileVersion> versions;

  /// The version under the cursor.
  final int index;
  final String path;
  final ValueChanged<int> onChanged;
  final bool playing;

  /// Plays or pauses. Null with a single version.
  final VoidCallback? onPlay;
  final FocusNode focusNode;

  /// Whether to mark the focus, when it is here.
  final bool showFocus;

  /// What it takes in the current text size.
  static double heightOf(BuildContext context) {
    final (:band, :dates, :clip, :track, :hint) = _heights(context);
    return band + dates + track + hint;
  }

  static ({double band, double dates, double clip, double track, double hint})
  _heights(BuildContext context) {
    final typography = AppTypography.of(context);
    final caption = DiffMetrics.heightOf(context, typography.caption);
    final meta = DiffMetrics.heightOf(context, typography.meta);
    final clip = caption * 2 + 5;
    return (
      band: meta + 16,
      dates: math.max(26, caption + 10),
      clip: clip,
      track: clip + 11,
      hint: meta + AppSpacing.of(context).xs * 2 + 1,
    );
  }

  @override
  State<VersionRuler> createState() => _VersionRulerState();
}

class _VersionRulerState extends State<VersionRuler>
    with SingleTickerProviderStateMixin {
  static const _labels = 158.0;
  static const _side = 14.0;
  static const _widestStep = 240.0;
  static const _maxTilt = 12 * math.pi / 180;

  /// Pixels a second that tilt the label all the way.
  static const _fast = 900.0;

  late final Ticker _ticker;

  /// The cursor, in versions from the start of the first one: 2.5 is the
  /// middle of the third.
  late final ValueNotifier<double> _place = ValueNotifier(widget.index + 0.5);
  final ValueNotifier<double> _tilt = ValueNotifier(0);
  double _tiltSpeed = 0;
  double _step = 1;
  bool _dragging = false;

  /// Where the cursor was in the frame before.
  late double _last = _place.value;
  Duration? _lastTick;

  double get _middle => widget.index + 0.5;

  bool get _still => AppMotion.of(context).fast == Duration.zero;

  @override
  void initState() {
    super.initState();
    _ticker = createTicker(_tick);
  }

  @override
  void didUpdateWidget(VersionRuler oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_dragging && _place.value != _middle) {
      _go(jump: !widget.playing && widget.index != oldWidget.index);
    }
  }

  @override
  void dispose() {
    _ticker.dispose();
    _place.dispose();
    _tilt.dispose();
    super.dispose();
  }

  /// Glides to the middle of the version, at once with reduced motion.
  void _go({bool jump = false}) {
    if (jump || _still) {
      _ticker.stop();
      if (!_dragging) _place.value = _middle;
      _last = _place.value;
      _tilt.value = _tiltSpeed = 0;
      return;
    }
    if (_ticker.isActive) return;
    _lastTick = null;
    unawaited(_ticker.start());
  }

  void _tick(Duration elapsed) {
    final before = _lastTick;
    _lastTick = elapsed;
    if (before == null) return;
    // A late frame must not throw the label over.
    final seconds = math.min((elapsed - before).inMicroseconds / 1e6, 0.05);
    if (seconds <= 0) return;
    if (!_dragging) {
      final left = _middle - _place.value;
      _place.value = left.abs() * _step < 0.2
          ? _middle
          : _place.value + left * (1 - math.exp(-14 * seconds));
    }
    final speed = (_place.value - _last) * _step / seconds;
    _last = _place.value;
    // Its top stays behind.
    final target = -(speed / _fast).clamp(-1, 1) * _maxTilt;
    _tiltSpeed += ((target - _tilt.value) * 220 - _tiltSpeed * 18) * seconds;
    _tilt.value = (_tilt.value + _tiltSpeed * seconds).clamp(
      -_maxTilt,
      _maxTilt,
    );
    if (speed == 0 && _tilt.value.abs() < 0.002 && _tiltSpeed.abs() < 0.02) {
      _tilt.value = _tiltSpeed = 0;
      if (!_dragging) _ticker.stop();
    }
  }

  void _drag(double x) {
    _place.value = ((x - _side) / _step).clamp(
      0,
      widget.versions.length.toDouble(),
    );
    _go();
    final index = math.min(
      _place.value.floor(),
      widget.versions.length - 1,
    );
    if (index != widget.index) widget.onChanged(index);
  }

  void _release() {
    if (!_dragging) return;
    _dragging = false;
    _go();
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    final versions = widget.versions;
    final (:band, :dates, :clip, :track, hint: foot) = VersionRuler._heights(
      context,
    );
    final hint = typography.meta.copyWith(color: palette.fg2);
    Widget label(double height, Widget child, {Color? ground}) => Container(
      height: height,
      alignment: Alignment.centerLeft,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      color: ground,
      child: child,
    );

    return ColoredBox(
      color: palette.bg2,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: _labels,
                decoration: BoxDecoration(
                  border: Border(right: BorderSide(color: palette.border)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    label(
                      band + dates,
                      AppIconButton(
                        icon: widget.playing ? Icons.pause : Icons.play_arrow,
                        tooltip: widget.playing
                            ? 'Pause the history'
                            : 'Play the history',
                        size: spacing.compactControlHeight,
                        iconSize: 18,
                        onPressed: widget.onPlay,
                      ),
                    ),
                    label(
                      track,
                      Tooltip(
                        message: widget.path,
                        child: Text(
                          _nameOf(widget.path),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: typography.meta.copyWith(
                            color: palette.fg0,
                            fontWeight: FontWeight.w600,
                            fontVariations: const [FontVariation('wght', 600)],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: SizedBox(
                  height: band + dates + track,
                  child: LayoutBuilder(
                    builder: (context, room) {
                      _step = math.min(
                        (room.maxWidth - _side * 2) / versions.length,
                        _widestStep,
                      );
                      return _time(
                        context,
                        room.maxWidth,
                        band: band,
                        dates: dates,
                        track: track,
                        clip: clip,
                      );
                    },
                  ),
                ),
              ),
            ],
          ),
          Container(
            height: foot,
            decoration: BoxDecoration(
              border: Border(top: BorderSide(color: palette.border)),
            ),
            padding: EdgeInsets.symmetric(horizontal: spacing.md),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    'Left and right arrows move one version. '
                    'Space plays the history.',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: hint,
                  ),
                ),
                SizedBox(width: spacing.lg),
                Expanded(
                  child: Text(
                    '${widget.path}, ${versions.length} '
                    '${versions.length == 1 ? 'version' : 'versions'}',
                    maxLines: 1,
                    textAlign: TextAlign.right,
                    overflow: TextOverflow.ellipsis,
                    style: hint,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _time(
    BuildContext context,
    double width, {
    required double band,
    required double dates,
    required double track,
    required double clip,
  }) {
    final palette = AppPalette.of(context);
    final typography = AppTypography.of(context);
    final style = DefaultTextStyle.of(context).style;
    final versions = widget.versions;
    final index = widget.index;
    final last = versions.length - 1;
    return Semantics(
      slider: true,
      label: 'Versions of ${widget.path}',
      value: describeVersion(versions, index),
      increasedValue: index == last
          ? null
          : describeVersion(versions, index + 1),
      decreasedValue: index == 0 ? null : describeVersion(versions, index - 1),
      onIncrease: index == last ? null : () => widget.onChanged(index + 1),
      onDecrease: index == 0 ? null : () => widget.onChanged(index - 1),
      child: Focus(
        focusNode: widget.focusNode,
        autofocus: true,
        child: MouseRegion(
          cursor: SystemMouseCursors.resizeLeftRight,
          child: Listener(
            behavior: HitTestBehavior.opaque,
            onPointerDown: (event) {
              if (event.buttons != kPrimaryButton) return;
              widget.focusNode.requestFocus();
              _dragging = true;
              _drag(event.localPosition.dx);
            },
            onPointerMove: (event) {
              if (_dragging) _drag(event.localPosition.dx);
            },
            onPointerUp: (_) => _release(),
            onPointerCancel: (_) => _release(),
            child: ExcludeSemantics(
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  Positioned.fill(
                    top: band,
                    child: RepaintBoundary(
                      child: CustomPaint(
                        painter: _ClipsPainter(
                          versions: versions,
                          index: index,
                          step: _step,
                          side: _side,
                          dates: dates,
                          clip: clip,
                          palette: palette,
                          caption: style.merge(typography.caption),
                          scaler: MediaQuery.textScalerOf(context),
                          radius: AppRadii.of(context).sign,
                        ),
                      ),
                    ),
                  ),
                  Positioned.fill(
                    top: band,
                    child: CustomPaint(
                      painter: _CursorPainter(
                        place: _place,
                        step: _step,
                        side: _side,
                        color: palette.accentCurrent,
                      ),
                    ),
                  ),
                  Positioned(
                    left: 0,
                    right: 0,
                    top: 3,
                    height: band - 6,
                    child: ListenableBuilder(
                      listenable: Listenable.merge([_place, _tilt]),
                      builder: (context, child) => CustomSingleChildLayout(
                        delegate: _AboveCursor(
                          _side + _place.value * _step,
                        ),
                        child: Transform.rotate(
                          angle: _tilt.value,
                          alignment: Alignment.bottomCenter,
                          child: child,
                        ),
                      ),
                      child: Container(
                        alignment: Alignment.center,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        decoration: BoxDecoration(
                          color: palette.accentCurrent,
                          borderRadius: AppRadii.of(context).signRadius,
                        ),
                        child: Text(
                          'Version ${index + 1} of ${versions.length}',
                          softWrap: false,
                          style: typography.meta.copyWith(
                            color: palette.onAccentCurrent,
                            fontWeight: FontWeight.w600,
                            fontVariations: const [FontVariation('wght', 600)],
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                    ),
                  ),
                  Positioned.fill(
                    top: band + dates,
                    child: ListenableBuilder(
                      listenable: widget.focusNode,
                      builder: (context, _) =>
                          widget.showFocus && widget.focusNode.hasPrimaryFocus
                          ? DecoratedBox(
                              decoration: BoxDecoration(
                                border: Border.all(
                                  color: palette.interactionFocusRing,
                                  width: 2,
                                ),
                                borderRadius: AppRadii.of(
                                  context,
                                ).controlRadius,
                              ),
                            )
                          : const SizedBox.shrink(),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Centres the label on the cursor, inside the ruler.
class _AboveCursor extends SingleChildLayoutDelegate {
  const _AboveCursor(this.x);
  final double x;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints(
        minHeight: constraints.maxHeight,
        maxHeight: constraints.maxHeight,
      );

  @override
  Offset getPositionForChild(Size size, Size childSize) => Offset(
    (x - childSize.width / 2).clamp(
      0,
      math.max(0, size.width - childSize.width),
    ),
    0,
  );

  @override
  bool shouldRelayout(_AboveCursor oldDelegate) => oldDelegate.x != x;
}

class _ClipsPainter extends CustomPainter {
  const _ClipsPainter({
    required this.versions,
    required this.index,
    required this.step,
    required this.side,
    required this.dates,
    required this.clip,
    required this.palette,
    required this.caption,
    required this.scaler,
    required this.radius,
  });

  final List<FileVersion> versions;
  final int index;
  final double step;
  final double side;

  /// Height of the row of dates.
  final double dates;
  final double clip;
  final AppPalette palette;
  final TextStyle caption;
  final TextScaler scaler;
  final double radius;

  TextPainter _text(String text, Color color, {double? width}) => TextPainter(
    text: TextSpan(
      text: text,
      style: caption.copyWith(color: color),
    ),
    textDirection: TextDirection.ltr,
    textScaler: scaler,
    maxLines: 1,
    ellipsis: width == null ? null : '…',
  )..layout(maxWidth: width ?? double.infinity);

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(
      Rect.fromLTRB(0, dates, size.width, size.height),
      Paint()..color = palette.bg3,
    );
    _paintDates(canvas, size);

    final top = dates + 5;
    final gap = step >= 24
        ? 4.0
        : step >= 4
        ? 1.0
        : 0.0;
    final ground = Color.alphaBlend(
      palette.lanePalette[1].withValues(alpha: 0.32),
      palette.bg1,
    );
    Rect rectOf(int i) => Rect.fromLTWH(
      side + i * step,
      top,
      math.max(1, step - gap),
      clip,
    );
    var painted = double.negativeInfinity;
    for (final (i, version) in versions.indexed) {
      final rect = rectOf(i);
      final deleted = version.change == FileChangeKind.deleted;
      final renamed = version.previousPath;
      // Several versions in one pixel need one stroke.
      if (rect.left < painted + 0.5 && !deleted && renamed == null) continue;
      painted = rect.left;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          rect,
          Radius.circular(math.min(radius, rect.width / 4)),
        ),
        Paint()..color = deleted ? palette.removedBg : ground,
      );
      if (rect.width >= 44) {
        final color = deleted ? palette.accentErr : palette.fg0;
        final lines = [
          version.summary,
          if (deleted)
            'Deleted here'
          else if (renamed != null)
            _nameOf(renamed) == _nameOf(version.path)
                ? 'Moved from $renamed'
                : 'Renamed from ${_nameOf(renamed)}',
        ];
        for (final (line, text) in lines.indexed) {
          _text(text, color, width: rect.width - 14)
            ..paint(
              canvas,
              rect.topLeft + Offset(7, 2 + line * (clip - 5) / 2),
            )
            ..dispose();
        }
      } else if (renamed != null || deleted) {
        // No room for words: a foot tells it apart, and the panel says it.
        canvas.drawRect(
          Rect.fromLTWH(rect.left, rect.bottom - 5, rect.width, 5),
          Paint()..color = deleted ? palette.accentErr : palette.accentWarn,
        );
      }
    }
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        rectOf(index).inflate(1),
        Radius.circular(radius),
      ),
      Paint()
        ..color = palette.fg0
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );
  }

  void _paintDates(Canvas canvas, Size size) {
    String? shown;
    var free = double.negativeInfinity;
    for (final (i, version) in versions.indexed) {
      final x = side + i * step;
      if (x < free) continue;
      final day = versionDay(version.when);
      if (day == shown) continue;
      final painter = _text(day, palette.fg2);
      if (x + 5 + painter.width <= size.width) {
        canvas.drawRect(
          Rect.fromLTWH(x, 6, 1, dates - 6),
          Paint()..color = palette.fg3,
        );
        painter.paint(canvas, Offset(x + 6, 5));
        shown = day;
        free = x + painter.width + 18;
      }
      painter.dispose();
    }
  }

  @override
  bool shouldRepaint(_ClipsPainter old) =>
      !listEquals(old.versions, versions) ||
      old.index != index ||
      old.step != step ||
      old.dates != dates ||
      old.clip != clip ||
      old.palette != palette ||
      old.caption != caption ||
      old.scaler != scaler;
}

class _CursorPainter extends CustomPainter {
  _CursorPainter({
    required this.place,
    required this.step,
    required this.side,
    required this.color,
  }) : super(repaint: place);

  final ValueListenable<double> place;
  final double step;
  final double side;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final x = side + place.value * step;
    canvas.drawPath(
      Path()
        ..addRect(Rect.fromLTRB(x - 1, 0, x + 1, size.height))
        ..addPolygon([
          Offset(x - 8, 0),
          Offset(x + 8, 0),
          Offset(x + 8, 10),
          Offset(x, 17),
          Offset(x - 8, 10),
        ], true),
      Paint()..color = color,
    );
  }

  @override
  bool shouldRepaint(_CursorPainter old) =>
      old.place != place ||
      old.step != step ||
      old.side != side ||
      old.color != color;
}
