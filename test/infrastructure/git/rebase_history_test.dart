import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/git_actions_service.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/git/restore_points.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/git_cli_read_operations.dart';
import 'package:gitopen/infrastructure/git/git_cli_restore_points.dart';
import 'package:gitopen/infrastructure/git/git_cli_write_operations.dart';
import 'package:gitopen/infrastructure/git/scripted_rebase.dart';
import 'package:path/path.dart' as p;

import '../../_helpers/git_sandbox.dart';
import '../../_helpers/history_state.dart';

const _pick = RebaseTodoAction.pick;
const _reword = RebaseTodoAction.reword;
const _squash = RebaseTodoAction.squash;
const _fixup = RebaseTodoAction.fixup;
const _drop = RebaseTodoAction.drop;

/// The app as it is after a restart: nothing is remembered in memory.
GitActionsService _app() => GitActionsService(
  write: GitCliWriteOperations(),
  restorePoints: GitCliRestorePoints(),
  resolveProfile: (_) async => null,
  errorText: (e) => '$e',
);

RepoLocation _at(String dir) => RepoLocation(const RepoId('t'), dir, 't');

void main() {
  late Directory root;
  late String dir;
  late RepoLocation repo;

  setUp(() async {
    root = Directory.systemTemp.createTempSync('gitopen-test-');
    // The last name has every character that a shell could read as its own.
    final name = Platform.isWindows ? r"d'été & $co" : r'''d'été & "$co"''';
    dir = p.join(root.path, name);
    Directory(dir).createSync();
    repo = _at(dir);
    await git(dir, ['init', '-q', '-b', 'main']);
    for (final MapEntry(:key, :value) in {
      'user.email': 'test@example.com',
      'user.name': 'Test',
      'commit.gpgsign': 'false',
      'core.autocrlf': 'false',
      'gc.auto': '0',
    }.entries) {
      await git(dir, ['config', key, value]);
    }
    await commit(dir, {'shared.txt': '0\n'}, 'base');
  });
  tearDown(() => root.deleteSync(recursive: true));

  /// A commit for each name, in a file of its own.
  Future<List<String>> chain(List<String> names, {String? at}) async => [
    for (final name in names)
      await commit(at ?? dir, {'$name.txt': '$name\n'}, name),
  ];

  /// Two commits that both change `shared.txt`: without the first one, the
  /// second conflicts.
  Future<(String, String)> clash({String? at}) async => (
    await commit(at ?? dir, {'shared.txt': '1\n'}, 'first'),
    await commit(at ?? dir, {'shared.txt': '2\n'}, 'second'),
  );

  Future<void> resolve({String? at}) async {
    write(at ?? dir, 'shared.txt', 'resolved\n');
    await git(at ?? dir, ['add', 'shared.txt']);
  }

  /// Messages after the first commit, oldest first.
  Future<List<String>> messages([String? at]) async =>
      (await git(at ?? dir, ['log', '--reverse', '--format=%B%x00']))
          .split('\x00')
          .map((m) => m.trim())
          .where((m) => m.isNotEmpty)
          .skip(1)
          .toList();

  RebaseTodoEntry entry(
    String commit,
    RebaseTodoAction action, [
    String? message,
  ]) => RebaseTodoEntry(CommitSha(commit), action, message: message);

  Future<bool> rebasing([String? at]) async => Directory(
    p.join(
      (await git(at ?? dir, ['rev-parse', '--absolute-git-dir'])).trim(),
      'rebase-merge',
    ),
  ).existsSync();

  Future<List<RestorePoint>> points() async =>
      (await GitCliRestorePoints().list(repo) as GitSuccess<List<RestorePoint>>)
          .value;

  void hook(String name, String script) {
    final file = File(p.join(dir, '.git', 'hooks', name))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('#!/bin/sh\n$script\n');
    if (!Platform.isWindows) Process.runSync('chmod', ['+x', file.path]);
  }

  group('a history that changed under the dialog', () {
    for (final (what, change) in <(String, Future<void> Function())>[
      ('a commit was added', () => commit(dir, {'new.txt': 'new\n'})),
      (
        'another branch at the same commit is checked out',
        () => git(dir, ['switch', '-q', '-c', 'twin']),
      ),
      ('HEAD was detached', () => git(dir, ['switch', '-q', '--detach'])),
    ]) {
      test('$what: nothing is rewritten', () async {
        final [a, b] = await chain(['a', 'b']);
        final history = await historyOf(repo);
        final start = await startFrom(repo, a);
        await change();
        final before = await stateOf(dir);
        final app = _app();
        final writer = GitCliWriteOperations();
        final plan = [entry(b, _reword, 'typed')];

        for (final result in [
          await app.rebase(repo, a, history),
          await app.interactiveRebase(repo, start, plan),
          await app.rewordCommit(repo, CommitSha(b), 'typed', history),
          await app.editAtCommit(repo, CommitSha(b), history),
          for (final mode in ResetMode.values)
            await app.reset(repo, CommitSha(a), mode, history),
        ]) {
          expect(result.outcome, ActionOutcome.failed);
          expect(result.message, historyChangedMessage);
        }
        // The writer reads it again, right before the command.
        for (final result in <GitResult<Object?>>[
          await writer.rebase(repo, a, history),
          await writer.interactiveRebase(repo, start, plan),
          await writer.rewordCommit(repo, CommitSha(b), 'typed', history),
          await writer.editAtCommit(repo, CommitSha(b), history),
          await writer.reset(repo, CommitSha(a), ResetMode.hard, history),
        ]) {
          expect(
            result,
            isA<GitFailure<Object?>>().having(
              (f) => f.message,
              'message',
              historyChangedMessage,
            ),
          );
        }
        expect(await stateOf(dir), before);
        expect(await points(), isEmpty);
      });
    }

    test('another worktree at the same commit is another history', () async {
      final [a, _] = await chain(['a', 'b']);
      final history = await historyOf(repo);
      final linked = p.join(root.path, 'linked');
      await git(dir, ['worktree', 'add', '-q', '--detach', linked]);
      await git(dir, ['switch', '-q', '--detach']);
      final result = await GitCliWriteOperations().reset(
        _at(linked),
        CommitSha(a),
        ResetMode.hard,
        HistoryState(worktree: history.worktree, head: history.head),
      );
      expect(result, isA<GitFailure<void>>());
    });

    test('the list git made must be the planned one', () async {
      final [a, b] = await chain(['a', 'b']);
      for (final (list, name, accepted) in [
        ('pick $a a\npick $b b\n\n# comment\n', 'refs/heads/main', true),
        ('pick $b b\npick $a a\n', 'refs/heads/main', false),
        ('pick $a a\n', 'refs/heads/main', false),
        ('pick $a a\npick $b b\npick $b b\n', 'refs/heads/main', false),
        ('pick $a a\nfixup $b b\n', 'refs/heads/main', false),
        ('pick $a a\npick $b b\n', 'refs/heads/twin', false),
      ]) {
        final state = Directory(root.path).createTempSync('state-');
        final todo = File(p.join(state.path, 'git-rebase-todo'))
          ..writeAsStringSync(list);
        write(state.path, 'head-name', '$name\n');
        final stage = RebaseStage(Directory(root.path).createTempSync("st'"))
          ..write(
            gitDir: p.join(dir, '.git'),
            branch: 'refs/heads/main',
            commits: [a, b],
            todo: 'pick $b\npick $a\n',
            comment: '#',
            ownCleanup: false,
            messages: const [],
            point: null,
          );
        // Through git, which runs an editor with its own shell.
        final result = await Process.run(
          'git',
          [
            '-c',
            'alias.edit=!${stage.environment['GIT_SEQUENCE_EDITOR']}',
            'edit',
            todo.path.replaceAll(r'\', '/'),
          ],
          workingDirectory: dir,
        );
        expect(result.exitCode == 0, accepted, reason: '$list$name');
        expect(stage.refused, !accepted);
        expect(
          todo.readAsStringSync(),
          accepted ? 'pick $b\npick $a\n' : list,
        );
      }
    });
  });

  group('the replayed commits', () {
    test("the user's settings change nothing, on a diverged base", () async {
      final base = await sha(dir, 'HEAD');
      final onto = (await chain(['theirs'])).single;
      await git(dir, ['switch', '-q', '-c', 'topic', base]);
      final [a, b] = await chain(['a', 'b']);
      await git(dir, ['branch', 'middle']);
      final [c, d] = await chain(['c', 'fixup! a']);
      for (final (key, value) in [
        ('rebase.autoSquash', 'true'),
        ('rebase.autoStash', 'true'),
        ('rebase.updateRefs', 'true'),
        ('rebase.rebaseMerges', 'true'),
        ('rebase.forkPoint', 'true'),
        ('rebase.missingCommitsCheck', 'error'),
        ('rebase.abbreviateCommands', 'true'),
        ('core.commentChar', ';'),
      ]) {
        await git(dir, ['config', key, value]);
      }

      final start = await startFrom(repo, onto);
      final plan = [
        entry(c, _pick),
        entry(a, _pick),
        entry(b, _drop),
        entry(d, _pick),
      ];
      final result = await _app().interactiveRebase(repo, start, plan);
      expect(result.outcome, ActionOutcome.success, reason: result.message);
      expect(result.message, '4 commits rewritten.');
      expect(await messages(), ['theirs', 'c', 'a', 'fixup! a']);
      expect(await sha(dir, 'middle'), b);
      expect(exists(dir, 'b.txt'), isFalse);

      // Dirty files are refused, not stashed.
      write(dir, 'a.txt', 'dirty\n');
      final head = await sha(dir, 'HEAD');
      final dirty = await _app().rewordCommit(
        repo,
        CommitSha(head),
        'typed',
        await historyOf(repo),
      );
      expect(dirty.outcome, ActionOutcome.failed);
      expect(dirty.unapplied.single.text, 'typed');
      expect(await sha(dir, 'HEAD'), head);
      expect(read(dir, 'a.txt'), 'dirty\n');
      expect(await git(dir, ['stash', 'list']), isEmpty);
    });

    test('a plan that misses or repeats a commit is refused', () async {
      final base = await sha(dir, 'HEAD');
      final [a, b] = await chain(['a', 'b']);
      final start = await startFrom(repo, base);
      final before = await stateOf(dir);
      for (final plan in [
        [entry(a, _pick)],
        [entry(a, _pick), entry(a, _pick)],
        [entry(a, _pick), entry(b, _pick), entry(b, _pick)],
      ]) {
        expect(
          (await _app().interactiveRebase(repo, start, plan)).message,
          contains('exactly once'),
        );
      }
      expect(await stateOf(dir), before);
    });

    test(
      'a root, a merge and a commit outside HEAD are not replayed',
      () async {
        final base = await sha(dir, 'HEAD');
        final before = (await chain(['before'])).single;
        await git(dir, ['switch', '-q', '-c', 'side', base]);
        final side = (await chain(['side'])).single;
        await git(dir, ['switch', '-q', 'main']);
        await git(dir, ['merge', '-q', '--no-ff', '-m', 'merge', 'side']);
        final merge = await sha(dir, 'HEAD');
        final after = (await chain(['after'])).single;
        await git(dir, ['switch', '-q', '-c', 'outside', base]);
        final outside = (await chain(['outside'])).single;
        await git(dir, ['switch', '-q', 'main']);

        final history = await historyOf(repo);
        final state = await stateOf(dir);
        final reads = GitCliReadOperations();
        for (final refused in [base, before, side, merge, outside]) {
          final commit = CommitSha(refused);
          expect(await reads.canReplay(repo, commit, history), isFalse);
          final reword = await _app().rewordCommit(repo, commit, 'x', history);
          expect(reword.outcome, ActionOutcome.failed);
          expect(reword.unapplied.single.text, 'x');
          final edit = await _app().editAtCommit(repo, commit, history);
          expect(edit.outcome, ActionOutcome.failed);
        }
        expect(await stateOf(dir), state);
        expect(await reads.canReplay(repo, CommitSha(after), history), isTrue);
      },
    );

    test('counts the commits the upstream already has', () async {
      final base = await sha(dir, 'HEAD');
      final reads = GitCliReadOperations();
      Future<({String upstream, int commits})?> count() async =>
          reads.countPublished(repo, CommitSha(base), await historyOf(repo));
      await chain(['a', 'b']);
      expect(await count(), isNull);

      final remote = p.join(root.path, 'remote.git');
      await git(dir, ['init', '-q', '--bare', remote]);
      await git(dir, ['remote', 'add', 'origin', remote]);
      await git(dir, ['push', '-q', '-u', 'origin', 'main']);
      await chain(['c']);
      expect(await count(), (upstream: 'origin/main', commits: 2));

      await git(dir, ['update-ref', '-d', 'refs/remotes/origin/main']);
      expect(await count(), isNull);
      await git(dir, ['switch', '-q', '--detach']);
      expect(await count(), isNull);
    });
  });

  group('typed messages', () {
    for (final linked in [false, true]) {
      test('reach their commits after a conflict and a restart'
          '${linked ? ', in a linked worktree' : ''}', () async {
        var at = dir;
        if (linked) {
          at = p.join(root.path, "linked d'été");
          await git(dir, ['worktree', 'add', '-q', '-b', 'linked', at]);
        }
        final here = _at(at);
        final base = await sha(at, 'HEAD');
        final (first, second) = await clash(at: at);
        final [c, d, e, f, g] = await chain(['c', 'd', 'e', 'f', 'g'], at: at);
        final stopped = await _app().interactiveRebase(
          here,
          await startFrom(here, base),
          [
            entry(first, _drop),
            entry(second, _pick),
            entry(c, _reword, 'c nuovo\n\n# perché\n; così'),
            entry(d, _pick),
            entry(e, _squash, 'insieme'),
            entry(f, _drop),
            entry(g, _fixup),
          ],
        );
        expect(stopped.outcome, ActionOutcome.conflict);
        expect(stopped.unapplied, isEmpty);
        expect((await points()).single.complete, isFalse);

        await resolve(at: at);
        final ended = await _app().rebaseContinue(here);
        expect(ended.outcome, ActionOutcome.success, reason: ended.message);
        expect(ended.unapplied, isEmpty);
        expect(await messages(at), [
          'second',
          'c nuovo\n\n# perché\n; così',
          'insieme',
        ]);
        expect(exists(at, 'g.txt'), isTrue);
        expect((await points()).single.complete, isTrue);
        expect(await git(at, ['status', '--porcelain']), isEmpty);
      });
    }

    test('reach a squash group that conflicts in the middle', () async {
      final base = await sha(dir, 'HEAD');
      final a = (await chain(['a'])).single;
      final (first, second) = await clash();
      final d = (await chain(['d'])).single;
      final stopped = await _app().interactiveRebase(
        repo,
        await startFrom(repo, base),
        [
          entry(first, _drop),
          entry(a, _pick),
          entry(second, _squash, 'insieme'),
          entry(d, _fixup),
        ],
      );
      expect(stopped.outcome, ActionOutcome.conflict);
      await resolve();
      final ended = await _app().rebaseContinue(repo);
      expect(ended.outcome, ActionOutcome.success, reason: ended.message);
      expect(ended.unapplied, isEmpty);
      expect(await messages(), ['insieme']);
    });

    test('a skipped commit gives its message back', () async {
      final base = await sha(dir, 'HEAD');
      final (first, second) = await clash();
      final c = (await chain(['c'])).single;
      final stopped = await _app().interactiveRebase(
        repo,
        await startFrom(repo, base),
        [
          entry(first, _drop),
          entry(second, _reword, 'per second'),
          entry(c, _reword, 'per c'),
        ],
      );
      expect(stopped.outcome, ActionOutcome.conflict);
      final ended = await _app().rebaseSkip(repo);
      expect(ended.outcome, ActionOutcome.success, reason: ended.message);
      expect(await messages(), ['per c']);
      expect(ended.unapplied.single.commit.value, second);
      expect(ended.unapplied.single.text, 'per second');
      expect((await points()).single.complete, isTrue);
    });

    test(
      'a skipped squash leaves the message to the rest of its group',
      () async {
        final base = await sha(dir, 'HEAD');
        final a = (await chain(['a'])).single;
        final (first, second) = await clash();
        final d = (await chain(['d'])).single;
        await _app().interactiveRebase(repo, await startFrom(repo, base), [
          entry(first, _drop),
          entry(a, _pick),
          entry(second, _squash, 'insieme'),
          entry(d, _squash),
        ]);
        final ended = await _app().rebaseSkip(repo);
        expect(ended.outcome, ActionOutcome.success, reason: ended.message);
        expect(ended.unapplied, isEmpty);
        expect(await messages(), ['insieme']);
        expect(exists(dir, 'd.txt'), isTrue);
      },
    );

    test('a commit that later squashes need cannot be skipped', () async {
      final base = await sha(dir, 'HEAD');
      final a = (await chain(['a'])).single;
      final (first, second) = await clash();
      final [c, d] = await chain(['c', 'd']);
      final head = await sha(dir, 'HEAD');
      await _app().interactiveRebase(repo, await startFrom(repo, base), [
        entry(first, _drop),
        entry(a, _pick),
        entry(second, _pick),
        entry(c, _drop),
        entry(d, _squash, 'typed'),
      ]);
      final before = await stateOf(dir);
      final skipped = await _app().rebaseSkip(repo);
      expect(skipped.outcome, ActionOutcome.failed);
      expect(skipped.message, contains('squashed into this one'));
      expect(await stateOf(dir), before);

      // Resolving to no change at all would skip it too.
      await git(dir, ['checkout', '-q', 'HEAD', '--', 'shared.txt']);
      final continued = await _app().rebaseContinue(repo);
      expect(continued.outcome, ActionOutcome.failed);
      expect(continued.message, contains('no changes left'));
      expect(await rebasing(), isTrue);

      final aborted = await _app().rebaseAbort(repo);
      expect(aborted.outcome, ActionOutcome.success);
      expect(aborted.unapplied.single.text, 'typed');
      expect(await sha(dir, 'main'), head);
      expect((await points()).single.complete, isTrue);
    });

    test(
      'a commit left empty keeps the rebase, and squashes keep it',
      () async {
        final base = await sha(dir, 'HEAD');
        await commit(dir, {'shared.txt': '1\n'}, 'theirs');
        final onto = await sha(dir, 'HEAD');
        await git(dir, ['switch', '-q', '-c', 'topic', base]);
        final a = (await chain(['a'])).single;
        final same = await commit(dir, {'shared.txt': '1\n'}, 'same change');
        final c = (await chain(['c'])).single;
        final stopped = await _app().interactiveRebase(
          repo,
          await startFrom(repo, onto),
          [
            entry(a, _pick),
            entry(same, _pick),
            entry(c, _squash, 'typed'),
          ],
        );
        expect(stopped.outcome, ActionOutcome.failed);
        expect(stopped.message, contains('stopped before the end'));
        expect(await rebasing(), isTrue);
        for (final step in [_app().rebaseSkip, _app().rebaseContinue]) {
          expect((await step(repo)).outcome, ActionOutcome.failed);
        }
        expect(await rebasing(), isTrue);

        // The user can still keep it, as a commit of their own.
        await git(dir, ['commit', '-q', '--allow-empty', '-m', 'kept']);
        final ended = await _app().rebaseContinue(repo);
        expect(ended.outcome, ActionOutcome.success, reason: ended.message);
        expect(ended.unapplied, isEmpty);
        expect(await messages(), ['theirs', 'a', 'typed']);
      },
    );

    for (final cleanup in [null, 'verbatim', 'scissors']) {
      test('git combines the kept messages, commit.cleanup=$cleanup', () async {
        if (cleanup != null) {
          await git(dir, ['config', 'commit.cleanup', cleanup]);
        }
        final base = await sha(dir, 'HEAD');
        final [a, b, c, d, e] = await chain(['a', 'b', 'c', 'd', 'e']);
        final result = await _app().interactiveRebase(
          repo,
          await startFrom(repo, base),
          [
            entry(a, _pick),
            entry(b, _fixup),
            entry(c, _drop),
            entry(d, _squash),
            entry(e, _fixup),
          ],
        );
        expect(result.outcome, ActionOutcome.success, reason: result.message);
        expect(await messages(), ['a\n\nd']);
      });
    }

    test('a failing hook keeps the rebase, and no message is lost', () async {
      final [a, _] = await chain(['a', 'b']);
      hook('commit-msg', r'! grep -q bad "$1"');
      final failed = await _app().rewordCommit(
        repo,
        CommitSha(a),
        'bad message',
        await historyOf(repo),
      );
      expect(failed.outcome, ActionOutcome.failed);
      expect(await rebasing(), isTrue);
      expect(failed.unapplied, isEmpty);

      File(p.join(dir, '.git', 'hooks', 'commit-msg')).deleteSync();
      final ended = await _app().rebaseContinue(repo);
      expect(ended.outcome, ActionOutcome.success, reason: ended.message);
      expect(await rebasing(), isFalse);
      expect(await messages(), ['a', 'b']);
      expect(ended.unapplied.single.text, 'bad message');
    });

    test('a rebase ended in a terminal leaves nothing to the next', () async {
      final base = await sha(dir, 'HEAD');
      final (first, second) = await clash();
      final c = (await chain(['c'])).single;
      final start = await startFrom(repo, base);
      await _app().interactiveRebase(repo, start, [
        entry(first, _drop),
        entry(second, _reword, 'old one'),
        entry(c, _reword, 'old two'),
      ]);
      await git(dir, ['rebase', '--abort']);

      await git(dir, ['switch', '-q', '-c', 'other', base]);
      await commit(dir, {'shared.txt': 'theirs\n'}, 'theirs');
      await git(dir, ['switch', '-q', 'main']);
      final conflict = await Process.run('git', [
        '-c',
        'core.editor=true',
        'rebase',
        'other',
      ], workingDirectory: dir);
      expect(conflict.exitCode, isNot(0));
      while (await rebasing()) {
        await resolve();
        final step = await _app().rebaseContinue(repo);
        expect(step.unapplied, isEmpty);
      }
      expect((await messages()).last, 'c');
      expect(await messages(), isNot(contains(startsWith('old'))));
      expect((await points()).single.complete, isFalse);
    });
  });

  group('a start', () {
    test('vetoed by the pre-rebase hook leaves no rebase', () async {
      final [a, _] = await chain(['a', 'b']);
      hook('pre-rebase', 'exit 1');
      final before = await stateOf(dir);
      final app = _app();
      final history = await historyOf(repo);
      final result = await app.rewordCommit(
        repo,
        CommitSha(a),
        'typed',
        history,
      );
      expect(result.outcome, ActionOutcome.failed);
      expect(result.unapplied.single.text, 'typed');
      expect(await rebasing(), isFalse);
      expect(await stateOf(dir), before);
      expect(
        (await git(dir, ['symbolic-ref', 'HEAD'])).trim(),
        'refs/heads/main',
      );
      expect((await points()).single.complete, isTrue);
    });

    test('that cannot check out its base leaves no rebase', () async {
      final base = await sha(dir, 'HEAD');
      final onto = (await chain(['theirs'])).single;
      await git(dir, ['switch', '-q', '-c', 'topic', base]);
      final a = (await chain(['a'])).single;
      write(dir, 'theirs.txt', 'not tracked\n');
      final before = await stateOf(dir);
      final result = await _app().interactiveRebase(
        repo,
        await startFrom(repo, onto),
        [entry(a, _reword, 'typed')],
      );
      expect(result.outcome, ActionOutcome.failed);
      expect(result.unapplied.single.text, 'typed');
      expect(await rebasing(), isFalse);
      expect(await stateOf(dir), before);
    });

    test('is refused while another rebase is in progress', () async {
      final [a, b] = await chain(['a', 'b']);
      final edit = await _app().editAtCommit(
        repo,
        CommitSha(a),
        await historyOf(repo),
      );
      expect(edit.outcome, ActionOutcome.success, reason: edit.message);
      final before = await stateOf(dir);
      final second = await _app().rewordCommit(
        repo,
        CommitSha(a),
        'typed',
        await historyOf(repo),
      );
      expect(second.message, contains('already in progress'));
      expect(second.unapplied.single.text, 'typed');
      expect(await stateOf(dir), before);
      expect(await rebasing(), isTrue);

      final ended = await _app().rebaseContinue(repo);
      expect(ended.outcome, ActionOutcome.success, reason: ended.message);
      expect(await sha(dir, 'main'), b);
    });

    test('can be undone with its restore point after a conflict', () async {
      final base = await sha(dir, 'HEAD');
      final (first, second) = await clash();
      final before = await stateOf(dir);
      await _app().interactiveRebase(repo, await startFrom(repo, base), [
        entry(first, _drop),
        entry(second, _pick),
      ]);
      await resolve();
      final result = await _app().rebaseContinue(repo);
      expect(result.message, '2 commits rewritten.');
      expect(await sha(dir, 'main'), isNot(second));
      final undone = await GitCliRestorePoints().restore(
        repo,
        (await points()).single.id,
      );
      expect(undone, isA<GitSuccess<String>>());
      expect(await stateOf(dir), before);
    });

    for (final stops in [false, true]) {
      test('with rebase.updateRefs${stops ? ', that stops,' : ''} is undone '
          'with every branch it moved', () async {
        await git(dir, ['config', 'rebase.updateRefs', 'true']);
        final base = await sha(dir, 'HEAD');
        await git(dir, ['switch', '-q', '-c', 'lower']);
        final lower = stops
            ? await commit(dir, {'shared.txt': '1\n'}, 'lower')
            : (await chain(['lower'])).single;
        await git(dir, ['config', 'branch.lower.description', 'Below']);
        await git(dir, ['switch', '-q', '-c', 'upper']);
        final upper = (await chain(['upper'])).single;
        await git(dir, ['branch', 'old', base]);
        await git(dir, ['switch', '-q', 'main']);
        final onto = await commit(dir, {'shared.txt': 'main\n'}, 'main');
        await git(dir, ['switch', '-q', 'upper']);

        final started = await _app().rebase(
          repo,
          'main',
          await historyOf(repo),
        );
        if (stops) {
          expect(started.outcome, ActionOutcome.conflict);
          // Someone else moves a branch meanwhile.
          await git(dir, ['update-ref', 'refs/heads/old', onto]);
          await resolve();
          expect((await _app().rebaseContinue(repo)).message, isNull);
        } else {
          expect(started.outcome, ActionOutcome.success);
        }
        final moved = await stateOf(dir);
        expect(await sha(dir, 'lower'), await sha(dir, 'upper~1'));
        expect(await sha(dir, 'lower'), isNot(lower));

        final id = (await points()).first.id;
        expect((await _app().restorePoint(repo, id)).message, isNull);
        expect(await sha(dir, 'lower'), lower);
        expect(await sha(dir, 'upper'), upper);
        expect(await sha(dir, 'old'), stops ? onto : base);
        expect(
          await git(dir, ['config', 'branch.lower.description']),
          'Below\n',
        );
        final redo = (await points()).first.id;
        expect((await _app().restorePoint(repo, redo)).message, isNull);
        expect(await stateOf(dir), moved);

        // Not under the feet of another worktree.
        final linked = p.join(root.path, 'linked');
        await git(dir, ['worktree', 'add', '-q', linked, 'lower']);
        final again = (await points()).first.id;
        final refused = await _app().restorePoint(repo, again);
        expect(refused.message, contains('"lower"'));
        expect(await stateOf(dir), moved);
      });
    }

    test('without rebase.updateRefs leaves the other branches alone', () async {
      final [lower, _] = await chain(['lower', 'upper']);
      await git(dir, ['branch', 'lower', lower]);
      await git(dir, ['switch', '-q', '-c', 'onto', 'HEAD~2']);
      await chain(['onto']);
      await git(dir, ['switch', '-q', 'main']);
      final result = await _app().rebase(repo, 'onto', await historyOf(repo));
      expect(result.outcome, ActionOutcome.success);
      expect(await sha(dir, 'lower'), lower);
      // It is not part of what the undo writes, or compares.
      await git(dir, ['branch', '-q', '-f', 'lower', 'onto']);
      final id = (await points()).first.id;
      expect((await _app().restorePoint(repo, id)).message, isNull);
      expect(await sha(dir, 'lower'), await sha(dir, 'onto'));
    });

    test('of a plain rebase keeps its restore point until the end', () async {
      final base = await sha(dir, 'HEAD');
      await commit(dir, {'shared.txt': 'theirs\n'}, 'theirs');
      await git(dir, ['switch', '-q', '-c', 'topic', base]);
      await commit(dir, {'shared.txt': 'ours\n'}, 'ours');
      final stopped = await _app().rebase(
        repo,
        'refs/heads/main',
        await historyOf(repo),
      );
      expect(stopped.outcome, ActionOutcome.conflict);
      expect((await points()).single.complete, isFalse);
      await resolve();
      expect(
        (await _app().rebaseContinue(repo)).outcome,
        ActionOutcome.success,
      );
      expect((await points()).single.complete, isTrue);
      expect(await messages(), ['theirs', 'ours']);
    });
  });
}
