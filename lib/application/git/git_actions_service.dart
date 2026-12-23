import 'dart:async';

import 'package:gitopen/application/auth/auth_spec.dart';
import 'package:gitopen/application/auth/git_url.dart';
import 'package:gitopen/application/auth/remote_auth.dart';
import 'package:gitopen/application/git/auth_failure_classifier.dart';
import 'package:gitopen/application/git/git_action_ports.dart';
import 'package:gitopen/application/git/git_progress.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/git/merge_outcome.dart';
import 'package:gitopen/application/git/restore_points.dart';
import 'package:gitopen/application/operations/running_operation.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/refs/stash.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';

/// How an action finished, from the caller's point of view.
enum ActionOutcome {
  /// The operation completed cleanly.
  success,

  /// The operation paused on a conflict the user must resolve.
  conflict,

  /// The operation could not complete (already surfaced to the user via the
  /// progress sink / a message).
  failed,
}

/// Severity of a user-facing message attached to an [ActionResult].
enum MessageSeverity {
  /// Neutral information.
  info,

  /// A successful outcome worth confirming.
  success,

  /// An error the user should notice.
  error,
}

/// The declarative result of a git action: what happened, and an optional
/// message for the UI adapter to surface.
final class ActionResult {
  const ActionResult(
    this.outcome, {
    this.message,
    this.severity,
    this.operationId,
  });

  /// What happened.
  final ActionOutcome outcome;

  /// Optional user-facing message (the adapter shows it as a snackbar).
  final String? message;

  /// Severity of [message], when present.
  final MessageSeverity? severity;

  /// Progress record this action started and did **not** finish: the UI
  /// adapter marks it successful only once the affected views have reloaded,
  /// so a spinner never ends before the result is on screen.
  final String? operationId;

  /// The same result, carrying [id] as its unfinished progress record.
  ActionResult withOperation(String? id) => ActionResult(
    outcome,
    message: message,
    severity: severity,
    operationId: id ?? operationId,
  );
}

/// Pure application-layer orchestrator for git actions.
///
/// Owns the sequencing every UI call site used to duplicate: drive the op
/// through a [ProgressSink], classify failures, run the auth-retry loop via an
/// [AuthPrompt], and hand back a declarative [ActionResult] (what happened
/// + any message). It depends only on the application interfaces and injected
/// ports — no Flutter, no `dart:io`, no infrastructure — so it is unit-testable
/// with fakes. The composition root injects `errorText` (the only code that
/// knows how to read git's stderr off a thrown infrastructure exception).
final class GitActionsService {
  GitActionsService({
    required GitWriteOperations write,
    required RestorePoints restorePoints,
    required Future<RemoteAuth?> Function(RemoteRequest request) resolveProfile,
    required String Function(Object error) errorText,
    AuthFailureClassifier classifier = const AuthFailureClassifier(),
    LoggerPort? log,
  }) : _write = write,
       _restorePoints = restorePoints,
       _resolveProfile = resolveProfile,
       _errorText = errorText,
       _classifier = classifier,
       _log = log;

  final GitWriteOperations _write;
  final RestorePoints _restorePoints;
  final Future<RemoteAuth?> Function(RemoteRequest request) _resolveProfile;
  final String Function(Object error) _errorText;
  final AuthFailureClassifier _classifier;
  final LoggerPort? _log;

  /// `git fetch` with progress + auth-retry.
  Future<ActionResult> fetch(
    RepoLocation repo, {
    required AuthPrompt prompt,
    required ProgressSink progress,
  }) {
    return _runStream(
      OpKind.fetch,
      'Fetching origin',
      RemoteRequest(repo),
      (auth) => _write.fetch(repo, auth: auth),
      prompt: prompt,
      progress: progress,
    );
  }

  /// `git pull` (with the caller-chosen [strategy]) with progress + auth-retry.
  Future<ActionResult> pull(
    RepoLocation repo,
    PullStrategy strategy, {
    required AuthPrompt prompt,
    required ProgressSink progress,
  }) {
    return _runStream(
      OpKind.pull,
      'Pulling',
      RemoteRequest(repo),
      (auth) => _write.pull(repo, strategy, auth: auth),
      prompt: prompt,
      progress: progress,
    );
  }

  /// `git push` with progress + auth-retry. The optional knobs map straight
  /// onto the write op: [remote]+[branch] push one ref, [forceWithLease]
  /// adds --force-with-lease, [pushTags] adds --tags.
  Future<ActionResult> push(
    RepoLocation repo, {
    required AuthPrompt prompt,
    required ProgressSink progress,
    String? remote,
    String? branch,
    bool forceWithLease = false,
    bool pushTags = false,
  }) {
    final label = forceWithLease
        ? 'Force-pushing'
        : pushTags
        ? 'Pushing tags'
        : branch != null
        ? 'Pushing $branch'
        : 'Pushing';
    return _runStream(
      OpKind.push,
      label,
      RemoteRequest(repo, remote: remote, push: true),
      (auth) => _write.push(
        repo,
        remote: remote,
        ref: branch == null ? null : 'refs/heads/$branch',
        forceWithLease: forceWithLease,
        pushTags: pushTags,
        auth: auth,
      ),
      prompt: prompt,
      progress: progress,
    );
  }

  /// `git push <remote> <tag>` — pushes exactly one tag ref, with progress +
  /// auth-retry.
  Future<ActionResult> pushTag(
    RepoLocation repo,
    String tagName, {
    required AuthPrompt prompt,
    required ProgressSink progress,
    String remote = 'origin',
  }) {
    return _runStream(
      OpKind.push,
      'Pushing tag $tagName',
      RemoteRequest(repo, remote: remote, push: true),
      (auth) => _write.push(
        repo,
        remote: remote,
        ref: 'refs/tags/$tagName',
        auth: auth,
      ),
      prompt: prompt,
      progress: progress,
    );
  }

  /// `git push <remote> --delete <branch>` — deletes [remoteRef]
  /// (`<remote>/<branch>`) on the server while it is at [sha], with progress +
  /// auth-retry.
  Future<ActionResult> deleteRemoteBranch(
    RepoLocation repo,
    String remoteRef, {
    required String sha,
    required AuthPrompt prompt,
    required ProgressSink progress,
  }) {
    return _runStream(
      OpKind.push,
      'Deleting $remoteRef',
      RemoteRequest(repo, remoteRef: remoteRef, push: true),
      (auth) =>
          _write.deleteRemoteBranch(repo, remoteRef, sha: sha, auth: auth),
      prompt: prompt,
      progress: progress,
    );
  }

  /// Puts back a server branch a restore point holds. Always a step of its
  /// own, because everyone who uses the server sees it.
  Future<ActionResult> restoreRemoteBranch(
    RepoLocation repo,
    String remoteRef, {
    required String sha,
    required AuthPrompt prompt,
    required ProgressSink progress,
  }) {
    return _runStream(
      OpKind.push,
      'Restoring $remoteRef',
      RemoteRequest(repo, remoteRef: remoteRef, push: true),
      (auth) =>
          _write.restoreRemoteBranch(repo, remoteRef, sha: sha, auth: auth),
      prompt: prompt,
      progress: progress,
    );
  }

  /// `git fetch <remote>` with progress + auth-retry.
  Future<ActionResult> fetchRemote(
    RepoLocation repo,
    String remote, {
    required AuthPrompt prompt,
    required ProgressSink progress,
  }) {
    return _runStream(
      OpKind.fetch,
      'Fetching $remote',
      RemoteRequest(repo, remote: remote),
      (auth) => _write.fetch(repo, remote: remote, auth: auth),
      prompt: prompt,
      progress: progress,
    );
  }

  /// Materialises GitHub PR [number] as the local branch `pr/<number>`
  /// (forced fetch of `pull/<number>/head`) and checks it out. The fetch has
  /// progress + auth-retry; a fetch failure stops before the checkout.
  Future<ActionResult> checkoutPullRequest(
    RepoLocation repo,
    int number, {
    required AuthPrompt prompt,
    required ProgressSink progress,
  }) async {
    final branch = 'pr/$number';
    final fetched = await _runStream(
      OpKind.fetch,
      'Fetching PR #$number',
      RemoteRequest(repo, remote: 'origin'),
      (auth) => _write.fetchRefspec(
        repo,
        'origin',
        '+pull/$number/head:refs/heads/$branch',
        auth: auth,
      ),
      prompt: prompt,
      progress: progress,
    );
    if (fetched.outcome != ActionOutcome.success) return fetched;
    final checkedOut = await _simple('Checkout', _write.checkout(repo, branch));
    final id = fetched.operationId;
    if (checkedOut.outcome != ActionOutcome.success) {
      // The fetch itself did complete; close its record here because the
      // failed checkout ends the action before any refresh.
      if (id != null) progress.success(id);
      return checkedOut;
    }
    return checkedOut.withOperation(id);
  }

  // ---- Local (non-streaming) actions ------------------------------------
  // No auth / progress streaming; each maps the write op's GitResult to a
  // declarative ActionResult. Conflict-bearing ops report
  // ActionOutcome.conflict so the UI surfaces the conflicts panel.

  Future<ActionResult> bisectStart(
    RepoLocation repo,
    String bad,
    String good,
  ) => _simple(
    'Start bisect',
    _write.bisectStart(repo, bad, good),
  );

  Future<ActionResult> bisectGood(RepoLocation repo) =>
      _simple('Bisect good', _write.bisectGood(repo));

  Future<ActionResult> bisectBad(RepoLocation repo) =>
      _simple('Bisect bad', _write.bisectBad(repo));

  Future<ActionResult> bisectSkip(RepoLocation repo) =>
      _simple('Bisect skip', _write.bisectSkip(repo));

  Future<ActionResult> bisectReset(RepoLocation repo) => _simple(
    'Reset bisect',
    _write.bisectReset(repo),
  );

  /// `git merge <ref>` with the given [strategy].
  Future<ActionResult> merge(
    RepoLocation repo,
    String ref,
    MergeStrategy strategy,
  ) async => _conflictable(
    await _write.merge(repo, ref, strategy: strategy),
    'Merge',
    (o) => o is MergeConflict ? o.conflictedPaths : null,
  );

  /// `git rebase <upstream>`.
  Future<ActionResult> rebase(RepoLocation repo, String upstream) async =>
      _conflictable(
        await _write.rebase(repo, upstream),
        'Rebase',
        (o) => o is RebaseConflict ? o.conflictedPaths : null,
      );

  /// `git cherry-pick <sha>`.
  Future<ActionResult> cherryPick(RepoLocation repo, CommitSha sha) async =>
      _conflictable(
        await _write.cherryPick(repo, sha),
        'Cherry-pick',
        (o) => o is CherryPickConflict ? o.conflictedPaths : null,
      );

  /// `git revert <sha>`.
  Future<ActionResult> revert(RepoLocation repo, CommitSha sha) async =>
      _conflictable(
        await _write.revert(repo, sha),
        'Revert',
        (o) => o is RevertConflict ? o.conflictedPaths : null,
      );

  /// `git reset --<mode>` to [to].
  Future<ActionResult> reset(
    RepoLocation repo,
    CommitSha to,
    ResetMode mode,
  ) => _simple(
    'Reset',
    _restorePoints.protect(
      repo,
      'Reset to ${to.short()}',
      RestoreWriteSet.reset(to, mode),
      () => _write.reset(repo, to, mode),
    ),
  );

  /// `git rebase -i` driven by a scripted [plan] (no editor). Conflict-bearing,
  /// like [rebase].
  Future<ActionResult> interactiveRebase(
    RepoLocation repo,
    CommitSha onto,
    List<RebaseTodoEntry> plan,
  ) async => _conflictable(
    await _write.interactiveRebase(repo, onto, plan),
    'Rebase',
    (o) => o is RebaseConflict ? o.conflictedPaths : null,
  );

  /// Rewrites [sha]'s commit message via a scripted `rebase -i` (reword).
  /// Conflict-bearing like [rebase].
  Future<ActionResult> rewordCommit(
    RepoLocation repo,
    CommitSha sha,
    String message,
  ) async => _conflictable(
    await _write.rewordCommit(repo, sha, message),
    'Reword',
    (o) => o is RebaseConflict ? o.conflictedPaths : null,
  );

  /// Starts a rebase paused at [sha] so the user can amend it; the in-progress
  /// panel then offers Continue/Abort.
  Future<ActionResult> editAtCommit(RepoLocation repo, CommitSha sha) async {
    final result = await _write.editAtCommit(repo, sha);
    return switch (result) {
      GitSuccess(value: RebaseStoppedForEdit()) => const ActionResult(
        ActionOutcome.success,
        message:
            'Rebase paused at the commit — amend it, then Continue '
            'in the panel below.',
        severity: MessageSeverity.info,
      ),
      GitSuccess(value: final RebaseConflict c) => ActionResult(
        ActionOutcome.conflict,
        message:
            'Edit conflict in ${c.conflictedPaths.length} file(s). '
            'Resolve in the conflicts panel below.',
        severity: MessageSeverity.error,
      ),
      GitSuccess() => const ActionResult(
        ActionOutcome.success,
      ),
      GitFailure(:final message) => ActionResult(
        ActionOutcome.failed,
        message: 'Edit failed: $message',
        severity: MessageSeverity.error,
      ),
    };
  }

  // ---- Ref / stash CRUD ---------------------------------------------------
  // Pure bookkeeping ops: success refreshes reads; failure surfaces the git
  // error (these call sites used to ignore it).

  /// Switches branches or detaches at an explicit tag or commit.
  Future<ActionResult> checkout(
    RepoLocation repo,
    String ref, {
    bool detach = false,
  }) => _simple('Checkout', _write.checkout(repo, ref, detach: detach));

  /// `git checkout --track <remoteRef>` — checks a remote branch out as a
  /// new local tracking branch.
  Future<ActionResult> checkoutTrack(RepoLocation repo, String remoteRef) =>
      _simple('Checkout', _write.checkoutTrack(repo, remoteRef));

  /// `git branch <name>` (optionally at [at], optionally checked out).
  Future<ActionResult> createBranch(
    RepoLocation repo,
    String name, {
    CommitSha? at,
    bool checkout = false,
  }) => _simple(
    'Create branch',
    _write.createBranch(repo, name, at: at, checkout: checkout),
  );

  /// `git branch -m <old> <new>`.
  Future<ActionResult> renameBranch(
    RepoLocation repo,
    String oldName,
    String newName,
  ) => _simple('Rename branch', _write.renameBranch(repo, oldName, newName));

  /// `git branch --set-upstream-to=<upstream> <branch>`.
  Future<ActionResult> setUpstream(
    RepoLocation repo,
    String branch,
    String upstream,
  ) => _simple('Set upstream', _write.setUpstream(repo, branch, upstream));

  /// `git tag <name>` (optionally annotated, optionally at [at]).
  Future<ActionResult> createTag(
    RepoLocation repo,
    String name, {
    CommitSha? at,
    String? message,
  }) => _simple(
    'Create tag',
    _write.createTag(repo, name, at: at, message: message),
  );

  /// `git tag -d <name>`.
  Future<ActionResult> deleteTag(RepoLocation repo, String name) =>
      _simple('Delete tag', _write.deleteTag(repo, name));

  /// `git stash push`.
  Future<ActionResult> stashSave(
    RepoLocation repo,
    String message, {
    bool includeUntracked = false,
    bool stagedOnly = false,
    List<String> paths = const [],
  }) => _simple(
    'Stash',
    _write.stashSave(
      repo,
      message,
      includeUntracked: includeUntracked,
      stagedOnly: stagedOnly,
      paths: paths,
    ),
  );

  Future<ActionResult> stashPatch(
    RepoLocation repo,
    List<String> patches,
    String message, {
    List<String>? worktreePatches,
  }) => _simple(
    'Stash',
    _write.stashPatch(repo, patches, message, worktreePatches: worktreePatches),
  );

  /// Applies exactly [stash].
  Future<ActionResult> stashApply(RepoLocation repo, Stash stash) => _simple(
    'Stash apply',
    _restorePoints.protect(
      repo,
      'Apply stash "${stash.message}"',
      RestoreWriteSet.stashApply(stash.sha),
      () => _write.stashApply(repo, stash),
    ),
  );

  /// Applies [stash], then drops it.
  Future<ActionResult> stashPop(RepoLocation repo, Stash stash) => _simple(
    'Stash pop',
    _restorePoints.protect(
      repo,
      'Pop stash "${stash.message}"',
      RestoreWriteSet.stashApply(stash.sha),
      () => _write.stashPop(repo, stash),
    ),
  );

  /// Drops exactly [stash].
  Future<ActionResult> stashDrop(RepoLocation repo, Stash stash) => _simple(
    'Stash drop',
    _restorePoints.protect(
      repo,
      'Drop stash "${stash.message}"',
      const RestoreWriteSet.stashDrop(),
      () => _write.stashDrop(repo, stash),
    ),
  );

  /// Resolves a conflicted file by taking one side wholesale.
  Future<ActionResult> takeConflictSide(
    RepoLocation repo,
    String path, {
    required bool ours,
  }) => _simple(
    'Resolve',
    _write.takeConflictSide(repo, path, ours: ours),
  );

  /// Discards the hunks in [patch] from the working tree.
  Future<ActionResult> discardHunk(RepoLocation repo, String patch) =>
      _simple('Discard', _write.discardPatch(repo, patch));

  // ---- In-progress-op flow control ---------------------------------------
  // Abort/continue for merge/cherry-pick/revert/rebase. These end (or advance)
  // an in-progress op, so they refresh the repo state too — and, on continue,
  // the reads cache, since a continue creates a commit.

  /// `git merge --abort`.
  Future<ActionResult> mergeAbort(RepoLocation repo) =>
      _simple('Abort merge', _write.mergeAbort(repo));

  /// `git merge --continue`.
  Future<ActionResult> mergeContinue(RepoLocation repo) => _simple(
    'Continue merge',
    _write.mergeContinue(repo),
  );

  /// `git cherry-pick --abort`.
  Future<ActionResult> cherryPickAbort(RepoLocation repo) => _simple(
    'Abort cherry-pick',
    _write.cherryPickAbort(repo),
  );

  /// `git cherry-pick --continue`.
  Future<ActionResult> cherryPickContinue(RepoLocation repo) => _simple(
    'Continue cherry-pick',
    _write.cherryPickContinue(repo),
  );

  /// `git revert --abort`.
  Future<ActionResult> revertAbort(RepoLocation repo) => _simple(
    'Abort revert',
    _write.revertAbort(repo),
  );

  /// `git revert --continue`.
  Future<ActionResult> revertContinue(RepoLocation repo) => _simple(
    'Continue revert',
    _write.revertContinue(repo),
  );

  /// `git rebase --abort`.
  Future<ActionResult> rebaseAbort(RepoLocation repo) => _simple(
    'Abort rebase',
    _write.rebaseAbort(repo),
  );

  /// `git rebase --continue`.
  Future<ActionResult> rebaseContinue(RepoLocation repo) => _simple(
    'Continue rebase',
    _write.rebaseContinue(repo),
  );

  /// Maps a plain write result to an [ActionResult]: failure adds a
  /// '`label` failed: …' error message (so call sites can never silently
  /// swallow a git error).
  Future<ActionResult> _simple<T>(String label, Future<GitResult<T>> op) async {
    final result = await op;
    return switch (result) {
      GitSuccess() => const ActionResult(ActionOutcome.success),
      GitFailure(:final message) => ActionResult(
        ActionOutcome.failed,
        message: '$label failed: $message',
        severity: MessageSeverity.error,
      ),
    };
  }

  /// Maps a conflict-bearing write result to an [ActionResult]: success,
  /// conflict (with a count message), or failure. [conflictPaths] returns the
  /// conflicted paths when the success-outcome is a conflict, else null.
  ActionResult _conflictable<T>(
    GitResult<T> result,
    String label,
    List<String>? Function(T outcome) conflictPaths,
  ) {
    switch (result) {
      case GitSuccess(:final value):
        final paths = conflictPaths(value);
        if (paths == null) {
          return const ActionResult(
            ActionOutcome.success,
          );
        }
        return ActionResult(
          ActionOutcome.conflict,
          message:
              '$label conflict in ${paths.length} file(s). '
              'Resolve in the conflicts panel below.',
          severity: MessageSeverity.error,
        );
      case GitFailure(:final message):
        return ActionResult(
          ActionOutcome.failed,
          message: '$label failed: $message',
          severity: MessageSeverity.error,
        );
    }
  }

  /// Drives a streaming git op through [progress], and on an auth-style failure
  /// prompts for an account and retries with the chosen credential. The user
  /// cancelling the prompt ends the loop; a non-auth failure ends it too.
  Future<ActionResult> _runStream(
    OpKind kind,
    String label,
    RemoteRequest request,
    Stream<GitProgress> Function(AuthSpec? auth) streamFactory, {
    required AuthPrompt prompt,
    required ProgressSink progress,
    RemoteAuth? auth,
    bool authResolved = false,
  }) async {
    StreamSubscription<GitProgress>? sub;
    final done = Completer<void>();
    var cancelled = false;
    // Register the operation BEFORE resolving auth so the overlay shows the
    // real label immediately (no generic "Working…" flash) and the cancel hook
    // is live during resolution. Cancelling the subscription tears down the git
    // process stream (whose sync-writer finally kills the process), and we
    // complete `done` so the await below returns.
    final id = progress.start(
      kind,
      label,
      repo: request.repo,
      onCancel: () {
        cancelled = true;
        final active = sub;
        if (active == null) {
          if (!done.isCompleted) done.complete();
        } else {
          unawaited(
            active.cancel().then((_) {
              if (!done.isCompleted) done.complete();
            }),
          );
        }
      },
    );
    var resolved = auth;
    try {
      if (!authResolved) resolved = await _resolveProfile(request);
      // Cancelled while resolving auth — don't start the git stream.
      if (cancelled) {
        return const ActionResult(ActionOutcome.failed);
      }
      sub = streamFactory(resolved?.spec).listen(
        (ev) => progress.progress(id, ev.fraction, ev.phase),
        onError: (Object e, StackTrace s) {
          if (!done.isCompleted) done.completeError(e, s);
        },
        onDone: () {
          if (!done.isCompleted) done.complete();
        },
        cancelOnError: true,
      );
      await done.future;
      if (cancelled) {
        return const ActionResult(ActionOutcome.failed);
      }
      // Deliberately NOT progress.success(id): git has exited, but the views
      // have not reloaded yet. The UI adapter finishes this record after its
      // refresh, so the toast cannot claim success too early.
      progress.progress(id, null, 'Updating views…');
      return const ActionResult(ActionOutcome.success).withOperation(id);
    } on Object catch (e) {
      if (cancelled) return const ActionResult(ActionOutcome.failed);
      // Classify ONLY git's stderr (via the injected extractor) — never the
      // full exception string, which embeds the argv and would false-positive.
      final error = _errorText(e);
      final reason = _classifier.classify(error);
      if (reason != null) {
        if (resolved?.failedOnPlainHttp(error) ?? false) {
          progress.failure(id, plainHttpMessage);
          return const ActionResult(ActionOutcome.failed);
        }
        progress.failure(
          id,
          reason == AuthFailureReason.wrongAccount
              ? 'Repository not visible to current account'
              : 'Authentication required',
        );
        final chosen = await prompt.forAccount(
          request.repo,
          reason,
          host: resolved?.failedHost(error),
        );
        if (chosen == null) return const ActionResult(ActionOutcome.failed);
        return _runStream(
          kind,
          label,
          request,
          streamFactory,
          prompt: prompt,
          progress: progress,
          auth: resolved?.withAccount(chosen),
          authResolved: true,
        );
      }
      _log?.w('git $label failed: $e');
      progress.failure(id, e.toString());
      return const ActionResult(ActionOutcome.failed);
    } finally {
      await sub?.cancel();
    }
  }
}
