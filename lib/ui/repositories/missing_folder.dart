import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/application/main_view_provider.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/workspaces/repository_validator.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/operations/action_feedback.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';

bool folderMissing(Object error) =>
    error is RepositoryValidationException &&
    error.kind == RepositoryValidationError.missing;

Future<void> showMissingFolder(BuildContext context, RepoLocation repo) =>
    showDialog<void>(
      context: context,
      builder: (context) => AppDialog(
        title: 'The folder no longer exists',
        content: Text(repo.path),
        actions: [
          AppButton.secondary(
            label: 'Cancel',
            onPressed: () => Navigator.pop(context),
          ),
          MissingFolderActions(
            repo,
            compact: false,
            onDone: () => Navigator.pop(context),
          ),
        ],
      ),
    );

class MissingFolderActions extends ConsumerStatefulWidget {
  const MissingFolderActions(
    this.repo, {
    this.onDone,
    this.compact = true,
    super.key,
  });
  final RepoLocation repo;
  final bool compact;
  final VoidCallback? onDone;

  @override
  ConsumerState<MissingFolderActions> createState() =>
      _MissingFolderActionsState();
}

class _MissingFolderActionsState extends ConsumerState<MissingFolderActions> {
  bool _busy = false;

  Future<void> _change({required bool find}) async {
    if (_busy) return;
    setState(() => _busy = true);
    final repo = widget.repo;
    final manager = ref.read(workspaceManagerProvider.notifier);
    final organiser = ref.read(repoOrganizerProvider.notifier);
    final active = ref.read(activeWorkspaceIdProvider.notifier);
    final view = ref.read(mainViewProvider.notifier);
    final feedback = ref.read(actionFeedbackProvider);
    try {
      RepoLocation? found;
      if (find) {
        final path = await ref
            .read(folderPickerProvider)
            .pickFolder('Find the folder');
        if (path == null || !mounted) return;
        final awaited = askForRepository(
          ProviderScope.containerOf(context, listen: false),
        );
        found = (await manager.open(path)).location;
        if (awaited()) {
          active.state = found.id;
          view.state = MainView.graph;
        }
      }
      // A cancelled or invalid choice must leave the original entry intact.
      if (found?.id != repo.id) {
        await manager.remove(repo.id);
        if (active.state == repo.id) active.state = found?.id;
      }
      await organiser.refresh();
      if (mounted) widget.onDone?.call();
    } on Object catch (error) {
      if (mounted) widget.onDone?.call();
      feedback.showActionFailure('$error', label: repo.displayName);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Wrap(
    spacing: AppSpacing.of(context).xs,
    children: [
      AppButton.secondary(
        label: 'Find the folder…',
        compact: widget.compact,
        onPressed: _busy ? null : () => _change(find: true),
      ),
      AppButton.secondary(
        label: 'Remove from the list',
        compact: widget.compact,
        onPressed: _busy ? null : () => _change(find: false),
      ),
    ],
  );
}
