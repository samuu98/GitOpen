import 'dart:async';

import 'package:gitopen/application/auth/auth_spec.dart';
import 'package:gitopen/application/auth/git_url.dart';
import 'package:gitopen/application/auth/remote_auth.dart';
import 'package:gitopen/application/git/auth_failure_classifier.dart';
import 'package:gitopen/application/git/git_action_ports.dart';
import 'package:gitopen/application/git/git_actions_service.dart';
import 'package:gitopen/application/git/git_progress.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git_lfs/git_lfs_operations.dart';
import 'package:gitopen/application/operations/running_operation.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';

/// Pure orchestrator for Git LFS actions, mirroring [GitActionsService]:
/// simple mutations map a [GitResult] to a declarative [ActionResult];
/// the sync commands (fetch/pull/push) stream progress and run the same
/// prompt-and-retry loop on auth failures.
final class GitLfsService {
  GitLfsService({
    required GitLfsOperations lfs,
    required Future<RemoteAuth?> Function(RemoteRequest request) resolveProfile,
    required String Function(Object error) errorText,
    AuthFailureClassifier classifier = const AuthFailureClassifier(),
  }) : _lfs = lfs,
       _resolveProfile = resolveProfile,
       _errorText = errorText,
       _classifier = classifier;

  final GitLfsOperations _lfs;
  final Future<RemoteAuth?> Function(RemoteRequest request) _resolveProfile;
  final String Function(Object error) _errorText;
  final AuthFailureClassifier _classifier;

  /// `git lfs install --local`.
  Future<ActionResult> installLocal(RepoLocation repo) =>
      _simple('Git LFS install', _lfs.installLocal(repo));

  /// `git lfs track <pattern>`.
  Future<ActionResult> track(RepoLocation repo, String pattern) =>
      _simple('Git LFS track', _lfs.track(repo, pattern));

  /// `git lfs untrack <pattern>`.
  Future<ActionResult> untrack(RepoLocation repo, String pattern) =>
      _simple('Git LFS untrack', _lfs.untrack(repo, pattern));

  /// `git lfs fetch` with progress + auth-retry.
  Future<ActionResult> fetch(
    RepoLocation repo, {
    required AuthPrompt prompt,
    required ProgressSink progress,
  }) => _runStream(
    OpKind.fetch,
    'Git LFS fetch',
    RemoteRequest(repo),
    (auth) => _lfs.fetch(repo, auth: auth),
    prompt: prompt,
    progress: progress,
  );

  /// `git lfs pull` with progress + auth-retry.
  Future<ActionResult> pull(
    RepoLocation repo, {
    required AuthPrompt prompt,
    required ProgressSink progress,
  }) => _runStream(
    OpKind.pull,
    'Git LFS pull',
    RemoteRequest(repo),
    (auth) => _lfs.pull(repo, auth: auth),
    prompt: prompt,
    progress: progress,
  );

  /// `git lfs push` of the current branch with progress + auth-retry.
  Future<ActionResult> push(
    RepoLocation repo, {
    required AuthPrompt prompt,
    required ProgressSink progress,
  }) => _runStream(
    OpKind.push,
    'Git LFS push',
    RemoteRequest(repo, push: true),
    (auth) => _lfs.push(repo, auth: auth),
    prompt: prompt,
    progress: progress,
  );

  /// Maps a plain LFS result to an [ActionResult]; failure carries a
  /// '`label` failed: …' message so call sites can never swallow it.
  Future<ActionResult> _simple(
    String label,
    Future<GitResult<void>> op,
  ) async {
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

  /// Same shape as `GitActionsService._runStream`: drive the stream through
  /// [progress]; on an auth-classified failure ask [prompt] for an account
  /// and retry once per choice; the user cancelling ends the loop.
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
      if (cancelled) return const ActionResult(ActionOutcome.failed);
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
      progress.success(id);
      return const ActionResult(ActionOutcome.success);
    } on Object catch (e) {
      if (cancelled) return const ActionResult(ActionOutcome.failed);
      // Classify ONLY the extracted error text — the full exception string
      // embeds the argv and could false-positive.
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
      progress.failure(id, e.toString());
      return const ActionResult(ActionOutcome.failed);
    } finally {
      await sub?.cancel();
    }
  }
}
