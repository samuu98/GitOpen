import 'package:gitopen/application/git/branch_preview.dart';
import 'package:gitopen/application/git/merge_outcome.dart';

// What the preview card says, apart from how it looks.

String previewTitle(PreviewRequest request) => switch (request.action) {
  PreviewAction.merge => 'Merge into ${request.target.name}',
  PreviewAction.rebase => 'Move on top of ${request.target.name}',
  PreviewAction.cherryPick => 'Copy onto ${request.target.name}',
  PreviewAction.addTo => 'Add to “${request.target.name}”',
};

String previewVerb(PreviewAction action) => switch (action) {
  PreviewAction.merge => 'Merge',
  PreviewAction.rebase => 'Rebase',
  PreviewAction.cherryPick => 'Cherry-pick',
  PreviewAction.addTo => 'Add',
};

/// So that the forecast in the graph is not read as done.
const nothingMovedYet = 'Nothing has moved yet';

String countOf(int count, String thing) =>
    '$count $thing${count == 1 ? '' : 's'}';

/// What changes, in one sentence.
String previewChange(BranchPreview preview) {
  final PreviewRequest(:action, :source, :target, :strategy) = preview.request;
  final commits = countOf(preview.commits, 'commit');
  final kept = preview.mine
      ? 'the ${preview.commits} you made'
      : 'the ${preview.commits} of ${source.name}';
  final rewritten = preview.replayed.length;
  if (preview.ownOptions case final options?
      when preview.result != PreviewResult.upToDate) {
    return '${target.name} has its own merge options ($options): the result of '
        'merging $commits cannot be foreseen';
  }
  return switch (preview.result) {
    null => '',
    PreviewResult.upToDate => switch (action) {
      PreviewAction.merge =>
        '${target.name} already has everything from ${source.name}',
      PreviewAction.rebase =>
        '${source.name} is already on top of ${target.name}',
      PreviewAction.cherryPick ||
      PreviewAction.addTo => '${target.name} already has this change',
    },
    PreviewResult.fastForward when action == PreviewAction.rebase =>
      'Moves ${source.name} forward by $commits, rewrites none',
    PreviewResult.fastForward =>
      'Moves ${target.name} forward by $commits, adds none',
    PreviewResult.staged =>
      'Stages the changes of $commits, without a commit of their own',
    PreviewResult.mergeCommit when strategy == MergeStrategy.noCommit =>
      'Prepares the merge of $commits and leaves the last step to you',
    PreviewResult.mergeCommit => 'Adds 1 commit, keeps $kept',
    PreviewResult.rewritten when rewritten == 0 =>
      '${target.name} already has these changes: ${source.name} moves there',
    PreviewResult.rewritten =>
      'Rewrites ${countOf(rewritten, 'commit')}, '
          '${preview.pushed == 0 ? 'none' : preview.pushed} '
          '${preview.pushed == 0 ? 'pushed yet' : 'already pushed'}',
    PreviewResult.picked =>
      'Adds 1 commit, a copy of “${preview.replayed.single.summary}”',
  };
}

/// What else the person should know before confirming.
List<String> previewNotes(BranchPreview preview) {
  if (!preview.canConfirm) return const [];
  final PreviewRequest(:action, :changed, :source, :target) = preview.request;
  final adds = action == PreviewAction.addTo;
  return [
    if (preview.switches)
      preview.localChanges
          ? 'Switches to ${changed.name} first. You choose what happens to '
                'your uncommitted changes.'
          : 'Switches to ${changed.name} first.',
    if (adds ? preview.tips?.branch == null : changed.isHead)
      preview.result == PreviewResult.staged
          ? 'No branch is checked out.'
          : 'No branch is checked out: what this makes belongs to no branch '
                'until you create one.',
    if (preview.unrelated) _apart(source, target),
    if (preview.pushed > 0)
      'The server keeps the old commits until a force push replaces them.',
    if (preview.merges > 0) _flattened(preview.merges),
    if (preview.dropped > 0 && adds)
      '${countOf(preview.dropped, 'commit')} '
          '${preview.dropped == 1 ? 'goes' : 'go'} away: '
          'what ${preview.dropped == 1 ? 'it changes' : 'they change'} would '
          'be there already.'
    else if (preview.dropped > 0 && preview.replayed.isNotEmpty)
      _left(preview.dropped, target.name),
    if (preview.staying.isNotEmpty) _staying(preview.staying),
    if (preview.moving.isNotEmpty) _moving(preview.moving),
  ];
}

String _staying(List<String> branches) => switch (branches) {
  [final branch] => '$branch does not move: it keeps the old commits.',
  [final a, final b] => '$a and $b do not move: they keep the old commits.',
  [final a, ...final rest] =>
    '$a and ${rest.length} more branches do not move: they keep the old '
        'commits.',
  [] => '',
};

String _moving(List<String> branches) => switch (branches) {
  [final branch] =>
    '$branch moves too: your Git settings take it along (rebase.updateRefs).',
  [final a, final b] =>
    '$a and $b move too: your Git settings take them along '
        '(rebase.updateRefs).',
  [final a, ...final rest] =>
    '$a and ${rest.length} more branches move too: your Git settings take '
        'them along (rebase.updateRefs).',
  [] => '',
};

String _flattened(int merges) =>
    '${countOf(merges, 'merge commit')} ${merges == 1 ? 'goes' : 'go'} away: '
    'the commits ${merges == 1 ? 'it' : 'they'} joined end up on one line.';

String _left(int dropped, String target) =>
    '${countOf(dropped, 'commit')} ${dropped == 1 ? 'is' : 'are'} left out: '
    '$target already has the same ${dropped == 1 ? 'change' : 'changes'}.';

String _apart(PreviewEnd source, PreviewEnd target) =>
    '${source.name} and ${target.name} share no history: every commit is made '
    'again.';

/// The files, as many as fit in a sentence.
String fewOf(List<String> paths) => switch (paths) {
  [final a] => a,
  [final a, final b] => '$a and $b',
  [final a, final b, final c] => '$a, $b and $c',
  [final a, final b, ...final rest] =>
    '$a, $b and ${countOf(rest.length, 'more file')}',
  [] => 'some files',
};

String conflictWords(ConflictsExpected conflicts) {
  final count = conflicts.paths.isEmpty ? 1 : conflicts.paths.length;
  return '${countOf(count, 'conflict')} expected in '
      '${fewOf(conflicts.paths)}';
}

/// Where a rebase stops, or null when there is one step only.
String? conflictPlace(ConflictsExpected conflicts) {
  final at = conflicts.at;
  if (at == null) return null;
  return switch (conflicts.later) {
    0 => 'At “${at.summary}”.',
    1 =>
      'At “${at.summary}”. The commit after it is not known until you '
          'solve it.',
    final later =>
      'At “${at.summary}”. The $later commits after it are not known until '
          'you solve it.',
  };
}

/// What was done, for the message at the end.
String doneWords(BranchPreview preview) {
  final PreviewRequest(:action, :source, :target, :strategy) = preview.request;
  final commits = countOf(preview.commits, 'commit');
  if (preview.ownOptions case final options?) {
    return 'Ran the merge of ${source.name} with the options of '
        '${target.name} ($options)';
  }
  return switch (preview.result!) {
    PreviewResult.fastForward =>
      'Moved ${preview.request.changed.name} forward by $commits',
    PreviewResult.staged => 'Staged the changes of ${source.name}',
    PreviewResult.mergeCommit when strategy == MergeStrategy.noCommit =>
      'Merge of ${source.name} prepared: commit to finish it',
    PreviewResult.mergeCommit => 'Merged ${source.name} into ${target.name}',
    PreviewResult.rewritten when action == PreviewAction.addTo =>
      'Added to “${target.name}”',
    PreviewResult.rewritten when preview.replayed.isEmpty =>
      'Moved ${source.name} to ${target.name}',
    PreviewResult.rewritten =>
      'Moved ${countOf(preview.replayed.length, 'commit')} on top of '
          '${target.name}',
    PreviewResult.picked =>
      'Copied “${preview.replayed.single.summary}” onto ${target.name}',
    PreviewResult.upToDate => previewChange(preview),
  };
}

final _plain = RegExp(r'^[\w@%+=:./-]+$');

/// A git command to paste in the person's shell: PowerShell on Windows, a
/// POSIX shell elsewhere.
String commandLine(List<String> args, {required bool windows}) => [
  'git',
  for (final arg in args)
    if (_plain.hasMatch(arg) && !(windows && arg.startsWith('@')))
      arg
    else
      "'${arg.replaceAll("'", windows ? "''" : r"'\''")}'",
].join(' ');
