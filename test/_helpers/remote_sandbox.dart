import 'dart:io';

import 'package:gitopen/application/auth/auth_profile.dart';
import 'package:gitopen/application/auth/auth_resolver.dart';
import 'package:gitopen/application/auth/remote_auth.dart';
import 'package:gitopen/application/git/auth_failure_classifier.dart';
import 'package:gitopen/application/git/git_action_ports.dart';
import 'package:gitopen/application/git/git_actions_service.dart';
import 'package:gitopen/application/operations/operations_notifier.dart';
import 'package:gitopen/application/operations/running_operation.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/git_cli_restore_points.dart';
import 'package:gitopen/infrastructure/git/git_cli_write_operations.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';
import 'package:gitopen/infrastructure/git/git_remote_url_reader.dart';
import 'package:path/path.dart' as p;

import 'auth_profiles.dart';
import 'git_sandbox.dart';
import 'operations.dart';
import 'repo_fixture.dart';

class _Urls implements RemoteUrlReader {
  _Urls(this.urls);
  final List<String> urls;

  @override
  Future<String?> remoteUrl(RepoLocation repo, String remote) async =>
      urls.first;

  @override
  Future<List<String>> destinations(RemoteRequest request) async => urls;
}

class NoPrompt implements AuthPrompt {
  @override
  Future<AuthProfile?> forAccount(
    RepoLocation repo,
    AuthFailureReason reason, {
    required String? host,
  }) async => null;
}

/// The operations the app shows, without the app.
class OperationsSink implements ProgressSink {
  final notifier = OperationsNotifier(InMemoryActivityLog());

  List<RunningOperation> get operations => notifier.state;

  Iterable<RunningOperation> get cancelable => operations.where(
    (op) => op.status == OperationStatus.running && op.onCancel != null,
  );

  @override
  String start(
    OpKind kind,
    String label, {
    RepoLocation? repo,
    void Function()? onCancel,
  }) => notifier.start(kind, label, repo: repo, onCancel: onCancel);

  @override
  void progress(String id, double? fraction, String phase) =>
      notifier.updateProgress(id, fraction, phase);

  @override
  void success(String id) => notifier.finishSuccess(id);

  @override
  void failure(String id, String message) =>
      notifier.finishFailure(id, message);
}

/// A repository on `master`, a bare server it has as `origin`, and a second
/// clone where a colleague works.
class RemoteSandbox {
  RemoteSandbox._(this.fixture, this._root)
    : dir = p.normalize(fixture.path),
      repo = RepoLocation(RepoId.newId(), p.normalize(fixture.path), 'repo');

  static Future<RemoteSandbox> create() async {
    final box = RemoteSandbox._(
      await RepoFixture.withLinearHistory(1),
      Directory.systemTemp.createTempSync('gitopen_remote_'),
    );
    await git(box._root.path, ['init', '-q', '--bare', '-b', 'master', 's']);
    await git(box.dir, ['config', 'core.autocrlf', 'false']);
    await git(box.dir, ['remote', 'add', 'origin', box.server]);
    await git(box.dir, ['push', '-q', '-u', 'origin', 'master']);
    await git(box._root.path, ['clone', '-q', box.server, 'colleague']);
    for (final setting in [
      ['user.name', 'Colleague'],
      ['user.email', 'colleague@example.com'],
      ['core.autocrlf', 'false'],
    ]) {
      await git(box.colleague, ['config', ...setting]);
    }
    return box;
  }

  final RepoFixture fixture;
  final Directory _root;
  final String dir;
  final RepoLocation repo;

  /// Set before the first use of [ops] or [service].
  GitProcessRunner runner = GitProcessRunner();

  /// The saved accounts for the server.
  RemoteAuth? account;

  /// The accounts in Settings. When set, the app looks there for the account of
  /// each URL in [account], or of the URLs git gives without one.
  FakeProfiles? profiles;
  final points = GitCliRestorePoints();
  final sink = OperationsSink();
  late final ops = GitCliWriteOperations(runner: runner);
  late final service = newService();

  /// The service of an app that was just started.
  GitActionsService newService() => GitActionsService(
    write: ops,
    restorePoints: points,
    resolveProfile: (request) async => profiles == null
        ? account
        : AuthResolver(
            profiles!,
            remoteUrl: account == null
                ? GitRemoteUrlReader(runner: runner)
                : _Urls(account!.accounts.keys.toList()),
          ).resolve(request),
    errorText: (error) =>
        error is GitProcessException ? error.stderr : '$error',
  );

  Directory get root => _root;
  String get server => p.join(_root.path, 's').replaceAll(r'\', '/');
  String get colleague => p.join(_root.path, 'colleague');

  /// Commits [files] on [from] and puts the commit at [ref] of the server.
  Future<String> onServer(
    String ref,
    String from,
    Map<String, String> files,
  ) async {
    await git(colleague, ['fetch', '-q', dir, from]);
    await git(colleague, ['switch', '-q', '--detach', from]);
    final made = await commit(colleague, files);
    await git(colleague, ['push', '-q', '-f', server, 'HEAD:$ref']);
    return made;
  }

  String get _started => p.join(_root.path, 'started');
  File get _go => File(p.join(_root.path, 'go'));

  /// A shell script that waits for [release], then runs [then].
  String gate(String then) =>
      '''
#!/bin/sh
touch '${_started.replaceAll(r'\', '/')}'
n=0
while [ ! -f '${_go.path.replaceAll(r'\', '/')}' ] && [ \$n -lt 300 ]; do
  sleep 0.1
  n=\$((n + 1))
done
$then
''';

  /// Makes the next fetch wait for [release].
  Future<void> holdFetch() async {
    write(_root.path, 'gate.sh', gate(r'exec git upload-pack "$@"'));
    final script = p.join(_root.path, 'gate.sh').replaceAll(r'\', '/');
    await git(dir, ['config', 'remote.origin.uploadpack', 'sh "$script"']);
  }

  Future<void> reached() async {
    while (!File(_started).existsSync()) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  }

  void release() => _go.writeAsStringSync('');

  Future<void> dispose() async {
    release();
    await fixture.dispose();
    try {
      _root.deleteSync(recursive: true);
    } on FileSystemException {
      // A process that is still ending can hold a file on Windows.
    }
  }
}
