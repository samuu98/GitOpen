import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/auth/auth_profile.dart';
import 'package:gitopen/application/auth/auth_resolver.dart';
import 'package:gitopen/application/github/github_api.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/common/app_empty_state.dart';
import 'package:gitopen/ui/common/app_panel_state.dart';
import 'package:gitopen/ui/dialogs/auth_dialog.dart';
import 'package:gitopen/ui/operations/action_feedback.dart';

/// Signs in for [repo], or again with the account that has [expired].
Future<void> _signIn(
  BuildContext context,
  WidgetRef ref,
  RepoLocation repo, {
  AuthProfile? expired,
}) async {
  // The view that asked can be gone by the time it ends.
  final settings = ref.read(appSettingsProvider.notifier);
  final container = ProviderScope.containerOf(context, listen: false);
  final feedback = ref.read(actionFeedbackProvider);
  final profile = await AuthDialog.show(
    context,
    'github.com',
    editing: expired,
    again: true,
  );
  if (profile == null) return;
  await settings.setAuthBinding(
    accountBindingKey(repo.id.value, profile.spec),
    profile.id,
  );
  if (expired != null && profile.id != expired.id) {
    final someoneElse =
        profile.isNamed &&
        profile.username.toLowerCase() != expired.username.toLowerCase();
    feedback.showActionSuccess(
      '${someoneElse ? 'Signed in as ${profile.username}' : 'GitHub did not '
                'say who signed in'}. '
      'It is saved as a new account, which only this repository uses.',
    );
  }
  container.invalidate(repoActiveProfileProvider(repo));
}

class GitHubSignInCta extends ConsumerWidget {
  const GitHubSignInCta({required this.repo, super.key});

  final RepoLocation repo;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return AppEmptyState(
      icon: Icons.cloud_off_outlined,
      title: 'Sign in to GitHub',
      message: 'Sign in to see pull requests and workflow runs.',
      actionIcon: Icons.login,
      actionLabel: 'Sign in with GitHub',
      onAction: () => unawaited(_signIn(context, ref, repo)),
    );
  }
}

class GitHubApiErrorView extends ConsumerWidget {
  const GitHubApiErrorView({
    required this.repo,
    required this.error,
    required this.onRetry,
    super.key,
  });

  final RepoLocation repo;
  final Object error;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (error case GitHubApiException(
      kind: GitHubApiErrorKind.auth,
      message: final why,
    )) {
      final expired = ref.watch(repoActiveProfileProvider(repo)).value;
      // The same token would be refused again.
      return AppEmptyState(
        icon: Icons.lock_outline,
        title: 'GitHub does not let this account in',
        message: why,
        actionIcon: Icons.login,
        actionLabel: 'Sign in again',
        onAction: () =>
            unawaited(_signIn(context, ref, repo, expired: expired)),
      );
    }
    final (icon, message) = switch (error) {
      GitHubApiException(kind: GitHubApiErrorKind.network) => (
        Icons.cloud_off_outlined,
        'GitHub does not answer',
      ),
      GitHubApiException(kind: GitHubApiErrorKind.rateLimit) => (
        Icons.hourglass_empty,
        'GitHub limits the requests for now',
      ),
      GitHubApiException(kind: GitHubApiErrorKind.notFound) => (
        Icons.search_off,
        'GitHub does not show this to the account',
      ),
      _ => (Icons.error_outline, 'GitHub request failed'),
    };
    return AppErrorState(
      icon: icon,
      message: message,
      detail: '$error',
      onRetry: onRetry,
    );
  }
}
