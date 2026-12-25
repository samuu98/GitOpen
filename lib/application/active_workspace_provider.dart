import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';

final activeWorkspaceIdProvider = StateProvider<RepoId?>((_) => null);

/// How many times the person asked for a repository.
final _askedProvider = StateProvider<int>((_) => 0);

/// Notes that the person asked for a repository. The result says whether it is
/// still what they wait for: a slow folder must not take over the window from
/// one asked for, or shown, after it.
bool Function() askForRepository(ProviderContainer container) {
  final asked = container.read(_askedProvider.notifier);
  final active = container.read(activeWorkspaceIdProvider.notifier);
  final turn = ++asked.state;
  final before = active.state;
  return () => asked.state == turn && active.state == before;
}

final selectedCommitShaProvider = StateProvider<CommitSha?>((_) => null);

/// The commit open under its row in the History of a repository, if any.
final openedCommitProvider = StateProvider.family<CommitSha?, RepoId>(
  (_, _) => null,
);

/// Incrementing counter — CommitCompose watches this and triggers a commit
/// whenever the value changes (i.e. on each Ctrl+Enter key event).
final triggerCommitProvider = StateProvider<int>((_) => 0);

/// Like [triggerCommitProvider] but the commit is followed by a push on
/// success. Driven by the Commit button's caret menu and the Ctrl+Shift+Enter
/// `commitAndPush` keybinding.
final triggerCommitAndPushProvider = StateProvider<int>((_) => 0);

/// Path of the file the diff of the opened commit should reveal (scroll to +
/// expand). Set by the list of files beside it; the diff consumes it then
/// resets it to null.
final revealFilePathProvider = StateProvider<String?>((_) => null);
