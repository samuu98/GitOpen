import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:gitopen/application/commit_graph/commit_node.dart';
import 'package:gitopen/application/commits/co_authors.dart';
import 'package:gitopen/ui/commit_graph/graph_layout.dart';
import 'package:gitopen/ui/commit_graph/ref_decoration.dart';
import 'package:gitopen/ui/commit_graph/ref_sign.dart';
import 'package:gitopen/ui/commit_graph/signs_and_message.dart';
import 'package:gitopen/ui/common/app_animated_row.dart';
import 'package:gitopen/ui/common/app_context_menu.dart';
import 'package:gitopen/ui/common/author_avatar.dart';
import 'package:gitopen/ui/common/relative_time.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:intl/intl.dart';

class CommitRow extends StatelessWidget {
  const CommitRow({
    required this.node,
    required this.layout,
    required this.now,
    required this.refs,
    required this.isSelected,
    required this.onTap,
    super.key,
    this.grep,
    this.subjectWidth = maxSubjectWidth,
    this.onSecondaryTap,
    this.onRefTap,
    this.onRefDoubleTap,
    this.bisectMarkers = const [],
    this.focused,
    this.showFocus = false,
    this.isOpen,
    this.onTitleFit,
    this.isPreview = false,
    this.isStop = false,
  });
  final CommitNode node;
  final GraphLayout layout;
  final String? grep;
  final double subjectWidth;

  /// The present for the relative time, which follows it on its own.
  final ValueListenable<DateTime> now;
  final List<RefDecoration> refs;
  final List<BisectMarker> bisectMarkers;
  final bool isSelected;
  final VoidCallback onTap;

  /// Whether the list, which keeps the focus, is on this row.
  final bool? focused;

  /// Draws the focus: it came from the keyboard.
  final bool showFocus;

  /// Whether the commit is open under its row, where rows open.
  final bool? isOpen;
  final ValueChanged<bool>? onTitleFit;

  /// The commit does not exist yet.
  final bool isPreview;

  /// It is the one git waits to make, and not only a preview.
  final bool isStop;

  /// Called when the user right-clicks / secondary-taps on this row.
  /// Receives the global position of the tap for context-menu placement.
  final void Function(Offset globalPosition)? onSecondaryTap;

  /// Called when the user left-clicks one of the signs.
  final void Function(RefDecoration ref)? onRefTap;

  /// Called when the user double-clicks one of the signs, or picks it from
  /// the full list.
  final void Function(RefDecoration ref)? onRefDoubleTap;

  /// Width of the columns after the message.
  static double authorWidth(GraphLayout layout) =>
      layout.showAuthorName ? 150 : 24;
  static const double shaWidth = 76;
  static double timeWidth(BuildContext context) =>
      MediaQuery.textScalerOf(context).scale(96);
  static const double maxSubjectWidth = 840;

  /// Left of the message and right of the time, inside the row's own hairline.
  static EdgeInsets paddingOf(GraphLayout layout) =>
      EdgeInsets.only(left: layout.graphWidth - 1, right: 17);

  /// Signs shown before the rest collapses to "+3".
  static const _maxSigns = 2;

  static final _dateFmt = DateFormat('yyyy-MM-dd HH:mm');
  static final _fullDateFmt = DateFormat('EEEE d MMMM yyyy, HH:mm');

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    final author = node.commit.author;
    final when = author.when.toLocal();
    final here = [
      for (final ref in refs)
        if (!ref.isForecast) ref.name,
    ];
    final refLabel = [
      if (here.isNotEmpty) ', refs ${here.join(', ')}',
      for (final ref in refs)
        if (ref.isForecast) ', ${ref.name} would move here',
    ].join();
    final authorEmail = author.email.toLowerCase();
    final coAuthors = parseCoAuthors(
      node.commit.message,
    ).where((c) => c.email.toLowerCase() != authorEmail).toList();
    final summary = node.commit.summary;
    final mark = grep;
    final title = Text.rich(
      mark == null || mark.isEmpty
          ? TextSpan(text: summary)
          : TextSpan(
              children: _marked(summary, mark, palette),
            ),
      overflow: TextOverflow.ellipsis,
      maxLines: 1,
      style: typography.message.copyWith(color: palette.fg0),
    );
    final message = onTitleFit == null
        ? title
        : LayoutBuilder(
            builder: (context, room) {
              final painter = TextPainter(
                text: TextSpan(style: title.style, children: [title.textSpan!]),
                textDirection: Directionality.of(context),
                textScaler: MediaQuery.textScalerOf(context),
                maxLines: 1,
                ellipsis: '…',
              )..layout(maxWidth: room.maxWidth);
              final fits = !painter.didExceedMaxLines;
              painter.dispose();
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (context.mounted) onTitleFit!(fits);
              });
              return title;
            },
          );

    return AppAnimatedRow(
      selected: isSelected,
      instantSelection: true,
      focused: focused,
      visualStates: {if (showFocus) WidgetState.focused},
      expanded: isOpen,
      semanticLabel: isPreview
          ? '${isStop ? 'Not committed yet' : 'Preview'}, '
                '${node.commit.summary}, by ${author.name}$refLabel'
          : 'Commit ${node.commit.sha.short()}, ${node.commit.summary}, '
                'by ${author.name}, ${_dateFmt.format(when)}$refLabel',
      onTap: onTap,
      onSecondaryTapDown: onSecondaryTap == null
          ? null
          : (details) => onSecondaryTap!(details.globalPosition),
      height: spacing.graph.rowHeight,
      borderRadius: BorderRadius.zero,
      hoverColor: palette.bg2,
      padding: paddingOf(layout),
      child: Row(
        children: [
          Flexible(
            child: SizedBox(
              width: subjectWidth,
              child: refs.isEmpty && bisectMarkers.isEmpty
                  ? Align(alignment: Alignment.centerLeft, child: message)
                  : LayoutBuilder(
                      builder: (context, constraints) =>
                          _subject(context, constraints.maxWidth, message),
                    ),
            ),
          ),
          SizedBox(width: spacing.md),
          SizedBox(
            width: authorWidth(layout),
            child: Row(
              children: [
                if (coAuthors.isEmpty)
                  Tooltip(
                    message: author.name,
                    excludeFromSemantics: true,
                    child: AuthorAvatar(
                      name: author.name,
                      email: author.email,
                      size: _AvatarCluster.size,
                    ),
                  )
                else
                  _AvatarCluster(
                    people: [
                      (name: author.name, email: author.email),
                      ...coAuthors,
                    ],
                    maxAvatars: layout.showAuthorName ? 3 : 1,
                  ),
                if (layout.showAuthorName) ...[
                  SizedBox(width: spacing.sm),
                  Expanded(
                    child: Text(
                      _firstName(author.name),
                      overflow: TextOverflow.ellipsis,
                      maxLines: 1,
                      style: typography.body.copyWith(color: palette.fg2),
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (layout.showSha) ...[
            SizedBox(width: spacing.md),
            SizedBox(
              width: shaWidth,
              child: Text(
                isPreview ? '' : node.commit.sha.short(),
                maxLines: 1,
                style: typography.monoSmall.copyWith(color: palette.fg2),
              ),
            ),
          ],
          SizedBox(width: spacing.md),
          SizedBox(
            width: timeWidth(context),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Tooltip(
                message: isPreview ? '' : _fullDateFmt.format(when),
                excludeFromSemantics: true,
                child: ValueListenableBuilder<DateTime>(
                  valueListenable: now,
                  builder: (context, now, _) => Text(
                    isStop
                        ? 'now'
                        : isPreview
                        ? 'preview'
                        : relativeTime(when, now),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: typography.body.copyWith(
                      color: palette.fg2,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  static List<TextSpan> _marked(String title, String grep, AppPalette palette) {
    final pattern = RegExp(RegExp.escape(grep), caseSensitive: false);
    final spans = <TextSpan>[];
    var start = 0;
    for (final match in pattern.allMatches(title)) {
      if (start < match.start) {
        spans.add(TextSpan(text: title.substring(start, match.start)));
      }
      spans.add(TextSpan(
        text: match.group(0),
        style: TextStyle(backgroundColor: palette.bgAccent),
      ));
      start = match.end;
    }
    if (start < title.length) spans.add(TextSpan(text: title.substring(start)));
    return spans;
  }

  static String _firstName(String name) =>
      name.trim().split(RegExp(r'\s+')).first;

  /// Reserve the message first. Each name that no longer fits joins the
  /// count, including the server name of a branch level with its remote.
  Widget _subject(BuildContext context, double width, Widget message) {
    final gap = AppSpacing.of(context).sm;
    final least = MediaQuery.textScalerOf(
      context,
    ).scale(SignsAndMessage.minSignWidth);
    final limit = width * SignsAndMessage.maxSignShare;
    final lines = AppPalette.of(context).lanePalette;
    final color = lines[node.color % lines.length];
    final names = <(RefDecoration, String?)>[
      for (final ref in refs) ...[
        (ref, null),
        for (final server in ref.syncedRemotes) (ref, server),
      ],
    ];
    final locals = refs.where((r) => r.isBranchHere).length;
    final signs = [
      for (final (ref, server) in names.take(_maxSigns))
        RefSign(
          // One that takes the place of another does not fade into it.
          key: ValueKey((
            ref.name,
            ref.isRemote,
            ref.isTag,
            ref.isForecast,
            server,
          )),
          decoration: ref,
          color: color,
          commit: isPreview || ref.isForecast ? null : node.commit.sha,
          server: server,
          markCurrent: ref.isCurrent && server == null && locals > 1,
          onTap: onRefTap == null ? null : () => onRefTap!(ref),
          onDoubleTap: onRefDoubleTap == null || ref.isCurrent
              ? null
              : () => onRefDoubleTap!(ref),
        ),
    ];
    final widths = [
      for (final sign in signs) least + sign.besideName(context),
    ];
    final markers = bisectMarkers.take((limit / (least + gap)).floor());
    var room = limit - markers.length * (least + gap);
    for (final width in widths) {
      room -= width + gap;
    }
    var hidden = names.length - signs.length;
    var countRoom = hidden == 0 ? 0.0 : MoreSigns.width(context, hidden);
    while (signs.isNotEmpty && room < (hidden == 0 ? 0 : countRoom + gap)) {
      signs.removeLast();
      room += widths.removeLast() + gap;
      countRoom = MoreSigns.width(context, ++hidden);
    }
    final more = hidden > 0;
    final available = more ? limit - countRoom - gap : limit;
    final shown = markers.take(
      (available / (least + gap)).floor().clamp(0, markers.length),
    );
    return SignsAndMessage(
      gap: gap,
      signs: [
        ...signs,
        if (more)
          MoreSigns(
            count: hidden,
            names: [for (final (ref, server) in names) server ?? ref.name],
            onOpen: _openSignList,
          ),
        for (final marker in shown) _BisectSign(marker: marker),
      ],
      minWidths: [
        ...widths,
        if (more) (limit - gap).clamp(0.0, countRoom),
        for (final _ in shown) least,
      ],
      message: message,
    );
  }

  Future<void> _openSignList(BuildContext button) async {
    final picked = await AppContextMenu.showFor<RefDecoration>(
      button,
      entries: [
        for (final ref in refs)
          AppMenuItem(
            value: ref,
            label: ref.isForecast
                ? '${ref.name} would move here'
                : ref.isCurrent
                ? '${_listName(ref)} (current)'
                : 'Check out ${_listName(ref)}',
            icon: ref.isTag
                ? Icons.local_offer_outlined
                : ref.isRemote
                ? Icons.cloud_outlined
                : Icons.alt_route,
            enabled:
                onRefDoubleTap != null && !ref.isCurrent && !ref.isForecast,
          ),
      ],
    );
    if (picked != null) onRefDoubleTap?.call(picked);
  }

  static String _listName(RefDecoration ref) => ref.isSynced
      ? '${ref.name}, level with ${ref.syncedRemotes.join(', ')}'
      : ref.name;
}

enum BisectMarker { candidate, good, bad, firstBad }

class _BisectSign extends StatelessWidget {
  const _BisectSign({required this.marker});

  final BisectMarker marker;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final (label, color, ground) = switch (marker) {
      BisectMarker.candidate => (
        'Candidate',
        palette.accentRemote,
        palette.bgAccent,
      ),
      BisectMarker.good => ('Good', palette.onAdded, palette.addedBg),
      BisectMarker.bad => ('Bad', palette.accentWarn, palette.warnBg),
      BisectMarker.firstBad => (
        'First bad',
        palette.accentErr,
        palette.removedBg,
      ),
    };
    return Container(
      height: spacing.graph.signHeight,
      padding: EdgeInsets.fromLTRB(spacing.sm, 1, spacing.sm, 0),
      decoration: BoxDecoration(
        color: ground,
        border: Border.all(color: color),
        borderRadius: AppRadii.of(context).signRadius,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTypography.of(context).sign.copyWith(color: color),
            ),
          ),
        ],
      ),
    );
  }
}

/// Overlapping avatar stack for a co-authored commit: the author first, then
/// each co-author, capped at [maxAvatars] with a `+N` disc for the rest.
class _AvatarCluster extends StatelessWidget {
  const _AvatarCluster({required this.people, required this.maxAvatars});

  /// Author first, then co-authors.
  final List<CoAuthor> people;
  final int maxAvatars;

  static const double size = 20;
  static const double _ring = 1.5;
  static const double _step = 13;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final shown = people.length > maxAvatars
        ? people.take(maxAvatars).toList()
        : people;
    final overflow = people.length - shown.length;
    final slots = shown.length + (overflow > 0 ? 1 : 0);
    final width = size + _ring * 2 + (slots - 1) * _step;

    final layers = <Widget>[
      for (var i = 0; i < shown.length; i++)
        Positioned(
          left: i * _step,
          child: _ringed(
            palette,
            AuthorAvatar(
              name: shown[i].name,
              email: shown[i].email,
              size: size,
            ),
          ),
        ),
      if (overflow > 0)
        Positioned(
          left: shown.length * _step,
          child: _ringed(palette, _overflowDisc(palette, overflow)),
        ),
    ];

    return Tooltip(
      message: 'Co-authored — ${people.map((p) => p.name).join(', ')}',
      child: SizedBox(
        width: width,
        height: size + _ring * 2,
        child: Stack(clipBehavior: Clip.none, children: layers),
      ),
    );
  }

  Widget _ringed(AppPalette palette, Widget child) {
    return Container(
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(color: palette.bg1, width: _ring),
      ),
      child: child,
    );
  }

  Widget _overflowDisc(AppPalette palette, int n) {
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(color: palette.bg4, shape: BoxShape.circle),
      child: Text(
        '+$n',
        style: TextStyle(
          color: palette.fg2,
          fontSize: size * 0.42,
          fontWeight: FontWeight.w700,
          height: 1,
        ),
      ),
    );
  }
}
