import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/auth/auth_profile.dart';
import 'package:gitopen/application/auth/auth_spec.dart';
import 'package:gitopen/application/git/auth_failure_classifier.dart';
import 'package:gitopen/application/git/git_action_ports.dart';
import 'package:gitopen/application/git/git_actions_service.dart';
import 'package:gitopen/application/git/git_progress.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/operations/running_operation.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';

import '../../_helpers/restore_points.dart';

final class _FakeWrite implements GitWriteOperations {
  final calls = <String>[];
  bool failFetch = false;

  @override
  Stream<GitProgress> fetchRefspec(
    RepoLocation r,
    String remote,
    String refspec, {
    AuthSpec? auth,
  }) {
    calls.add('fetch $remote $refspec');
    if (failFetch) {
      return Stream.error(Exception('fatal: could not read from remote'));
    }
    return const Stream.empty();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

final class _NoPrompt implements AuthPrompt {
  @override
  Future<AuthProfile?> forAccount(
    RepoLocation repo,
    AuthFailureReason reason, {
    required String? host,
  }) async => null;
}

final class _NullSink implements ProgressSink {
  @override
  String start(
    OpKind kind,
    String label, {
    RepoLocation? repo,
    void Function()? onCancel,
  }) => 'op';

  @override
  void progress(String id, double? fraction, String phase) {}

  @override
  void success(String id) {}

  @override
  void failure(String id, String message) {}
}

void main() {
  final repo = RepoLocation(RepoId.newId(), 'unused', 'repo');

  GitActionsService service(_FakeWrite write) => GitActionsService(
    write: write,
    restorePoints: FakeRestorePoints(),
    resolveProfile: (_) async => null,
    errorText: (e) => e.toString(),
  );

  for (final fails in [false, true]) {
    test('fetchPullRequest moves no branch, failure: $fails', () async {
      final write = _FakeWrite()..failFetch = fails;
      final result = await service(write).fetchPullRequest(
        repo,
        42,
        prompt: _NoPrompt(),
        progress: _NullSink(),
      );
      expect(
        result.outcome,
        fails ? ActionOutcome.failed : ActionOutcome.success,
      );
      expect(write.calls, [
        'fetch origin +refs/pull/42/head:refs/gitopen/pr/origin/42',
      ]);
    });
  }
}
