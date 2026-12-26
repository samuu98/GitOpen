import 'package:flutter_riverpod/legacy.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';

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
}

/// The hidden refs of one repository, for as long as the app runs: names such
/// as `refs/heads/main` are the same in many.
final hiddenRefsProvider =
    StateNotifierProvider.family<HiddenRefsNotifier, Set<String>, RepoId>(
      (ref, repo) => HiddenRefsNotifier(),
    );
