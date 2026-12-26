import 'package:flutter/material.dart';
import 'package:gitopen/ui/common/segmented_choice.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

class GitHubTabsBar extends StatelessWidget {
  const GitHubTabsBar({
    required this.active,
    required this.onSelect,
    super.key,
  });

  final String active;
  final ValueChanged<String> onSelect;

  @override
  Widget build(BuildContext context) => Container(
    color: AppPalette.of(context).bg2,
    padding: EdgeInsets.symmetric(
      horizontal: AppSpacing.of(context).md,
    ),
    alignment: Alignment.centerLeft,
    child: SegmentedChoice<String>.tabs(
      label: 'GitHub',
      options: const {'prs': 'Pull requests', 'actions': 'Actions'},
      value: active,
      onChanged: onSelect,
    ),
  );
}
