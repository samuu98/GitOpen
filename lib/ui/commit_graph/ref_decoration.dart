import 'package:gitopen/ui/commit_graph/stack_mark.dart';

/// Pre-computed decoration for a single ref pill in the commit row.
///
/// When a local branch and one (or more) of its remote-tracking branches
/// resolve to the same commit, they are merged into a single decoration
/// with [syncedRemotes] listing the remote-side names. The pill widget
/// uses that to render the local name + a sync indicator + the remote
/// host(s) rather than two stacked pills.
class RefDecoration {
  const RefDecoration({
    required this.name,
    required this.isRemote,
    required this.isTag,
    required this.isCurrent,
    this.syncedRemotes = const [],
    this.stack,
    this.isForecast = false,
  });
  final String name;
  final bool isRemote;
  final bool isTag;
  final bool isCurrent;
  final List<String> syncedRemotes;

  /// Its place on the branch it stands on, if any.
  final StackMark? stack;

  /// Where the branch would go: a preview draws it, and it is not there.
  final bool isForecast;

  bool get isSynced => syncedRemotes.isNotEmpty;

  bool get isBranchHere => !isRemote && !isTag && !isForecast;

  /// Whether this is the local branch [name].
  bool isLocal(String name) => isBranchHere && this.name == name;

  RefDecoration on(StackMark? stack) => RefDecoration(
    name: name,
    isRemote: isRemote,
    isTag: isTag,
    isCurrent: isCurrent,
    syncedRemotes: syncedRemotes,
    stack: stack,
    isForecast: isForecast,
  );
}

/// The order of the signs of a commit: the current branch, then the other
/// local ones, then tags, then the ones on the server.
int compareDecorations(RefDecoration a, RefDecoration b) {
  int rank(RefDecoration r) {
    if (r.isCurrent) return 0;
    if (!r.isRemote && !r.isTag) return 1;
    if (r.isTag) return 2;
    return 3;
  }

  final cmp = rank(a).compareTo(rank(b));
  return cmp != 0 ? cmp : a.name.compareTo(b.name);
}
