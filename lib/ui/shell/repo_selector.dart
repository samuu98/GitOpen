import 'dart:math' as math;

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
final repoPopoverProvider = Provider<RepoPopoverController>((ref) {
  final controller = RepoPopoverController();
  ref.onDispose(controller.dispose);
  return controller;
});

class RepoPopoverController extends ValueNotifier<bool> {
  RepoPopoverController() : super(false);
  final portal = OverlayPortalController();

  bool get isShowing => value;
  void toggle() => value ? hide() : show();
  void hide() => value = false;
  void show() {
    value = true;
    portal.show();
  }
}

/// The repository switcher of the bar: name and path of the open one. It opens
/// the repository tree popover (the persistent catalog of known repos,
/// organized into folders).
class RepoSelector extends ConsumerStatefulWidget {
  const RepoSelector({super.key});

  @override
  ConsumerState<RepoSelector> createState() => _RepoSelectorState();
}

class _RepoSelectorState extends ConsumerState<RepoSelector> {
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

    return OverlayPortal.overlayChildLayoutBuilder(
      controller: portal.portal,
      overlayChildBuilder: (_, opener) => _buildOverlay(portal, opener),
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
    );
  }

  Widget _buildOverlay(
    RepoPopoverController portal,
    OverlayChildLayoutInfo opener,
  ) {
    const gap = 4.0;
    final top = MatrixUtils.transformPoint(
      opener.childPaintTransform,
      opener.childSize.bottomLeft(Offset.zero),
    ).dy;
    return ValueListenableBuilder(
      valueListenable: portal,
      builder: (context, open, _) => Stack(
        children: [
          // A tap outside dismisses the popover.
          Positioned.fill(
            child: IgnorePointer(
              ignoring: !open,
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onTap: portal.hide,
              ),
            ),
          ),
          GrowUnder(
            opener: opener,
            gap: gap,
            onHidden: () {
              if (!portal.isShowing) portal.portal.hide();
            },
            child: !open
                ? null
                : ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight: math.max(
                        0,
                        opener.overlaySize.height - top - 2 * gap,
                      ),
                    ),
                    child: RepoTreePopover(onDismiss: portal.hide),
                  ),
          ),
        ],
      ),
    );
  }
}
