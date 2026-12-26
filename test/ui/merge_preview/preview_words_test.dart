import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/branch_preview.dart';
import 'package:gitopen/application/git/merge_outcome.dart';
import 'package:gitopen/domain/commits/commit_info.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/commits/commit_signature.dart';
import 'package:gitopen/ui/merge_preview/open_preview.dart';
import 'package:gitopen/ui/merge_preview/preview_words.dart';
import 'package:gitopen/ui/merge_preview/sign_drag.dart';

const _wind = PreviewEnd.local('feature/wind-rose');
const _main = PreviewEnd.local('main');
CommitSha _sha(int i) => CommitSha(i.toRadixString(16).padLeft(40, '0'));

CommitInfo _commit(int i) {
  final who = CommitSignature('Ines', 'ines@meridian.dev', DateTime(2026));
  return CommitInfo(
    sha: _sha(i),
    parentShas: const [],
    author: who,
    committer: who,
    summary: 'Step $i',
    message: 'Step $i',
  );
}

BranchPreview _preview(
  PreviewAction action,
  PreviewResult result, {
  MergeStrategy strategy = MergeStrategy.defaultStrategy,
  int commits = 3,
  int replayed = 0,
  int pushed = 0,
  int dropped = 0,
  int merges = 0,
  bool mine = true,
  bool switches = false,
  bool localChanges = false,
  bool unrelated = false,
  List<String> moving = const [],
  String? ownOptions,
}) => BranchPreview(
  request: PreviewRequest(
    action: action,
    source: _wind,
    target: _main,
    strategy: strategy,
  ),
  tips: PreviewTips(source: _sha(1), target: _sha(2), head: _sha(2)),
  result: result,
  replayed: [for (var i = 0; i < replayed; i++) _commit(i + 10)],
  published: {for (var i = 0; i < pushed; i++) _sha(i + 10)},
  commits: commits,
  mine: mine,
  dropped: dropped,
  merges: merges,
  switches: switches,
  localChanges: localChanges,
  unrelated: unrelated,
  moving: moving,
  ownOptions: ownOptions,
);

void main() {
  test('says what changes, with the numbers', () {
    const merge = PreviewAction.merge;
    const rebase = PreviewAction.rebase;
    for (final (preview, words) in [
      (
        _preview(merge, PreviewResult.mergeCommit),
        'Adds 1 commit, keeps the 3 you made',
      ),
      (
        _preview(merge, PreviewResult.mergeCommit, mine: false),
        'Adds 1 commit, keeps the 3 of feature/wind-rose',
      ),
      (
        _preview(merge, PreviewResult.fastForward, commits: 1),
        'Moves main forward by 1 commit, adds none',
      ),
      (
        _preview(merge, PreviewResult.upToDate),
        'main already has everything from feature/wind-rose',
      ),
      (
        _preview(merge, PreviewResult.staged, strategy: MergeStrategy.squash),
        'Stages the changes of 3 commits, without a commit of their own',
      ),
      (
        _preview(rebase, PreviewResult.rewritten, replayed: 3),
        'Rewrites 3 commits, none pushed yet',
      ),
      (
        _preview(rebase, PreviewResult.rewritten, replayed: 3, pushed: 2),
        'Rewrites 3 commits, 2 already pushed',
      ),
      (
        _preview(rebase, PreviewResult.upToDate),
        'feature/wind-rose is already on top of main',
      ),
      (
        _preview(PreviewAction.cherryPick, PreviewResult.picked, replayed: 1),
        'Adds 1 commit, a copy of “Step 10”',
      ),
    ]) {
      expect(previewChange(preview), words);
    }
  });

  test('each thing to know has its own words', () {
    List<String> notes({
      int pushed = 0,
      int dropped = 0,
      int merges = 0,
      bool switches = false,
      bool localChanges = false,
      bool unrelated = false,
    }) => previewNotes(
      _preview(
        PreviewAction.rebase,
        PreviewResult.rewritten,
        replayed: 3,
        pushed: pushed,
        dropped: dropped,
        merges: merges,
        switches: switches,
        localChanges: localChanges,
        unrelated: unrelated,
      ),
    );
    expect(notes(), isEmpty);
    expect(notes(switches: true), ['Switches to feature/wind-rose first.']);
    expect(
      notes(switches: true, localChanges: true).single,
      contains('uncommitted changes'),
    );
    expect(notes(pushed: 1).single, contains('force push'));
    expect(notes(merges: 1).single, startsWith('1 merge commit goes away'));
    expect(notes(merges: 2).single, startsWith('2 merge commits go away'));
    expect(notes(dropped: 1).single, startsWith('1 commit is left out'));
    expect(notes(unrelated: true).single, contains('share no history'));
  });

  test('a rebase names the branches it takes along', () {
    for (final (moving, words) in [
      (['a'], 'a moves too: '),
      (['a', 'b'], 'a and b move too: '),
      (['a', 'b', 'c'], 'a and 2 more branches move too: '),
    ]) {
      final note = previewNotes(
        _preview(
          PreviewAction.rebase,
          PreviewResult.rewritten,
          replayed: 3,
          moving: moving,
        ),
      ).single;
      expect(note, startsWith(words));
      expect(note, contains('rebase.updateRefs'));
    }
  });

  test('a merge with options of the branch promises nothing', () {
    final preview = _preview(
      PreviewAction.merge,
      PreviewResult.staged,
      ownOptions: '--squash --log',
    );
    expect(
      previewChange(preview),
      'main has its own merge options (--squash --log): the result of merging '
      '3 commits cannot be foreseen',
    );
    expect(
      doneWords(preview),
      'Ran the merge of feature/wind-rose with the options of main '
      '(--squash --log)',
    );
  });

  test('an addition names its commit, and the branches that stay', () {
    final target = PreviewEnd.commit(_sha(2), name: 'Draw the rose');
    BranchPreview adds({
      List<String> staying = const [],
      int dropped = 0,
      String? branch = 'main',
    }) => BranchPreview(
      request: PreviewRequest(
        action: PreviewAction.addTo,
        source: const PreviewEnd.head(),
        target: target,
      ),
      tips: PreviewTips(
        source: _sha(1),
        target: _sha(2),
        head: _sha(1),
        branch: branch,
      ),
      result: PreviewResult.rewritten,
      replayed: [_commit(10), _commit(11)],
      dropped: dropped,
      staying: staying,
    );

    expect(previewTitle(adds().request), 'Add to “Draw the rose”');
    expect(previewChange(adds()), startsWith('Rewrites 2 commits'));
    expect(doneWords(adds()), 'Added to “Draw the rose”');
    expect(previewNotes(adds()), isEmpty);
    expect(
      previewNotes(adds(branch: null)).single,
      startsWith('No branch is checked out'),
    );
    expect(
      previewNotes(adds(dropped: 1)).single,
      startsWith('1 commit goes away'),
    );
    for (final (staying, words) in [
      (['a'], 'a does not move'),
      (['a', 'b'], 'a and b do not move'),
      (['a', 'b', 'c'], 'a and 2 more branches do not move'),
    ]) {
      expect(previewNotes(adds(staying: staying)).single, startsWith(words));
    }
  });

  test('names the files in conflict, and where a rebase stops', () {
    expect(
      conflictWords(const ConflictsExpected(['src/units.ts'])),
      '1 conflict expected in src/units.ts',
    );
    expect(
      conflictWords(const ConflictsExpected(['a', 'b', 'c', 'd'])),
      '4 conflicts expected in a, b and 2 more files',
    );
    expect(conflictPlace(const ConflictsExpected(['a'])), isNull);
    expect(
      conflictPlace(ConflictsExpected(const ['a'], at: _commit(1), later: 2)),
      'At “Step 1”. The 2 commits after it are not known until you solve it.',
    );
  });

  test('a command can be pasted as it is', () {
    String line(String name, {required bool windows}) =>
        commandLine(['switch', name], windows: windows);
    expect(line('main', windows: true), 'git switch main');
    expect(line("it's", windows: true), "git switch 'it''s'");
    expect(line("it's", windows: false), r"git switch 'it'\''s'");
    expect(line(r'a$b', windows: false), r"git switch 'a$b'");
    expect(line('@x', windows: true), "git switch '@x'");
    expect(line('a,b', windows: true), "git switch 'a,b'");
  });

  test('only what can take a sign takes it', () {
    DragPlace place(
      PreviewEnd end,
      int sha, {
      bool current = false,
      bool tag = false,
    }) => DragPlace(end: end, sha: _sha(sha), isCurrent: current, isTag: tag);
    final wind = place(_wind, 1);
    final server = place(const PreviewEnd.remote('origin/main'), 2);
    final commit = place(PreviewEnd.commit(_sha(5)), 5);
    expect(dropOn(wind, place(_main, 2)).action, PreviewAction.merge);
    // Only a push changes the server, but a branch can move on top of it.
    expect(dropOn(wind, server).action, PreviewAction.rebase);
    expect(dropOn(server, place(_main, 3)).action, PreviewAction.merge);
    expect(
      dropOn(commit, place(_main, 2, current: true)).action,
      PreviewAction.cherryPick,
    );
    for (final (dragged, on, why) in [
      (wind, place(_main, 1), 'main is on the same commit.'),
      (
        wind,
        place(const PreviewEnd.local('v1'), 2, tag: true),
        'v1 is a tag',
      ),
      (
        server,
        place(const PreviewEnd.remote('origin/next'), 3),
        'origin/next is on the server',
      ),
      (commit, place(_main, 2), 'check out main first'),
    ]) {
      final drop = dropOn(dragged, on);
      expect(drop.action, isNull);
      expect(drop.why, contains(why));
    }
    expect(
      firstPossible(_wind, const PreviewEnd.remote('origin/main')),
      PreviewAction.rebase,
    );
  });
}
