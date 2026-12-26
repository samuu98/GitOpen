import 'package:flutter/material.dart';

/// Measures of the metro map in History: one set per density.
enum GraphMetrics {
  comfortable(
    rowHeight: 42,
    laneGap: 42,
    lanePad: 34,
    laneTail: 30,
    lineWidth: 4,
    stopRadius: 6.5,
    stopStroke: 3.5,
    headRadius: 9,
    headStroke: 5,
    signHeight: 24,
  ),
  compact(
    rowHeight: 28,
    laneGap: 24,
    lanePad: 20,
    laneTail: 18,
    lineWidth: 3,
    stopRadius: 4.5,
    stopStroke: 2.5,
    headRadius: 6.5,
    headStroke: 3.5,
    signHeight: 20,
  );

  const GraphMetrics({
    required this.rowHeight,
    required this.laneGap,
    required this.lanePad,
    required this.laneTail,
    required this.lineWidth,
    required this.stopRadius,
    required this.stopStroke,
    required this.headRadius,
    required this.headStroke,
    required this.signHeight,
  });

  final double rowHeight;

  /// Distance between two parallel lines.
  final double laneGap;

  /// From the left edge to the centre of the first line.
  final double lanePad;

  /// From the centre of the last line to the signs and the message.
  final double laneTail;
  final double lineWidth;
  final double stopRadius;
  final double stopStroke;
  final double headRadius;
  final double headStroke;
  final double signHeight;
}

@immutable
final class AppSpacing extends ThemeExtension<AppSpacing> {
  const AppSpacing({
    required this.xxs,
    required this.xs,
    required this.sm,
    required this.md,
    required this.lg,
    required this.xl,
    required this.xxl,
    this.compactControlHeight = 28,
    this.regularControlHeight = 38,
    this.graph = GraphMetrics.comfortable,
    this.listRowHeight = 30,
    this.menuRowHeight = 30,
    this.statusIconSize = 11,
    this.compactIconSize = 13,
    this.regularIconSize = 14,
    this.panelIconSize = 34,
    this.detailIndicatorSize = 20,
  });

  const factory AppSpacing.desktop() = AppSpacing._desktop;

  const AppSpacing._desktop()
    : xxs = 4,
      xs = 6,
      sm = 8,
      md = 12,
      lg = 16,
      xl = 24,
      xxl = 32,
      compactControlHeight = 28,
      regularControlHeight = 38,
      graph = GraphMetrics.comfortable,
      listRowHeight = 30,
      menuRowHeight = 30,
      statusIconSize = 11,
      compactIconSize = 13,
      regularIconSize = 14,
      panelIconSize = 34,
      detailIndicatorSize = 20;

  final double xxs;
  final double xs;
  final double sm;
  final double md;
  final double lg;
  final double xl;
  final double xxl;
  final double compactControlHeight;
  final double regularControlHeight;
  final GraphMetrics graph;
  final double listRowHeight;
  final double menuRowHeight;
  final double statusIconSize;
  final double compactIconSize;
  final double regularIconSize;
  final double panelIconSize;
  final double detailIndicatorSize;

  EdgeInsets get panel => EdgeInsets.all(md);
  EdgeInsets get row => EdgeInsets.symmetric(horizontal: md, vertical: sm);
  EdgeInsets get compactRow => EdgeInsets.symmetric(
    horizontal: sm,
    vertical: xxs,
  );

  @override
  AppSpacing copyWith({
    double? xxs,
    double? xs,
    double? sm,
    double? md,
    double? lg,
    double? xl,
    double? xxl,
    double? compactControlHeight,
    double? regularControlHeight,
    GraphMetrics? graph,
    double? listRowHeight,
    double? menuRowHeight,
    double? statusIconSize,
    double? compactIconSize,
    double? regularIconSize,
    double? panelIconSize,
    double? detailIndicatorSize,
  }) {
    return AppSpacing(
      xxs: xxs ?? this.xxs,
      xs: xs ?? this.xs,
      sm: sm ?? this.sm,
      md: md ?? this.md,
      lg: lg ?? this.lg,
      xl: xl ?? this.xl,
      xxl: xxl ?? this.xxl,
      compactControlHeight: compactControlHeight ?? this.compactControlHeight,
      regularControlHeight: regularControlHeight ?? this.regularControlHeight,
      graph: graph ?? this.graph,
      listRowHeight: listRowHeight ?? this.listRowHeight,
      menuRowHeight: menuRowHeight ?? this.menuRowHeight,
      statusIconSize: statusIconSize ?? this.statusIconSize,
      compactIconSize: compactIconSize ?? this.compactIconSize,
      regularIconSize: regularIconSize ?? this.regularIconSize,
      panelIconSize: panelIconSize ?? this.panelIconSize,
      detailIndicatorSize: detailIndicatorSize ?? this.detailIndicatorSize,
    );
  }

  @override
  AppSpacing lerp(ThemeExtension<AppSpacing>? other, double t) {
    if (other is! AppSpacing) return this;
    return AppSpacing(
      xxs: _lerpDouble(xxs, other.xxs, t),
      xs: _lerpDouble(xs, other.xs, t),
      sm: _lerpDouble(sm, other.sm, t),
      md: _lerpDouble(md, other.md, t),
      lg: _lerpDouble(lg, other.lg, t),
      xl: _lerpDouble(xl, other.xl, t),
      xxl: _lerpDouble(xxl, other.xxl, t),
      compactControlHeight: _lerpDouble(
        compactControlHeight,
        other.compactControlHeight,
        t,
      ),
      regularControlHeight: _lerpDouble(
        regularControlHeight,
        other.regularControlHeight,
        t,
      ),
      graph: t < 0.5 ? graph : other.graph,
      listRowHeight: _lerpDouble(listRowHeight, other.listRowHeight, t),
      menuRowHeight: _lerpDouble(menuRowHeight, other.menuRowHeight, t),
      statusIconSize: _lerpDouble(statusIconSize, other.statusIconSize, t),
      compactIconSize: _lerpDouble(compactIconSize, other.compactIconSize, t),
      regularIconSize: _lerpDouble(regularIconSize, other.regularIconSize, t),
      panelIconSize: _lerpDouble(panelIconSize, other.panelIconSize, t),
      detailIndicatorSize: _lerpDouble(
        detailIndicatorSize,
        other.detailIndicatorSize,
        t,
      ),
    );
  }

  static AppSpacing of(BuildContext context) =>
      Theme.of(context).extension<AppSpacing>() ?? _defaultSpacing;
}

@immutable
final class AppRadii extends ThemeExtension<AppRadii> {
  const AppRadii({
    required this.control,
    required this.row,
    required this.panel,
    required this.dialog,
    required this.sign,
  });

  const factory AppRadii.desktop() = AppRadii._desktop;

  const AppRadii._desktop()
    : control = 4,
      row = 4,
      panel = 6,
      dialog = 6,
      sign = 3;

  final double control;
  final double row;
  final double panel;
  final double dialog;
  final double sign;

  BorderRadius get controlRadius => BorderRadius.circular(control);
  BorderRadius get rowRadius => BorderRadius.circular(row);
  BorderRadius get panelRadius => BorderRadius.circular(panel);
  BorderRadius get dialogRadius => BorderRadius.circular(dialog);
  BorderRadius get signRadius => BorderRadius.circular(sign);

  @override
  AppRadii copyWith({
    double? control,
    double? row,
    double? panel,
    double? dialog,
    double? sign,
  }) {
    return AppRadii(
      control: control ?? this.control,
      row: row ?? this.row,
      panel: panel ?? this.panel,
      dialog: dialog ?? this.dialog,
      sign: sign ?? this.sign,
    );
  }

  @override
  AppRadii lerp(ThemeExtension<AppRadii>? other, double t) {
    if (other is! AppRadii) return this;
    return AppRadii(
      control: _lerpDouble(control, other.control, t),
      row: _lerpDouble(row, other.row, t),
      panel: _lerpDouble(panel, other.panel, t),
      dialog: _lerpDouble(dialog, other.dialog, t),
      sign: _lerpDouble(sign, other.sign, t),
    );
  }

  static AppRadii of(BuildContext context) =>
      Theme.of(context).extension<AppRadii>() ?? _defaultRadii;
}

@immutable
final class AppTypography extends ThemeExtension<AppTypography> {
  const AppTypography({
    required this.caption,
    required this.captionStrong,
    required this.meta,
    required this.body,
    required this.bodyStrong,
    required this.message,
    required this.sign,
    required this.title,
    required this.pageTitle,
    required this.mono,
    required this.monoSmall,
  });

  const factory AppTypography.desktop() = AppTypography._desktop;

  const AppTypography._desktop()
    : caption = const TextStyle(
        fontFamily: family,
        fontSize: 11.5,
      ),
      captionStrong = const TextStyle(
        fontFamily: family,
        fontSize: 11.5,
        fontWeight: FontWeight.w600,
        fontVariations: [FontVariation('wght', 600)],
      ),
      meta = const TextStyle(
        fontFamily: family,
        fontSize: 12,
      ),
      body = const TextStyle(
        fontFamily: family,
        fontSize: 13,
      ),
      bodyStrong = const TextStyle(
        fontFamily: family,
        fontSize: 13,
        fontWeight: FontWeight.w600,
        fontVariations: [FontVariation('wght', 600)],
      ),
      message = const TextStyle(
        fontFamily: family,
        fontSize: 14,
      ),
      sign = const TextStyle(
        fontFamily: family,
        fontSize: 12.5,
        fontWeight: FontWeight.w700,
        fontVariations: [FontVariation('wght', 700)],
      ),
      title = const TextStyle(
        fontFamily: family,
        fontSize: 16,
        fontWeight: FontWeight.w700,
        fontVariations: [FontVariation('wght', 700)],
      ),
      pageTitle = const TextStyle(
        fontFamily: family,
        fontSize: 22,
        fontWeight: FontWeight.w700,
        fontVariations: [FontVariation('wght', 700)],
      ),
      mono = const TextStyle(
        fontSize: 12.5,
        fontFamily: monoFamily,
        fontFeatures: _noLigatures,
      ),
      monoSmall = const TextStyle(
        fontSize: 12,
        fontFamily: monoFamily,
        fontFeatures: _noLigatures,
      );

  /// Takes out the letter spacing Material adds for Roboto.
  static const spacing = TextTheme(
    bodyLarge: _unspaced,
    bodyMedium: _unspaced,
    bodySmall: _unspaced,
    labelLarge: _unspaced,
    labelMedium: _unspaced,
    labelSmall: _unspaced,
    titleMedium: _unspaced,
    titleSmall: _unspaced,
  );
  static const _unspaced = TextStyle(letterSpacing: 0);

  /// The interface family, also set on the theme for text without a role; a
  /// role names it because some Material widgets do not merge their style.
  ///
  /// Both families are bundled variable fonts: a role heavier than 400 names
  /// its `wght` too, and a text at 400 names neither, so a heavier child style
  /// is never held back.
  static const family = 'Overpass';

  /// Code, commit ids and commands only.
  static const monoFamily = 'Overpass Mono';

  static const _noLigatures = [
    FontFeature.disable('liga'),
    FontFeature.disable('calt'),
  ];

  /// Badges.
  final TextStyle caption;

  /// Badges that must stand out.
  final TextStyle captionStrong;

  /// Foot, dates and other data about the content.
  final TextStyle meta;

  /// Interface text.
  final TextStyle body;

  /// Emphasis inside interface text.
  final TextStyle bodyStrong;

  /// Commit messages in History.
  final TextStyle message;

  /// Branch and tag signs.
  final TextStyle sign;

  /// Titles of panels and dialogs.
  final TextStyle title;

  /// Titles of whole pages.
  final TextStyle pageTitle;

  /// Code and commands.
  final TextStyle mono;

  /// Commit ids and line numbers.
  final TextStyle monoSmall;

  @override
  AppTypography copyWith({
    TextStyle? caption,
    TextStyle? captionStrong,
    TextStyle? meta,
    TextStyle? body,
    TextStyle? bodyStrong,
    TextStyle? message,
    TextStyle? sign,
    TextStyle? title,
    TextStyle? pageTitle,
    TextStyle? mono,
    TextStyle? monoSmall,
  }) {
    return AppTypography(
      caption: caption ?? this.caption,
      captionStrong: captionStrong ?? this.captionStrong,
      meta: meta ?? this.meta,
      body: body ?? this.body,
      bodyStrong: bodyStrong ?? this.bodyStrong,
      message: message ?? this.message,
      sign: sign ?? this.sign,
      title: title ?? this.title,
      pageTitle: pageTitle ?? this.pageTitle,
      mono: mono ?? this.mono,
      monoSmall: monoSmall ?? this.monoSmall,
    );
  }

  @override
  AppTypography lerp(ThemeExtension<AppTypography>? other, double t) {
    if (other is! AppTypography) return this;
    return AppTypography(
      caption: TextStyle.lerp(caption, other.caption, t)!,
      captionStrong: TextStyle.lerp(captionStrong, other.captionStrong, t)!,
      meta: TextStyle.lerp(meta, other.meta, t)!,
      body: TextStyle.lerp(body, other.body, t)!,
      bodyStrong: TextStyle.lerp(bodyStrong, other.bodyStrong, t)!,
      message: TextStyle.lerp(message, other.message, t)!,
      sign: TextStyle.lerp(sign, other.sign, t)!,
      title: TextStyle.lerp(title, other.title, t)!,
      pageTitle: TextStyle.lerp(pageTitle, other.pageTitle, t)!,
      mono: TextStyle.lerp(mono, other.mono, t)!,
      monoSmall: TextStyle.lerp(monoSmall, other.monoSmall, t)!,
    );
  }

  static AppTypography of(BuildContext context) =>
      Theme.of(context).extension<AppTypography>() ?? _defaultTypography;
}

@immutable
final class AppMotion extends ThemeExtension<AppMotion> {
  const AppMotion({
    required this.fast,
    required this.normal,
    required this.rearrange,
    required this.cycle,
    required this.curve,
    required this.rearrangeCurve,
    required this.indicatorDelay,
    required this.indicatorMinimum,
    this.hold = const Duration(milliseconds: 900),
  });

  const factory AppMotion.standard() = AppMotion._standard;

  const AppMotion._standard()
    : fast = const Duration(milliseconds: 120),
      normal = const Duration(milliseconds: 200),
      rearrange = const Duration(milliseconds: 460),
      cycle = const Duration(milliseconds: 900),
      curve = const Cubic(0.2, 0.8, 0.2, 1),
      rearrangeCurve = Curves.easeOutQuart,
      indicatorDelay = const Duration(milliseconds: 150),
      indicatorMinimum = const Duration(milliseconds: 400),
      hold = const Duration(milliseconds: 900);

  /// Feedback on hover, press and focus.
  final Duration fast;

  /// Panels and cards.
  final Duration normal;

  /// Lines and stops sliding to a new place.
  final Duration rearrange;

  /// The single drawing at startup, and the final beat of a landing.
  Duration get startup => normal + fast;

  Curve get closeDashes {
    if (rearrange <= fast) return curve;
    // Use seconds, as the animation controller does at the interval boundary.
    double seconds(Duration d) =>
        d.inMicroseconds / Duration.microsecondsPerSecond;
    return Interval(
      seconds(rearrange - fast) / seconds(rearrange),
      1,
      curve: curve,
    );
  }

  /// One turn of a repeated movement: the branch of the app mark drawing
  /// itself, the breathing of a loading list.
  final Duration cycle;
  final Curve curve;
  final Curve rearrangeCurve;

  /// How long an action may run before its pending indicator appears. Anything
  /// that finishes sooner shows nothing at all instead of flashing a spinner.
  final Duration indicatorDelay;

  /// How long a pending indicator stays once it is shown, so a fast refresh
  /// cannot make it blink out the frame after it appeared.
  final Duration indicatorMinimum;

  /// How long a button that asks to be held must be.
  final Duration hold;

  @override
  AppMotion copyWith({
    Duration? fast,
    Duration? normal,
    Duration? rearrange,
    Duration? cycle,
    Curve? curve,
    Curve? rearrangeCurve,
    Duration? indicatorDelay,
    Duration? indicatorMinimum,
    Duration? hold,
  }) {
    return AppMotion(
      fast: fast ?? this.fast,
      normal: normal ?? this.normal,
      rearrange: rearrange ?? this.rearrange,
      cycle: cycle ?? this.cycle,
      curve: curve ?? this.curve,
      rearrangeCurve: rearrangeCurve ?? this.rearrangeCurve,
      indicatorDelay: indicatorDelay ?? this.indicatorDelay,
      indicatorMinimum: indicatorMinimum ?? this.indicatorMinimum,
      hold: hold ?? this.hold,
    );
  }

  @override
  AppMotion lerp(ThemeExtension<AppMotion>? other, double t) {
    if (other is! AppMotion) return this;
    return AppMotion(
      fast: _lerpDuration(fast, other.fast, t),
      normal: _lerpDuration(normal, other.normal, t),
      rearrange: _lerpDuration(rearrange, other.rearrange, t),
      cycle: _lerpDuration(cycle, other.cycle, t),
      curve: t < 0.5 ? curve : other.curve,
      rearrangeCurve: t < 0.5 ? rearrangeCurve : other.rearrangeCurve,
      indicatorDelay: _lerpDuration(
        indicatorDelay,
        other.indicatorDelay,
        t,
      ),
      indicatorMinimum: _lerpDuration(
        indicatorMinimum,
        other.indicatorMinimum,
        t,
      ),
      hold: _lerpDuration(hold, other.hold, t),
    );
  }

  /// The one place that decides on reduced motion. `MediaQuery` carries the
  /// system setting, and the app root adds the app's own; when either is on,
  /// every movement takes no time. The indicator waits are not movement.
  static AppMotion of(BuildContext context) {
    final motion = Theme.of(context).extension<AppMotion>() ?? _defaultMotion;
    if (!(MediaQuery.maybeDisableAnimationsOf(context) ?? false)) return motion;
    return motion.copyWith(
      fast: Duration.zero,
      normal: Duration.zero,
      rearrange: Duration.zero,
      cycle: Duration.zero,
      hold: Duration.zero,
    );
  }
}

/// Canonical desktop defaults, used by the `of(context)` accessors when a
/// theme has not registered the extension (e.g. lightweight widget tests).
const AppSpacing _defaultSpacing = AppSpacing.desktop();
const AppRadii _defaultRadii = AppRadii.desktop();
const AppTypography _defaultTypography = AppTypography.desktop();
const AppMotion _defaultMotion = AppMotion.standard();

double _lerpDouble(double a, double b, double t) => a + (b - a) * t;

Duration _lerpDuration(Duration a, Duration b, double t) {
  return Duration(
    microseconds: _lerpDouble(
      a.inMicroseconds.toDouble(),
      b.inMicroseconds.toDouble(),
      t,
    ).round(),
  );
}
