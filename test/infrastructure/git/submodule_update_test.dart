@Timeout(Duration(minutes: 4))
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/auth/auth_profile.dart';
import 'package:gitopen/application/auth/auth_spec.dart';
import 'package:gitopen/application/git/auth_failure_classifier.dart';
import 'package:gitopen/application/git/git_action_ports.dart';
import 'package:gitopen/application/git/git_actions_service.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/operations/running_operation.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/credential_helper.dart';
import 'package:path/path.dart' as p;

import '../../_helpers/auth_profiles.dart';
import '../../_helpers/git_http_host.dart';
import '../../_helpers/git_sandbox.dart';
import '../../_helpers/remote_sandbox.dart';

class _Prompt implements AuthPrompt {
  _Prompt(this.answer);
  final AuthProfile answer;
  final hosts = <String?>[];

  @override
  Future<AuthProfile?> forAccount(
    RepoLocation repo,
    AuthFailureReason reason, {
    required String? host,
  }) async {
    hosts.add(host);
    return hosts.length == 1 ? answer : null;
  }
}

void main() {
  late RemoteSandbox box;
  late IsolatedGitRunner runner;
  late GitHttpHost host;
  late AuthProfile profile;
  late String lib;
  late String recorded;

  const account = AuthHttpsPat(username: 'alice', token: 'token-a');

  /// `lib` is a private submodule, and only its server asks for an account.
  setUp(() async {
    box = await RemoteSandbox.create();
    box.runner = runner = IsolatedGitRunner(box.root);
    host = await GitHttpHost.start(box.root, user: 'alice', secret: 'token-a');
    addTearDown(host.close);
    final root = box.root.path;
    final work = p.join(root, 'work');
    lib = p.join(box.dir, 'lib');
    await git(root, ['init', '-q', '--bare', '-b', 'master', 'l']);
    await git(root, ['clone', '-q', 'l', 'work']);
    await identify(work);
    recorded = await commit(work, {'lib.txt': '1\n'}, 'lib');
    await git(work, ['push', '-q', 'origin', 'HEAD:refs/heads/master']);
    profile = AuthProfile(
      id: 'a',
      host: host.host,
      username: 'alice',
      spec: account,
    );
    box.profiles = FakeProfiles([profile]);
    final helper = CredentialHelper.setup(account, url: host.origin);
    final added = await runner.capture(box.dir, [
      ...helper.extraArgs,
      ...['submodule', '--quiet', 'add', '${host.origin}/l', 'lib'],
    ], environment: helper.env);
    expect(added.exitCode, 0, reason: '${added.stderr}');
    await identify(lib);
    await git(box.dir, ['commit', '-q', '-m', 'add lib']);
    host.requests.clear();
  });
  tearDown(() => box.dispose());

  /// Leaves `lib` as a clone of the repository does.
  Future<void> notCloned() async {
    await git(box.dir, ['submodule', '--quiet', 'deinit', '-f', 'lib']);
    Directory(
      p.join(box.dir, '.git', 'modules', 'lib'),
    ).deleteSync(recursive: true);
  }

  Future<ActionResult> update({
    bool init = false,
    AuthPrompt? prompt,
    Future<bool> Function(SubmoduleWork work)? keep,
  }) => box.service.updateSubmodule(
    box.repo,
    'lib',
    init: init,
    confirmKeep: keep ?? (work) async => fail('asked about $work'),
    prompt: prompt ?? NoPrompt(),
    progress: box.sink,
  );

  test('"Init & update" uses the saved account', () async {
    await notCloned();
    expect((await update(init: true)).outcome, ActionOutcome.success);
    expect(read(lib, 'lib.txt').trim(), '1');
    expect(host.credentials, contains('alice:token-a'));
    expect(box.sink.operations.single.label, 'Updating submodule lib');
  });

  test('it asks again when access is refused', () async {
    await notCloned();
    box.profiles = FakeProfiles([]);
    final prompt = _Prompt(profile);
    final result = await update(init: true, prompt: prompt);
    expect(prompt.hosts, [host.host]);
    expect(result.outcome, ActionOutcome.success);
    expect(read(lib, 'lib.txt').trim(), '1');
  });

  test('its clone can be stopped, and started again', () async {
    await notCloned();
    final reached = Completer<void>();
    final go = Completer<void>();
    addTearDown(go.complete);
    host.extra = (request) async {
      if (!reached.isCompleted) reached.complete();
      await go.future;
      return false;
    };
    final running = update(init: true);
    await reached.future;
    box.sink.notifier.cancel(box.sink.cancelable.single.id);
    final result = await running;
    expect(result.message, 'The update of the submodule was stopped.');
    expect(result.severity, MessageSeverity.info);
    expect(box.sink.operations.single.status, OperationStatus.cancelled);

    host.extra = null;
    expect((await update(init: true)).outcome, ActionOutcome.success);
    expect(read(lib, 'lib.txt').trim(), '1');
  });

  group('commits that only the submodule stands on', () {
    late String head;
    setUp(() async {
      await git(lib, ['switch', '-q', '--detach']);
      await commit(lib, {'mine.txt': '1\n'}, 'one');
      head = await commit(lib, {'mine.txt': '2\n'}, 'two');
    });

    test('stay where they are without a yes', () async {
      final asked = <SubmoduleWork>[];
      final result = await update(
        keep: (work) async {
          asked.add(work);
          return false;
        },
      );
      expect(result.outcome, ActionOutcome.failed);
      expect(result.message, isNull);
      expect(asked, [
        (count: 2, head: head, branch: 'kept-${head.substring(0, 8)}'),
      ]);
      expect(await sha(lib, 'HEAD'), head);
      expect(box.sink.operations, isEmpty);
    });

    test('are kept on the branch the question names', () async {
      late String branch;
      final result = await update(
        keep: (work) async {
          branch = work.branch;
          return true;
        },
      );
      expect(result.outcome, ActionOutcome.success);
      expect(await sha(lib, 'HEAD'), recorded);
      expect(await sha(lib, 'refs/heads/$branch'), head);
    });

    test('are counted again after the question', () async {
      final counts = <int>[];
      final result = await update(
        keep: (work) async {
          counts.add(work.count);
          if (counts.length == 1) {
            head = await commit(lib, {'mine.txt': '3\n'}, 'three');
          }
          return true;
        },
      );
      expect(result.outcome, ActionOutcome.success);
      expect(counts, [2, 3]);
      expect(
        await sha(lib, 'refs/heads/kept-${head.substring(0, 8)}'),
        head,
      );
    });

    test('are no reason to ask when a branch has them', () async {
      await git(lib, ['branch', 'mine']);
      expect((await update()).outcome, ActionOutcome.success);
      expect(await sha(lib, 'HEAD'), recorded);
    });

    test('are no reason to ask when nothing moves', () async {
      await git(box.dir, ['commit', '-q', '-am', 'record them']);
      expect((await update()).outcome, ActionOutcome.success);
      expect(await sha(lib, 'HEAD'), head);
    });
  });
}
