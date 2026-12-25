import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/branch_preview.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/merge_outcome.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/git_cli_branch_preview_reader.dart';
import 'package:gitopen/infrastructure/git/git_cli_read_operations.dart';
import 'package:gitopen/infrastructure/git/git_cli_write_operations.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';
import 'package:gitopen/infrastructure/git/io_git_dir_probe.dart';
import 'package:path/path.dart' as p;

import '../../_helpers/git_sandbox.dart';

const _main = PreviewEnd.local('main');
const _side = PreviewEnd.local('side');
const _ten = '1\n2\n3\n4\n5\n6\n7\n8\n9\n10\n';

/// Remembers the commands, and can answer for one of them.
final class _Runner extends GitProcessRunner {
  _Runner({this.instead});

  /// What to run in place of these arguments, or null for them as they are.
  final List<String>? Function(List<String> args)? instead;
  final List<List<String>> ran = [];

  @override
  Future<Process> start(
    String workingDir,
    List<String> args, {
    Map<String, String> environment = const {},
    GitProcessStarter? startProcess,
  }) {
    ran.add(args);
    return super.start(
      workingDir,
      instead?.call(args) ?? args,
      environment: environment,
      startProcess: startProcess,
    );
  }
}

void main() {
  late Directory root;
  late String dir;
  late RepoLocation repo;

  setUp(() async {
    root = Directory.systemTemp.createTempSync('preview_test_');
    dir = p.join(root.path, 'repo');
    Directory(dir).createSync();
    repo = RepoLocation(RepoId.newId(), dir, 'repo');
    await git(dir, ['init', '-q', '-b', 'main']);
    for (final MapEntry(:key, :value) in const {
      'user.name': 'Nora',
      'user.email': 'nora@example.com',
      'commit.gpgsign': 'false',
      'core.autocrlf': 'false',
    }.entries) {
      await git(dir, ['config', key, value]);
    }
    await commit(dir, {'a.txt': _ten, 'b.txt': _ten}, 'base');
    await git(dir, ['switch', '-q', '-c', 'side']);
  });

  tearDown(() => root.deleteSync(recursive: true));

  GitCliBranchPreviewReader reader({
    GitProcessRunner? runner,
    Duration limit = const Duration(minutes: 2),
  }) {
    final git = runner ?? GitProcessRunner();
    return GitCliBranchPreviewReader(
      runner: git,
      reads: GitCliReadOperations(runner: GitProcessRunner()),
      probe: const IoGitDirProbe(),
      limit: limit,
    );
  }

  Future<BranchPreview> foresee(
    PreviewAction action,
    PreviewEnd source,
    PreviewEnd target, {
    MergeStrategy strategy = MergeStrategy.defaultStrategy,
    GitProcessRunner? runner,
    Duration limit = const Duration(minutes: 2),
  }) => reader(runner: runner, limit: limit)
      .foresee(
        repo,
        PreviewRequest(
          action: action,
          source: source,
          target: target,
          strategy: strategy,
        ),
      )
      .last;

  /// Runs what the preview says, as the app does after the switch.
  Future<Object> really(BranchPreview preview) async {
    final PreviewRequest(:action, :source, :target, :strategy) =
        preview.request;
    final runner = _Runner();
    final write = GitCliWriteOperations(runner: runner);
    if (preview.switches) {
      await write.checkout(repo, preview.request.changed.name);
    }
    final result = switch (action) {
      PreviewAction.merge => await write.merge(
        repo,
        source.ref,
        strategy: strategy,
      ),
      PreviewAction.rebase => await write.rebase(
        repo,
        target.ref,
        await GitCliReadOperations(
          runner: GitProcessRunner(),
        ).getHistory(repo),
      ),
      PreviewAction.cherryPick => await write.cherryPick(
        repo,
        CommitSha(source.ref),
      ),
      PreviewAction.addTo => fail('add_to_commit_preview_test.dart does this'),
    };
    expect(
      runner.ran,
      containsAllInOrder(preview.commands),
      reason: 'the commands shown are the commands that ran',
    );
    return switch (result) {
      GitSuccess(:final value) => value,
      GitFailure(:final message) => fail(message),
    };
  }

  Future<List<String>> subjects(String range) async => const LineSplitter()
      .convert(await git(dir, ['log', '--reverse', '--format=%s', range]));

  /// main and side each change their own end of a file.
  Future<void> diverge({String mainLine = '9', int sides = 3}) async {
    for (var i = 1; i <= sides; i++) {
      final lines = read(dir, 'a.txt').replaceFirst('$i\n', 'side $i\n');
      await commit(dir, {'a.txt': lines}, 'side $i');
    }
    await git(dir, ['switch', '-q', 'main']);
    await commit(dir, {
      'a.txt': _ten.replaceFirst('$mainLine\n', 'main $mainLine\n'),
    }, 'main 1');
  }

  group('merge', () {
    test('of two lines makes one commit, as the real one', () async {
      await diverge();

      final preview = await foresee(PreviewAction.merge, _side, _main);

      expect(preview.result, PreviewResult.mergeCommit);
      expect(preview.conflicts, isA<NoConflicts>());
      expect((preview.commits, preview.mine), (3, true));
      expect(preview.canConfirm, isTrue);
      expect(preview.author?.name, 'Nora');
      expect(await really(preview), isA<MergeMerged>());
    });

    test('names the files the real one stops on', () async {
      await diverge(mainLine: '2');

      final preview = await foresee(PreviewAction.merge, _side, _main);

      final expected = preview.conflicts as ConflictsExpected;
      expect(expected.paths, ['a.txt']);
      expect(preview.canConfirm, isTrue);
      final real = await really(preview) as MergeConflict;
      expect(real.conflictedPaths, expected.paths);
    });

    test('knows who wrote the commits', () async {
      await commit(dir, {'c.txt': 'c'}, 'mine');
      await git(dir, [
        'commit',
        '-q',
        '--allow-empty',
        '--author=Tomas <tomas@example.com>',
        '-m',
        'his',
      ]);

      final preview = await foresee(PreviewAction.merge, _side, _main);

      expect((preview.commits, preview.mine), (2, false));
    });

    test('only goes forward when it can', () async {
      await commit(dir, {'c.txt': 'c'}, 'side 1');
      await git(dir, ['switch', '-q', 'main']);

      final preview = await foresee(PreviewAction.merge, _side, _main);

      expect(preview.result, PreviewResult.fastForward);
      expect(preview.conflicts, isA<NoConflicts>());
      final kept = await foresee(
        PreviewAction.merge,
        _side,
        _main,
        strategy: MergeStrategy.noFF,
      );
      expect(kept.result, PreviewResult.mergeCommit);
      final squashed = await foresee(
        PreviewAction.merge,
        _side,
        _main,
        strategy: MergeStrategy.squash,
      );
      expect(squashed.result, PreviewResult.staged);
      expect(await really(preview), isA<MergeFastForward>());
    });

    test('follows the fast-forward settings of git', () async {
      await commit(dir, {'c.txt': 'c'}, 'side 1');
      await git(dir, ['switch', '-q', 'main']);
      await git(dir, ['config', 'merge.ff', 'false']);

      final preview = await foresee(PreviewAction.merge, _side, _main);
      expect(preview.result, PreviewResult.mergeCommit);

      await commit(dir, {'d.txt': 'd'}, 'main 1');
      await git(dir, ['config', 'merge.ff', 'only']);
      final refused = await foresee(PreviewAction.merge, _side, _main);
      expect(refused.refusal, contains('merge.ff'));
      expect(refused.canConfirm, isFalse);
    });

    test('has nothing to do when everything is there', () async {
      final preview = await foresee(PreviewAction.merge, _side, _main);

      expect(preview.result, PreviewResult.upToDate);
      expect(preview.canConfirm, isFalse);
    });

    test('refuses branches without a common commit', () async {
      await git(dir, ['switch', '-q', '--orphan', 'other']);
      await commit(dir, {'z.txt': 'z'}, 'other root');

      final preview = await foresee(
        PreviewAction.merge,
        const PreviewEnd.local('other'),
        _main,
      );

      expect(preview.refusal, contains('share no history'));
    });

    for (final strategy in [
      MergeStrategy.noFF,
      MergeStrategy.squash,
      MergeStrategy.noCommit,
    ]) {
      test('shows the command of ${strategy.name}', () async {
        await diverge();
        final preview = await foresee(
          PreviewAction.merge,
          _side,
          _main,
          strategy: strategy,
        );

        final real = await really(preview);

        expect(
          real,
          strategy == MergeStrategy.noFF
              ? isA<MergeMerged>()
              : isA<MergeStaged>(),
        );
      });
    }
  });

  group('rebase', () {
    test('makes the commits again, and counts the pushed ones', () async {
      await diverge();
      await git(dir, ['update-ref', 'refs/remotes/origin/side', 'side~1']);

      final preview = await foresee(PreviewAction.rebase, _side, _main);

      expect(preview.result, PreviewResult.rewritten);
      expect(preview.switches, isTrue);
      expect(preview.conflicts, isA<NoConflicts>());
      expect(preview.pushed, 2);
      expect(await really(preview), isA<RebaseApplied>());
      expect(await subjects('main..side'), [
        for (final commit in preview.replayed) commit.summary,
      ]);
    });

    test('names the first commit that stops, as the real one', () async {
      await diverge(mainLine: '2');

      final preview = await foresee(PreviewAction.rebase, _side, _main);

      final expected = preview.conflicts as ConflictsExpected;
      expect(expected.at?.summary, 'side 1');
      expect(expected.later, 2);
      final real = await really(preview) as RebaseConflict;
      expect(real.conflictedPaths, expected.paths);
      expect(await sha(dir, 'REBASE_HEAD'), expected.at?.sha.value);
    });

    test('stops at a later commit after the clean ones', () async {
      await diverge(mainLine: '6', sides: 6);

      final preview = await foresee(PreviewAction.rebase, _side, _main);

      final expected = preview.conflicts as ConflictsExpected;
      await really(preview);
      expect(await sha(dir, 'REBASE_HEAD'), expected.at?.sha.value);
      expect(expected.at?.summary, isNot('side 1'));
    });

    test('leaves out what is already there, and the merges', () async {
      await commit(dir, {'c.txt': 'c'}, 'same change');
      await commit(dir, {'d.txt': '1'}, 'own');
      await git(dir, ['switch', '-q', '-c', 'twig', 'HEAD~1']);
      await commit(dir, {'e.txt': 'e'}, 'twig');
      await git(dir, ['switch', '-q', 'side']);
      await git(dir, ['merge', '-q', '--no-edit', 'twig']);
      await git(dir, ['commit', '-q', '--allow-empty', '-m', 'empty']);
      await git(dir, ['switch', '-q', 'main']);
      await commit(dir, {'c.txt': 'c'}, 'the same elsewhere');

      final preview = await foresee(PreviewAction.rebase, _side, _main);

      expect((preview.merges, preview.dropped), (1, 1));
      expect(preview.conflicts, isA<NoConflicts>());
      await really(preview);
      expect(await subjects('main..side'), [
        for (final commit in preview.replayed) commit.summary,
      ]);
    });

    test('drops a commit that has become empty', () async {
      await commit(dir, {'c.txt': '1'}, 'one');
      await commit(dir, {'c.txt': '1', 'd.txt': 'd'}, 'two');
      await git(dir, ['switch', '-q', 'main']);
      await commit(dir, {'c.txt': '1', 'x.txt': 'x'}, 'has one and more');

      final preview = await foresee(PreviewAction.rebase, _side, _main);

      expect(preview.replayed.map((c) => c.summary), ['two']);
      expect(preview.dropped, 1);
      await really(preview);
      expect(await subjects('main..side'), ['two']);
    });

    test('replays a whole history on one it shares nothing with', () async {
      await git(dir, ['switch', '-q', '--orphan', 'other']);
      await commit(dir, {'z.txt': 'z'}, 'other root');
      await commit(dir, {'y.txt': 'y'}, 'other 2');

      final preview = await foresee(
        PreviewAction.rebase,
        const PreviewEnd.local('other'),
        _main,
      );

      expect(preview.unrelated, isTrue);
      expect(preview.conflicts, isA<NoConflicts>());
      await really(preview);
      expect(await subjects('main..other'), ['other root', 'other 2']);
    });

    test('goes forward, or has nothing to do', () async {
      await git(dir, ['switch', '-q', 'main']);
      await commit(dir, {'c.txt': 'c'}, 'main 1');

      final forward = await foresee(PreviewAction.rebase, _side, _main);
      final nothing = await foresee(PreviewAction.rebase, _main, _side);

      expect((forward.result, forward.commits), (PreviewResult.fastForward, 1));
      expect(nothing.result, PreviewResult.upToDate);
    });

    test('is not foreseen when git makes the merges again', () async {
      await git(dir, ['switch', '-q', '-c', 'twig']);
      await commit(dir, {'e.txt': 'e'}, 'twig');
      await git(dir, ['switch', '-q', 'side']);
      await git(dir, ['merge', '-q', '--no-ff', '--no-edit', 'twig']);
      await git(dir, ['switch', '-q', 'main']);
      await commit(dir, {'c.txt': 'c'}, 'main 1');
      await git(dir, ['config', 'rebase.rebaseMerges', 'true']);

      final preview = await foresee(PreviewAction.rebase, _side, _main);

      expect(preview.conflicts, isA<ConflictsUnknown>());
      expect(preview.canConfirm, isTrue);
    });
  });

  group('cherry-pick', () {
    test('copies one commit, as the real one', () async {
      await diverge();
      final picked = PreviewEnd.commit(CommitSha(await sha(dir, 'side~2')));

      final preview = await foresee(PreviewAction.cherryPick, picked, _main);

      expect(preview.result, PreviewResult.picked);
      expect(preview.conflicts, isA<NoConflicts>());
      expect(await really(preview), isA<CherryPickApplied>());
    });

    test('names the conflicts, a merge, and what is there', () async {
      await diverge(mainLine: '2');
      final tip = PreviewEnd.commit(CommitSha(await sha(dir, 'side')));
      final base = PreviewEnd.commit(CommitSha(await sha(dir, 'main~1')));

      final there = await foresee(PreviewAction.cherryPick, base, _main);
      expect(there.result, PreviewResult.upToDate);
      final preview = await foresee(PreviewAction.cherryPick, tip, _main);
      final expected = preview.conflicts as ConflictsExpected;
      final real = await really(preview) as CherryPickConflict;
      expect(real.conflictedPaths, expected.paths);

      await git(dir, ['cherry-pick', '--abort']);
      await git(dir, ['switch', '-q', '-c', 'joined']);
      await git(dir, ['merge', '-q', '-X', 'ours', '--no-edit', 'side']);
      final merge = PreviewEnd.commit(CommitSha(await sha(dir, 'joined')));
      await git(dir, ['switch', '-q', 'main']);
      final refused = await foresee(PreviewAction.cherryPick, merge, _main);
      expect(refused.refusal, contains('is a merge'));
    });

    test('has nothing to do when the change is there already', () async {
      final same = await commit(dir, {'c.txt': 'c'}, 'same');
      await git(dir, ['switch', '-q', 'main']);
      await commit(dir, {'c.txt': 'c', 'd.txt': 'd'}, 'main 1');

      final preview = await foresee(
        PreviewAction.cherryPick,
        PreviewEnd.commit(CommitSha(same)),
        _main,
      );

      expect(preview.result, PreviewResult.upToDate);
    });
  });

  group('the state of the repository', () {
    test('an operation in progress comes first', () async {
      await diverge(mainLine: '2');
      await really(await foresee(PreviewAction.merge, _side, _main));

      final preview = await foresee(PreviewAction.rebase, _side, _main);

      expect(preview.refusal, startsWith('A merge is in progress'));
    });

    test('a branch open in another folder is refused', () async {
      await diverge();
      await git(dir, ['worktree', 'add', '-q', p.join(root.path, 't'), 'side']);

      final preview = await foresee(PreviewAction.rebase, _side, _main);

      expect(preview.refusal, startsWith('side is checked out in'));
      expect(
        (await foresee(PreviewAction.merge, _side, _main)).refusal,
        isNull,
        reason: 'reading it is no problem',
      );
    });

    test('without a branch the commit is added to HEAD', () async {
      await diverge();
      await git(dir, ['switch', '-q', '--detach', 'main']);

      final preview = await foresee(
        PreviewAction.merge,
        _side,
        const PreviewEnd.head(),
      );

      expect((preview.switches, preview.tips?.branch), (false, null));
      expect(preview.canConfirm, isTrue);
      expect(await really(preview), isA<MergeMerged>());
    });

    test('changes in the way are named, others are not', () async {
      await diverge();
      write(dir, 'b.txt', 'changed');
      var preview = await foresee(PreviewAction.merge, _side, _main);
      expect((preview.refusal, preview.localChanges), (null, true));

      write(dir, 'a.txt', 'changed');
      preview = await foresee(PreviewAction.merge, _side, _main);
      expect(preview.refusal, contains('a.txt'));

      await git(dir, ['checkout', '--', 'a.txt']);
      await git(dir, ['add', 'b.txt']);
      preview = await foresee(PreviewAction.merge, _side, _main);
      expect(preview.refusal, contains('unstage b.txt'));
      await git(dir, ['config', 'merge.autoStash', 'true']);
      preview = await foresee(PreviewAction.merge, _side, _main);
      expect(preview.refusal, isNull);
      expect(await really(preview), isA<MergeMerged>());
    });

    test('a new file in the way is named', () async {
      await commit(dir, {'new/c.txt': 'c'}, 'side 1');
      await git(dir, ['switch', '-q', 'main']);
      write(dir, 'new/c.txt', 'mine');

      final preview = await foresee(PreviewAction.merge, _side, _main);

      expect(preview.refusal, contains('new/'));
    });

    test(
      'a rebase needs a folder without changes, unless it switches',
      () async {
        await diverge();
        write(dir, 'b.txt', 'changed');

        final here = await foresee(PreviewAction.rebase, _main, _side);
        final there = await foresee(PreviewAction.rebase, _side, _main);

        expect(here.refusal, contains('b.txt'));
        expect((there.refusal, there.localChanges), (null, true));
      },
    );

    test('a branch that is gone, and one without commits', () async {
      final gone = await foresee(
        PreviewAction.merge,
        const PreviewEnd.local('nowhere'),
        _main,
      );
      expect(gone.refusal, contains('nowhere'));
      expect(gone.tips, isNull);
      await git(dir, ['switch', '-q', '--orphan', 'empty']);
      final unborn = await foresee(PreviewAction.merge, _side, _main);
      expect(unborn.refusal, contains('no commit yet'));
    });

    test('what is on the server never changes here', () async {
      await diverge();
      await git(dir, ['update-ref', 'refs/remotes/origin/main', 'main']);
      const server = PreviewEnd.remote('origin/main');

      final into = await foresee(PreviewAction.merge, _side, server);
      final onto = await foresee(PreviewAction.rebase, _side, server);

      expect(into.refusal, contains('is on the server'));
      expect(onto.canConfirm, isTrue);
    });
  });

  group('the repository stays as it was', () {
    /// Every file, the ones of git included, and when the index was written.
    Map<String, String> everything() => {
      for (final file in Directory(
        dir,
      ).listSync(recursive: true, followLinks: false).whereType<File>())
        p.relative(
          file.path,
          from: dir,
        ): '${file.lastModifiedSync()} ${base64Encode(file.readAsBytesSync())}',
    };

    Set<String> leftovers() => {
      for (final entry in Directory.systemTemp.listSync())
        if (p.basename(entry.path).startsWith('gitopen-preview-')) entry.path,
    };

    /// With a temporary folder that no other test writes in.
    Future<void> apart(Future<void> Function() body) {
      final own = Directory(p.join(root.path, 'temp'))..createSync();
      return IOOverrides.runZoned(body, getSystemTempDirectory: () => own);
    }

    test(
      'no ref, index, file, object, hook or merge program',
      () => apart(() async {
        await commit(dir, {
          '.gitattributes': 'a.txt merge=own\n',
        }, 'attributes');
        await git(dir, ['branch', '-f', 'main']);
        await diverge(mainLine: '2');
        final marker = p.join(root.path, 'marker').replaceAll(r'\', '/');
        await git(dir, ['config', 'merge.own.driver', 'echo ran > $marker']);
        for (final hook in [
          'post-checkout',
          'pre-merge-commit',
          'prepare-commit-msg',
          'commit-msg',
          'pre-rebase',
          'post-rewrite',
          'reference-transaction',
          'post-index-change',
        ]) {
          final file = File(p.join(dir, '.git', 'hooks', hook))
            ..writeAsStringSync('#!/bin/sh\necho $hook >> $marker\n');
          if (!Platform.isWindows) {
            await Process.run('chmod', ['+x', file.path]);
          }
        }
        write(dir, 'b.txt', 'changed');
        write(dir, 'new.txt', 'new');
        final before = everything();
        final folders = leftovers();

        final merge = await foresee(PreviewAction.merge, _side, _main);
        final rebase = await foresee(PreviewAction.rebase, _side, _main);

        expect(merge.conflicts, isA<ConflictsUnknown>());
        expect(
          (merge.conflicts as ConflictsUnknown).reason,
          contains('a.txt'),
        );
        expect(rebase.conflicts, isA<ConflictsUnknown>());
        expect(everything(), before);
        expect(File(marker).existsSync(), isFalse);
        expect(leftovers(), folders);
      }),
    );

    test(
      'also with objects to write, and when it is stopped',
      () => apart(() async {
        await diverge();
        final before = everything();
        final folders = leftovers();

        final merge = await foresee(PreviewAction.merge, _side, _main);
        final rebase = await foresee(PreviewAction.rebase, _side, _main);
        expect(merge.conflicts, isA<NoConflicts>());
        expect(rebase.conflicts, isA<NoConflicts>());

        final first = Completer<void>();
        final stopped = reader()
            .foresee(
              repo,
              const PreviewRequest(
                action: PreviewAction.rebase,
                source: _side,
                target: _main,
              ),
            )
            .listen((_) {
              if (!first.isCompleted) first.complete();
            });
        await first.future;
        await stopped.cancel();

        expect(everything(), before);
        expect(leftovers(), folders);
      }),
    );
  });

  group('without a forecast', () {
    test('an older git says so', () async {
      await diverge();
      final runner = _Runner(
        // What a git without these options answers.
        instead: (args) => args.contains('merge-tree')
            ? ['merge-tree', '--unheard-of-option']
            : null,
      );

      final preview = await foresee(
        PreviewAction.merge,
        _side,
        _main,
        runner: runner,
      );

      expect(
        (preview.conflicts as ConflictsUnknown).reason,
        contains('Git 2.38'),
      );
      expect(preview.canConfirm, isTrue);
    });

    test('a failure and a slow repository still leave the rest', () async {
      await diverge();
      final failing = _Runner(
        instead: (args) =>
            args.contains('merge-tree') ? ['merge-tree', 'x', 'y', 'z'] : null,
      );
      final failed = await foresee(
        PreviewAction.rebase,
        _side,
        _main,
        runner: failing,
      );
      expect(failed.conflicts, isA<ConflictsUnknown>());
      expect(failed.replayed, hasLength(3));

      final slow = await foresee(
        PreviewAction.rebase,
        _side,
        _main,
        limit: Duration.zero,
      );
      expect((slow.conflicts as ConflictsUnknown).reason, contains('long'));
      expect(slow.canConfirm, isTrue);
    });
  });

  test('tells that a branch moved', () async {
    await diverge();
    const request = PreviewRequest(
      action: PreviewAction.merge,
      source: _side,
      target: _main,
    );
    final preview = await reader().foresee(repo, request).last;
    expect(await reader().tips(repo, request), preview.tips);

    await commit(dir, {'c.txt': 'c'}, 'main 2');

    expect(await reader().tips(repo, request), isNot(preview.tips));
  });
}
