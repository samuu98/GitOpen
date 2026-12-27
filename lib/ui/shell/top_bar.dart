import 'dart:math';

import 'package:bitsdojo_window/bitsdojo_window.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/commit_graph/commit_graph_search_field.dart';
import 'package:gitopen/ui/common/app_mark.dart';
import 'package:gitopen/ui/shell/repo_selector.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:gitopen/ui/toolbar/git_toolbar.dart';
import 'package:gitopen/ui/toolbar/open_dropdown.dart';

/// The bar at the top of the window, in place of the title bar: repository,
/// search, Pull and Push, window controls. The rest of it moves the window.
class TopBar extends ConsumerWidget {
  const TopBar({required this.repo, super.key});

  static const double height = 40;

  /// Null while no repository is open.
  final RepoLocation? repo;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final repo = this.repo;
    return Container(
      height: height,
      decoration: BoxDecoration(
        color: palette.bg2,
        border: Border(bottom: BorderSide(color: palette.border)),
      ),
      child: Stack(
        children: [
          // Under the controls, so whatever they leave free moves the window.
          Positioned.fill(child: MoveWindow()),
          Positioned.fill(
            child: CustomMultiChildLayout(
              delegate: _BarLayout(),
              children: [
                LayoutId(
                  id: _Slot.repository,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(width: spacing.md),
                      IgnorePointer(
                        child: AppMark(
                          working: ref.watch(
                            busyProvider.select((b) => b.isVisible),
                          ),
                        ),
                      ),
                      const Flexible(child: RepoSelector()),
                      if (repo != null) OpenDropdown(repo: repo),
                    ],
                  ),
                ),
                LayoutId(
                  id: _Slot.search,
                  child: repo == null
                      ? const SizedBox.shrink()
                      : Center(child: CommitGraphSearchField(repo: repo)),
                ),
                LayoutId(
                  id: _Slot.actions,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (repo != null) GitToolbar(repo: repo),
                      SizedBox(width: spacing.sm),
                      const _WindowControls(),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

enum _Slot { repository, search, actions }

/// The actions take what they need, the search up to 250 px, the repository
/// the rest. The search floats in the middle of the room between the two, and
/// some of that room is always left to move the window by.
class _BarLayout extends MultiChildLayoutDelegate {
  static const double _searchWidth = 250;
  static const double _leastRepositoryWidth = 200;
  static const double _leastGap = 40;

  @override
  void performLayout(Size size) {
    BoxConstraints upTo(double width) =>
        BoxConstraints(maxWidth: max(0, width)).tighten(height: size.height);

    final actions = layoutChild(_Slot.actions, upTo(size.width));
    final right = size.width - actions.width;
    positionChild(_Slot.actions, Offset(right, 0));

    final searchWidth = min<double>(
      _searchWidth,
      max(0, right - _leastRepositoryWidth - 2 * _leastGap),
    );
    layoutChild(
      _Slot.search,
      BoxConstraints.tight(Size(searchWidth, size.height)),
    );
    final repository = layoutChild(
      _Slot.repository,
      upTo(right - searchWidth - 2 * _leastGap),
    );
    positionChild(_Slot.repository, Offset.zero);
    positionChild(
      _Slot.search,
      Offset((repository.width + right - searchWidth) / 2, 0),
    );
  }

  @override
  bool shouldRelayout(_BarLayout oldDelegate) => false;
}

class _WindowControls extends StatelessWidget {
  const _WindowControls();

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final colors = WindowButtonColors(
      iconNormal: palette.fg2,
      mouseOver: palette.bg4,
      mouseDown: palette.bg5,
      iconMouseOver: palette.fg0,
      iconMouseDown: palette.fg0,
    );
    final closeColors = WindowButtonColors(
      iconNormal: palette.fg2,
      mouseOver: palette.accentErr,
      mouseDown: palette.accentErr,
      iconMouseOver: palette.onAccentErr,
      iconMouseDown: palette.onAccentErr,
    );
    return Row(
      children: [
        for (final (label, button) in [
          ('Minimize', MinimizeWindowButton(colors: colors)),
          ('Maximize', MaximizeWindowButton(colors: colors)),
          ('Close', CloseWindowButton(colors: closeColors)),
        ])
          Semantics(
            button: true,
            label: label,
            child: SizedBox.square(dimension: 40, child: button),
          ),
      ],
    );
  }
}
