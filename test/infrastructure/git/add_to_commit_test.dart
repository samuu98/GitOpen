// Each test runs some thirty git processes.
@Timeout(Duration(minutes: 4))
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/git_actions_service.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/git/merge_outcome.dart';
import 'package:gitopen/application/operations/action_record.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/git_cli_restore_points.dart';
import 'package:gitopen/infrastructure/git/git_cli_write_operations.dart';
import 'package:path/path.dart' as p;

import '../../_helpers/git_sandbox.dart';

/// The app as it is after a restart: nothing is remembered in memory.
GitActionsService _app() => GitActionsService(
  write: GitCliWriteOperations(),
  restorePoints: GitCliRestorePoints(),
  resolveProfile: (_) async => null,
  errorText: (e) => '$e',
);

/// Lets [meanwhile] happen once everything is ready for the action.
final class _Slow implements GitWriteOperations {
  _Slow(this.meanwhile);
  final Future<void> Function() meanwhile;
  final _git = GitCliWriteOperations();

  @override
  Future<GitResult<Addition>> readAddition(RepoLocation r, CommitSha target) =>
      _git.readAddition(r, target);

  @override
  Future<GitResult<RebaseOutcome>> addToCommit(
    RepoLocation r,
    Addition addition, {
    bool sign = false,
    String? point,
    OnRebaseEnded? onEnded,
  }) async {
    await meanwhile();
    return _git.addToCommit(
      r,
      addition,
      sign: sign,
      point: point,
      onEnded: onEnded,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late Directory root;
  late String dir;
  late RepoLocation repo;

  setUp(() async {
    root = Directory.systemTemp.createTempSync('gitopen-test-');
    dir = p.join(root.path, 'repo');
    Directory(dir).createSync();
    repo = RepoLocation(const RepoId('t'), dir, 't');
    await git(dir, ['init', '-q', '-b', 'main']);
    await identify(dir);
    for (final MapEntry(:key, :value) in {
      'commit.gpgsign': 'false',
      'core.autocrlf': 'false',
      'gc.auto': '0',
    }.entries) {
      await git(dir, ['config', key, value]);
    }
    await commit(dir, {'shared.txt': '1\n2\n3\n4\n5\n6\n7\n8\n9\n'}, 'base');
  });
  tearDown(() => root.deleteSync(recursive: true));

  void bytes(String path, List<int> content) => File(p.join(dir, path))
    ..parent.createSync(recursive: true)
    ..writeAsBytesSync(content);

  /// Commits what is staged with exactly [message], as someone else.
  Future<String> commitAs(String message, int day) async {
    final file = File(p.join(root.path, 'message'))..writeAsStringSync(message);
    await git(dir, [
      '-c', 'user.name=Someone $day', //
      '-c', 'user.email=someone$day@example.com',
      'commit', '-q', '--allow-empty', '--allow-empty-message',
      '--cleanup=verbatim', '--date=2020-01-0${day}T10:00:00+05:00',
      '--file=${file.path}',
    ]);
    return sha(dir, 'HEAD');
  }

  Future<ActionResult> add(String target, {bool sign = false}) =>
      _app().addToCommit(repo, CommitSha(target), sign: sign);

  /// Author, date and message of every commit, oldest first.
  Future<String> described() async => git(dir, [
    'log', '--reverse', '--encoding=UTF-8', //
    '--format=%an|%ae|%ad|%B%x00',
  ]);

  Future<List<String>> commits() async => const LineSplitter().convert(
    await git(dir, ['rev-list', '--reverse', 'HEAD']),
  );

  Future<List<String>> pathsOf(String commit) async =>
      const LineSplitter().convert(
        await git(dir, [
          'diff-tree', '--root', '-r', '--no-commit-id', '--name-only', //
          commit,
        ]),
      );

  Future<bool> rebasing() async =>
      Directory(p.join(dir, '.git', 'rebase-merge')).existsSync();

  /// Two commits that change line 5: what is staged for the first one then
  /// conflicts with it.
  Future<(String, String)> clash() async => (
    await commit(dir, {'shared.txt': '1\n2\n3\n4\nfirst\n6\n7\n8\n9\n'}, 'one'),
    await commit(dir, {'shared.txt': '1\n2\n3\n4\nother\n6\n7\n8\n9\n'}, 'two'),
  );

  /// The point of the only action so far.
  Future<String> point() async =>
      switch (await GitCliRestorePoints().list(repo)) {
        GitSuccess(:final value) => value.single.id,
        GitFailure(:final message) => throw TestFailure(message),
      };

  /// Commits the files [mess] changes, and returns the commit of most of them.
  Future<String> files() async {
    final made = await commit(dir, {
      'both.txt': 'a\nb\nc\nd\ne\n',
      'clean.txt': 'a\nb\n',
      'gone.txt': 'gone\n',
      'old name.txt': 'moved\nmoved\nmoved\n',
      'tool.sh': 'echo\n',
    }, 'files');
    bytes('image.bin', [0, 1, 2, 255, 13, 10, 0]);
    await git(dir, ['add', 'image.bin']);
    await git(dir, ['commit', '-q', '-m', 'image']);
    return made;
  }

  /// Unstaged work of every kind, next to a staged change of the same file.
  Future<void> mess() async {
    write(dir, 'both.txt', 'staged\nb\nc\nd\ne\n');
    await git(dir, ['add', 'both.txt']);
    write(dir, 'both.txt', 'staged\nb\nc\nd\nnot staged\n');
    await git(dir, ['mv', 'old name.txt', 'new name.txt']);
    await git(dir, ['update-index', '--chmod=+x', 'tool.sh']);
    bytes('added.bin', [0, 10, 13, 10, 254]);
    await git(dir, ['add', 'added.bin']);
    bytes('image.bin', [0, 9, 9, 13, 10, 13, 13]);
    File(p.join(dir, 'gone.txt')).deleteSync();
    write(dir, 'new/untracked.txt', 'untracked\r\nlines\n');
  }

  test('the target gets what is staged, and every commit keeps its message, '
      'author and date', () async {
    final messages = [
      'same',
      'same',
      'fixup! same',
      '# hash\n\n# of a body\n',
      '',
      'squash! fixup! gone\n\n\nbody  \n\n',
      'last',
    ];
    for (final (i, message) in messages.indexed) {
      write(dir, 'file$i.txt', 'file\n');
      await git(dir, ['add', '.']);
      await commitAs(message, i + 1);
    }
    final before = await described();

    for (var i = 0; i < messages.length; i++) {
      write(dir, 'added to $i.txt', 'added\n');
      await git(dir, ['add', '.']);
      final tree = (await git(dir, ['write-tree'])).trim();
      final target = (await commits())[i + 1];

      final result = await add(target);

      expect(result.outcome, ActionOutcome.success, reason: result.message);
      expect(await described(), before, reason: messages[i]);
      expect(await sha(dir, 'HEAD^{tree}'), tree);
      expect(
        await pathsOf((await commits())[i + 1]),
        unorderedEquals(['added to $i.txt', 'file$i.txt']),
      );
    }
  });

  for (final crlf in ['false', 'true', 'input']) {
    test('what is not staged keeps its bytes with autocrlf $crlf', () async {
      final target = await files();
      // The files on disk are older than the setting: git sees no change.
      await git(dir, ['config', 'core.autocrlf', crlf]);
      await mess();
      write(dir, 'staged mixed.txt', 'a\r\nb\nc\r\n');
      await git(dir, ['add', 'staged mixed.txt']);
      final onDisk = bytesOf(dir);
      final staged = await git(dir, ['ls-files', '-s']);
      final unstaged = await git(dir, ['diff', '--raw']);
      final state = await stateOf(dir);

      final result = await add(target);

      expect(result.outcome, ActionOutcome.success, reason: result.message);
      expect(bytesOf(dir), onDisk);
      expect(await git(dir, ['ls-files', '-s']), staged);
      expect(await git(dir, ['diff', '--cached', '--name-only']), '');
      expect(await git(dir, ['diff', '--raw']), unstaged);
      expect(await git(dir, ['stash', 'list']), '');
      expect(
        await pathsOf((await commits())[1]),
        unorderedEquals([
          'added.bin', 'both.txt', 'clean.txt', 'gone.txt', //
          'new name.txt', 'staged mixed.txt', 'tool.sh',
        ]),
      );

      final undone = await _app().restorePoint(repo, await point());
      expect(undone.outcome, ActionOutcome.success, reason: undone.message);
      expect(await stateOf(dir), state);
    });
  }

  test('one undo brings back the branch, the staged changes and the files, '
      'and a redo adds them again', () async {
    final target = await files();
    await mess();
    final before = await stateOf(dir);
    final record = ActionRecord();
    await record.record(() => add(target));
    final after = await stateOf(dir);
    expect(after, isNot(before));

    expect(record.action, 'Add to ${CommitSha(target).short()}');
    final undo = ActionRecord();
    await undo.record(() => _app().restorePoint(repo, record.point!));
    expect(await stateOf(dir), before);
    await _app().restorePoint(repo, undo.point!);
    expect(await stateOf(dir), after);
  });

  test('the first commit of the repository takes them too', () async {
    await commit(dir, {'a.txt': 'a\n'}, 'second');
    write(dir, 'b.txt', 'b\n');
    await git(dir, ['add', '.']);
    final before = await described();

    final result = await add((await commits()).first);

    expect(result.outcome, ActionOutcome.success, reason: result.message);
    expect(await described(), before);
    expect(await pathsOf((await commits()).first), ['b.txt', 'shared.txt']);
    expect(await commits(), hasLength(2));
  });

  test('a conflict stops the rebase, and abort brings back all of it, staged '
      'lines too', () async {
    await files();
    final (first, _) = await clash();
    await mess();
    write(dir, 'shared.txt', '1\n2\n3\n4\nmine\n6\n7\n8\n9\n');
    await git(dir, ['add', 'shared.txt']);
    write(dir, 'shared.txt', '1\n2\n3\n4\nmine\n6\n7\n8\nunstaged\n');
    final before = await stateOf(dir);

    final stopped = await add(first);

    expect(stopped.outcome, ActionOutcome.conflict, reason: stopped.message);
    expect(await rebasing(), isTrue);

    final skipped = await _app().rebaseSkip(repo);
    expect(skipped.outcome, ActionOutcome.failed);
    expect(skipped.message, contains('no commit would have them'));

    final aborted = await _app().rebaseAbort(repo);
    expect(aborted.outcome, ActionOutcome.success, reason: aborted.message);
    expect(await rebasing(), isFalse);
    expect(await stateOf(dir), before);
    expect(await git(dir, ['stash', 'list']), '');
  });

  test('a solved conflict goes on, keeps the bytes of the rest, and one undo '
      'takes all of it back', () async {
    await files();
    final (first, _) = await clash();
    await git(dir, ['config', 'core.autocrlf', 'true']);
    await mess();
    write(dir, 'shared.txt', '1\n2\n3\n4\nmine\n6\n7\n8\n9\n');
    await git(dir, ['add', 'shared.txt']);
    final before = await stateOf(dir);
    final messages = await described();
    final onDisk = bytesOf(dir)..remove('shared.txt');

    var result = await add(first);
    for (var i = 0; result.outcome == ActionOutcome.conflict && i < 3; i++) {
      write(dir, 'shared.txt', '1\n2\n3\n4\nsolved $i\n6\n7\n8\n9\n');
      await git(dir, ['add', 'shared.txt']);
      result = await _app().rebaseContinue(repo);
    }

    expect(result.outcome, ActionOutcome.success, reason: result.message);
    expect(await described(), messages);
    expect(bytesOf(dir)..remove('shared.txt'), onDisk);
    final undone = await _app().restorePoint(repo, await point());
    expect(undone.outcome, ActionOutcome.success, reason: undone.message);
    expect(await stateOf(dir), before);
  });

  test('unstaged lines that do not fit on a solved conflict are named, and '
      'undo brings them back', () async {
    final (first, _) = await clash();
    write(dir, 'shared.txt', '1\n2\n3\n4\nmine\n6\n7\n8\n9\n');
    await git(dir, ['add', 'shared.txt']);
    write(dir, 'shared.txt', '1\n2\n3\n4\nmine and more\n6\n7\n8\n9\n');
    final before = await stateOf(dir);

    var result = await add(first);
    for (var i = 0; result.outcome == ActionOutcome.conflict && i < 3; i++) {
      write(dir, 'shared.txt', '1\n2\n3\n4\nsolved $i\n6\n7\n8\n9\n');
      await git(dir, ['add', 'shared.txt']);
      result = await _app().rebaseContinue(repo);
    }

    expect(result.outcome, ActionOutcome.success, reason: result.message);
    expect(result.message, contains('stash list'));
    expect(await git(dir, ['stash', 'list']), isNotEmpty);
    final undone = await _app().restorePoint(repo, await point());
    expect(undone.outcome, ActionOutcome.success, reason: undone.message);
    expect(await stateOf(dir), before);
    expect(await git(dir, ['stash', 'list']), '');
  });

  group('a stash somebody else makes meanwhile stays:', () {
    /// Two commits, a linked worktree with a change at the same commit, and an
    /// addition that waits at its conflict over local changes.
    Future<void> waits({required bool fits}) async {
      final (first, _) = await clash();
      await git(dir, ['worktree', 'add', '-q', '-b', 'linked', '../linked']);
      write(p.join(root.path, 'linked'), 'shared.txt', 'theirs\n');
      write(dir, 'shared.txt', '1\n2\n3\n4\nmine\n6\n7\n8\n9\n');
      await git(dir, ['add', 'shared.txt']);
      write(
        dir,
        'shared.txt',
        fits
            ? '1\n2\n3\n4\nmine\n6\n7\n8\nunstaged\n'
            : '1\n2\n3\n4\nmine and more\n6\n7\n8\n9\n',
      );
      expect((await add(first)).outcome, ActionOutcome.conflict);
    }

    Future<void> stash() => git(p.join(root.path, 'linked'), [
      'stash', 'push', '-q', '-m', 'theirs', //
    ]);

    Future<List<String>> stashes() async => const LineSplitter().convert(
      await git(dir, ['stash', 'list', '--format=%gs']),
    );

    test('after an abort', () async {
      await waits(fits: true);
      await stash();
      final aborted = await _app().rebaseAbort(repo);
      expect(aborted.outcome, ActionOutcome.success, reason: aborted.message);
      expect(await stashes(), ['On linked: theirs']);
    });

    test('after an undo, which takes its own away', () async {
      await waits(fits: false);
      await stash();
      ActionResult result;
      var i = 0;
      do {
        write(dir, 'shared.txt', '1\n2\n3\n4\nsolved $i\n6\n7\n8\n9\n');
        await git(dir, ['add', 'shared.txt']);
        result = await _app().rebaseContinue(repo);
      } while (result.outcome == ActionOutcome.conflict && ++i < 3);
      expect(result.outcome, ActionOutcome.success, reason: result.message);
      expect(await stashes(), ['autostash', 'On linked: theirs']);
      final undo = ActionRecord();
      final undone = await undo.record(
        () async => _app().restorePoint(repo, await point()),
      );
      expect(undone.outcome, ActionOutcome.success, reason: undone.message);
      expect(await stashes(), ['On linked: theirs']);
      await _app().restorePoint(repo, undo.point!);
      expect(await stashes(), ['autostash', 'On linked: theirs']);
    });
  });

  group('refused when something changed meanwhile, which stays:', () {
    for (final (what, args) in [
      ('a commit', ['commit', '-q', '-m', 'from a terminal']),
      ('a staging', ['add', 'both.txt']),
    ]) {
      test(what, () async {
        final target = await files();
        await mess();
        late Map<String, Object> changed;
        final service = GitActionsService(
          write: _Slow(() async {
            await git(dir, args);
            changed = await stateOf(dir);
          }),
          restorePoints: GitCliRestorePoints(),
          resolveProfile: (_) async => null,
          errorText: (e) => '$e',
        );

        final result = await service.addToCommit(
          repo,
          CommitSha(target),
          sign: false,
        );

        expect(result.outcome, ActionOutcome.failed);
        expect(await stateOf(dir), changed);
      });
    }
  });

  group('a failure leaves everything as it was', () {
    late String target;
    late Map<String, Object> before;

    Future<void> start() async {
      target = await files();
      await mess();
    }

    void hook(String name, String script) {
      final file = File(p.join(dir, '.git', 'hooks', name))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('#!/bin/sh\n$script\n');
      if (!Platform.isWindows) Process.runSync('chmod', ['+x', file.path]);
    }

    Future<void> fails(String reason) async {
      before = await stateOf(dir);
      final record = ActionRecord();
      final result = await record.record(() => add(target));
      expect(result.outcome, ActionOutcome.failed);
      expect(result.message, contains(reason));
      expect(await rebasing(), isFalse);
      expect(await stateOf(dir), before);
      expect(record.point, isNull, reason: 'there is nothing to undo');
    }

    test('of a hook that refuses the commit, after it wrote a file', () async {
      await start();
      hook('pre-commit', 'echo changed > both.txt\necho not today\nexit 1');
      await fails('not today');
    });

    test('of a hook that refuses the rebase', () async {
      await start();
      hook('pre-rebase', 'echo never >&2\nexit 1');
      await fails('never');
    });

    test('of a signature, with the setting on', () async {
      await start();
      await git(dir, ['config', 'gpg.program', 'gitopen-no-such-gpg']);
      before = await stateOf(dir);
      final result = await add(target, sign: true);
      expect(result.outcome, ActionOutcome.failed);
      expect(result.message, contains('sign'));
      expect(await stateOf(dir), before);
      expect(
        (await add(target)).outcome,
        ActionOutcome.success,
        reason: 'nothing is signed with the setting off',
      );
    });

    test(
      'of a file that is only announced, which git cannot put aside',
      () async {
        await start();
        write(dir, 'announced.txt', 'not yet\r\n');
        await git(dir, ['add', '--intent-to-add', 'announced.txt']);
        await fails('');
      },
    );

    test('of a commit that would keep nothing', () async {
      final made = await commit(dir, {'a.txt': 'a\n'}, 'only a');
      await commit(dir, {'b.txt': 'b\n'}, 'b');
      await git(dir, ['rm', '-q', 'a.txt']);
      target = made;
      await fails('');
    });

    test('of an untracked file where a commit has one', () async {
      target = await commit(dir, {'way.txt': 'way\n'}, 'way');
      await git(dir, ['rm', '-q', 'way.txt']);
      await git(dir, ['commit', '-q', '-m', 'without']);
      write(dir, 'way.txt', 'mine\r\n');
      write(dir, 'a.txt', 'a\n');
      await git(dir, ['add', 'a.txt']);
      await fails('way.txt');
    });
  });

  test(
    'an ignored file that a commit had on the way keeps its bytes',
    () async {
      final target = await commit(dir, {'build.log': 'old\n'}, 'log');
      await git(dir, ['rm', '-q', 'build.log']);
      await git(dir, ['commit', '-q', '-m', 'without']);
      await commit(dir, {'.gitignore': '*.log\n'}, 'ignore');
      write(dir, 'build.log', 'mine\r\n');
      write(dir, 'a.txt', 'a\n');
      await git(dir, ['add', 'a.txt']);
      final onDisk = bytesOf(dir);

      final result = await add(target);

      expect(result.outcome, ActionOutcome.success, reason: result.message);
      expect(bytesOf(dir), onDisk);
      expect(await git(dir, ['show', 'HEAD~2:a.txt']), 'a\n');
    },
  );

  test('an ignored file changed since capture stops the addition', () async {
    final target = await commit(dir, {'build.log': 'old\n'}, 'log');
    await git(dir, ['rm', '-q', 'build.log']);
    await git(dir, ['commit', '-q', '-m', 'without']);
    await commit(dir, {'.gitignore': '*.log\n'}, 'ignore');
    write(dir, 'build.log', 'mine\n');
    write(dir, 'a.txt', 'a\n');
    await git(dir, ['add', 'a.txt']);
    final head = await sha(dir, 'HEAD');
    final service = GitActionsService(
      write: _Slow(() async => write(dir, 'build.log', 'newer\n')),
      restorePoints: GitCliRestorePoints(),
      resolveProfile: (_) async => null,
      errorText: (e) => '$e',
    );
    final result = await service.addToCommit(
      repo,
      CommitSha(target),
      sign: false,
    );
    expect(result.outcome, ActionOutcome.failed);
    expect(read(dir, 'build.log'), 'newer\n');
    expect(await sha(dir, 'HEAD'), head);
    expect(await git(dir, ['show', ':a.txt']), 'a\n');
  });

  test('hooks run as in a commit, and other branches stay', () async {
    final target = await commit(dir, {'a.txt': 'a\n'}, 'a');
    await git(dir, ['branch', 'other']);
    await commit(dir, {'b.txt': 'b\n'}, 'b');
    await git(dir, ['config', 'rebase.updateRefs', 'true']);
    for (final name in ['pre-commit', 'commit-msg', 'pre-rebase']) {
      final hook = File(p.join(dir, '.git', 'hooks', name))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('#!/bin/sh\necho $name >> .git/ran\n');
      if (!Platform.isWindows) Process.runSync('chmod', ['+x', hook.path]);
    }
    write(dir, 'c.txt', 'c\n');
    await git(dir, ['add', '.']);

    final result = await add(target);

    expect(result.outcome, ActionOutcome.success, reason: result.message);
    expect(await sha(dir, 'other'), target);
    expect(
      read(dir, '.git/ran').split('\n'),
      containsAll(['pre-commit', 'commit-msg', 'pre-rebase']),
    );
  });

  test('with the setting on, every commit made is signed', () async {
    final target = await commit(dir, {'a.txt': 'a\n'}, 'a');
    await commit(dir, {'b.txt': 'b\n'}, 'b');
    final signer = File(p.join(root.path, 'signer.sh'))
      ..writeAsStringSync(
        '#!/bin/sh\ncat > /dev/null\n'
        r"printf '\n[GNUPG:] SIG_CREATED \n' >&2"
        '\necho signature\n',
      );
    if (!Platform.isWindows) Process.runSync('chmod', ['+x', signer.path]);
    await git(dir, ['config', 'gpg.program', signer.path]);
    write(dir, 'c.txt', 'c\n');
    await git(dir, ['add', '.']);

    final result = await add(target, sign: true);

    expect(result.outcome, ActionOutcome.success, reason: result.message);
    for (final commit in (await commits()).skip(1)) {
      expect(
        await git(dir, ['cat-file', 'commit', commit]),
        contains('gpgsig'),
      );
    }
  });

  group('is refused, with the reason and nothing changed:', () {
    Future<void> stage() async {
      write(dir, 'staged.txt', 'staged\n');
      await git(dir, ['add', 'staged.txt']);
    }

    Future<void> refuses(String target, String reason) async {
      final before = await stateOf(dir);
      final result = await add(target);
      expect(result.outcome, ActionOutcome.failed);
      expect(result.message, contains(reason));
      expect(await stateOf(dir), before);
      expect(
        Directory(p.join(dir, '.git', 'gitopen')).existsSync(),
        isFalse,
        reason: 'no restore point is needed',
      );
    }

    test('a merge after the target', () async {
      final target = await commit(dir, {'a.txt': 'a\n'}, 'a');
      await git(dir, ['switch', '-q', '-c', 'side', 'HEAD^']);
      await commit(dir, {'b.txt': 'b\n'}, 'b');
      await git(dir, ['switch', '-q', 'main']);
      await git(dir, ['merge', '-q', '--no-edit', 'side']);
      await stage();
      await refuses(target, 'The merge ');
      await refuses(await sha(dir, 'HEAD'), 'is a merge');
    });

    test('a pushed target, also without a branch', () async {
      final target = await commit(dir, {'a.txt': 'a\n'}, 'a');
      await git(dir, ['update-ref', 'refs/remotes/origin/main', target]);
      await stage();
      await refuses(target, 'is already on origin/main');
      await git(dir, ['switch', '-q', '--detach']);
      await refuses(target, 'is already on origin/main');
    });

    test('a commit of another branch', () async {
      await git(dir, ['switch', '-q', '-c', 'side']);
      final target = await commit(dir, {'a.txt': 'a\n'}, 'a');
      await git(dir, ['switch', '-q', 'main']);
      await stage();
      await refuses(target, 'is not in the history');
    });

    test('nothing staged', () async {
      write(dir, 'shared.txt', 'changed\n');
      await refuses(await sha(dir, 'HEAD'), 'Nothing is taken');
    });

    test('an operation in progress', () async {
      await stage();
      final head = await sha(dir, 'HEAD');
      for (final (file, operation) in [
        ('MERGE_HEAD', 'A merge'),
        ('CHERRY_PICK_HEAD', 'A cherry-pick'),
        ('REVERT_HEAD', 'A revert'),
        ('BISECT_LOG', 'A bisect'),
      ]) {
        final marker = File(p.join(dir, '.git', file))
          ..writeAsStringSync('$head\n');
        await refuses(head, '$operation is in progress');
        marker.deleteSync();
      }
    });

    test('the last commit when they undo all of it', () async {
      final target = await commit(dir, {'a.txt': 'a\n'}, 'a');
      await git(dir, ['rm', '-q', 'a.txt']);
      await refuses(target, 'Nothing would be left');
    });
  });
}
