import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/repositories/folder.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/common/app_icon_button.dart';
import 'package:gitopen/ui/common/app_interactive_surface.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// Left padding for a row at [depth] in the tree.
double rowIndent(int depth) => 10 + depth * 16.0;

/// A collapsible folder header. Tapping it toggles its collapsed state; the
/// trailing trash icon removes the folder (children move up to its parent).
class FolderRow extends ConsumerWidget {
  const FolderRow({
    required this.folder,
    required this.depth,
    required this.onRemove,
    super.key,
  });
  final Folder folder;
  final int depth;
  final Future<void> Function() onRemove;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = AppPalette.of(context);
    return Semantics(
      container: true,
      child: AppInteractiveSurface(
        onTap: () => ref
            .read(repoOrganizerProvider.notifier)
            .setCollapsed(folder.id, collapsed: !folder.collapsed),
        semanticLabel: folder.name,
        expanded: !folder.collapsed,
        borderRadius: BorderRadius.zero,
        alignment: null,
        // The border takes a pixel of it.
        padding: EdgeInsets.fromLTRB(rowIndent(depth) - 1, 5, 3, 5),
        child: (context, _) => Row(
          children: [
            Icon(
              folder.collapsed ? Icons.chevron_right : Icons.expand_more,
              size: 16,
              color: palette.fg2,
            ),
            const SizedBox(width: 4),
            Icon(Icons.folder, size: 15, color: palette.fg2),
            const SizedBox(width: 8),
            Expanded(
              child: ExcludeSemantics(
                child: Text(
                  folder.name,
                  overflow: TextOverflow.ellipsis,
                  style: AppTypography.of(
                    context,
                  ).bodyStrong.copyWith(color: palette.fg0),
                ),
              ),
            ),
            _DeleteButton(onRemove: onRemove, tooltip: 'Remove folder'),
            Icon(Icons.drag_indicator, size: 15, color: palette.fg3),
          ],
        ),
      ),
    );
  }
}

/// A repository row. Tapping selects it; the trailing menu removes it from
/// the catalog.
class RepoRow extends StatelessWidget {
  const RepoRow({
    required this.location,
    required this.depth,
    required this.isActive,
    required this.onSelect,
    required this.onRemove,
    super.key,
  });
  final RepoLocation location;
  final int depth;
  final bool isActive;
  final VoidCallback onSelect;
  final Future<void> Function() onRemove;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return Semantics(
      container: true,
      child: AppInteractiveSurface(
        autofocus: isActive,
        onTap: onSelect,
        semanticLabel: [
          location.displayName,
          if (isActive) 'current repository',
          location.path,
        ].join(', '),
        borderRadius: BorderRadius.zero,
        alignment: null,
        // The border takes a pixel of it.
        padding: EdgeInsets.fromLTRB(rowIndent(depth) - 1, 4, 3, 4),
        child: (context, _) => Row(
          children: [
            SizedBox(
              width: 14,
              child: isActive
                  ? Icon(Icons.check, size: 14, color: palette.accentCurrent)
                  : null,
            ),
            const SizedBox(width: 4),
            Expanded(
              child: ExcludeSemantics(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      location.displayName,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.of(context).body.copyWith(
                        color: isActive ? palette.fg0 : palette.fg2,
                      ),
                    ),
                    Text(
                      location.path,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.of(
                        context,
                      ).caption.copyWith(color: palette.fg2),
                    ),
                  ],
                ),
              ),
            ),
            _DeleteButton(
              onRemove: onRemove,
              tooltip: 'Remove from this list only: the files stay on disk',
            ),
            Icon(Icons.drag_indicator, size: 15, color: palette.fg3),
          ],
        ),
      ),
    );
  }
}

/// A compact trash button used by both repo and folder rows. The actual
/// confirmation + removal lives in the popover handler [onRemove].
class _DeleteButton extends StatelessWidget {
  const _DeleteButton({required this.onRemove, required this.tooltip});
  final Future<void> Function() onRemove;
  final String tooltip;

  @override
  Widget build(BuildContext context) {
    return AppIconButton(
      icon: Icons.delete_outline,
      tooltip: tooltip,
      size: 28,
      onPressed: () => unawaited(onRemove()),
    );
  }
}
