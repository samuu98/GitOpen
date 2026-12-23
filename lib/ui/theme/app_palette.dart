import 'package:flutter/material.dart';

/// One colour per kind of token in source code.
@immutable
final class AppSyntaxColors {
  const AppSyntaxColors({
    required this.keyword,
    required this.type,
    required this.function,
    required this.string,
    required this.number,
    required this.property,
    required this.comment,
  });

  final Color keyword;
  final Color type;
  final Color function;
  final Color string;
  final Color number;
  final Color property;
  final Color comment;
}

@immutable
final class AppPalette extends ThemeExtension<AppPalette> {
  const AppPalette({
    required this.bg1,
    required this.bg2,
    required this.bg3,
    required this.bg4,
    required this.bg5,
    required this.bgAccent,
    required this.border,
    required this.borderStrong,
    required this.fg0,
    required this.fg2,
    required this.fg3,
    required this.accentCurrent,
    required this.onAccentCurrent,
    required this.accentTag,
    required this.accentRemote,
    required this.onAccentRemote,
    required this.accentWarn,
    required this.accentErr,
    required this.onAccentErr,
    required this.interactionHover,
    required this.interactionPressed,
    required this.interactionFocusRing,
    required this.interactionDisabledForeground,
    required this.interactionDisabledOpacity,
    required this.interactionSelectedHover,
    required this.scrim,
    required this.shadow,
    required this.lanePalette,
    required this.addedBg,
    required this.onAdded,
    required this.removedBg,
    required this.warnBg,
    required this.syntax,
  });

  factory AppPalette.dark() => const AppPalette(
    bg1: Color(0xFF1D2223),
    bg2: Color(0xFF262D2E),
    bg3: Color(0xFF343D3E),
    bg4: Color(0xFF3C4647),
    bg5: Color(0xFF475354),
    bgAccent: Color(0xFF25433F),
    border: Color(0xFF384243),
    borderStrong: Color(0xFF4B5859),
    fg0: Color(0xFFEAF0EE),
    fg2: Color(0xFFA9B6B3),
    fg3: Color(0xFF80908C),
    accentCurrent: Color(0xFF55D6BE),
    onAccentCurrent: Color(0xFF10201D),
    accentTag: Color(0xFFE0C46F),
    accentRemote: Color(0xFF7FA9FF),
    onAccentRemote: Color(0xFF10201D),
    accentWarn: Color(0xFFFFD07A),
    accentErr: Color(0xFFFFA294),
    onAccentErr: Color(0xFF10201D),
    addedBg: Color(0xFF1D3B33),
    onAdded: Color(0xFF7FE0B8),
    removedBg: Color(0xFF472A28),
    warnBg: Color(0xFF443718),
    interactionHover: Color(0xFF343D3E),
    interactionPressed: Color(0xFF475354),
    interactionFocusRing: Color(0xFF7FA9FF),
    interactionDisabledForeground: Color(0xFF80908C),
    interactionDisabledOpacity: 0.45,
    interactionSelectedHover: Color(0xFF2A4A45),
    scrim: Color(0x66000000),
    shadow: Color(0x80000000),
    lanePalette: [
      Color(0xFF55D6BE),
      Color(0xFF7FA9FF),
      Color(0xFFFF8D6E),
      Color(0xFFE58CC4),
      Color(0xFFE0C46F),
      Color(0xFFB49CFF),
      Color(0xFFA8D468),
      Color(0xFFFF6685),
    ],
    syntax: AppSyntaxColors(
      keyword: Color(0xFF7FA9FF),
      type: Color(0xFF55D6BE),
      function: Color(0xFFE0C46F),
      string: Color(0xFFFFA294),
      number: Color(0xFFE58CC4),
      property: Color(0xFF9CC9E8),
      comment: Color(0xFFA9B6B3),
    ),
  );

  factory AppPalette.light() => const AppPalette(
    bg1: Color(0xFFFFFFFF),
    bg2: Color(0xFFEDF1F0),
    bg3: Color(0xFFDDE4E2),
    bg4: Color(0xFFD0D9D7),
    bg5: Color(0xFFC2CDCA),
    bgAccent: Color(0xFFD5EFE8),
    border: Color(0xFFD3DBD9),
    borderStrong: Color(0xFFB4C0BD),
    fg0: Color(0xFF14211F),
    fg2: Color(0xFF4C5D5A),
    fg3: Color(0xFF74837F),
    accentCurrent: Color(0xFF0A7E68),
    onAccentCurrent: Color(0xFFFFFFFF),
    accentTag: Color(0xFF8A6A00),
    accentRemote: Color(0xFF2C62C9),
    onAccentRemote: Color(0xFFFFFFFF),
    accentWarn: Color(0xFF9A5A00),
    accentErr: Color(0xFFA8321F),
    onAccentErr: Color(0xFFFFFFFF),
    addedBg: Color(0xFFDCF3E8),
    onAdded: Color(0xFF08694F),
    removedBg: Color(0xFFFBE3DF),
    warnBg: Color(0xFFFBECC9),
    interactionHover: Color(0xFFDDE4E2),
    interactionPressed: Color(0xFFC2CDCA),
    interactionFocusRing: Color(0xFF2C62C9),
    interactionDisabledForeground: Color(0xFF74837F),
    interactionDisabledOpacity: 0.45,
    interactionSelectedHover: Color(0xFFCBE9E1),
    scrim: Color(0x4D14211F),
    shadow: Color(0x3314211F),
    lanePalette: [
      Color(0xFF0A7E68),
      Color(0xFF2C62C9),
      Color(0xFFC4482B),
      Color(0xFFA3417F),
      Color(0xFF8A6A00),
      Color(0xFF5B4FA8),
      Color(0xFF4A7A12),
      Color(0xFF741C28),
    ],
    syntax: AppSyntaxColors(
      keyword: Color(0xFF2656B5),
      type: Color(0xFF08694F),
      function: Color(0xFF7A5C00),
      string: Color(0xFFA8321F),
      number: Color(0xFF8F3570),
      property: Color(0xFF1F5F7A),
      comment: Color(0xFF4C5D5A),
    ),
  );

  /// Surface: graph and content.
  final Color bg1;

  /// Chrome: bars, rail, sidebar, open panels, menus.
  final Color bg2;

  /// Control: buttons, fields, segmented tracks.
  final Color bg3;

  /// Control under the pointer.
  final Color bg4;

  /// Control pressed.
  final Color bg5;

  /// Selection.
  final Color bgAccent;
  final Color border;
  final Color borderStrong;

  /// Text 1.
  final Color fg0;

  /// Text 2: the quietest text a user must still read.
  final Color fg2;

  /// Text 3, below 4.5:1: icons, disabled and decorative marks only.
  final Color fg3;

  /// Action. As text it needs [bg1]; on any other ground use [onAdded].
  final Color accentCurrent;
  final Color onAccentCurrent;

  /// Line 4: tags.
  final Color accentTag;

  /// Line 1: links and what lives on the server.
  final Color accentRemote;
  final Color onAccentRemote;

  /// Text and icons on [warnBg], and warnings elsewhere.
  final Color accentWarn;

  /// Text on [removedBg], and errors elsewhere.
  final Color accentErr;
  final Color onAccentErr;
  final Color interactionHover;
  final Color interactionPressed;
  final Color interactionFocusRing;
  final Color interactionDisabledForeground;
  final double interactionDisabledOpacity;
  final Color interactionSelectedHover;

  /// Dim laid over the app behind a modal/blocking surface.
  final Color scrim;

  /// Drop shadow for surfaces that float above the shell (toasts, menus).
  final Color shadow;

  /// Metro lines 0 to 7, used in turn. Neighbours stay apart for colour-blind
  /// users, and each one carries [onAccentCurrent] as sign text.
  final List<Color> lanePalette;

  /// Ground of added lines and good results; [onAdded] is its text.
  final Color addedBg;
  final Color onAdded;

  /// Ground of removed lines and failures; [accentErr] is its text.
  final Color removedBg;

  /// Ground of warnings; [accentWarn] is its text.
  final Color warnBg;

  /// Code colours, readable on [bg1], [addedBg] and [removedBg].
  final AppSyntaxColors syntax;

  @override
  AppPalette copyWith({
    Color? bg1,
    Color? bg2,
    Color? bg3,
    Color? bg4,
    Color? bg5,
    Color? bgAccent,
    Color? border,
    Color? borderStrong,
    Color? fg0,
    Color? fg2,
    Color? fg3,
    Color? accentCurrent,
    Color? onAccentCurrent,
    Color? accentTag,
    Color? accentRemote,
    Color? onAccentRemote,
    Color? accentWarn,
    Color? accentErr,
    Color? onAccentErr,
    Color? interactionHover,
    Color? interactionPressed,
    Color? interactionFocusRing,
    Color? interactionDisabledForeground,
    double? interactionDisabledOpacity,
    Color? interactionSelectedHover,
    Color? scrim,
    Color? shadow,
    List<Color>? lanePalette,
    Color? addedBg,
    Color? onAdded,
    Color? removedBg,
    Color? warnBg,
    AppSyntaxColors? syntax,
  }) {
    return AppPalette(
      bg1: bg1 ?? this.bg1,
      bg2: bg2 ?? this.bg2,
      bg3: bg3 ?? this.bg3,
      bg4: bg4 ?? this.bg4,
      bg5: bg5 ?? this.bg5,
      bgAccent: bgAccent ?? this.bgAccent,
      border: border ?? this.border,
      borderStrong: borderStrong ?? this.borderStrong,
      fg0: fg0 ?? this.fg0,
      fg2: fg2 ?? this.fg2,
      fg3: fg3 ?? this.fg3,
      accentCurrent: accentCurrent ?? this.accentCurrent,
      onAccentCurrent: onAccentCurrent ?? this.onAccentCurrent,
      accentTag: accentTag ?? this.accentTag,
      accentRemote: accentRemote ?? this.accentRemote,
      onAccentRemote: onAccentRemote ?? this.onAccentRemote,
      accentWarn: accentWarn ?? this.accentWarn,
      accentErr: accentErr ?? this.accentErr,
      onAccentErr: onAccentErr ?? this.onAccentErr,
      interactionHover: interactionHover ?? this.interactionHover,
      interactionPressed: interactionPressed ?? this.interactionPressed,
      interactionFocusRing: interactionFocusRing ?? this.interactionFocusRing,
      interactionDisabledForeground:
          interactionDisabledForeground ?? this.interactionDisabledForeground,
      interactionDisabledOpacity:
          interactionDisabledOpacity ?? this.interactionDisabledOpacity,
      interactionSelectedHover:
          interactionSelectedHover ?? this.interactionSelectedHover,
      scrim: scrim ?? this.scrim,
      shadow: shadow ?? this.shadow,
      lanePalette: lanePalette ?? this.lanePalette,
      addedBg: addedBg ?? this.addedBg,
      onAdded: onAdded ?? this.onAdded,
      removedBg: removedBg ?? this.removedBg,
      warnBg: warnBg ?? this.warnBg,
      syntax: syntax ?? this.syntax,
    );
  }

  @override
  AppPalette lerp(ThemeExtension<AppPalette>? other, double t) {
    if (other is! AppPalette) return this;
    return AppPalette(
      bg1: Color.lerp(bg1, other.bg1, t)!,
      bg2: Color.lerp(bg2, other.bg2, t)!,
      bg3: Color.lerp(bg3, other.bg3, t)!,
      bg4: Color.lerp(bg4, other.bg4, t)!,
      bg5: Color.lerp(bg5, other.bg5, t)!,
      bgAccent: Color.lerp(bgAccent, other.bgAccent, t)!,
      border: Color.lerp(border, other.border, t)!,
      borderStrong: Color.lerp(borderStrong, other.borderStrong, t)!,
      fg0: Color.lerp(fg0, other.fg0, t)!,
      fg2: Color.lerp(fg2, other.fg2, t)!,
      fg3: Color.lerp(fg3, other.fg3, t)!,
      accentCurrent: Color.lerp(accentCurrent, other.accentCurrent, t)!,
      onAccentCurrent: Color.lerp(
        onAccentCurrent,
        other.onAccentCurrent,
        t,
      )!,
      accentTag: Color.lerp(accentTag, other.accentTag, t)!,
      accentRemote: Color.lerp(accentRemote, other.accentRemote, t)!,
      onAccentRemote: Color.lerp(onAccentRemote, other.onAccentRemote, t)!,
      accentWarn: Color.lerp(accentWarn, other.accentWarn, t)!,
      accentErr: Color.lerp(accentErr, other.accentErr, t)!,
      onAccentErr: Color.lerp(onAccentErr, other.onAccentErr, t)!,
      interactionHover: Color.lerp(
        interactionHover,
        other.interactionHover,
        t,
      )!,
      interactionPressed: Color.lerp(
        interactionPressed,
        other.interactionPressed,
        t,
      )!,
      interactionFocusRing: Color.lerp(
        interactionFocusRing,
        other.interactionFocusRing,
        t,
      )!,
      interactionDisabledForeground: Color.lerp(
        interactionDisabledForeground,
        other.interactionDisabledForeground,
        t,
      )!,
      interactionDisabledOpacity:
          interactionDisabledOpacity +
          (other.interactionDisabledOpacity - interactionDisabledOpacity) * t,
      interactionSelectedHover: Color.lerp(
        interactionSelectedHover,
        other.interactionSelectedHover,
        t,
      )!,
      scrim: Color.lerp(scrim, other.scrim, t)!,
      shadow: Color.lerp(shadow, other.shadow, t)!,
      lanePalette: lanePalette, // not lerped — palette swap is discrete
      addedBg: Color.lerp(addedBg, other.addedBg, t)!,
      onAdded: Color.lerp(onAdded, other.onAdded, t)!,
      removedBg: Color.lerp(removedBg, other.removedBg, t)!,
      warnBg: Color.lerp(warnBg, other.warnBg, t)!,
      syntax: syntax, // discrete, like the lines
    );
  }

  static AppPalette of(BuildContext context) =>
      Theme.of(context).extension<AppPalette>()!;
}
