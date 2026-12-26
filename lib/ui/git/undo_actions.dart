import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/application/commit_search_provider.dart';
import 'package:gitopen/application/git/git_actions_service.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/restore_points.dart';
import 'package:gitopen/application/main_view_provider.dart';
import 'package:gitopen/application/operations/running_operation.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/scroll_request_provider.dart';
import 'package:gitopen/application/working_copy/commit_draft.dart';
import 'package:gitopen/application/workspaces/other_repo_name.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/dialogs/confirm_dialog.dart';
import 'package:gitopen/ui/git/git_actions_controller.dart';
import 'package:gitopen/ui/operations/action_feedback.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;

final undoActionsProvider = Provider<UndoActions>(UndoActions.new);

/// Undoes and does again the actions listed in Activity, each by its own
/// restore point: the shortcuts, the toasts and Activity all end in [undo].
class UndoActions {
  UndoActions(this._ref);
  final Ref _ref;
  bool _asking = false;

  /// Undoes the latest action in [repo].
  Future<void> undoLatest(BuildContext context, RepoLocation repo) async {
    final op = _ref.read(operationsProvider.notifier).undoable(repo);
    if (op != null) await undo(context, op);
  }

  /// Does again what the latest undo in [repo] took back.
  Future<void> redoLatest(BuildContext context, RepoLocation repo) async {
    final op = _ref.read(operationsProvider.notifier).redoable(repo);
    if (op != null) await undo(context, op);
  }

  /// Puts back what was there before [op], after the questions it takes: the
  /// restore point never changes a server, and refuses what changed since.
  Future<void> undo(BuildContext context, RunningOperation op) async {
    if (_asking) return;
    _asking = true;
    try {
      // A toast is gone before the questions are answered.
      await _undo(Navigator.of(context, rootNavigator: true).context, op);
    } finally {
      _asking = false;
    }
  }

  Future<void> _undo(BuildContext context, RunningOperation op) async {
    final repo = op.repo!;
    final point = op.point!;
    final service = _ref.read(gitActionsServiceProvider);
    final UndoPlan plan;
    switch (await service.undoPlan(repo, point)) {
      case GitFailure(:final message):
        return _failed(context, op, message);
      case GitSuccess(:final value):
        plan = value;
    }
    if (!context.mounted) return;
    var putBack = false;
    if (plan.sentTo case final server?) {
      final choice = await _askSent(context, op, plan, server);
      if (choice == null || !context.mounted) return;
      if (choice == _Choice.newCommit) return _askNewWork(context, repo, plan);
    } else if (plan.serverBranches.isNotEmpty) {
      final choice = await _askServerBranches(context, op, plan);
      if (choice == null || !context.mounted) return;
      putBack = choice == _Choice.server;
    } else if (_elsewhere(op) != null ||
        _ref.read(operationsProvider.notifier).isFollowed(op)) {
      final changes = op.isUndo
          ? 'What the undo took back is put there again.'
          : 'What it changed goes back to how it was before it.';
      final confirmed = await ConfirmDialog.show(
        context,
        title: op.isUndo ? 'Redo this action?' : 'Undo this action?',
        body:
            '${actionOf(op)}${_where(op)}\n'
            '${DateFormat('yyyy-MM-dd HH:mm').format(op.startedAt.toLocal())}'
            '\n\n'
            'It may not be the last thing done here. '
            '$changes If any of that has changed since, '
            'nothing is touched.',
        confirmLabel: op.isUndo ? 'Redo' : 'Undo',
      );
      if (!confirmed || !context.mounted) return;
    }

    final status = repoStatusProvider(repo);
    final before = _ref.exists(status)
        ? _ref.read(status).value?.headSha
        : null;
    final result = await _ref
        .read(gitActionsControllerProvider)
        .restorePoint(repo, point, shownByCaller: () => true);
    if (result.outcome != ActionOutcome.success) {
      final message = result.message;
      if (message != null && context.mounted) {
        _failed(context, op, message);
      }
      return;
    }
    _ref.read(operationsProvider.notifier).markUndone(op.id);
    if (_ref.read(activeWorkspaceIdProvider) == repo.id &&
        _ref.read(mainViewProvider) == MainView.graph &&
        _ref.read(commitSearchProvider(repo.id)).isEmpty) {
      final restored = _ref.read(status).asData?.value.headSha;
      if (restored != null && restored != before) {
        _ref.read(selectedCommitShaProvider.notifier).state = restored;
        _ref.read(scrollRequestProvider.notifier).show(repo.id, restored);
      }
    }
    if (plan.message case final message?) {
      await _returnMessage(repo, message, back: !op.isUndo);
    }
    if (!putBack) return;
    for (final MapEntry(key: branch, value: sha)
        in plan.serverBranches.entries) {
      if (!context.mounted) return;
      await _ref
          .read(gitActionsControllerProvider)
          .restoreRemoteBranch(context, repo, branch, sha);
    }
  }

  /// What [op] is about: the undo of a redo undoes the action itself, and the
  /// undo of an undo does it again.
  static String actionOf(RunningOperation op) =>
      op.isUndo || op.isRedo ? op.label.substring('Undo '.length) : op.label;

  String? _elsewhere(RunningOperation op) =>
      _ref.read(otherRepoNameProvider(op.repo!));

  /// A line that names the repository of [op] when it is not the open one.
  String _where(RunningOperation op) => switch (_elsewhere(op)) {
    final name? => '\nIn $name, which is not the repository on screen',
    null => '',
  };

  /// Puts the [message] of an undone commit in the draft of the next one,
  /// before what was typed there since; with [back] false takes it out again.
  Future<void> _returnMessage(
    RepoLocation repo,
    String message, {
    required bool back,
  }) async {
    final template = await _ref
        .read(gitCommitTemplateReaderProvider)
        .read(repo);
    _ref.read(commitDraftsProvider.notifier).change(repo.id, (draft) {
      final typed = draft.message?.trim() ?? '';
      if (!back) {
        return typed != message
            ? draft
            : CommitDraft(
                amend: draft.amend,
                signOff: draft.signOff,
                sign: draft.sign,
              );
      }
      if (typed.startsWith(message)) return draft;
      return draft.copyWith(
        message: typed.isEmpty || typed == template?.trim()
            ? message
            : '$message\n\n${draft.message}',
      );
    });
  }

  /// The next step for an action a server already has: a commit that takes it
  /// back, or a branch with the commits a push replaced.
  Future<void> _askNewWork(
    BuildContext context,
    RepoLocation repo,
    UndoPlan plan,
  ) async {
    final controller = _ref.read(gitActionsControllerProvider);
    if (plan.replaced case final old?) {
      await controller.createBranch(
        repo,
        'before-push-${old.short()}',
        at: old,
      );
    } else {
      await controller.revert(repo, plan.revertable!);
    }
  }

  Future<_Choice?> _askSent(
    BuildContext context,
    RunningOperation op,
    UndoPlan plan,
    String server,
  ) => _ask(
    context,
    title: op.isUndo ? 'Already undone on the server' : 'Already on the server',
    body:
        '${actionOf(op)}${_where(op)}\n\n'
        '$server has ${op.isUndo ? 'the undo, and a redo' : 'it, and an undo'} '
        'changes only this computer. '
        '${plan.replaced != null
            ? 'The commits the push replaced can come back here on a new '
                  'branch, for you to compare or push.'
            : plan.revertable != null
            ? 'A new commit that takes it back can be pushed like any other.'
            : 'Others may have built on it, so the server keeps it until you '
                  'push something else.'}',
    choices: [
      ('${op.isUndo ? 'Redo' : 'Undo'} on this computer only', _Choice.here),
      if (plan.replaced != null)
        ('Put the old commits on a new branch', _Choice.newCommit)
      else if (plan.revertable != null)
        ('Revert with a new commit', _Choice.newCommit),
    ],
  );

  Future<_Choice?> _askServerBranches(
    BuildContext context,
    RunningOperation op,
    UndoPlan plan,
  ) {
    final branches = plan.serverBranches.keys.join(', ');
    return _ask(
      context,
      title: 'Also removed on the server',
      body:
          '${actionOf(op)}${_where(op)}\n\n'
          'An undo changes only this computer. Putting $branches back on the '
          'server is a push.',
      choices: const [
        ('Undo on this computer only', _Choice.here),
        ('Undo and push', _Choice.server),
      ],
    );
  }

  /// Asks which of [choices] to do; the last one is the suggested one.
  Future<_Choice?> _ask(
    BuildContext context, {
    required String title,
    required String body,
    required List<(String, _Choice)> choices,
  }) => showDialog<_Choice>(
    context: context,
    builder: (context) => AppDialog(
      title: title,
      width: 560,
      content: Text(
        body,
        style: AppTypography.of(
          context,
        ).body.copyWith(color: AppPalette.of(context).fg2),
      ),
      actions: [
        AppButton.secondary(
          label: 'Cancel',
          onPressed: () => Navigator.pop(context),
        ),
        for (final (label, choice) in choices)
          AppButton(
            label: label,
            kind: choice == choices.last.$2
                ? AppButtonKind.primary
                : AppButtonKind.secondary,
            autofocus: choice == choices.last.$2,
            onPressed: () => Navigator.pop(context, choice),
          ),
      ],
    ),
  );

  void _failed(
    BuildContext context,
    RunningOperation op,
    String message,
  ) => _ref
      .read(actionFeedbackProvider)
      .showActionFailure(
        message,
        label: op.isUndo ? 'Nothing was done again' : 'Nothing was undone',
        retry: () => recover(op.repo!, op.point!),
        retryLabel: 'Recover to a new place…',
      );

  /// Copies what restore point [point] saved to a new folder the user picks the
  /// place of, and to new branches and stashes.
  Future<void> recover(RepoLocation repo, String point) async {
    final parent = await _ref
        .read(folderPickerProvider)
        .pickFolder('Folder for the copy');
    if (parent == null) return;
    if (p.equals(repo.path, parent) || p.isWithin(repo.path, parent)) {
      return _ref
          .read(actionFeedbackProvider)
          .showActionFailure(
            'Choose a folder outside this repository, or the copy would show '
            'up among its files.',
            label: 'Nothing was copied',
            retry: () => recover(repo, point),
            retryLabel: 'Choose another folder…',
          );
    }
    final now = DateFormat('yyyy-MM-dd-HHmmss').format(DateTime.now());
    await _ref
        .read(gitActionsControllerProvider)
        .recoverPoint(repo, point, p.join(parent, 'gitopen-copy-$now'));
  }
}

enum _Choice { here, server, newCommit }

/// The history of a text field that leaves the undo keys to the window when it
/// has nothing of its own to take back.
class FieldHistory extends UndoHistoryController {
  FieldHistory(this._text) : _start = _text.text;
  final TextEditingController _text;
  final String _start;

  /// Whether the field uses the key of an undo, or of a redo. What was just
  /// typed is not in [value] yet.
  bool uses({required bool redo}) =>
      value.canUndo || (redo ? value.canRedo : _text.text != _start);
}

/// The keys of [keys], left to a text field that has the focus, to what is over
/// the window and to the next press when they are held down.
class UndoActivator extends ShortcutActivator {
  const UndoActivator(this.keys, {required this.enabled});
  final ShortcutActivator keys;
  final bool Function() enabled;

  @override
  Iterable<LogicalKeyboardKey>? get triggers => keys.triggers;

  @override
  bool accepts(KeyEvent event, HardwareKeyboard state) {
    if (event is KeyRepeatEvent || !keys.accepts(event, state)) return false;
    final field = FocusManager.instance.primaryFocus?.context
        ?.findAncestorWidgetOfExactType<EditableText>();
    final isFree = switch (field?.undoController) {
      final FieldHistory history => !history.uses(
        redo:
            event.logicalKey == LogicalKeyboardKey.keyY ||
            event.logicalKey == LogicalKeyboardKey.keyZ && state.isShiftPressed,
      ),
      _ => field == null || field.readOnly,
    };
    return isFree && enabled();
  }

  @override
  String debugDescribeKeys() => keys.debugDescribeKeys();
}
