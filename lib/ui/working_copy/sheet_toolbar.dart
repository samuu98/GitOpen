import 'package:flutter/material.dart';
import 'package:gitopen/ui/common/app_icon_button.dart';
import 'package:gitopen/ui/common/diff_prefs.dart';
import 'package:gitopen/ui/common/file_list_mode_toggle.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// Over the sheet: the filter, how the lines are drawn, and what goes for all
/// the files. Without room for it, how the lines are drawn moves into the menu.
class SheetToolbar extends StatelessWidget {
  const SheetToolbar({
    required this.search,
    required this.filtered,
    required this.refreshTooltip,
    required this.onRefresh,
    required this.onTakeAll,
    required this.onMenu,
    super.key,
  });
  final Widget search;
  final bool filtered;
  final String refreshTooltip;
  final VoidCallback onRefresh;
  final VoidCallback? onTakeAll;
  final void Function(BuildContext anchor, {required bool tight}) onMenu;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final tight =
          constraints.maxWidth < MediaQuery.textScalerOf(context).scale(440);
      return Padding(
        padding: const EdgeInsets.fromLTRB(10, 7, 8, 7),
        child: Row(
          children: [
            if (filtered) ...[
              Text(
                'Filter',
                style: AppTypography.of(context).bodyStrong.copyWith(
                  color: AppPalette.of(context).fg0,
                ),
              ),
              const SizedBox(width: 6),
            ],
            Expanded(child: search),
            const SizedBox(width: 6),
            if (!tight) ...const [
              WordDiffToggle(),
              SplitDiffToggle(),
              FileListModeToggle(),
            ],
            AppIconButton(
              icon: Icons.refresh,
              tooltip: refreshTooltip,
              onPressed: onRefresh,
            ),
            const SizedBox(width: 6),
            AppButton(
              label: filtered ? 'Take shown' : 'Take all',
              compact: true,
              onPressed: onTakeAll,
            ),
            Builder(
              builder: (anchor) => AppIconButton(
                icon: Icons.more_vert,
                tooltip: 'More for all files',
                onPressed: () => onMenu(anchor, tight: tight),
              ),
            ),
          ],
        ),
      );
    },
  );
}
