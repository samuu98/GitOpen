@Timeout(Duration(minutes: 4))
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/git_actions_service.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/git/restore_points.dart';
import 'package:path/path.dart' as p;

import '../../_helpers/git_sandbox.dart';
import '../../_helpers/remote_sandbox.dart';

const _pull = 'refs/pull/7/head';

void main() {
  late RemoteSandbox box;
  late String base;

  setUp(() async {
    box = await RemoteSandbox.create();
    base = await sha(box.dir, 'HEAD');
  });
  tearDown(() => box.dispose());

  Future<PullRequestCheckout> fetched() async {
    final result = await box.service.fetchPullRequest(
      box.repo,
      7,
      prompt: NoPrompt(),
      progress: box.sink,
    );
    expect(result.outcome, ActionOutcome.success);
    final resolved = await box.service.resolvePullRequest(box.repo, 7);
    return (resolved as GitSuccess<PullRequestCheckout>).value;
  }

  Future<void> succeeds(PullRequestCheckout request) async {
    final result = await box.service.checkoutPullRequest(box.repo, request);
    expect(result.message, isNull);
    expect(result.outcome, ActionOutcome.success);
    expect(await sha(box.dir, 'HEAD'), request.sha);
    expect(
      (await git(box.dir, ['branch', '--show-current'])).trim(),
      request.branch,
    );
  }

  test('creates the branch, repeats, and moves it forward', () async {
    final first = await box.onServer(_pull, base, {'a.txt': '1\n'});
    await succeeds(await fetched());
    final equal = await fetched();
    expect(
      (equal.tip, equal.isCurrent, equal.ownCommits),
      (
        first,
        true,
        false,
      ),
    );

    // Behind while it is the current branch.
    final second = await box.onServer(_pull, first, {'b.txt': '2\n'});
    final current = await fetched();
    expect((current.sha, current.isCurrent), (second, true));
    await succeeds(current);
    expect(read(box.dir, 'b.txt'), '2\n');

    // Behind while another branch is.
    await git(box.dir, ['switch', '-q', 'master']);
    await box.onServer(_pull, second, {'c.txt': '3\n'});
    final behind = await fetched();
    expect((behind.isCurrent, behind.ownCommits), (false, false));
    await succeeds(behind);

    final points =
        await box.points.list(box.repo) as GitSuccess<List<RestorePoint>>;
    final undone = await box.points.restore(box.repo, points.value.first.id);
    expect(undone, isA<GitSuccess<String>>());
    expect(await sha(box.dir, 'pr/7'), second);
    expect((await git(box.dir, ['branch', '--show-current'])).trim(), 'master');
  });

  test('own commits stay when the pull request was rewritten', () async {
    final first = await box.onServer(_pull, base, {'a.txt': '1\n'});
    await succeeds(await fetched());
    final own = await commit(box.dir, {'own.txt': 'own\n'});
    expect((await fetched()).ownCommits, isTrue);

    await box.onServer(_pull, base, {'a.txt': 'rewritten\n'});
    for (final elsewhere in [false, true]) {
      if (elsewhere) await git(box.dir, ['switch', '-q', 'master']);
      final request = await fetched();
      expect((request.tip, request.ownCommits), (own, true));
      final refused = await box.service.checkoutPullRequest(box.repo, request);
      expect(refused.outcome, ActionOutcome.failed);
      expect(await sha(box.dir, 'pr/7'), own);
    }
    final request = (await fetched()).onNewBranch();
    expect(request.branch, 'pr/7-2');
    await succeeds(request);
    expect(await sha(box.dir, 'pr/7'), own);
    expect(await sha(box.dir, 'pr/7~1'), first);
  });

  test('a server branch named like the pull request keeps its own', () async {
    final other = await box.onServer('refs/heads/pr/7', base, {'o.txt': 'o\n'});
    await git(box.dir, ['fetch', '-q', 'origin']);
    await git(box.dir, ['branch', '-q', 'pr/7', 'origin/pr/7']);
    await box.onServer(_pull, base, {'a.txt': '1\n'});

    final request = await fetched();
    expect(request.ownCommits, isTrue);
    await succeeds(request.onNewBranch());
    for (final ref in ['refs/heads/pr/7', 'refs/remotes/origin/pr/7']) {
      expect(await sha(box.dir, ref), other);
    }
    expect(await sha(box.server, 'refs/heads/pr/7'), other);
  });

  test('an ignored file in the way is kept', () async {
    write(box.dir, '.git/info/exclude', 'local.cfg\n');
    write(box.dir, 'local.cfg', 'mine\n');
    await box.onServer(_pull, base, {'local.cfg': 'theirs\n'});

    for (final existing in [false, true]) {
      if (existing) await git(box.dir, ['branch', '-q', 'pr/7', base]);
      final result = await box.service.checkoutPullRequest(
        box.repo,
        await fetched(),
      );
      expect(result.outcome, ActionOutcome.failed);
      expect(result.message, contains('local.cfg'));
      expect(read(box.dir, 'local.cfg'), 'mine\n');
      expect(await sha(box.dir, 'HEAD'), base);
      expect(
        (await git(box.dir, [
          'for-each-ref',
          'refs/heads/pr',
        ])).split(' ').first,
        existing ? base : '',
      );
    }
    await git(box.dir, ['switch', '-q', 'pr/7']);
    final result = await box.service.checkoutPullRequest(
      box.repo,
      await fetched(),
    );
    expect(result.outcome, ActionOutcome.failed);
    expect(read(box.dir, 'local.cfg'), 'mine\n');
    expect(await sha(box.dir, 'HEAD'), base);
  });

  test('a branch open in another worktree does not move', () async {
    await box.onServer(_pull, base, {'a.txt': '1\n'});
    final tree = p.join(p.dirname(box.colleague), 'tree');
    await git(box.dir, ['worktree', 'add', '-q', '-b', 'pr/7', tree, base]);

    final request = await fetched();
    expect(p.basename(request.worktree!), 'tree');
    final result = await box.service.checkoutPullRequest(box.repo, request);
    expect(result.outcome, ActionOutcome.failed);
    expect(result.message, contains(p.basename(tree)));
    expect(await sha(box.dir, 'pr/7'), base);
    expect(await git(tree, ['status', '--porcelain']), isEmpty);
  });
}
