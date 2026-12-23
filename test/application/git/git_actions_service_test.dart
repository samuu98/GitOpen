import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/auth/auth_profile.dart';
import 'package:gitopen/application/auth/auth_spec.dart';
import 'package:gitopen/application/auth/git_url.dart';
import 'package:gitopen/application/auth/remote_auth.dart';
import 'package:gitopen/application/git/auth_failure_classifier.dart';
import 'package:gitopen/application/git/git_action_ports.dart';
import 'package:gitopen/application/git/git_actions_service.dart';
import 'package:gitopen/application/git/git_progress.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/operations/running_operation.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';

import '../../_helpers/restore_points.dart';

const _chosen = AuthProfile(
  id: 'chosen',
  host: 'github.com',
  username: 'b',
  spec: AuthSystemDefault(),
);

Stream<GitProgress> _ok() => Stream<GitProgress>.fromIterable(
  const [GitProgress(phase: 'done', rawLine: '', fraction: 1)],
);
Stream<GitProgress> _err(String stderr) =>
    Stream<GitProgress>.error(StateError(stderr));

/// Fake write op: `fetch`/`push` return the next queued stream per call
/// (initial, then retry), so a test can script "fail, then succeed".
/// Arguments are recorded so routing (remote/branch/tags) can be asserted.
class _FakeWrite implements GitWriteOperations {
  _FakeWrite(this._streams);
  final List<Stream<GitProgress> Function()> _streams;
  int calls = 0;
  String? lastFetchRemote;
  String? lastPushRemote;
  String? lastPushRef;
  bool? lastPushTags;
  bool? lastPushForce;
  String? lastDeleteRemoteRef;

  Stream<GitProgress> _next() {
    final s = _streams[calls < _streams.length ? calls : _streams.length - 1];
    calls++;
    return s();
  }

  @override
  Stream<GitProgress> fetch(
    RepoLocation r, {
    String? remote,
    bool all = false,
    AuthSpec? auth,
  }) {
    lastFetchRemote = remote;
    return _next();
  }

  @override
  Stream<GitProgress> push(
    RepoLocation r, {
    String? remote,
    String? ref,
    bool forceWithLease = false,
    bool pushTags = false,
    AuthSpec? auth,
  }) {
    lastPushRemote = remote;
    lastPushRef = ref;
    lastPushTags = pushTags;
    lastPushForce = forceWithLease;
    return _next();
  }

  @override
  Stream<GitProgress> deleteRemoteBranch(
    RepoLocation r,
    String remoteRef, {
    required String sha,
    AuthSpec? auth,
  }) {
    lastDeleteRemoteRef = remoteRef;
    return _next();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} not faked');
}

class _FakePrompt implements AuthPrompt {
  _FakePrompt(this.result);
  final AuthProfile? result;
  int calls = 0;
  AuthFailureReason? lastReason;
  String? lastHost;

  @override
  Future<AuthProfile?> forAccount(
    RepoLocation repo,
    AuthFailureReason reason, {
    required String? host,
  }) async {
    calls++;
    lastReason = reason;
    lastHost = host;
    return result;
  }
}

class _FakeProgress implements ProgressSink {
  final List<String> events = [];
  String? lastFailure;
  int _n = 0;

  @override
  String start(
    OpKind kind,
    String label, {
    RepoLocation? repo,
    void Function()? onCancel,
  }) {
    final id = 'op${_n++}';
    events.add('start:$id');
    return id;
  }

  @override
  void progress(String id, double? fraction, String phase) =>
      events.add('progress:$id');
  @override
  void success(String id) => events.add('success:$id');
  @override
  void failure(String id, String message) {
    events.add('failure:$id');
    lastFailure = message;
  }
}

void main() {
  final repo = RepoLocation(RepoId.newId(), 'unused', 'test');

  GitActionsService service(
    _FakeWrite write, {
    String url = 'https://github.com/o/r.git',
  }) {
    return GitActionsService(
      write: write,
      restorePoints: FakeRestorePoints(),
      resolveProfile: (_) async =>
          RemoteAuth({url: null}),
      errorText: (e) => e.toString(),
    );
  }

  test('success: completes, no prompt', () async {
    final write = _FakeWrite([_ok]);
    final prompt = _FakePrompt(null);
    final progress = _FakeProgress();

    final result = await service(
      write,
    ).fetch(repo, prompt: prompt, progress: progress);

    expect(result.outcome, ActionOutcome.success);
    expect(prompt.calls, 0);
    expect(write.calls, 1);
    // The operation stays open on purpose: the UI adapter finishes it only
    // once the affected views have reloaded.
    expect(progress.events.any((e) => e.startsWith('success')), isFalse);
    expect(result.operationId, isNotNull);
  });

  test('registers the operation before resolving the auth profile', () async {
    final write = _FakeWrite([_ok]);
    final progress = _FakeProgress();
    final resolveEntered = Completer<void>();
    final allowResolve = Completer<RemoteAuth?>();
    final svc = GitActionsService(
      write: write,
      restorePoints: FakeRestorePoints(),
      resolveProfile: (_) {
        resolveEntered.complete();
        return allowResolve.future;
      },
      errorText: (e) => e.toString(),
    );

    final future = svc.fetch(
      repo,
      prompt: _FakePrompt(null),
      progress: progress,
    );
    // We are now suspended inside resolveProfile (it returns a pending future).
    await resolveEntered.future;
    // The operation must already be registered — its label drives the overlay,
    // so it can't wait for auth resolution to finish.
    final startedDuringResolve = progress.events.any(
      (e) => e.startsWith('start'),
    );

    allowResolve.complete(null);
    await future;

    expect(startedDuringResolve, isTrue);
  });

  test('auth resolver failure closes the activity', () async {
    final progress = _FakeProgress();
    final result = await GitActionsService(
      write: _FakeWrite([_ok]),
      restorePoints: FakeRestorePoints(),
      resolveProfile: (_) async => throw StateError('store unavailable'),
      errorText: (e) => e.toString(),
    ).fetch(repo, prompt: _FakePrompt(null), progress: progress);

    expect(result.outcome, ActionOutcome.failed);
    expect(progress.events, ['start:op0', 'failure:op0']);
  });

  test('auth failure → prompt → retry succeeds', () async {
    final write = _FakeWrite([() => _err('fatal: Authentication failed'), _ok]);
    final prompt = _FakePrompt(_chosen);
    final progress = _FakeProgress();

    final result = await service(
      write,
    ).fetch(repo, prompt: prompt, progress: progress);

    expect(result.outcome, ActionOutcome.success);
    expect(prompt.calls, 1);
    expect(prompt.lastReason, AuthFailureReason.authRequired);
    expect(prompt.lastHost, 'github.com');
    expect(write.calls, 2); // initial + retry
  });

  test('auth failure on plain HTTP explains itself, no prompt', () async {
    final write = _FakeWrite([() => _err('fatal: Authentication failed')]);
    final prompt = _FakePrompt(_chosen);
    final progress = _FakeProgress();

    final result = await service(
      write,
      url: 'http://git.lan:3000/o/r.git',
    ).fetch(repo, prompt: prompt, progress: progress);

    expect(result.outcome, ActionOutcome.failed);
    expect(prompt.calls, 0);
    expect(progress.lastFailure, plainHttpMessage);
  });

  test('auth failure → user cancels prompt → failed, no retry', () async {
    final write = _FakeWrite([() => _err('fatal: Authentication failed')]);
    final prompt = _FakePrompt(null);
    final progress = _FakeProgress();

    final result = await service(
      write,
    ).fetch(repo, prompt: prompt, progress: progress);

    expect(result.outcome, ActionOutcome.failed);
    expect(prompt.calls, 1);
    expect(write.calls, 1); // not retried
  });

  test('wrong-account failure classifies as wrongAccount', () async {
    final write = _FakeWrite([() => _err('remote: Repository not found'), _ok]);
    final prompt = _FakePrompt(_chosen);
    final progress = _FakeProgress();

    await service(write).fetch(repo, prompt: prompt, progress: progress);

    expect(prompt.lastReason, AuthFailureReason.wrongAccount);
  });

  test('non-auth failure → failed, no prompt', () async {
    final write = _FakeWrite([() => _err('fatal: not a git repository')]);
    final prompt = _FakePrompt(_chosen);
    final progress = _FakeProgress();

    final result = await service(
      write,
    ).fetch(repo, prompt: prompt, progress: progress);

    expect(result.outcome, ActionOutcome.failed);
    expect(prompt.calls, 0);
    expect(progress.events.any((e) => e.startsWith('failure')), isTrue);
  });

  test('deleteRemoteBranch streams to success and routes the ref', () async {
    final write = _FakeWrite([_ok]);
    final result = await service(write).deleteRemoteBranch(
      repo,
      'origin/feature',
      sha: 'abcd1234',
      prompt: _FakePrompt(null),
      progress: _FakeProgress(),
    );

    expect(result.outcome, ActionOutcome.success);
    expect(write.lastDeleteRemoteRef, 'origin/feature');
  });

  test('deleteRemoteBranch retries after an auth failure', () async {
    final write = _FakeWrite([() => _err('fatal: Authentication failed'), _ok]);
    final prompt = _FakePrompt(_chosen);

    final result = await service(write).deleteRemoteBranch(
      repo,
      'origin/feature',
      sha: 'abcd1234',
      prompt: prompt,
      progress: _FakeProgress(),
    );

    expect(result.outcome, ActionOutcome.success);
    expect(prompt.calls, 1);
    expect(write.calls, 2); // initial + retry
  });

  test('pushTag pushes the single tag ref to the named remote', () async {
    final write = _FakeWrite([_ok]);
    final prompt = _FakePrompt(null);
    final progress = _FakeProgress();

    final result = await service(
      write,
    ).pushTag(repo, 'v1.2.3', prompt: prompt, progress: progress);

    expect(result.outcome, ActionOutcome.success);
    expect(write.lastPushRemote, 'origin');
    expect(write.lastPushRef, 'refs/tags/v1.2.3');
    expect(write.lastPushTags, isFalse); // --tags would push EVERY tag
    expect(prompt.calls, 0);
  });

  test('fetchRemote fetches the named remote with auth-retry', () async {
    final write = _FakeWrite([() => _err('fatal: Authentication failed'), _ok]);
    final prompt = _FakePrompt(_chosen);
    final progress = _FakeProgress();

    final result = await service(
      write,
    ).fetchRemote(repo, 'upstream', prompt: prompt, progress: progress);

    expect(result.outcome, ActionOutcome.success);
    expect(write.lastFetchRemote, 'upstream');
    expect(prompt.calls, 1);
    expect(write.calls, 2); // initial + retry
  });

  test('push forwards forceWithLease / branch / remote', () async {
    final write = _FakeWrite([_ok]);
    final prompt = _FakePrompt(null);
    final progress = _FakeProgress();

    final result = await service(write).push(
      repo,
      remote: 'origin',
      branch: 'feature/x',
      forceWithLease: true,
      prompt: prompt,
      progress: progress,
    );

    expect(result.outcome, ActionOutcome.success);
    expect(write.lastPushRemote, 'origin');
    expect(write.lastPushRef, 'refs/heads/feature/x');
    expect(write.lastPushForce, isTrue);
    expect(write.lastPushTags, isFalse);
  });

  test('push --tags only', () async {
    final write = _FakeWrite([_ok]);
    final prompt = _FakePrompt(null);
    final progress = _FakeProgress();

    await service(
      write,
    ).push(repo, pushTags: true, prompt: prompt, progress: progress);

    expect(write.lastPushTags, isTrue);
    expect(write.lastPushRef, isNull);
  });
}
