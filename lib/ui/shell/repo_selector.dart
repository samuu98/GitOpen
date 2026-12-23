import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/ui/common/app_context_menu.dart';
import 'package:gitopen/ui/common/app_interactive_surface.dart';
import 'package:gitopen/ui/common/shortcut_label.dart';
import 'package:gitopen/ui/shell/repo_tree_popover.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// Shows and hides the tree of the known repositories, from the switcher, the
/// shortcut and the palette.
final repoPopoverProvider = Provider<OverlayPortalController>(
  (_) => OverlayPortalController(),
);

/// The repository switcher of the bar: name and path of the open one. It opens
/// the repository tree popover (the persistent catalog of known repos,
/// organized into folders).
class RepoSelector extends ConsumerStatefulWidget {
  const RepoSelector({super.key});

  @override
  ConsumerState<RepoSelector> createState() => _RepoSelectorState();
}

class _RepoSelectorState extends ConsumerState<RepoSelector> {
  final LayerLink _link = LayerLink();

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    final portal = ref.watch(repoPopoverProvider);
    final activeId = ref.watch(activeWorkspaceIdProvider);
    final active = ref
        .watch(workspaceManagerProvider)
        .firstWhereOrNull((w) => w.location.id == activeId)
        ?.location;
    final binding = ref.watch(
      appSettingsProvider.select((s) => s.keybindings['openRepoSelector']),
    );
    final name = active?.displayName ?? 'Choose a repository';

    return CompositedTransformTarget(
      link: _link,
      child: OverlayPortal(
        controller: portal,
        overlayChildBuilder: (_) => _buildOverlay(portal),
        child: AppInteractiveSurface(
          onTap: portal.toggle,
          tooltip: withShortcut(
            active == null ? name : '$name\n${active.path}',
            binding,
          ),
          semanticLabel: active == null ? name : 'Current repository: $name',
          height: spacing.compactControlHeight,
          alignment: null,
          hoverColor: palette.bg4,
          padding: EdgeInsets.symmetric(horizontal: spacing.xs),
          child: (context, visual) => Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: ExcludeSemantics(
                  child: Text.rich(
                    TextSpan(
                      text: name,
                      style: typography.sign.copyWith(
                        fontSize: typography.body.fontSize,
                        color: palette.fg0,
                      ),
                      children: [
                        if (active != null)
                          TextSpan(
                            text: '  ${active.path}',
                            style: typography.body.copyWith(
                              color: palette.fg2,
                              fontWeight: FontWeight.w400,
                            ),
                          ),
                      ],
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
              SizedBox(width: spacing.xxs),
              Icon(
                Icons.expand_more,
                size: spacing.regularIconSize,
                color: palette.fg2,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildOverlay(OverlayPortalController portal) {
    return Stack(
      children: [
        // Full-screen barrier: a tap anywhere outside the popover dismisses it.
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onTap: portal.hide,
          ),
        ),
        CompositedTransformFollower(
          link: _link,
          targetAnchor: Alignment.bottomLeft,
          offset: const Offset(0, 4),
          child: Align(
            alignment: Alignment.topLeft,
            child: GrowIn(
              from: Alignment.topLeft,
              child: RepoTreePopover(onDismiss: portal.hide),
            ),
          ),
        ),
      ],
    );
  }
}
