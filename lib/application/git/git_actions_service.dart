import 'dart:async';

import 'package:gitopen/application/auth/auth_profile.dart';
import 'package:gitopen/application/auth/auth_spec.dart';
import 'package:gitopen/application/auth/git_url.dart';
import 'package:gitopen/application/auth/remote_auth.dart';
import 'package:gitopen/application/git/auth_failure_classifier.dart';
import 'package:gitopen/application/git/branch_stack.dart';
import 'package:gitopen/application/git/git_action_ports.dart';
import 'package:gitopen/application/git/git_progress.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/git/merge_outcome.dart';
import 'package:gitopen/application/git/rebase_plan.dart';
import 'package:gitopen/application/git/restore_points.dart';
import 'package:gitopen/application/git/stopped_operation.dart';
import 'package:gitopen/application/operations/action_record.dart';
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
    this.restorePoint,
    this.unapplied = const [],
    this.moved = const {},
    this.inTheWay,
    this.pushRejected = false,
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

  /// Restore point to offer when the action failed after it had already
  /// discarded files.
  final String? restorePoint;

  /// Messages the user typed for a rebase that ended without them.
  final List<UnappliedMessage> unapplied;

  /// The branches the update of a stack moved, and where they are now.
  final Map<String, String> moved;

  /// The files whose changes a switch would have overwritten, as far as git
  /// named them. Null when it did not refuse for that.
  final List<String>? inTheWay;

  final bool pushRejected;

  /// The same result, carrying [id] as its unfinished progress record.
  ActionResult withOperation(String? id) => ActionResult(
    outcome,
    message: message,
    severity: severity,
    operationId: id ?? operationId,
    restorePoint: restorePoint,
    unapplied: unapplied,
    moved: moved,
    inTheWay: inTheWay,
    pushRejected: pushRejected,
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
    BranchStackOperations? stacks,
    AuthFailureClassifier classifier = const AuthFailureClassifier(),
    LoggerPort? log,
  }) : _write = write,
       _stacks = stacks,
       _restorePoints = restorePoints,
       _resolveProfile = resolveProfile,
       _errorText = errorText,
       _classifier = classifier,
       _log = log;

  final GitWriteOperations _write;
  final RestorePoints _restorePoints;

  /// Without it, no branch has a parent.
  final BranchStackOperations? _stacks;
  final Future<RemoteAuth?> Function(RemoteRequest request) _resolveProfile;
  final String Function(Object error) _errorText;
  final AuthFailureClassifier _classifier;
  final LoggerPort? _log;

  /// The remote and the ids of the accounts of the last pull that stopped in
  /// each repository, by path. An entry counts only while the merge or rebase
  /// with its id is open.
  final _openPulls =
      <String, ({String id, String remote, Set<String> accounts})>{};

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

  /// `git pull` with the [preferred] strategy: a fetch with progress,
  /// auth-retry and cancel, then an integration that cannot be cancelled.
  Future<ActionResult> pull(
    RepoLocation repo,
    PullStrategy preferred, {
    required AuthPrompt prompt,
    required ProgressSink progress,
    PullSource? from,
    Future<PullStrategy?> Function(PullStart start, int incoming)?
    chooseRewrite,
    Future<bool> Function(List<String> paths)? askToStash,
  }) async {
    var strategy = preferred;
    final PullStart start;
    switch (await _write.preparePull(repo, from: from)) {
      case GitFailure(:final message):
        return ActionResult(
          ActionOutcome.failed,
          message: 'Pull failed: $message',
          severity: MessageSeverity.error,
        );
      case GitSuccess(:final value):
        start = value;
    }
    RemoteAuth? used;
    try {
      final fetched = await _runStream(
        OpKind.pull,
        'Fetching ${start.remote}',
        RemoteRequest(repo, remote: start.remote),
        (auth) => _write.fetchForPull(repo, start, auth: auth),
        others: start.submoduleUrls,
        prompt: prompt,
        progress: progress,
        onAuth: (auth) => used = auth,
        stopped: const ActionResult(
          ActionOutcome.failed,
          message: 'The fetch was stopped. Your branch was not changed.',
          severity: MessageSeverity.info,
        ),
      );
      if (fetched.outcome != ActionOutcome.success) return fetched;
      // Its cancel button goes with it.
      if (fetched.operationId case final id?) progress.success(id);
      if (chooseRewrite != null) {
        switch (await _write.rewrittenIncoming(repo, start)) {
          case GitFailure(:final message):
            return ActionResult(
              ActionOutcome.failed,
              message: message,
              severity: MessageSeverity.error,
            );
          case GitSuccess(value: final incoming?):
            final chosen = await chooseRewrite(start, incoming);
            if (chosen == null) {
              return const ActionResult(
                ActionOutcome.failed,
                message: 'Fetched. Your branch was not changed.',
                severity: MessageSeverity.info,
              );
            }
            strategy = chosen;
          case GitSuccess():
            break;
        }
      }
      final accounts = {
        for (final account in used?.accounts.values.nonNulls ?? <AuthProfile>[])
          account.id,
      };
      final before = await _write.openIntegration(repo);
      final integrated = await _integratePull(
        repo,
        start,
        strategy,
        used?.spec,
        askToStash,
      );
      final open = await _write.openIntegration(repo);
      if (open != null && open.id != before?.id) {
        _openPulls[repo.path] = (
          id: open.id,
          remote: start.remote,
          accounts: accounts,
        );
      }
      switch (integrated) {
        case GitFailure(:final message):
          return ActionResult(
            ActionOutcome.failed,
            message: 'Fetched, not integrated: $message',
            severity: MessageSeverity.error,
          );
        case GitSuccess(
          value: PullStopped(stashNotice: final notice?, :final conflicts),
        ):
          return ActionResult(
            conflicts.isEmpty ? ActionOutcome.failed : ActionOutcome.conflict,
            message: notice,
            severity: MessageSeverity.error,
          );
        case GitSuccess(value: PullStopped()):
          return _conflictable(integrated, 'Pull', (stop) => stop?.conflicts);
        case GitSuccess():
          break;
      }
      switch (await _write.submodulesToUpdate(repo, start)) {
        case GitFailure(:final message):
          return ActionResult(
            ActionOutcome.failed,
            message: 'Pulled, but the submodules were not updated: $message',
            severity: MessageSeverity.error,
          );
        case GitSuccess(value: null):
          return const ActionResult(ActionOutcome.success);
        case GitSuccess(value: (:final urls, :final missing)?):
          RemoteAuth? auth = await _savedAccounts(repo, urls, accounts);
          const stopped = ActionResult(
            ActionOutcome.failed,
            message: 'Pulled. The update of the submodules was stopped.',
            severity: MessageSeverity.info,
          );
          for (final MapEntry(key: folder, value: paths) in missing.entries) {
            final cloned = await _runStream(
              OpKind.pull,
              'Cloning submodules',
              RemoteRequest(repo),
              (auth) => _write.cloneSubmodules(
                repo,
                folder,
                paths,
                strategy,
                auth: auth,
              ),
              prompt: prompt,
              progress: progress,
              auth: auth,
              authResolved: true,
              onAuth: (used) => auth = used,
              stopped: stopped,
            );
            // One missing inside a submodule does not keep that one behind.
            if (cloned.outcome != ActionOutcome.success &&
                (cloned == stopped || folder == repo.path)) {
              return cloned;
            }
            if (cloned.operationId case final id?) progress.success(id);
          }
          return await _runStream(
            OpKind.pull,
            'Updating submodules',
            RemoteRequest(repo),
            (auth) => _write.updatePulledSubmodules(repo, strategy, auth: auth),
            prompt: prompt,
            progress: progress,
            auth: auth,
            authResolved: true,
            cancelable: false,
          );
      }
    } finally {
      await _write.finishPull(repo, start);
    }
  }

  Future<GitResult<PullStopped?>> _integratePull(
    RepoLocation repo,
    PullStart start,
    PullStrategy strategy,
    AuthSpec? auth,
    Future<bool> Function(List<String>)? askToStash,
  ) async {
    switch (await _write.fetchedByPull(repo, start, strategy)) {
      case GitFailure(:final kind, :final message, :final rawOutput):
        return GitFailure(kind, message, rawOutput);
      case GitSuccess(value: null):
        return const GitSuccess(null);
      case GitSuccess(value: final sha?):
        final result = await _restorePoints.offerUndo(
          repo,
          'Pull ${start.branch}',
          RestoreWriteSet(
            head: true,
            index: RestoreScope.changed,
            files: RestoreScope.changed,
            target: sha,
            rebase: strategy == PullStrategy.rebase,
          ),
          () => _write.integratePull(repo, start, sha, strategy, auth: auth),
        );
        if (askToStash == null ||
            result is! GitFailure<PullStopped?> ||
            result.kind != GitErrorKind.dirtyWorkingTree) {
          return result;
        }
        final reason = result.message.toLowerCase();
        if (reason.contains('untracked working tree files') ||
            !(reason.contains('local changes') ||
                reason.contains('cannot rebase'))) {
          return result;
        }
        final paths = [
          for (final line in result.message.split('\n'))
            if (line.startsWith('\t')) line.trim(),
        ];
        if (!await askToStash(paths)) return result;
        return _restorePoints.protect(
          repo,
          'Pull ${start.branch} and bring back changes',
          RestoreWriteSet(
            head: true,
            index: RestoreScope.changed,
            files: RestoreScope.changed,
            target: sha,
            rebase: strategy == PullStrategy.rebase,
            stashList: true,
          ),
          () => _write.integratePull(
            repo,
            start,
            sha,
            strategy,
            auth: auth,
            stash: true,
          ),
        );
    }
  }

  /// The saved account for each of [remotes], names or URLs, with those in
  /// [first] before any other.
  Future<RemoteAuth> _savedAccounts(
    RepoLocation repo,
    Iterable<String?> remotes, [
    Set<String> first = const {},
  ]) async => RemoteAuth({
    for (final remote in remotes)
      ...?(await _resolveProfile(
        RemoteRequest(repo, remote: remote, accounts: first),
      ))?.accounts,
  });

  /// The account for the next step of what is in progress in [repo]: the one
  /// of its pull, or the saved one when the app was started again since.
  Future<AuthSpec?> _accountToContinue(RepoLocation repo) async {
    try {
      final open = await _write.openIntegration(repo);
      final last = _openPulls[repo.path];
      final pull = last?.id == open?.id ? last : null;
      if (pull != null) {
        final auth = await _savedAccounts(repo, [pull.remote], pull.accounts);
        if (auth.accounts.keys.any((url) => remoteHost(url) != null)) {
          return auth.spec;
        }
        // The remote can have another name by now.
      }
      return (await _savedAccounts(
        repo,
        [open?.remote],
        pull?.accounts ?? const {},
      )).spec;
    } on Object catch (e) {
      // Most steps need no account.
      _log?.w('no account to continue with: $e');
      return null;
    }
  }

  /// `git push` with progress + auth-retry. The optional knobs map straight
  /// onto the write op: [remote]+[branch] push one ref, [pushTags] adds
  /// --tags.
  Future<ActionResult> push(
    RepoLocation repo, {
    required AuthPrompt prompt,
    required ProgressSink progress,
    String? remote,
    String? branch,
    bool pushTags = false,
  }) {
    final label = pushTags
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
        pushTags: pushTags,
        auth: auth,
      ),
      prompt: prompt,
      progress: progress,
    );
  }

  /// Where all the tags go, or one of them with [pushTag].
  Future<GitResult<String>> pushRemote(RepoLocation repo) =>
      _write.pushRemote(repo);

  /// Where [forcePush] would send the current branch, for the confirmation.
  Future<GitResult<ForcePushTarget>> resolveForcePush(
    RepoLocation repo, {
    String? branch,
    String? to,
  }) => _write.resolveForcePush(repo, branch: branch, to: to);

  /// Force-pushes the confirmed [target], and nothing when the branch or its
  /// push settings are not the confirmed ones any more. [confirmUnknown] is
  /// asked before commits the local branch does not know are removed.
  Future<ActionResult> forcePush(
    RepoLocation repo,
    ForcePushTarget target, {
    required Future<bool> Function(UnknownCommits commits) confirmUnknown,
    required AuthPrompt prompt,
    required ProgressSink progress,
  }) async {
    UnknownCommits? confirmed;
    // Checked again after the question: it can stay open for long.
    for (var ready = false; !ready;) {
      switch (await _write.checkForcePush(repo, target)) {
        case GitFailure(:final message):
          return ActionResult(
            ActionOutcome.failed,
            message: 'Force push refused: $message',
            severity: MessageSeverity.error,
          );
        case GitSuccess(value: final unknown?) when unknown != confirmed:
          if (!await confirmUnknown(unknown)) {
            return const ActionResult(ActionOutcome.failed);
          }
          confirmed = unknown;
        case GitSuccess():
          ready = true;
      }
    }
    // The push moves the local ref that still holds the replaced commits, and
    // can set the upstream of the branch. The branch itself stays, and a commit
    // made on it meanwhile is not the push's.
    final String point;
    switch (await _restorePoints.captureConfirmed(
      repo,
      'Force push ${target.branch}',
      RestoreWriteSet(
        refs: {?target.tracking},
        settings: {'refs/heads/${target.branch}'},
      ),
    )) {
      case GitFailure(:final message):
        return ActionResult(
          ActionOutcome.failed,
          message: message,
          severity: MessageSeverity.error,
        );
      case GitSuccess(:final value):
        point = value;
    }
    try {
      return await _runStream(
        OpKind.push,
        'Force-pushing ${target.branch} to '
        '${target.remote}/${target.destination}',
        RemoteRequest(repo, remote: target.remote, push: true),
        (auth) => _write.forcePush(repo, target, auth: auth),
        prompt: prompt,
        progress: progress,
      );
    } finally {
      await _restorePoints.complete(repo, point);
    }
  }

  /// `git push <remote> <tag>` — pushes exactly one tag ref to [remote], by
  /// default the one a push of the current branch goes to, with progress +
  /// auth-retry.
  Future<ActionResult> pushTag(
    RepoLocation repo,
    String tagName, {
    required AuthPrompt prompt,
    required ProgressSink progress,
    String? remote,
  }) async {
    final String to;
    if (remote != null) {
      to = remote;
    } else {
      switch (await _write.pushRemote(repo)) {
        case GitFailure(:final message):
          return ActionResult(
            ActionOutcome.failed,
            message: 'Push tag failed: $message',
            severity: MessageSeverity.error,
          );
        case GitSuccess(:final value):
          to = value;
      }
    }
    return _runStream(
      OpKind.push,
      'Pushing tag $tagName to ${redactSecrets(to)}',
      RemoteRequest(repo, remote: to, push: true),
      (auth) => _write.push(
        repo,
        remote: to,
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

  /// `git submodule update` for the one at [path], with progress + auth-retry.
  /// [confirmKeep] is asked before it leaves commits that nothing else in the
  /// submodule has: a new branch there keeps them.
  Future<ActionResult> updateSubmodule(
    RepoLocation repo,
    String path, {
    required bool init,
    required Future<bool> Function(SubmoduleWork work) confirmKeep,
    required AuthPrompt prompt,
    required ProgressSink progress,
  }) async {
    SubmoduleWork? confirmed;
    // Read again after the question: it can stay open for long.
    while (true) {
      switch (await _write.readSubmodule(repo, path)) {
        case GitFailure(:final message):
          return _submoduleFailed(message);
        case GitSuccess(value: (urls: _, missing: _, :final work?))
            when work != confirmed:
          if (!await confirmKeep(work)) {
            return const ActionResult(ActionOutcome.failed);
          }
          confirmed = work;
        case GitSuccess(value: (:final urls, :final missing, :final work)):
          if (work != null) {
            if (await _write.keepSubmoduleWork(repo, path, work)
                case GitFailure(:final message)) {
              return _submoduleFailed(message);
            }
          }
          return _runStream(
            OpKind.other,
            'Updating submodule $path',
            RemoteRequest(repo),
            (auth) =>
                _write.updateSubmodule(repo, path, init: init, auth: auth),
            others: urls,
            prompt: prompt,
            progress: progress,
            // Git does not repair a checkout that was stopped halfway.
            cancelable: missing,
            stopped: const ActionResult(
              ActionOutcome.failed,
              message: 'The update of the submodule was stopped.',
              severity: MessageSeverity.info,
            ),
          );
      }
    }
  }

  static ActionResult _submoduleFailed(String message) => ActionResult(
    ActionOutcome.failed,
    message: 'Submodule update failed: $message',
    severity: MessageSeverity.error,
  );

  /// Fetches GitHub PR [number] into a private ref, with progress +
  /// auth-retry. No local branch moves.
  Future<ActionResult> fetchPullRequest(
    RepoLocation repo,
    int number, {
    required AuthPrompt prompt,
    required ProgressSink progress,
  }) => _runStream(
    OpKind.fetch,
    'Fetching PR #$number',
    RemoteRequest(repo, remote: 'origin'),
    (auth) => _write.fetchRefspec(
      repo,
      'origin',
      '+refs/pull/$number/head:${_pullRequestRef(number)}',
      auth: auth,
    ),
    prompt: prompt,
    progress: progress,
  );

  static String _pullRequestRef(int number) => 'refs/gitopen/pr/origin/$number';

  /// How the PR [fetchPullRequest] fetched compares to its local branch.
  Future<GitResult<PullRequestCheckout>> resolvePullRequest(
    RepoLocation repo,
    int number,
  ) => _write.resolvePullRequest(repo, _pullRequestRef(number), number);

  /// Creates or advances the branch in [request] and checks it out, after
  /// discarding the files in [discard].
  Future<ActionResult> checkoutPullRequest(
    RepoLocation repo,
    PullRequestCheckout request, {
    DiscardSelection? discard,
    Future<bool> Function(List<String> files)? confirmUncovered,
  }) => _leaveFor(
    repo,
    'Checkout ${request.branch}',
    request.sha,
    () => _write.checkoutPullRequest(repo, request),
    refs: {'refs/heads/${request.branch}'},
    discard: discard,
    confirmUncovered: confirmUncovered,
  );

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
  ) => _restorePoints.offerUndo(
    repo,
    'Merge ${_shortName(ref)}',
    _moveTo(ref),
    () async => _conflictable(
      await _write.merge(repo, ref, strategy: strategy),
      'Merge',
      (o) => o is MergeConflict ? o.conflictedPaths : null,
    ),
  );

  static String _shortName(String ref) =>
      ref.replaceFirst(RegExp('^refs/[^/]+/'), '');

  /// HEAD moves, and only the paths in which it differs from [target] change.
  static RestoreWriteSet _moveTo(String? target) => RestoreWriteSet(
    head: true,
    index: RestoreScope.listed,
    files: RestoreScope.listed,
    target: target,
  );

  /// `git rebase <upstream>`.
  Future<ActionResult> rebase(
    RepoLocation repo,
    String upstream,
    HistoryState expected,
  ) => _startRebase(
    repo,
    'Rebase onto ${_shortName(upstream)}',
    upstream,
    expected,
    (point, onEnded) async => _rebaseResult(
      await _write.rebase(
        repo,
        upstream,
        expected,
        point: point,
        onEnded: onEnded,
      ),
      'Rebase',
    ),
    ownSettings: true,
  );

  /// `git cherry-pick <sha>`.
  Future<ActionResult> cherryPick(RepoLocation repo, CommitSha sha) =>
      _restorePoints.offerUndo(
        repo,
        'Cherry-pick ${sha.short()}',
        _moveTo(sha.value),
        () async => _conflictable(
          await _write.cherryPick(repo, sha),
          'Cherry-pick',
          (o) => o is CherryPickConflict ? o.conflictedPaths : null,
        ),
      );

  /// `git revert <sha>`.
  Future<ActionResult> revert(RepoLocation repo, CommitSha sha) =>
      _restorePoints.offerUndo(
        repo,
        'Revert ${sha.short()}',
        // A revert brings back what was there before the commit.
        _moveTo('${sha.value}^'),
        () async => _conflictable(
          await _write.revert(repo, sha),
          'Revert',
          (o) => o is RevertConflict ? o.conflictedPaths : null,
        ),
      );

  /// `git reset --<mode>` to [to].
  Future<ActionResult> reset(
    RepoLocation repo,
    CommitSha to,
    ResetMode mode,
    HistoryState expected,
  ) async {
    if (await _write.checkHistory(repo, expected) case GitFailure(
      :final message,
    )) {
      return _refused(message);
    }
    return _simple(
      'Reset',
      _restorePoints.protect(
        repo,
        'Reset to ${to.short()}',
        RestoreWriteSet.reset(to, mode),
        () => _write.reset(repo, to, mode, expected),
      ),
    );
  }

  /// `git rebase -i` driven by a scripted [plan] (no editor). Conflict-bearing,
  /// like [rebase].
  Future<ActionResult> interactiveRebase(
    RepoLocation repo,
    RebaseStart start,
    List<RebaseTodoEntry> plan,
  ) => _startRebase(
    repo,
    'Rebase onto ${start.onto.short()}',
    start.onto.value,
    start.history,
    (point, onEnded) async => _rebaseResult(
      await _write.interactiveRebase(
        repo,
        start,
        plan,
        point: point,
        onEnded: onEnded,
      ),
      'Rebase',
    ),
    typed: typedMessages(plan),
  );

  /// Rewrites [sha]'s commit message via a scripted `rebase -i` (reword).
  /// Conflict-bearing like [rebase].
  Future<ActionResult> rewordCommit(
    RepoLocation repo,
    CommitSha sha,
    String message,
    HistoryState expected,
  ) => _startRebase(
    repo,
    'Reword ${sha.short()}',
    '${sha.value}^',
    expected,
    (point, onEnded) async => _rebaseResult(
      await _write.rewordCommit(
        repo,
        sha,
        message,
        expected,
        point: point,
        onEnded: onEnded,
      ),
      'Reword',
    ),
    typed: [UnappliedMessage(sha, message)],
  );

  /// Starts a rebase paused at [sha] so the user can amend it; the in-progress
  /// panel then offers Continue/Abort.
  Future<ActionResult> editAtCommit(
    RepoLocation repo,
    CommitSha sha,
    HistoryState expected,
  ) => _startRebase(
    repo,
    'Edit ${sha.short()}',
    '${sha.value}^',
    expected,
    (point, onEnded) async => switch (await _write.editAtCommit(
      repo,
      sha,
      expected,
      point: point,
      onEnded: onEnded,
    )) {
      GitSuccess(value: RebaseStoppedForEdit()) => const ActionResult(
        ActionOutcome.success,
        message:
            'Rebase paused at the commit — amend it, then Continue '
            'in the banner above.',
        severity: MessageSeverity.info,
      ),
      GitSuccess(value: final RebaseConflict c) => ActionResult(
        ActionOutcome.conflict,
        message: 'Edit conflict in ${_filesToSolve(c.conflictedPaths.length)}',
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
    },
  );

  /// Folds the staged changes into the commit [target] of the current branch,
  /// and makes the commits after it again. Everything else stays as it is, and
  /// comes back when it fails. Conflict-bearing like [rebase].
  Future<ActionResult> addToCommit(
    RepoLocation repo,
    CommitSha target, {
    required bool sign,
  }) async {
    final Addition addition;
    switch (await _write.readAddition(repo, target)) {
      case GitFailure(:final message):
        return _refused(message);
      case GitSuccess(:final value):
        addition = value;
    }
    switch (await _restorePoints.captureConfirmed(
      repo,
      'Add to ${target.short()}',
      RestoreWriteSet(
        head: true,
        index: RestoreScope.changed,
        files: RestoreScope.changed,
        target: (addition.onto ?? target).value,
        paths: addition.paths,
        stashList: true,
        bytes: true,
      ),
    )) {
      case GitFailure(:final message):
        return _refused(message);
      case GitSuccess(value: final point):
        return _rebaseStep(
          repo,
          (onEnded) async => _rebaseResult(
            await _write.addToCommit(
              repo,
              addition,
              sign: sign,
              point: point,
              onEnded: onEnded,
            ),
            'Add to commit',
          ),
        );
    }
  }

  /// Runs [start] behind a restore point, which stays open while the rebase
  /// is in progress. Nothing runs when the history is not the [expected] one,
  /// and the [typed] messages come back. With [ownSettings] it follows those of
  /// the user.
  Future<ActionResult> _startRebase(
    RepoLocation repo,
    String action,
    String onto,
    HistoryState expected,
    Future<ActionResult> Function(String point, OnRebaseEnded onEnded) start, {
    List<UnappliedMessage> typed = const [],
    bool ownSettings = false,
  }) async {
    final List<String> paths;
    switch (await _write.rebasePaths(
      repo,
      onto,
      expected,
      scripted: !ownSettings,
    )) {
      case GitFailure(:final message):
        return _refused(message, typed);
      case GitSuccess(:final value):
        paths = value;
    }
    switch (await _restorePoints.captureConfirmed(
      repo,
      action,
      RestoreWriteSet(
        head: true,
        index: RestoreScope.changed,
        files: RestoreScope.changed,
        target: onto,
        paths: paths,
        rebase: ownSettings,
      ),
    )) {
      case GitFailure(:final message):
        return _refused(message, typed);
      case GitSuccess(value: final point):
        return _rebaseStep(repo, (onEnded) => start(point, onEnded));
    }
  }

  /// Runs a [step] of a rebase. When that ends the rebase, records what it
  /// left in its restore point and returns the messages it did not use.
  Future<ActionResult> _rebaseStep(
    RepoLocation repo,
    Future<ActionResult> Function(OnRebaseEnded onEnded) step,
  ) async {
    RebaseEnd? ended;
    final result = await step((end) => ended = end);
    if (ended?.point case final point?) {
      if (ended!.putBack == PutBack.all) {
        final back = await _restorePoints.takeBack(repo, point);
        if (back case GitFailure(:final message)) {
          return _refused(
            [
              ?result.message,
              'What was there before could not be put back: $message',
              'It is saved under Recover.',
            ].join('\n'),
          );
        }
      } else {
        if (ended!.putBack == PutBack.bytes) {
          await _restorePoints.keepBytes(repo, point);
        }
        await _restorePoints.complete(repo, point);
      }
    }
    if (result.outcome == ActionOutcome.success && (ended?.stashed ?? false)) {
      return const ActionResult(
        ActionOutcome.success,
        message:
            'The commits are made, but your unstaged changes do not fit on '
            'them. They are in the stash list: solve what the files show, or '
            'undo this action.',
        severity: MessageSeverity.error,
      );
    }
    return ActionResult(
      result.outcome,
      message: switch (ended?.rewritten) {
        final count?
            when count > 0 && result.outcome == ActionOutcome.success =>
          count == 1 ? '1 commit rewritten.' : '$count commits rewritten.',
        _ => result.message,
      },
      severity: result.severity,
      unapplied: ended?.unapplied ?? const [],
    );
  }

  ActionResult _refused(
    String message, [
    List<UnappliedMessage> unapplied = const [],
  ]) => ActionResult(
    ActionOutcome.failed,
    message: message,
    severity: MessageSeverity.error,
    unapplied: unapplied,
  );

  ActionResult _rebaseResult(GitResult<RebaseOutcome> result, String label) =>
      _conflictable(
        result,
        label,
        (o) => o is RebaseConflict ? o.conflictedPaths : null,
      );

  // ---- Ref / stash CRUD ---------------------------------------------------
  // Pure bookkeeping ops: success refreshes reads; failure surfaces the git
  // error (these call sites used to ignore it).

  /// Switches branches or detaches at an explicit tag or commit, after
  /// discarding the files in [discard].
  Future<ActionResult> checkout(
    RepoLocation repo,
    String ref, {
    bool detach = false,
    DiscardSelection? discard,
    Future<bool> Function(List<String> files)? confirmUncovered,
  }) => _leaveFor(
    repo,
    'Checkout $ref',
    detach ? ref : 'refs/heads/$ref',
    () => _write.checkout(repo, ref, detach: detach),
    discard: discard,
    confirmUncovered: confirmUncovered,
  );

  /// `git checkout --track <remoteRef>` — checks a remote branch out as a
  /// new local tracking branch, after discarding the files in [discard].
  Future<ActionResult> checkoutTrack(
    RepoLocation repo,
    String remoteRef, {
    DiscardSelection? discard,
    Future<bool> Function(List<String> files)? confirmUncovered,
  }) => _leaveFor(
    repo,
    'Checkout $remoteRef',
    'refs/remotes/$remoteRef',
    () => _write.checkoutTrack(repo, remoteRef),
    discard: discard,
    confirmUncovered: confirmUncovered,
  );

  /// The index lock [message] complains about, when a command the app stopped
  /// left it.
  String? leftLock(String message) => _write.leftLock(message);

  /// Removes the lock [leftLock] found.
  Future<ActionResult> removeLeftLock(String path) =>
      _simple('Remove lock', _write.removeLeftLock(path));

  /// What undoing the action of restore point [id] would mean now.
  Future<GitResult<UndoPlan>> undoPlan(RepoLocation repo, String id) =>
      _restorePoints.plan(repo, id);

  /// Undoes what restore point [id] was taken for.
  Future<ActionResult> restorePoint(RepoLocation repo, String id) async =>
      switch (await _restorePoints.restore(repo, id)) {
        GitSuccess() => const ActionResult(ActionOutcome.success),
        GitFailure(:final message) => _refused(message),
      };

  /// Copies what restore point [id] saved to the new [folder], new branches
  /// and the stash list; the message says what was made.
  Future<ActionResult> recoverPoint(
    RepoLocation repo,
    String id,
    String folder,
  ) async {
    switch (await _restorePoints.recover(repo, id, folder)) {
      case GitFailure(:final message):
        return _refused('Copy failed: $message');
      case GitSuccess(value: final made):
        final branches = made.branches;
        final branch = branches.length == 1 ? 'New branch' : 'New branches';
        final stash = made.stashes == 1 ? 'stash' : 'stashes';
        final lines = [
          if (made.folder case final path?) 'New folder: $path',
          if (branches.isNotEmpty) '$branch: ${branches.join(', ')}',
          if (made.stashes > 0)
            'Added to the stash list: ${made.stashes} $stash',
        ];
        return ActionResult(
          ActionOutcome.success,
          message: lines.isEmpty
              ? 'Nothing was copied: what this restore point saved is still '
                    'in the repository.'
              : [
                  ...lines,
                  if (made.folder == null)
                    'There were no files to copy, so no folder was made.',
                ].join('\n'),
          severity: MessageSeverity.success,
        );
    }
  }

  /// Discards [discard] and moves the worktree to [target] with [move], behind
  /// one restore point. [move] never starts when the discard fails. Without a
  /// discard nothing can be lost, so it does not need the point.
  Future<ActionResult> _leaveFor(
    RepoLocation repo,
    String action,
    String target,
    Future<GitResult<void>> Function() move, {
    Set<String> refs = const {},
    DiscardSelection? discard,
    Future<bool> Function(List<String> files)? confirmUncovered,
  }) async {
    final writes = RestoreWriteSet(
      head: true,
      index: RestoreScope.listed,
      files: RestoreScope.listed,
      target: target,
      refs: refs,
      paths: [...?discard?.restored.keys, ...?discard?.deleted.keys],
    );
    if (discard == null) {
      final moved = await _restorePoints.offerUndo(repo, action, writes, move);
      if (moved case GitFailure(
        kind: GitErrorKind.dirtyWorkingTree,
        :final message,
      )) {
        return ActionResult(
          ActionOutcome.failed,
          message: 'Checkout failed: $message',
          severity: MessageSeverity.error,
          // Git lists them one on each line, after a tab.
          inTheWay: [
            for (final line in message.split('\n'))
              if (line.startsWith('\t')) line.trim(),
          ],
        );
      }
      return _simple('Checkout', Future.value(moved));
    }
    final saved = await _restorePoints.captureConfirmed(
      repo,
      action,
      writes,
      confirmUncovered: confirmUncovered,
    );
    final String id;
    switch (saved) {
      case GitFailure(:final message):
        return ActionResult(
          ActionOutcome.failed,
          message: message,
          severity: MessageSeverity.error,
        );
      case GitSuccess(:final value):
        id = value;
    }
    var discarded = false;
    GitResult<void> result = const GitSuccess(null);
    try {
      result = await _write.discardSelected(
        repo,
        discard,
        onStart: () => discarded = true,
      );
      if (result is GitSuccess<void>) result = await move();
    } finally {
      await _restorePoints.complete(repo, id);
    }
    return switch (result) {
      GitSuccess() => const ActionResult(ActionOutcome.success),
      GitFailure(:final message) => ActionResult(
        ActionOutcome.failed,
        message: 'Checkout failed: $message',
        severity: MessageSeverity.error,
        restorePoint: discarded ? id : null,
      ),
    };
  }

  /// `git branch <name>` (optionally at [at], optionally checked out). It
  /// remembers [parent], the branch it was created on. [configure] gives it
  /// more settings, which Undo takes back with it.
  Future<ActionResult> createBranch(
    RepoLocation repo,
    String name, {
    CommitSha? at,
    bool checkout = false,
    String? parent,
    Future<void> Function()? configure,
  }) => _simple(
    'Create branch',
    _restorePoints.offerUndo(
      repo,
      'Create branch $name',
      RestoreWriteSet(
        head: checkout,
        index: checkout && at != null ? RestoreScope.listed : RestoreScope.none,
        files: checkout && at != null ? RestoreScope.listed : RestoreScope.none,
        target: checkout ? at?.value : null,
        refs: {'refs/heads/$name'},
      ),
      () async {
        final created = await _write.createBranch(
          repo,
          name,
          at: at,
          checkout: checkout,
        );
        if (created is GitSuccess<void> && parent != null) {
          // The branch is there all the same: its menu can set the parent.
          await _stacks?.setParent(repo, name, parent);
        }
        if (created is GitSuccess<void>) await configure?.call();
        return created;
      },
    ),
  );

  /// `git branch -m <old> <new>`.
  Future<ActionResult> renameBranch(
    RepoLocation repo,
    String oldName,
    String newName,
  ) async {
    final children = await childrenOf(_stacks, repo, {oldName});
    return _simple(
      'Rename branch',
      _restorePoints.offerUndo(
        repo,
        'Rename $oldName to $newName',
        // HEAD goes with the branch when it is on it.
        RestoreWriteSet(
          headOnRefs: true,
          refs: {
            'refs/heads/$oldName',
            'refs/heads/$newName',
            for (final child in children) 'refs/heads/$child',
          },
        ),
        () async {
          final renamed = await _write.renameBranch(repo, oldName, newName);
          return renamed is GitSuccess<void> && children.isNotEmpty
              ? _stacks!.renamed(repo, oldName, newName)
              : renamed;
        },
      ),
    );
  }

  /// Puts [branch] on [parent] in the stack, or on nothing. No commit moves.
  Future<ActionResult> setParent(
    RepoLocation repo,
    String branch,
    String? parent,
  ) => _simple(
    'Set parent',
    _restorePoints.offerUndo(
      repo,
      parent == null
          ? 'Remove the parent of $branch'
          : 'Set the parent of $branch to $parent',
      RestoreWriteSet(refs: {'refs/heads/$branch'}),
      () => _stacks!.setParent(repo, branch, parent),
    ),
  );

  /// Moves every branch of [plan] onto the new tip of its parent, behind one
  /// restore point, which stays open while a conflict waits.
  Future<ActionResult> updateStack(RepoLocation repo, StackPlan plan) async {
    final List<String> paths;
    switch (await _stacks!.pathsOf(repo, plan)) {
      case GitFailure(:final message):
        return _refused(message);
      case GitSuccess(:final value):
        paths = value;
    }
    switch (await _restorePoints.captureConfirmed(
      repo,
      'Update the stack on ${plan.trunk}',
      RestoreWriteSet(
        head: true,
        index: RestoreScope.changed,
        files: RestoreScope.changed,
        paths: paths,
        refs: {for (final step in plan.steps) 'refs/heads/${step.branch}'},
      ),
    )) {
      case GitFailure(:final message):
        return _refused(message);
      case GitSuccess(value: final point):
        return _stackResult(
          repo,
          point,
          await _stacks.start(repo, plan, point),
        );
    }
  }

  Future<ActionResult> _continueStack(
    RepoLocation repo,
    StackPlace stack,
  ) async => _stackResult(repo, stack.point, await _stacks!.resume(repo));

  Future<ActionResult> _abortStack(RepoLocation repo, StackPlace stack) async {
    final result = await _stacks!.abort(repo);
    await _completeStack(repo, stack.point);
    return switch (result) {
      GitFailure(:final message) => _refused(
        'Abort stack update failed: $message',
      ),
      GitSuccess(value: []) => const ActionResult(ActionOutcome.success),
      GitSuccess(value: final untouched) => ActionResult(
        ActionOutcome.success,
        message:
            'Every other branch is back where it was. Changed or removed '
            'meanwhile, and left as it is: ${_named(untouched)}.',
        severity: MessageSeverity.info,
      ),
    };
  }

  static String _named(List<String> branches) =>
      branches.map((name) => '"$name"').join(', ');

  /// Records in [point] what the update left, once it is over.
  Future<void> _completeStack(RepoLocation repo, String point) async {
    if (await _stacks!.place(repo) == null) {
      await _restorePoints.complete(repo, point);
    }
  }

  Future<ActionResult> _stackResult(
    RepoLocation repo,
    String point,
    GitResult<StackProgress> result,
  ) async {
    await _completeStack(repo, point);
    switch (result) {
      case GitFailure(:final message):
        return _refused(message);
      case GitSuccess(value: StackUpdated(:final moved, :final untouched)):
        return ActionResult(
          ActionOutcome.success,
          moved: moved,
          message: untouched.isEmpty
              ? null
              : 'The update left these as they are, because a branch was '
                    'renamed or deleted meanwhile: ${_named(untouched)}.',
          severity: untouched.isEmpty ? null : MessageSeverity.info,
        );
      case GitSuccess(value: StackStopped(:final branch, :final conflicts)):
        final files = conflicts.length == 1
            ? '1 file is in conflict'
            : '${conflicts.length} files are in conflict';
        return ActionResult(
          ActionOutcome.conflict,
          message:
              'The update stopped at $branch: '
              '${conflicts.isEmpty ? 'Git waits for you' : files}. '
              'Continue goes on with the rest of the stack.',
          severity: MessageSeverity.error,
        );
    }
  }

  /// `git branch --set-upstream-to=<upstream> <branch>`.
  Future<ActionResult> setUpstream(
    RepoLocation repo,
    String branch,
    String upstream,
  ) => _simple(
    'Set upstream',
    _restorePoints.offerUndo(
      repo,
      'Set upstream of $branch to $upstream',
      RestoreWriteSet(refs: {'refs/heads/$branch'}),
      () => _write.setUpstream(repo, branch, upstream),
    ),
  );

  /// `git tag <name>` (optionally annotated, optionally at [at]).
  Future<ActionResult> createTag(
    RepoLocation repo,
    String name, {
    CommitSha? at,
    String? message,
  }) => _simple(
    'Create tag',
    _restorePoints.offerUndo(
      repo,
      'Create tag $name',
      RestoreWriteSet(refs: {'refs/tags/$name'}),
      () => _write.createTag(repo, name, at: at, message: message),
    ),
  );

  /// `git tag -d <name>`.
  Future<ActionResult> deleteTag(RepoLocation repo, String name) => _simple(
    'Delete tag',
    _restorePoints.protect(
      repo,
      'Delete tag $name',
      RestoreWriteSet(refs: {'refs/tags/$name'}),
      () => _write.deleteTag(repo, name),
    ),
  );

  /// `git stash push`.
  Future<ActionResult> stashSave(
    RepoLocation repo,
    String message, {
    bool includeUntracked = false,
    bool stagedOnly = false,
    List<String> paths = const [],
  }) => _simple(
    'Stash',
    _restorePoints.offerUndo(
      repo,
      message.isEmpty ? 'Stash changes' : 'Stash "$message"',
      RestoreWriteSet(
        index: paths.isEmpty ? RestoreScope.changed : RestoreScope.listed,
        files: paths.isNotEmpty
            ? RestoreScope.listed
            : includeUntracked
            ? RestoreScope.everything
            : RestoreScope.changed,
        paths: paths,
        stashList: true,
      ),
      () => _write.stashSave(
        repo,
        message,
        includeUntracked: includeUntracked,
        stagedOnly: stagedOnly,
        paths: paths,
      ),
    ),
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
    ifSilent: stashRestoreFailure,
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
    ifSilent: stashRestoreFailure,
  );

  static const stashRestoreFailure =
      'Git could not finish applying the stash. Check your files in Changes.';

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

  /// Resolves a conflicted file by taking one side wholesale: its version, or
  /// its deletion. A file with edits of the user, [edited], is saved first.
  Future<ActionResult> takeConflictSide(
    RepoLocation repo,
    String path, {
    required bool ours,
    bool edited = false,
    bool submodule = false,
    Future<bool> Function(List<String> files)? confirmUncovered,
  }) async {
    Future<GitResult<void>> take() =>
        _write.takeConflictSide(repo, path, ours: ours);
    final result = await _simple(
      'Resolve',
      edited
          ? _restorePoints.protect(
              repo,
              'Resolve $path',
              RestoreWriteSet(
                index: RestoreScope.listed,
                files: RestoreScope.listed,
                paths: [path],
              ),
              take,
              confirmUncovered: confirmUncovered,
            )
          : take(),
    );
    if (result.outcome != ActionOutcome.success || !submodule) return result;
    return ActionResult(
      ActionOutcome.success,
      message:
          'Resolved. The folder of the submodule $path was not moved: update '
          'the submodule to do that.',
      severity: MessageSeverity.info,
    );
  }

  /// Resolves a conflicted file by keeping it although a side deleted it.
  Future<ActionResult> keepConflictedFile(RepoLocation repo, String path) =>
      _simple('Resolve', _write.keepConflictedFile(repo, path));

  /// Resolves a conflicted file with what it holds on disk.
  Future<ActionResult> markResolved(RepoLocation repo, String path) =>
      _simple('Mark resolved', _write.stageFiles(repo, [path]));

  /// Makes the file at [path] what it was in [version], given as the user reads
  /// it, whose content is [blob]. A change to commit, behind a restore point.
  Future<ActionResult> bringFileBack(
    RepoLocation repo,
    String path, {
    required String version,
    required String blob,
    required bool executable,
    Future<bool> Function(List<String> files)? confirmUncovered,
  }) async {
    final result = await _simple(
      'Bring back',
      _restorePoints.protect(
        repo,
        'Bring back $path, $version',
        RestoreWriteSet.files([path]),
        () => _write.writeFileVersion(
          repo,
          path,
          blob: blob,
          executable: executable,
        ),
        confirmUncovered: confirmUncovered,
      ),
    );
    return result.outcome == ActionOutcome.success
        ? ActionResult(
            ActionOutcome.success,
            message:
                '$path is what it was in $version. Commit it to keep the '
                'change.',
            severity: MessageSeverity.success,
          )
        : result;
  }

  // ---- In-progress-op flow control ---------------------------------------
  // Abort/continue for merge/cherry-pick/revert/rebase. These end (or advance)
  // an in-progress op, so they refresh the repo state too — and, on continue,
  // the reads cache, since a continue creates a commit.

  /// Runs [step] of the operation in progress. Skip and abort drop what was
  /// resolved so far, so they keep a restore point first.
  Future<ActionResult> operationStep(
    RepoLocation repo,
    StoppedOperation stopped,
    OperationStep step, {
    Future<bool> Function(List<String> files)? confirmUncovered,
  }) async {
    final stack = stopped.stack;
    if (stack != null && !stack.rebasing && step != OperationStep.abort) {
      // Nothing is half done: every commit is in the point of the update.
      return _continueStack(repo, stack);
    }
    final runStep = switch ((step, stopped.op)) {
      (OperationStep.commitEmpty, _) => (RepoLocation repo) => commitEmpty(
        repo,
        stopped.label,
      ),
      (OperationStep.resume, InProgressOp.merge) => mergeContinue,
      (OperationStep.resume, InProgressOp.cherryPick) => cherryPickContinue,
      (OperationStep.resume, InProgressOp.revert) => revertContinue,
      (OperationStep.resume, _) => rebaseContinue,
      (OperationStep.skip, InProgressOp.cherryPick) => cherryPickSkip,
      (OperationStep.skip, InProgressOp.revert) => revertSkip,
      (OperationStep.skip, _) => rebaseSkip,
      (OperationStep.abort, InProgressOp.merge) => mergeAbort,
      (OperationStep.abort, InProgressOp.cherryPick) => cherryPickAbort,
      (OperationStep.abort, InProgressOp.revert) => revertAbort,
      (OperationStep.abort, _) when stack != null =>
        (RepoLocation repo) => _abortStack(repo, stack),
      // No rebase is there, only a record of an update that cannot be read.
      (OperationStep.abort, InProgressOp.rebase)
          when _stacks != null && stopped.start == null =>
        (RepoLocation repo) =>
            _simple('Abort stack update', _stacks.abort(repo)),
      (OperationStep.abort, _) => rebaseAbort,
    };
    Future<ActionResult> run(RepoLocation repo) async {
      final result = await runStep(repo);
      return stack != null &&
              step != OperationStep.abort &&
              result.outcome == ActionOutcome.success
          ? _continueStack(repo, stack)
          : result;
    }

    final waits =
        stopped.op != InProgressOp.rebase &&
        await _restorePoints.waiting(repo) != null;
    Future<ActionResult> runAndSettle() async {
      try {
        return await run(repo);
      } finally {
        if (waits) await _restorePoints.settle(repo, stepped: true);
      }
    }

    if (step == OperationStep.resume || step == OperationStep.commitEmpty) {
      // The operation has the point of its start, unless it started elsewhere.
      // The list of the commits to come is not in a point, so one inside a
      // sequence could not be undone whole.
      return stopped.op == InProgressOp.rebase || waits || stopped.sequence
          ? runAndSettle()
          : _restorePoints.offerUndo(
              repo,
              'Continue ${stopped.label.toLowerCase()}',
              const RestoreWriteSet(head: true),
              () => run(repo),
            );
    }
    final skip = step == OperationStep.skip;
    switch (await _restorePoints.captureConfirmed(
      repo,
      skip
          ? 'Skip ${stopped.commitLabel}'
          : 'Abort ${stopped.label.toLowerCase()}',
      RestoreWriteSet(
        head: true,
        index: RestoreScope.changed,
        files: RestoreScope.changed,
        target: skip ? null : stopped.start?.value,
        paths: stopped.paths,
        refs: {
          // The branches can have commits the update did not make.
          if (!skip)
            for (final branch in stack?.branches ?? const <String>[])
              'refs/heads/$branch',
        },
      ),
      confirmUncovered: confirmUncovered,
    )) {
      case GitFailure(:final message):
        return _refused(message);
      case GitSuccess(value: final point):
        try {
          return await runAndSettle();
        } finally {
          final whole = ActionRecord.current?.point;
          await _restorePoints.complete(repo, point);
          // The step ended the operation: Undo takes back all of it.
          if (skip && whole != null) ActionRecord.current?.point = whole;
        }
    }
  }

  /// `git merge --abort`.
  Future<ActionResult> mergeAbort(RepoLocation repo) =>
      _simple('Abort merge', _write.mergeAbort(repo));

  /// `git merge --continue`.
  Future<ActionResult> mergeContinue(RepoLocation repo) async => _simple(
    'Continue merge',
    _write.mergeContinue(repo, auth: await _accountToContinue(repo)),
  );

  /// `git cherry-pick --abort`.
  Future<ActionResult> cherryPickAbort(RepoLocation repo) => _simple(
    'Abort cherry-pick',
    _write.cherryPickAbort(repo),
  );

  /// `git cherry-pick --continue`.
  Future<ActionResult> cherryPickContinue(RepoLocation repo) async =>
      _stepResult(
        await _write.cherryPickContinue(repo),
        'Continue cherry-pick',
        'Cherry-pick',
      );

  /// `git cherry-pick --skip`.
  Future<ActionResult> cherryPickSkip(RepoLocation repo) async => _stepResult(
    await _write.cherryPickSkip(repo),
    'Skip commit',
    'Cherry-pick',
  );

  /// `git revert --abort`.
  Future<ActionResult> revertAbort(RepoLocation repo) => _simple(
    'Abort revert',
    _write.revertAbort(repo),
  );

  /// `git revert --continue`.
  Future<ActionResult> revertContinue(RepoLocation repo) async => _stepResult(
    await _write.revertContinue(repo),
    'Continue revert',
    'Revert',
  );

  /// `git revert --skip`.
  Future<ActionResult> revertSkip(RepoLocation repo) async =>
      _stepResult(await _write.revertSkip(repo), 'Skip commit', 'Revert');

  /// Commits the stopped commit without changes, then goes on with the
  /// [operation].
  Future<ActionResult> commitEmpty(RepoLocation repo, String operation) =>
      _rebaseStep(
        repo,
        (onEnded) async => _stepResult(
          await _write.commitEmpty(
            repo,
            onEnded: onEnded,
            auth: await _accountToContinue(repo),
          ),
          'Commit it empty',
          operation,
        ),
      );

  /// `git rebase --abort`.
  Future<ActionResult> rebaseAbort(RepoLocation repo) => _rebaseStep(
    repo,
    (onEnded) =>
        _simple('Abort rebase', _write.rebaseAbort(repo, onEnded: onEnded)),
  );

  /// `git rebase --continue`.
  Future<ActionResult> rebaseContinue(RepoLocation repo) => _rebaseStep(
    repo,
    (onEnded) async => _stepResult(
      await _write.rebaseContinue(
        repo,
        onEnded: onEnded,
        auth: await _accountToContinue(repo),
      ),
      'Continue rebase',
      'Rebase',
    ),
  );

  /// `git rebase --skip`.
  Future<ActionResult> rebaseSkip(RepoLocation repo) => _rebaseStep(
    repo,
    (onEnded) async => _stepResult(
      await _write.rebaseSkip(
        repo,
        onEnded: onEnded,
        auth: await _accountToContinue(repo),
      ),
      'Skip commit',
      'Rebase',
    ),
  );

  /// Maps a plain write result to an [ActionResult]: failure adds a
  /// '`label` failed: …' error message (so call sites can never silently
  /// swallow a git error).
  Future<ActionResult> _simple<T>(
    String label,
    Future<GitResult<T>> op, {
    String? ifSilent,
  }) async {
    final result = await op;
    return switch (result) {
      GitSuccess() => const ActionResult(ActionOutcome.success),
      GitFailure(:final message)
          when ifSilent != null && message.trim().isEmpty =>
        _refused(ifSilent),
      GitFailure(:final message) => ActionResult(
        ActionOutcome.failed,
        message: '$label failed: $message',
        severity: MessageSeverity.error,
      ),
    };
  }

  /// The result of a [step] that goes on with an [operation], which can stop
  /// again at the next conflict.
  ActionResult _stepResult(
    GitResult<List<String>?> result,
    String step,
    String operation,
  ) => _conflictable(
    result,
    result is GitFailure ? step : operation,
    (paths) => paths,
  );

  static String _filesToSolve(int count) => count == 1
      ? '1 file. Solve it to go on.'
      : '$count files. Solve them to go on.';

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
          message: paths.isEmpty
              ? '$label stopped with no file in conflict: Git already '
                    'resolved it with a resolution recorded before, or '
                    'nothing is left to commit. Check the staged changes, '
                    'then press Continue or Skip in the banner above.'
              : '$label conflict in ${_filesToSolve(paths.length)}',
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
  /// cancelling the prompt ends the loop; a non-auth failure ends it too. A
  /// cancelled operation returns [stopped] once its git process has ended.
  /// [others] are URLs it contacts besides [request], and [onAuth] gets the
  /// accounts of each attempt.
  Future<ActionResult> _runStream(
    OpKind kind,
    String label,
    RemoteRequest request,
    Stream<GitProgress> Function(AuthSpec? auth) streamFactory, {
    required AuthPrompt prompt,
    required ProgressSink progress,
    RemoteAuth? auth,
    bool authResolved = false,
    bool cancelable = true,
    List<String> others = const [],
    ActionResult stopped = const ActionResult(ActionOutcome.failed),
    void Function(RemoteAuth? auth)? onAuth,
  }) async {
    StreamSubscription<GitProgress>? sub;
    final done = Completer<void>();
    var cancelled = false;
    // Set when git has ended: a cancel then comes too late.
    var settled = false;
    void stop() {
      if (settled) return;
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
    }

    // Register the operation BEFORE resolving auth so the overlay shows the
    // real label immediately (no generic "Working…" flash) and the cancel hook
    // is live during resolution. Cancelling the subscription tears down the git
    // process stream (whose sync-writer waits for the process to end), and we
    // complete `done` so the await below returns.
    final id = progress.start(
      kind,
      label,
      repo: request.repo,
      onCancel: cancelable ? stop : null,
    );
    var resolved = auth;
    try {
      if (!authResolved) {
        resolved = await _resolveProfile(request);
        if (others.isNotEmpty) {
          resolved = RemoteAuth({
            ...?resolved?.accounts,
            ...(await _savedAccounts(request.repo, others)).accounts,
          });
        }
      }
      // Cancelled while resolving auth — don't start the git stream.
      if (cancelled) return stopped;
      onAuth?.call(resolved);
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
      if (cancelled) return stopped;
      settled = true;
      // Deliberately NOT progress.success(id): git has exited, but the views
      // have not reloaded yet. The UI adapter finishes this record after its
      // refresh, so the toast cannot claim success too early.
      progress.progress(id, null, 'Updating views…');
      return const ActionResult(ActionOutcome.success).withOperation(id);
    } on Object catch (e) {
      if (cancelled) return stopped;
      settled = true;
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
          cancelable: cancelable,
          stopped: stopped,
          onAuth: onAuth,
        );
      }
      _log?.w('git $label failed: $e');
      if (kind == OpKind.push &&
          RegExp(
            r'^\s*!\s+\[rejected\].*\((?:non-fast-forward|fetch first)\)\s*$',
            multiLine: true,
          ).hasMatch(error)) {
        progress.failure(
          id,
          'The server refused the push because it has commits missing here.',
        );
        return const ActionResult(ActionOutcome.failed, pushRejected: true);
      }
      progress.failure(id, e.toString());
      return const ActionResult(ActionOutcome.failed);
    } finally {
      await sub?.cancel();
    }
  }
}
