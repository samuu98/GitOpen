import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/common/app_select.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/git/repo_on_screen.dart';
import 'package:gitopen/ui/sidebar/remotes_section.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// Picks a local branch and a remote for `git push <remote> <branch>`.
class PushBranchDialog {
  static Future<({String branch, String remote})?> show(
    BuildContext context,
    WidgetRef ref,
    RepoLocation repo,
  ) async {
    final spacing = AppSpacing.of(context);
    final read = ref.read(gitReadOperationsProvider);
    final branches = await read.getLocalBranches(repo);
    var remotes = await read.getRemotes(repo);
    if (!context.mounted || !isOnScreen(context, repo)) return null;
    if (remotes.isEmpty) {
      if (!await addRemote(context, ref, repo, forPush: true)) return null;
      remotes = await read.getRemotes(repo);
    }
    if (!context.mounted ||
        !isOnScreen(context, repo) ||
        branches.isEmpty ||
        remotes.isEmpty) {
      return null;
    }

    final current = branches
        .where((b) => b.isCurrent)
        .map((b) => b.name)
        .firstOrNull;
    var branch = current ?? branches.first.name;
    var remote = remotes.first.name;

    return showDialog<({String branch, String remote})>(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setState) => AppDialog(
            title: 'Push branch',
            width: AppDialog.narrow,
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const _FieldName('Branch'),
                AppSelect<String>(
                  label: 'Branch',
                  value: branch,
                  options: {for (final b in branches) b.name: b.name},
                  onChanged: (v) => setState(() => branch = v),
                ),
                SizedBox(height: spacing.md),
                const _FieldName('Remote'),
                AppSelect<String>(
                  label: 'Remote',
                  value: remote,
                  options: {for (final r in remotes) r.name: r.name},
                  onChanged: (v) => setState(() => remote = v),
                ),
              ],
            ),
            actions: [
              AppButton.secondary(
                label: 'Cancel',
                onPressed: () => Navigator.pop(ctx),
              ),
              AppButton.primary(
                label: 'Push',
                onPressed: () =>
                    Navigator.pop(ctx, (branch: branch, remote: remote)),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _FieldName extends StatelessWidget {
  const _FieldName(this.name);
  final String name;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(bottom: AppSpacing.of(context).xxs),
    child: ExcludeSemantics(
      child: Text(
        name,
        style: AppTypography.of(
          context,
        ).caption.copyWith(color: AppPalette.of(context).fg2),
      ),
    ),
  );
}
