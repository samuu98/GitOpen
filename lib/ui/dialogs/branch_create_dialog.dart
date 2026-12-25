import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/git/git_actions_service.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/ref_name.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/refs/branch.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/common/app_check_row.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/dialogs/ref_name_field.dart';
import 'package:gitopen/ui/git/git_actions_controller.dart';
import 'package:gitopen/ui/git/repo_on_screen.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';

class BranchCreateDialog extends ConsumerStatefulWidget {
  const BranchCreateDialog({required this.repo, super.key, this.at, this.on});
  final RepoLocation repo;
  final CommitSha? at;

  /// The branch whose sign was picked, when several are at [at].
  final String? on;

  static Future<bool> show(
    BuildContext context,
    RepoLocation r, {
    CommitSha? at,
    String? on,
  }) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => BranchCreateDialog(repo: r, at: at, on: on),
    );
    return ok ?? false;
  }

  @override
  ConsumerState<BranchCreateDialog> createState() => _State();
}

class _State extends ConsumerState<BranchCreateDialog> {
  final _ctl = TextEditingController();
  bool _checkout = true;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  /// The local branch the new one starts from: the current one, or the one at
  /// the commit when there is no doubt which.
  String? get _parent {
    if (widget.on != null) return widget.on;
    final locals =
        ref.watch(localBranchesProvider(widget.repo)).value ?? const [];
    final here = [
      for (final branch in locals)
        if (widget.at == null ? branch.isCurrent : branch.tipSha == widget.at)
          branch,
    ];
    return here.length == 1
        ? here.single.name
        : here.where((branch) => branch.isCurrent).firstOrNull?.name;
  }

  @override
  Widget build(BuildContext context) {
    final parent = _parent;
    final spacing = AppSpacing.of(context);
    final taken = {
      for (final branch
          in ref.watch(localBranchesProvider(widget.repo)).value ??
              const <Branch>[])
        branch.name,
    };
    final name = _ctl.text.trim();
    final ready =
        !_busy && name.isNotEmpty && refNameProblem(name, taken: taken) == null;
    return AppDialog(
      title: 'New branch',
      subtitle: switch ((widget.at?.short(), parent)) {
        (final at?, final parent?) => 'From $at, on top of $parent',
        (final at?, null) => 'From $at',
        (null, final parent?) => 'On top of $parent',
        (null, null) => null,
      },
      width: AppDialog.narrow,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          RefNameField(
            controller: _ctl,
            label: 'Branch name',
            taken: taken,
            onChanged: () => setState(() => _error = null),
            onSubmitted: () {
              if (ready) unawaited(_create(name, parent));
            },
          ),
          SizedBox(height: spacing.md),
          AppCheckRow(
            label: 'Switch to this branch',
            value: _checkout,
            onChanged: (v) => setState(() => _checkout = v),
          ),
          if (_error case final error?) AppDialogError(error),
        ],
      ),
      actions: [
        AppButton.secondary(
          label: 'Cancel',
          onPressed: () => Navigator.pop(context, false),
        ),
        AppButton.primary(
          label: 'Create',
          onPressed: ready ? () => _create(name, parent) : null,
        ),
      ],
    );
  }

  Future<void> _create(String name, String? parent) async {
    if (!closeUnlessOnScreen(context, widget.repo)) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final result = await ref
        .read(gitActionsControllerProvider)
        .createBranch(
          widget.repo,
          name,
          at: widget.at,
          checkout: _checkout,
          parent: parent,
          shownByCaller: () => mounted,
        );
    if (!mounted) return;
    if (result.outcome == ActionOutcome.success) {
      return Navigator.pop(context, true);
    }
    setState(() {
      _busy = false;
      _error = result.message;
    });
  }
}
