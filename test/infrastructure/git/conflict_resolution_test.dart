@Timeout(Duration(minutes: 4))
library;

import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/conflict_text.dart';
import 'package:gitopen/application/git/git_actions_service.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/git/repo_state_provider.dart';
import 'package:gitopen/application/git/restore_points.dart';
import 'package:gitopen/application/git/stopped_operation.dart';
import 'package:gitopen/application/operations/operations_notifier.dart';
import 'package:gitopen/application/operations/running_operation.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/diff/merge_conflict.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/domain/status/repo_status.dart';
import 'package:gitopen/domain/status/working_file_entry.dart';
import 'package:gitopen/infrastructure/git/git_cli_read_operations.dart';
import 'package:gitopen/infrastructure/git/git_cli_restore_points.dart';
import 'package:gitopen/infrastructure/git/git_cli_write_operations.dart';
import 'package:gitopen/ui/conflicts/operation_banner.dart';
import 'package:path/path.dart' as p;

import '../../_helpers/git_sandbox.dart';
import '../../_helpers/history_state.dart';
import '../../_helpers/operations.dart';

void main() {
  late Directory root;
  late String dir;
  late RepoLocation repo;
  final reads = GitCliReadOperations();
  final app = GitActionsService(
    write: GitCliWriteOperations(),
    restorePoints: GitCliRestorePoints(),
    resolveProfile: (_) async => null,
    errorText: (e) => '$e',
  );

  Future<void> create(String at) async {
    Directory(at).createSync();
    await git(at, ['init', '-q', '-b', 'main']);
    for (final MapEntry(:key, :value) in {
      'user.email': 'test@example.com',
      'user.name': 'Test',
      'commit.gpgsign': 'false',
      'core.autocrlf': 'false',
      'gc.auto': '0',
    }.entries) {
      await git(at, ['config', key, value]);
    }
  }

  setUp(() async {
    root = Directory.systemTemp.createTempSync('gitopen-test-');
    dir = p.join(root.path, 'repo é');
    await create(dir);
    repo = RepoLocation(const RepoId('t'), dir, 't');
    await commit(dir, {'a.txt': 'base\n', 'keep.txt': '0\n'}, 'base');
  });
  tearDown(() => root.deleteSync(recursive: true));

  /// Runs git where it is expected to stop.
  Future<void> stops(List<String> args) async {
    final result = await Process.run('git', args, workingDirectory: dir);
    expect(result.exitCode, isNot(0), reason: args.join(' '));
  }

  Future<RepoStatus> status() => reads.getStatus(repo);

  Future<List<WorkingFileEntry>> conflicts() async => [
    for (final entry in (await status()).entries)
      if (entry.workingTreeState == WorkingFileState.conflicted) entry,
  ];

  /// What the panel and the banner read.
  Future<StoppedOperation?> stopped() async {
    final container = ProviderContainer();
    try {
      final sub = container.listen(stoppedOperationProvider(repo), (_, _) {});
      final result = await container.read(
        stoppedOperationProvider(repo).future,
      );
      sub.close();
      return result;
    } finally {
      container.dispose();
    }
  }

  Future<List<RestorePoint>> points() async =>
      (await GitCliRestorePoints().list(repo) as GitSuccess<List<RestorePoint>>)
          .value;

  Future<String> log([String format = '%s', int count = 1]) async => (await git(
    dir,
    ['log', '-$count', '--format=$format'],
  )).trim();

  void succeeded(ActionResult result) =>
      expect(result.outcome, ActionOutcome.success, reason: result.message);

  /// `main` and `topic`, which both start at base, with [ours] and [theirs]
  /// applied. Ends on `main`.
  Future<void> diverge(
    Future<void> Function() ours,
    Future<void> Function() theirs,
  ) async {
    await git(dir, ['branch', 'topic']);
    await ours();
    await git(dir, ['commit', '-qam', 'ours']);
    await git(dir, ['switch', '-q', 'topic']);
    await theirs();
    await git(dir, ['commit', '-qam', 'theirs subject\n\n#12 stays\n\nbody']);
    await git(dir, ['switch', '-q', 'main']);
  }

  Future<void> change(String content) async => write(dir, 'a.txt', content);

  Future<void> clash() => diverge(() => change('A\n'), () => change('B\n'));

  Future<void> resolve(String content) async {
    write(dir, 'a.txt', content);
    await git(dir, ['add', 'a.txt']);
  }

  group('every unmerged state', () {
    Future<void> remove() => git(dir, ['rm', '-q', 'a.txt']);
    Future<void> rename(String to) => git(dir, ['mv', 'a.txt', to]);
    Future<void> add(String content) async {
      write(dir, 'n.txt', content);
      await git(dir, ['add', 'n.txt']);
    }

    // For each path: its state, and what our and their side have there.
    final cases =
        <
          String,
          (
            Future<void> Function(),
            Future<void> Function(),
            Map<String, (UnmergedKind, String?, String?)>,
          )
        >{
          'changed in both': (
            () => change('A\n'),
            () => change('B\n'),
            {'a.txt': (UnmergedKind.bothModified, 'A\n', 'B\n')},
          ),
          'added in both': (
            () => add('A\n'),
            () => add('B\n'),
            {'n.txt': (UnmergedKind.bothAdded, 'A\n', 'B\n')},
          ),
          'deleted in ours': (
            remove,
            () => change('B\n'),
            {'a.txt': (UnmergedKind.deletedByUs, null, 'B\n')},
          ),
          'deleted in theirs': (
            () => change('A\n'),
            remove,
            {'a.txt': (UnmergedKind.deletedByThem, 'A\n', null)},
          ),
          'renamed in ours, deleted in theirs': (
            () => rename('b.txt'),
            remove,
            {'b.txt': (UnmergedKind.deletedByThem, 'base\n', null)},
          ),
          'renamed in both': (
            () => rename('b.txt'),
            () => rename('c.txt'),
            {
              'a.txt': (UnmergedKind.bothDeleted, null, null),
              'b.txt': (UnmergedKind.addedByUs, 'base\n', null),
              'c.txt': (UnmergedKind.addedByThem, null, 'base\n'),
            },
          ),
        };
    for (final MapEntry(key: name, value: (ours, theirs, expected))
        in cases.entries) {
      for (final takeOurs in [true, false]) {
        test('$name: ${takeOurs ? 'ours' : 'theirs'}', () async {
          await diverge(ours, theirs);
          await stops(['merge', 'topic']);
          expect(
            {for (final e in await conflicts()) e.path: e.unmerged},
            {for (final e in expected.entries) e.key: e.value.$1},
          );
          for (final MapEntry(key: path, value: (_, our, their))
              in expected.entries) {
            succeeded(await app.takeConflictSide(repo, path, ours: takeOurs));
            final side = takeOurs ? our : their;
            expect(exists(dir, path), side != null, reason: path);
            if (side != null) expect(read(dir, path), side);
          }
          expect(await conflicts(), isEmpty);
          expect((await stopped())!.resolved, expected.keys);
        });
      }

      test('$name: keep the file', () async {
        await diverge(ours, theirs);
        await stops(['merge', 'topic']);
        for (final path in expected.keys) {
          final before = exists(dir, path) ? read(dir, path) : null;
          succeeded(await app.keepConflictedFile(repo, path));
          expect(exists(dir, path), isTrue, reason: path);
          if (before != null) expect(read(dir, path), before);
        }
        expect(await conflicts(), isEmpty);
      });
    }

    test('kept with the edits made on disk', () async {
      await diverge(remove, () => change('B\n'));
      await stops(['merge', 'topic']);
      write(dir, 'a.txt', 'by hand\n');
      succeeded(await app.keepConflictedFile(repo, 'a.txt'));
      expect(await git(dir, ['show', ':a.txt']), 'by hand\n');
    });

    test('a file that is not in conflict any more is left alone', () async {
      await clash();
      await stops(['merge', 'topic']);
      await resolve('by hand\n');
      final result = await app.takeConflictSide(repo, 'a.txt', ours: true);
      expect(result.outcome, ActionOutcome.failed);
      expect(result.message, contains('no longer in conflict'));
      expect(read(dir, 'a.txt'), 'by hand\n');
    });
  });

  test('a submodule takes a commit and its folder is not moved', () async {
    final lib = p.join(root.path, 'lib');
    await create(lib);
    final commits = [
      for (final name in ['one', 'two', 'three'])
        await commit(lib, {'f.txt': '$name\n'}, name),
    ];
    // Three commits where none contains another.
    for (final (i, name) in ['x', 'y'].indexed) {
      await git(lib, ['switch', '-q', '-c', name, commits[0]]);
      commits[i + 1] = await commit(lib, {'$name.txt': '$name\n'}, name);
    }
    await git(dir, [
      '-c',
      'protocol.file.allow=always',
      'submodule',
      'add',
      '-q',
      lib,
      'sub',
    ]);
    final sub = p.join(dir, 'sub');
    Future<void> point(String to) async {
      await git(sub, ['switch', '-q', '--detach', to]);
      await git(dir, ['add', 'sub']);
    }

    await point(commits[0]);
    await git(dir, ['commit', '-qm', 'submodule']);
    await diverge(() => point(commits[1]), () => point(commits[2]));
    await git(sub, ['switch', '-q', '--detach', commits[1]]);
    await stops(['merge', 'topic']);
    final entry = (await conflicts()).single;
    expect((entry.path, entry.isSubmodule), ('sub', true));

    final result = await app.takeConflictSide(
      repo,
      'sub',
      ours: false,
      submodule: true,
    );
    succeeded(result);
    expect(result.message, contains('not moved'));
    expect(await sha(dir, ':sub'), commits[2]);
    expect(await sha(sub, 'HEAD'), commits[1]);
    expect(await conflicts(), isEmpty);
  });

  group('edits', () {
    test('a file as git left it is not edited, any other is', () async {
      await clash();
      await stops(['merge', 'topic']);
      expect(await reads.isConflictEdited(repo, 'a.txt'), isFalse);
      final markers = read(dir, 'a.txt');
      write(dir, 'a.txt', '$markers by hand');
      expect(await reads.isConflictEdited(repo, 'a.txt'), isTrue);
      write(dir, 'a.txt', 'A\n');
      expect(await reads.isConflictEdited(repo, 'a.txt'), isFalse);
    });

    test(
      'conflicts of a stash and of a rebase are not edited either',
      () async {
        await clash();
        await git(dir, ['switch', '-q', 'topic']);
        await stops(['rebase', 'main']);
        expect(await reads.isConflictEdited(repo, 'a.txt'), isFalse);
        await git(dir, ['rebase', '--abort']);
        write(dir, 'a.txt', 'stashed\n');
        await git(dir, ['stash', 'push', '-q']);
        await commit(dir, {'a.txt': 'moved on\n'});
        await stops(['stash', 'pop']);
        expect(await reads.isConflictEdited(repo, 'a.txt'), isFalse);
      },
    );

    test('are kept by a restore point when a side replaces them', () async {
      await clash();
      await stops(['merge', 'topic']);
      write(dir, 'a.txt', 'by hand\n');
      final before = await stateOf(dir);
      succeeded(
        await app.takeConflictSide(repo, 'a.txt', ours: true, edited: true),
      );
      expect(read(dir, 'a.txt'), 'A\n');
      final point = (await points()).single;
      expect(
        await GitCliRestorePoints().restore(repo, point.id),
        isA<GitSuccess<String>>(),
      );
      expect(await stateOf(dir), before);
    });
  });

  group('abort', () {
    test('of a merge can be undone, resolved files included', () async {
      await diverge(
        () async {
          await change('A\n');
          write(dir, 'keep.txt', 'A\n');
        },
        () async {
          await change('B\n');
          write(dir, 'keep.txt', 'B\n');
        },
      );
      final tip = await sha(dir, 'HEAD');
      await stops(['merge', 'topic']);
      await resolve('by hand\n');
      write(dir, 'keep.txt', 'half done\n');
      final now = (await stopped())!;
      expect(now.op, InProgressOp.merge);
      expect(now.resolved, ['a.txt']);
      expect(now.name, 'topic');
      final before = await stateOf(dir);

      succeeded(await app.operationStep(repo, now, OperationStep.abort));
      expect(await stopped(), isNull);
      expect(await sha(dir, 'HEAD'), tip);
      expect(await git(dir, ['diff', '--cached', '--name-only']), isEmpty);
      expect(read(dir, 'a.txt'), 'A\n');
      final point = (await points()).single;
      expect(
        await GitCliRestorePoints().restore(repo, point.id),
        isA<GitSuccess<String>>(),
      );
      expect(await stateOf(dir), before);
      expect((await stopped())!.op, InProgressOp.merge);
    });

    test('of a rebase keeps a point that cannot be put back', () async {
      await clash();
      await git(dir, ['switch', '-q', 'topic']);
      final tip = await sha(dir, 'HEAD');
      expect(
        (await app.rebase(repo, 'main', await historyOf(repo))).outcome,
        ActionOutcome.conflict,
      );
      await resolve('by hand\n');
      final known = {for (final point in await points()) point.id};
      succeeded(
        await app.operationStep(repo, (await stopped())!, OperationStep.abort),
      );
      expect(await sha(dir, 'HEAD'), tip);
      expect(await stopped(), isNull);
      final point = (await points()).singleWhere((e) => !known.contains(e.id));
      expect(
        await GitCliRestorePoints().restore(repo, point.id),
        isA<GitFailure<String>>(),
      );
    });

    test('of a sequence of picks goes back to where it started', () async {
      await git(dir, ['switch', '-q', '-c', 'topic']);
      final first = await commit(dir, {'one.txt': '1\n'}, 'one');
      final second = await commit(dir, {'a.txt': 'B\n'}, 'two');
      final third = await commit(dir, {'three.txt': '3\n'}, 'three');
      await git(dir, ['switch', '-q', 'main']);
      final tip = await commit(dir, {'a.txt': 'A\n'}, 'ours');
      await stops(['cherry-pick', first, second, third]);
      final now = (await stopped())!;
      expect(now.sequence, isTrue);
      expect(now.start, CommitSha(tip));
      expect(now.paths, containsAll(['a.txt', 'three.txt']));
      succeeded(await app.operationStep(repo, now, OperationStep.abort));
      expect(await sha(dir, 'HEAD'), tip);
      expect(exists(dir, 'one.txt'), isFalse);
      expect(await stopped(), isNull);
    });
  });

  group('the stopped commit', () {
    /// Where the branch was before the operation.
    late String tip;

    Future<void> start(InProgressOp op) async {
      if (op == InProgressOp.revert) {
        final target = await commit(dir, {'a.txt': 'B\n'}, 'target\n\n#1');
        tip = await commit(dir, {'a.txt': 'A\n'}, 'after');
        return stops(['revert', '--no-edit', target]);
      }
      await clash();
      tip = await sha(dir, op == InProgressOp.rebase ? 'topic' : 'main');
      if (op == InProgressOp.cherryPick) return stops(['cherry-pick', 'topic']);
      await git(dir, ['switch', '-q', 'topic']);
      await app.rebase(repo, 'main', await historyOf(repo));
    }

    for (final op in [
      InProgressOp.rebase,
      InProgressOp.cherryPick,
      InProgressOp.revert,
    ]) {
      Future<StoppedOperation> stop() async {
        await start(op);
        return (await stopped())!;
      }

      test('${op.name}: is skipped, with a restore point', () async {
        final now = await stop();
        expect(now.op, op);
        expect(now.waiting, isTrue);
        expect(now.empty, isFalse);
        expect(now.steps, contains(OperationStep.skip));
        final known = (await points()).length;
        final head = await sha(dir, 'HEAD');
        succeeded(await app.operationStep(repo, now, OperationStep.skip));
        expect(await stopped(), isNull);
        expect(await sha(dir, 'HEAD'), head);
        expect(read(dir, 'a.txt'), 'A\n');
        expect(await points(), hasLength(known + 1));
      });

      test('${op.name}: aborted, all is as before', () async {
        final now = await stop();
        final before = op == InProgressOp.rebase ? 'topic' : 'main';
        succeeded(await app.operationStep(repo, now, OperationStep.abort));
        expect(await stopped(), isNull);
        expect(
          (await git(dir, ['symbolic-ref', '--short', 'HEAD'])).trim(),
          before,
        );
        expect(await sha(dir, 'HEAD'), tip);
        expect(await git(dir, ['status', '--porcelain']), isEmpty);
        expect(read(dir, 'a.txt'), op == InProgressOp.rebase ? 'B\n' : 'A\n');
      });

      test('${op.name}: with nothing left it can be committed empty', () async {
        await stop();
        await resolve('A\n');
        final now = (await stopped())!;
        expect(now.empty, isTrue);
        expect(now.steps, [
          OperationStep.skip,
          OperationStep.commitEmpty,
          OperationStep.abort,
        ]);
        final head = await sha(dir, 'HEAD');
        succeeded(
          await app.operationStep(repo, now, OperationStep.commitEmpty),
        );
        expect(await stopped(), isNull);
        expect(await sha(dir, 'HEAD^'), head);
        expect(await git(dir, ['diff', 'HEAD^', 'HEAD']), isEmpty);
        final message = await log('%B');
        expect(message, isNot(contains('Conflicts')));
        if (op == InProgressOp.revert) {
          expect(message, startsWith('Revert "target"'));
        } else {
          expect(message, 'theirs subject\n\n#12 stays\n\nbody');
        }
        expect(await status(), isA<RepoStatus>());
        expect((await status()).entries, isEmpty);
      });
    }

    test('keeps its author and date when it is committed empty', () async {
      for (final op in [InProgressOp.rebase, InProgressOp.cherryPick]) {
        if (op == InProgressOp.rebase) {
          await clash();
          await git(dir, ['switch', '-q', 'topic']);
          await git(dir, [
            'commit',
            '-q',
            '--amend',
            '--no-edit',
            '--author=Ann Ünal <ann@example.com>',
            '--date=2001-02-03T04:05:06+0200',
          ]);
          await git(dir, ['branch', 'other']);
          await app.rebase(repo, 'main', await historyOf(repo));
        } else {
          await git(dir, ['switch', '-q', 'main']);
          await stops(['cherry-pick', 'other']);
        }
        await resolve('A\n');
        succeeded(
          await app.operationStep(
            repo,
            (await stopped())!,
            OperationStep.commitEmpty,
          ),
        );
        expect(
          await log('%an <%ae> %aI'),
          'Ann Ünal <ann@example.com> 2001-02-03T04:05:06+02:00',
        );
      }
    });

    test('is dropped in the middle, and the next one goes on', () async {
      await git(dir, ['switch', '-q', '-c', 'topic']);
      await commit(dir, {'a.txt': 'B\n'}, 'one');
      await commit(dir, {'two.txt': '2\n'}, 'two');
      await git(dir, ['switch', '-q', 'main']);
      await commit(dir, {'a.txt': 'A\n'}, 'ours');
      await git(dir, ['switch', '-q', 'topic']);
      await app.rebase(repo, 'main', await historyOf(repo));
      await resolve('A\n');
      succeeded(
        await app.operationStep(
          repo,
          (await stopped())!,
          OperationStep.commitEmpty,
        ),
      );
      expect(await log('%s', 3), 'two\none\nours');
    });

    test('a sequence of picks goes on after an empty commit', () async {
      await git(dir, ['switch', '-q', '-c', 'topic']);
      final one = await commit(dir, {'a.txt': 'B\n'}, 'one');
      final two = await commit(dir, {'two.txt': '2\n'}, 'two');
      await git(dir, ['switch', '-q', 'main']);
      await commit(dir, {'a.txt': 'A\n'}, 'ours');
      await stops(['cherry-pick', one, two]);
      await resolve('A\n');
      succeeded(
        await app.operationStep(
          repo,
          (await stopped())!,
          OperationStep.commitEmpty,
        ),
      );
      expect(await log('%s', 3), 'two\none\nours');
      expect(await stopped(), isNull);
    });

    test('a typed message is the one of the empty commit', () async {
      await clash();
      await git(dir, ['switch', '-q', 'topic']);
      final tip = await sha(dir, 'HEAD');
      await app.interactiveRebase(
        repo,
        await startFrom(repo, await sha(dir, 'main')),
        [
          RebaseTodoEntry(
            CommitSha(tip),
            RebaseTodoAction.reword,
            message: 'typed',
          ),
        ],
      );
      await resolve('A\n');
      succeeded(
        await app.operationStep(
          repo,
          (await stopped())!,
          OperationStep.commitEmpty,
        ),
      );
      expect(await log('%B'), 'typed');
    });

    test('is not waiting at an edit stop', () async {
      final target = await commit(dir, {'a.txt': '1\n'}, 'one');
      await commit(dir, {'two.txt': '2\n'}, 'two');
      succeeded(
        await app.editAtCommit(
          repo,
          CommitSha(target),
          await historyOf(repo),
        ),
      );
      final now = (await stopped())!;
      expect(now.op, InProgressOp.rebase);
      expect(now.steps, [OperationStep.resume, OperationStep.abort]);
      expect((await status()).hasConflicts, isFalse);
      succeeded(await app.operationStep(repo, now, OperationStep.resume));
      expect(await stopped(), isNull);
      expect(await log('%s', 2), 'two\none');
    });

    test('a pick that stops inside a rebase is still the rebase', () async {
      await clash();
      await app.editAtCommit(
        repo,
        CommitSha(await sha(dir, 'HEAD')),
        await historyOf(repo),
      );
      await stops(['cherry-pick', 'topic']);
      expect(exists(dir, '.git/CHERRY_PICK_HEAD'), isTrue);
      expect((await stopped())!.op, InProgressOp.rebase);
    });

    test('a sequence between two commits can go on', () async {
      await git(dir, ['switch', '-q', '-c', 'topic']);
      final one = await commit(dir, {'a.txt': 'B\n'}, 'one');
      final two = await commit(dir, {'two.txt': '2\n'}, 'two');
      await git(dir, ['switch', '-q', 'main']);
      final tip = await commit(dir, {'a.txt': 'A\n'}, 'ours');
      await stops(['cherry-pick', one, two]);
      // Committed in a terminal: only the list of the next ones is left.
      await resolve('both\n');
      await git(dir, ['commit', '-q', '--no-edit']);
      final now = (await stopped())!;
      expect(now.op, InProgressOp.cherryPick);
      expect(now.start, CommitSha(tip));
      expect(now.steps, [OperationStep.resume, OperationStep.abort]);
      succeeded(await app.operationStep(repo, now, OperationStep.resume));
      expect(await log('%s', 3), 'two\none\nours');
      expect(await stopped(), isNull);
    });

    test('names the two sides of a rebase', () async {
      await start(InProgressOp.rebase);
      final sides = conflictSides(
        await stopped(),
        branch: (await status()).currentBranch,
      );
      expect(sides.ours.title, 'main');
      expect(sides.theirs.title, 'Your commit');
      final short = (await sha(dir, 'topic')).substring(0, 7);
      expect(sides.theirs.detail, '$short theirs subject');
      // And they are what taking a side does.
      succeeded(await app.takeConflictSide(repo, 'a.txt', ours: false));
      expect(read(dir, 'a.txt'), 'B\n');
    });

    test('with a recorded resolution there is no file in conflict', () async {
      await git(dir, ['config', 'rerere.enabled', 'true']);
      await git(dir, ['config', 'rerere.autoUpdate', 'true']);
      await clash();
      await stops(['merge', 'topic']);
      await resolve('both\n');
      await git(dir, ['commit', '-qm', 'merged']);
      await git(dir, ['reset', '-q', '--hard', 'HEAD~1']);
      await git(dir, ['switch', '-q', 'topic']);
      final result = await app.rebase(repo, 'main', await historyOf(repo));
      expect(result.outcome, ActionOutcome.conflict);
      expect(result.message, contains('already resolved'));
      expect(result.message, isNot(contains('0 file')));
      final now = (await stopped())!;
      expect((await status()).hasConflicts, isFalse);
      expect(now.steps.first, OperationStep.resume);
      succeeded(await app.operationStep(repo, now, OperationStep.resume));
      expect(read(dir, 'a.txt'), 'both\n');
    });
  });

  group('the next stop', () {
    /// Starts [op] over three commits: the first is clean, the other two
    /// conflict. Ends at the second one.
    Future<ActionResult?> start(InProgressOp op) async {
      if (op == InProgressOp.revert) {
        final third = await commit(dir, {'a.txt': 'B\n'}, 'three');
        final second = await commit(dir, {'a.txt': 'C\n'}, 'two');
        final first = await commit(dir, {'one.txt': '1\n'}, 'one');
        await commit(dir, {'a.txt': 'A\n'}, 'ours');
        await stops(['revert', '--no-edit', first, second, third]);
        return null;
      }
      await git(dir, ['switch', '-q', '-c', 'topic']);
      final commits = [
        await commit(dir, {'one.txt': '1\n'}, 'one'),
        await commit(dir, {'a.txt': 'B\n'}, 'two'),
        await commit(dir, {'a.txt': 'C\n'}, 'three'),
      ];
      await git(dir, ['switch', '-q', 'main']);
      await commit(dir, {'a.txt': 'A\n'}, 'ours');
      if (op == InProgressOp.rebase) {
        await git(dir, ['switch', '-q', 'topic']);
        return app.rebase(repo, 'main', await historyOf(repo));
      }
      await stops(['cherry-pick', ...commits]);
      return null;
    }

    Future<ActionResult> run(OperationStep step) async =>
        app.operationStep(repo, (await stopped())!, step);

    void hook(String script) {
      write(dir, '.git/hooks/prepare-commit-msg', '#!/bin/sh\n$script\n');
      if (!Platform.isWindows) {
        Process.runSync('chmod', [
          '+x',
          p.join(dir, '.git/hooks/prepare-commit-msg'),
        ]);
      }
    }

    for (final (op, label) in [
      (InProgressOp.rebase, 'Rebase'),
      (InProgressOp.cherryPick, 'Cherry-pick'),
      (InProgressOp.revert, 'Revert'),
    ]) {
      for (final step in [
        OperationStep.resume,
        OperationStep.skip,
        OperationStep.commitEmpty,
      ]) {
        test('${op.name}, ${step.name}: is a conflict', () async {
          await start(op);
          final before = (await stopped())!;
          expect(before.subject, 'two');
          if (step == OperationStep.resume) await resolve('R\n');
          if (step == OperationStep.commitEmpty) await resolve('A\n');
          final result = await run(step);
          expect(
            result.outcome,
            ActionOutcome.conflict,
            reason: result.message,
          );
          expect(
            result.message,
            startsWith('$label conflict in 1 file. Solve it'),
          );
          expect((await stopped())!.subject, 'three');
          expect((await conflicts()).single.path, 'a.txt');

          await resolve('end\n');
          succeeded(await run(OperationStep.resume));
          expect(await stopped(), isNull);
        });
      }

      test('${op.name}: the same stop is a failure', () async {
        await start(op);
        final before = await stopped();
        Future<void> refused(OperationStep step, String message) async {
          final result = await run(step);
          expect(result.outcome, ActionOutcome.failed, reason: result.message);
          expect(result.message, startsWith(message));
          expect((await stopped())!.commit, before!.commit);
        }

        final resume = 'Continue ${label.toLowerCase()} failed: ';
        // The file is still in conflict.
        await refused(OperationStep.resume, resume);
        hook('echo "no way" >&2; exit 1');
        await resolve('R\n');
        await refused(OperationStep.resume, '${resume}no way');
        await resolve('A\n');
        await refused(
          OperationStep.commitEmpty,
          'Commit it empty failed: no way',
        );
        hook('exit 0');
        await resolve('R\n');
        expect(
          (await run(OperationStep.resume)).outcome,
          ActionOutcome.conflict,
        );
      });

      test('${op.name}: with every file resolved by Git', () async {
        await git(dir, ['config', 'rerere.enabled', 'true']);
        await git(dir, ['config', 'rerere.autoUpdate', 'true']);
        await start(op);
        final tip = op == InProgressOp.rebase
            ? 'topic'
            : (await stopped())!.start!.value;
        final from = await sha(dir, tip);
        for (final content in ['R\n', 'end\n']) {
          await resolve(content);
          await run(OperationStep.resume);
        }
        expect(await stopped(), isNull);

        // The same again, with both resolutions on record.
        final commits = switch (op) {
          InProgressOp.revert => ['HEAD~1', 'HEAD~2', 'HEAD~3'],
          _ => ['topic~2', 'topic~1', 'topic'],
        };
        await git(dir, ['reset', '-q', '--hard', from]);
        if (op == InProgressOp.rebase) {
          await app.rebase(repo, 'main', await historyOf(repo));
        } else {
          await stops([
            if (op == InProgressOp.revert) ...[
              'revert',
              '--no-edit',
            ] else
              'cherry-pick',
            ...commits,
          ]);
        }
        expect((await stopped())!.subject, 'two');
        expect(await conflicts(), isEmpty);
        final result = await run(OperationStep.resume);
        expect(result.outcome, ActionOutcome.conflict, reason: result.message);
        expect(result.message, contains('already resolved'));
        expect((await stopped())!.subject, 'three');
        succeeded(await run(OperationStep.resume));
        expect(read(dir, 'a.txt'), 'end\n');
      });
    }
  });

  group('conflicts without an operation', () {
    Future<void> expectPanel({String? ours, String? theirs}) async {
      expect(await stopped(), isNull);
      expect((await status()).hasConflicts, isTrue);
      final bytes = await reads.readWorkingFile(repo, 'a.txt');
      final segments = const MergeConflictParser().parse(
        ConflictText.decode(bytes!).text,
      );
      final sides = conflictSides(null, labels: conflictLabels(segments));
      expect(sides.ours.title, ours);
      expect(sides.theirs.title, theirs);
      succeeded(await app.takeConflictSide(repo, 'a.txt', ours: false));
      expect(await conflicts(), isEmpty);
      expect(read(dir, 'a.txt'), 'B\n');
    }

    for (final pop in [true, false]) {
      test('a stash ${pop ? 'popped' : 'applied'}', () async {
        write(dir, 'a.txt', 'B\n');
        await git(dir, ['stash', 'push', '-q']);
        await commit(dir, {'a.txt': 'A\n'});
        await stops(['stash', if (pop) 'pop' else 'apply']);
        await expectPanel(ours: 'Updated upstream', theirs: 'Stashed changes');
      });
    }

    test('a branch switched with changes', () async {
      await clash();
      await git(dir, ['reset', '-q', '--hard', 'HEAD~1']);
      write(dir, 'a.txt', 'B\n');
      await git(dir, ['branch', 'other']);
      await git(dir, ['stash', 'push', '-q']);
      await git(dir, ['switch', '-q', 'other']);
      await commit(dir, {'a.txt': 'A\n'});
      await git(dir, ['switch', '-q', 'main']);
      await git(dir, ['stash', 'pop', '-q']);
      await Process.run('git', [
        'checkout',
        '-q',
        '-m',
        'other',
      ], workingDirectory: dir);
      await expectPanel(ours: 'other', theirs: 'local');
    });

    test('a squash merge', () async {
      await clash();
      await stops(['merge', '--squash', 'topic']);
      await expectPanel(ours: 'HEAD', theirs: 'topic');
    });
  });

  group('markers', () {
    test('left in a file, by the marker size of its attributes', () async {
      write(dir, '.gitattributes', '*.md conflict-marker-size=12\n');
      await commit(dir, {
        'a.md': 'x\n',
        '.gitattributes': read(dir, '.gitattributes'),
      });
      await diverge(
        () async => write(dir, 'a.md', 'A\n<<<<<<< text\n'),
        () async => write(dir, 'a.md', 'B\n<<<<<<< text\n'),
      );
      await stops(['merge', 'topic']);
      expect(await reads.conflictMarkerSize(repo, 'a.md'), 12);
      expect(await reads.conflictMarkersLeft(repo, ['a.md', 'no.txt']), {
        'a.md': 3,
        'no.txt': null,
      });
    });

    test('of a rename in both sides are found as well', () async {
      await commit(dir, {'a.txt': '1\n2\n3\n4\n5\n6\n7\n8\n'});
      await diverge(
        () async {
          await git(dir, ['mv', 'a.txt', 'b.txt']);
          write(dir, 'b.txt', '1\n2\n3\nA\n5\n6\n7\n8\n');
          await git(dir, ['add', 'b.txt']);
        },
        () async {
          await git(dir, ['mv', 'a.txt', 'c.txt']);
          write(dir, 'c.txt', '1\n2\n3\nB\n5\n6\n7\n8\n');
          await git(dir, ['add', 'c.txt']);
        },
      );
      await stops(['merge', 'topic']);
      expect(await reads.conflictMarkersLeft(repo, ['b.txt', 'c.txt']), {
        'b.txt': 3,
        'c.txt': 3,
      });
      final segments = const MergeConflictParser().parse(read(dir, 'b.txt'));
      expect(segments.whereType<ConflictSegment>().single.theirs, 'B\n');
    });
  });

  group('a stop that moved since the user saw it', () {
    ProviderContainer window() {
      final container = ProviderContainer(
        overrides: [
          operationsProvider.overrideWith(
            (ref) => OperationsNotifier(InMemoryActivityLog()),
          ),
        ],
      );
      addTearDown(container.dispose);
      return container;
    }

    /// Expects that Git is not where [seen] was any more, that the message has
    /// [said] and that nothing ran.
    Future<void> refuses(
      (StoppedOperation, CommitSha?) seen,
      String said,
    ) async {
      final container = window();
      Future<List<Object?>> state() async => [
        await stateOf(dir),
        await stopped(),
        (await points()).length,
      ];
      final before = await state();
      expect(
        await isStillStopped(container, repo, seen.$1, seen.$2),
        isFalse,
      );
      final told = container.read(operationsProvider).single;
      expect(told.status, OperationStatus.failed);
      expect(
        told.errorMessage,
        allOf(startsWith('Nothing was done: '), contains(said)),
      );
      expect(await state(), before);
    }

    /// Stops at the first of two commits that conflict.
    Future<(StoppedOperation, CommitSha?)> start(InProgressOp op) async {
      await git(dir, ['switch', '-q', '-c', 'topic']);
      final one = await commit(dir, {'a.txt': 'B\n'}, 'one');
      final two = await commit(dir, {'a.txt': 'C\n'}, 'two');
      await git(dir, ['switch', '-q', 'main']);
      await commit(dir, {'a.txt': 'A\n'}, 'ours');
      if (op == InProgressOp.rebase) {
        await git(dir, ['switch', '-q', 'topic']);
        await stops(['rebase', 'main']);
      } else {
        await stops(['cherry-pick', one, two]);
      }
      return ((await stopped())!, (await status()).headSha);
    }

    for (final (op, command) in [
      (InProgressOp.rebase, 'rebase'),
      (InProgressOp.cherryPick, 'cherry-pick'),
    ]) {
      test('${op.name}: went on to the next one', () async {
        final seen = await start(op);
        expect(seen.$1.subject, 'one');
        await resolve('R\n');
        await stops(['-c', 'core.editor=true', command, '--continue']);
        await refuses(seen, 'two');
      });

      test('${op.name}: is over', () async {
        final seen = await start(op);
        await git(dir, [command, '--abort']);
        await refuses(seen, 'over');
      });
    }

    test('the same branch is merged again, on another commit', () async {
      await clash();
      await stops(['merge', 'topic']);
      final seen = ((await stopped())!, (await status()).headSha);
      await git(dir, ['merge', '--abort']);
      await commit(dir, {'keep.txt': '1\n'}, 'more');
      await stops(['merge', 'topic']);
      await refuses(seen, 'theirs subject');
    });

    test('files resolved or staged meanwhile do not move it', () async {
      final (seen, head) = await start(InProgressOp.rebase);
      await resolve('R\n');
      expect(await isStillStopped(window(), repo, seen, head), isTrue);
    });
  });

  test('a failed add is shown', () async {
    await clash();
    await stops(['merge', 'topic']);
    write(dir, 'a.txt', 'done\n');
    write(dir, '.git/index.lock', '');
    final result = await app.markResolved(repo, 'a.txt');
    expect(result.outcome, ActionOutcome.failed);
    expect(result.message, contains('Mark resolved failed'));
    File(p.join(dir, '.git', 'index.lock')).deleteSync();
    succeeded(await app.markResolved(repo, 'a.txt'));
    expect(await git(dir, ['show', ':a.txt']), 'done\n');
  });
}
