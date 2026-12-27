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

/// The one of [locals] a new sign starts from: the current one, or the one at
/// the commit [at] when there is no doubt which.
Branch? branchAt(List<Branch> locals, CommitSha? at) {
  final here = [
    for (final branch in locals)
      if (at == null ? branch.isCurrent : branch.tipSha == at) branch,
  ];
  return here.length == 1
      ? here.single
      : here.where((branch) => branch.isCurrent).firstOrNull;
}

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
  String? _creating;
  String? _error;

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final locals =
        ref.watch(localBranchesProvider(widget.repo)).value ?? const <Branch>[];
    final parent = widget.on ?? branchAt(locals, widget.at)?.name;
    // The branch list may refresh before the create operation returns.
    final taken = {
      for (final branch in locals)
        if (branch.name != _creating) branch.name,
    };
    final name = _ctl.text.trim();
    final ready =
        _creating == null &&
        name.isNotEmpty &&
        refNameProblem(name, taken: taken) == null;
    return KeepsTyped(
      typed: name.isNotEmpty,
      child: AppDialog(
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
              error: _error,
              onChanged: () => setState(() => _error = null),
              onSubmitted: () {
                if (ready) unawaited(_create(name, parent));
              },
            ),
            AppCheckRow(
              label: 'Switch to this branch',
              value: _checkout,
              onChanged: (v) => setState(() => _checkout = v),
            ),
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
      ),
    );
  }

  Future<void> _create(String name, String? parent) async {
    if (_creating != null || !closeUnlessOnScreen(context, widget.repo)) return;
    setState(() {
      _creating = name;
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
      _creating = null;
      _error = result.message;
    });
  }
}
