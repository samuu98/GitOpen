import 'package:flutter_riverpod/legacy.dart';
import 'package:gitopen/domain/refs/branch.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';

/// A remote's HEAD is an alias, not a second way to see a hidden tip.
List<Branch> visibleBranches(List<Branch> branches, Set<String> hidden) {
  if (hidden.isEmpty) return branches;
  final hiddenTips = {
    for (final b in branches)
      if (b.isRemote && hidden.contains(b.fullName) && b.tipSha != null)
        (b.name.split('/').first, b.tipSha),
  };
  return [
    for (final b in branches)
      if (!hidden.contains(b.fullName) &&
          !(b.isRemote &&
              b.name.substring(b.name.indexOf('/') + 1) == 'HEAD' &&
              hiddenTips.contains((b.name.split('/').first, b.tipSha))))
        b,
  ];
}

/// Set of `Branch.fullName` values that are CURRENTLY HIDDEN.
/// We invert (track hidden, not visible) so that fresh repos default to
/// "everything visible" without needing to pre-populate.
class HiddenRefsNotifier extends StateNotifier<Set<String>> {
  HiddenRefsNotifier() : super(<String>{});

  void toggle(String fullName) {
    final next = Set<String>.from(state);
    if (!next.add(fullName)) next.remove(fullName);
    state = next;
  }

  void hide(Iterable<Branch> branches, List<Branch> all) {
    final locals = {
      for (final b in branches)
        if (!b.isRemote) b.name,
    };
    state = {
      ...state,
      for (final b in branches) b.fullName,
      for (final b in all)
        if (b.isRemote &&
            locals.contains(b.name.substring(b.name.indexOf('/') + 1)))
          b.fullName,
    };
  }

  void showOnly(String prefix, List<Branch> all) {
    state = {
      for (final b in all)
        if (!b.fullName.startsWith(prefix)) b.fullName,
    };
  }

  void showAll() => state = {};
}

/// The hidden refs of one repository, for as long as the app runs: names such
/// as `refs/heads/main` are the same in many.
final hiddenRefsProvider =
    StateNotifierProvider.family<HiddenRefsNotifier, Set<String>, RepoId>(
      (ref, repo) => HiddenRefsNotifier(),
    );
