import 'package:flutter/material.dart';
import 'package:gitopen/application/git/branch_preview.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/ui/commit_graph/ref_decoration.dart';
import 'package:gitopen/ui/common/app_interactive_surface.dart';
import 'package:gitopen/ui/merge_preview/sign_drag.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// A road sign with the name of a branch or tag, in the colour of its line.
/// Local branches and tags are filled; branches on the server are outlined.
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

  /// Room the tick takes from the name.
  static double tickWidth(BuildContext context) {
    final spacing = AppSpacing.of(context);
    return spacing.compactIconSize + spacing.xxs;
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
    final outlined = decoration.isRemote || server != null;
    final ink = outlined ? line : palette.onAccentCurrent;
    final ground = outlined ? palette.bg1 : line;
    final padding = EdgeInsets.fromLTRB(
      spacing.sm - _border / 2,
      // Overpass sits high in its box.
      1,
      spacing.sm - _border / 2,
      0,
    );

    final content = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (markCurrent) ...[
          Icon(Icons.check, size: spacing.compactIconSize, color: ink),
          SizedBox(width: spacing.xxs),
        ],
        Flexible(
          child: Text(
            server ?? decoration.name,
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.ellipsis,
            style: AppTypography.of(context).sign.copyWith(color: ink),
          ),
        ),
      ],
    );

    if (onTap == null && onDoubleTap == null) {
      return Container(
        height: spacing.graph.signHeight,
        padding: padding,
        decoration: BoxDecoration(
          color: ground,
          borderRadius: radius,
          border: Border.all(color: line, width: _border),
        ),
        child: content,
      );
    }
    final kind = decoration.isTag
        ? 'tag'
        : decoration.isRemote
        ? 'remote branch'
        : 'branch';
    final name = '$kind ${decoration.name}';
    final tooltip = onDoubleTap == null
        ? 'Select $name'
        : onTap == null
        ? 'Double-click to check out $name'
        : 'Select $name · double-click to check out';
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

/// Stands for the signs that do not fit: "+3" opens the full list.
class MoreSigns extends StatelessWidget {
  const MoreSigns({
    required this.count,
    required this.names,
    required this.onOpen,
    super.key,
  });

  final int count;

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
      padding: EdgeInsets.fromLTRB(spacing.sm, 1, spacing.sm, 0),
      borderRadius: AppRadii.of(context).signRadius,
      baseColor: palette.bg3,
      hoverColor: palette.bg4,
      child: (context, visual) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '+$count',
            style: AppTypography.of(
              context,
            ).sign.copyWith(color: visual.foreground),
          ),
        ],
      ),
    );
  }
}
