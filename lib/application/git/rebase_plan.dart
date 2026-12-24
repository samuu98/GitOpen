import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';

/// Pre-flight check for an interactive-rebase plan (entries OLDEST-FIRST).
/// Returns a user-facing error, or `null` when the plan can run.
String? validateRebasePlan(List<RebaseTodoEntry> plan) {
  final kept = plan.where((p) => p.action != RebaseTodoAction.drop).toList();
  if (kept.isEmpty) return 'The plan must keep at least one commit.';
  if (_folds(kept.first)) {
    return 'The first kept commit cannot fold (squash/fixup) — there is no '
        'previous commit to fold into.';
  }
  for (final group in _groups(plan)) {
    if (group.map(_typed).nonNulls.toSet().length > 1) {
      return 'Commits that fold together become one commit: type only one '
          'message for them.';
    }
  }
  return null;
}

/// A message the user typed, and the commits git has folded, or is folding,
/// when it asks for that message. Without [folds] it rewords [commit].
final class PlannedMessage {
  const PlannedMessage(this.commit, this.text, {this.folds = const []});
  final CommitSha commit;
  final String text;
  final List<CommitSha> folds;
}

/// The messages typed in [plan] (entries OLDEST-FIRST), one for each stop.
List<PlannedMessage> plannedMessages(List<RebaseTodoEntry> plan) {
  final messages = <PlannedMessage>[];
  for (final group in _groups(plan)) {
    final folds = [
      for (final entry in group)
        if (_folds(entry)) entry.sha,
    ];
    if (_typed(group.first) case final text?) {
      messages.add(PlannedMessage(group.first.sha, text));
    }
    for (final entry in group.skip(1)) {
      if (_typed(entry) case final text?) {
        messages.add(PlannedMessage(entry.sha, text, folds: folds));
        break;
      }
    }
  }
  return messages;
}

/// The messages typed in [plan], as they are given back when it does not run.
List<UnappliedMessage> typedMessages(List<RebaseTodoEntry> plan) => [
  for (final PlannedMessage(:commit, :text) in plannedMessages(plan))
    UnappliedMessage(commit, text),
];

bool _folds(RebaseTodoEntry entry) =>
    entry.action == RebaseTodoAction.squash ||
    entry.action == RebaseTodoAction.fixup;

String? _typed(RebaseTodoEntry entry) =>
    entry.action == RebaseTodoAction.reword ||
        entry.action == RebaseTodoAction.squash
    ? entry.message
    : null;

/// The entries that become one commit each. A drop does not end a group: git
/// looks past it for the next commit to fold.
List<List<RebaseTodoEntry>> _groups(List<RebaseTodoEntry> plan) {
  final groups = <List<RebaseTodoEntry>>[];
  for (final entry in plan) {
    if (entry.action == RebaseTodoAction.drop) continue;
    if (_folds(entry) && groups.isNotEmpty) {
      groups.last.add(entry);
    } else {
      groups.add([entry]);
    }
  }
  return groups;
}
