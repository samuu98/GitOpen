import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/git/git_actions_service.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/ref_name.dart';
import 'package:gitopen/domain/refs/branch.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/dialogs/ref_name_field.dart';
import 'package:gitopen/ui/git/git_actions_controller.dart';
import 'package:gitopen/ui/git/repo_on_screen.dart';

/// Renames the local branch [branch]. It stays open until git has done it.
class BranchRenameDialog extends ConsumerStatefulWidget {
  const BranchRenameDialog({
    required this.repo,
    required this.branch,
    super.key,
  });
  final RepoLocation repo;
  final String branch;

  static Future<void> show(
    BuildContext context,
    RepoLocation repo,
    String branch,
  ) => showDialog<void>(
    context: context,
    builder: (_) => BranchRenameDialog(repo: repo, branch: branch),
  );

  @override
  ConsumerState<BranchRenameDialog> createState() => _State();
}

class _State extends ConsumerState<BranchRenameDialog> {
  late final _ctl = TextEditingController(text: widget.branch);
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  Set<String> get _taken => {
    for (final branch
        in ref.watch(localBranchesProvider(widget.repo)).value ??
            const <Branch>[])
      if (branch.name != widget.branch) branch.name,
  };

  @override
  Widget build(BuildContext context) {
    final taken = _taken;
    final name = _ctl.text.trim();
    final ready =
        !_busy && name.isNotEmpty && refNameProblem(name, taken: taken) == null;
    return AppDialog(
      title: 'Rename branch',
      width: AppDialog.narrow,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          RefNameField(
            controller: _ctl,
            label: 'New name',
            taken: taken,
            onChanged: () => setState(() => _error = null),
            onSubmitted: () {
              if (ready) unawaited(_rename(name));
            },
          ),
          if (_error case final error?) AppDialogError(error),
        ],
      ),
      actions: [
        AppButton.secondary(
          label: 'Cancel',
          onPressed: () => Navigator.pop(context),
        ),
        AppButton.primary(
          label: 'Rename',
          onPressed: ready ? () => _rename(name) : null,
        ),
      ],
    );
  }

  Future<void> _rename(String name) async {
    if (!closeUnlessOnScreen(context, widget.repo)) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final result = await ref
        .read(gitActionsControllerProvider)
        .renameBranch(
          widget.repo,
          widget.branch,
          name,
          shownByCaller: () => mounted,
        );
    if (!mounted) return;
    if (result.outcome == ActionOutcome.success) return Navigator.pop(context);
    setState(() {
      _busy = false;
      _error = result.message;
    });
  }
}
