import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/operations/action_feedback.dart';

/// Whether what [context] shows of [repo] is still on screen. A slow folder can
/// open under a menu or a dialog, which must not act on what went away.
bool isOnScreen(BuildContext context, RepoLocation repo) {
  if (!context.mounted) return false;
  final shown = ProviderScope.containerOf(
    context,
    listen: false,
  ).read(activeWorkspaceIdProvider);
  return shown == null || shown == repo.id;
}

/// The same for the dialog of [context], just before it acts on [repo]: when
/// another repository is there, the dialog closes and the window says why.
bool closeUnlessOnScreen(BuildContext context, RepoLocation repo) {
  if (isOnScreen(context, repo)) return true;
  ProviderScope.containerOf(context, listen: false)
      .read(actionFeedbackProvider)
      .showActionFailure(
        'Another repository was opened meanwhile. Nothing was done to '
        '"${repo.displayName}".',
      );
  Navigator.pop(context);
  return false;
}
