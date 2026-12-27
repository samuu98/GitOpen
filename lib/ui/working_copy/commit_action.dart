import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:gitopen/application/git/commit_request.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/working_copy/commit_draft.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/git/action_runner.dart';
import 'package:gitopen/ui/git/git_actions_controller.dart';
import 'package:gitopen/ui/operations/action_feedback.dart';
import 'package:gitopen/ui/working_copy/staging.dart';

/// The commit template of a repository, null without one.
final commitTemplateProvider = FutureProvider.autoDispose
    .family<String?, RepoLocation>(
      (ref, repo) => ref.read(gitCommitTemplateReaderProvider).read(repo),
    );

/// The repositories a commit is being made in.
final commitActionProvider = NotifierProvider<CommitAction, Set<RepoId>>(
  CommitAction.new,
);

/// Files taken in full when a commit was refused. A later edit to one of
/// these is different from deliberately taking just part of a file.
final refusedFilesProvider = StateProvider.family<Set<String>, RepoId>(
  (_, _) => const {},
);

/// Makes a commit out of the draft of a repository. It outlives the view that
/// asked for it: a commit goes on, and ends, while another view is shown.
class CommitAction extends Notifier<Set<RepoId>> {
  @override
  Set<RepoId> build() => const {};

  Future<void> commit(
    BuildContext context,
    RepoLocation repo, {
    required ValueChanged<String> onMessageError,
    bool thenPush = false,
  }) async {
    if (state.contains(repo.id)) return;
    // The view may be gone by the time the push asks for a password.
    final root = Navigator.of(context, rootNavigator: true);
    state = {...state, repo.id};
    var committed = false;
    try {
      committed = await _commit(repo, onMessageError);
    } finally {
      if (ref.mounted) state = {...state}..remove(repo.id);
    }
    if (!committed || !thenPush) return;
    if (root.mounted) {
      await ref.read(gitActionsControllerProvider).push(root.context, repo);
    } else if (ref.mounted) {
      _say(repo, 'The commit was made, but it was not pushed.', 'Push');
    }
  }

  /// Runs [body], which makes commits out of what is taken: until it ends, no
  /// commit starts and nothing is taken or given back.
  Future<void> hold(RepoLocation repo, Future<void> Function() body) async {
    if (state.contains(repo.id)) return;
    state = {...state, repo.id};
    try {
      await body();
    } finally {
      if (ref.mounted) state = {...state}..remove(repo.id);
    }
  }

  Future<bool> _commit(
    RepoLocation repo,
    ValueChanged<String> onMessageError,
  ) async {
    // What was just taken belongs to this commit.
    if (!await ref.read(stagingProvider(repo).notifier).settled) {
      _say(
        repo,
        'Not committed: some of what was taken is not in it.',
        'Commit',
      );
      return false;
    }
    final draft = ref.read(commitDraftsProvider.notifier).of(repo.id);
    final settings = ref.read(appSettingsProvider);
    final label = draft.amend ? 'Amend commit' : 'Commit';
    final String message;
    try {
      final written = await _message(repo, draft, onMessageError);
      if (written == null) return false;
      message = written;
    } on Object catch (error) {
      _say(repo, '$error', label);
      return false;
    }
    final taken = {
      for (final file in ref.read(shownFilesProvider(repo)))
        if (file.inIndex && !file.onDisk) file.path,
    };
    final run = await ref
        .read(actionRunnerProvider)
        .runAndRefresh<GitResult<CommitSha>>(
          key: 'working-copy:commit',
          repo: repo,
          scopes: const {
            RefreshScope.status,
            RefreshScope.graph,
            RefreshScope.sidebar,
            RefreshScope.workingCopy,
          },
          label: label,
          failed: (value) => value is GitFailure<CommitSha>,
          successMessage: draft.amend ? 'Commit amended' : 'Commit created',
          action: () async {
            final result = await ref
                .read(gitWriteOperationsProvider)
                .commit(
                  repo,
                  CommitRequest(
                    message: message,
                    amend: draft.amend,
                    signOff: draft.signOff ?? settings.commitSignoffDefault,
                    sign: draft.sign ?? settings.gpgSignByDefault,
                  ),
                );
            if (result is GitSuccess<CommitSha>) {
              ref.read(commitDraftsProvider.notifier).clear(repo.id);
            }
            return result;
          },
        );
    if (run.value case final GitFailure<CommitSha> failure) {
      final refused = ref.read(refusedFilesProvider(repo.id).notifier);
      refused.state = {...refused.state, ...taken};
      _say(repo, failure.message, label);
    } else if (run.value is GitSuccess<CommitSha>) {
      ref.invalidate(refusedFilesProvider(repo.id));
    }
    return run.value is GitSuccess<CommitSha>;
  }

  /// The message to commit with, or null after saying what is missing.
  Future<String?> _message(
    RepoLocation repo,
    CommitDraft draft,
    ValueChanged<String> onMessageError,
  ) async {
    final template =
        (await ref.read(gitCommitTemplateReaderProvider).read(repo))?.trim() ??
        '';
    final text = (draft.message ?? template).trim();
    final untouched = template.isNotEmpty && text == template;
    if (text.isNotEmpty && !untouched) return text;
    if (!draft.amend) {
      onMessageError(
        untouched
            ? 'Edit the commit template before committing.'
            : 'Write a message before committing.',
      );
      return null;
    }
    final git = ref.read(gitReadOperationsProvider);
    final head = (await git.getStatus(repo)).headSha;
    final kept = head == null
        ? null
        : (await git.getCommitFullMessage(repo, head))?.trim();
    if (kept != null && kept.isNotEmpty) return kept;
    onMessageError(
      head == null
          ? 'There is no commit to amend yet.'
          : 'The commit has no message to keep. Write one.',
    );
    return null;
  }

  void _say(RepoLocation repo, String message, String label) => ref
      .read(actionFeedbackProvider)
      .showActionFailure(message, label: label, repo: repo);
}
