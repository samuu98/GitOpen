import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/application/git/repo_state_provider.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/workspaces/repo_glance.dart';
import 'package:gitopen/application/workspaces/repo_groups.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/repositories/fetch_all.dart';

/// Whether the repositories with something to do come first, for this session.
final toDoFirstProvider = StateProvider<bool>((_) => false);

/// Kept for the session, so the queue bounds the reads of every visit.
final _readRepositoriesProvider = Provider<ReadRepositories>(
  (ref) => ReadRepositories(ref.watch(repoGlanceReaderProvider)),
);

/// The last glances, shown on the next visit until each is read again.
final _knownGlancesProvider = Provider<Map<RepoId, RepoGlance>>((_) => {});

typedef GlancesState = ({
  Map<RepoId, RepoGlance> glances,

  /// The repositories being read, or waiting for it.
  Set<RepoId> pending,
});

/// What the page knows of each repository. The reads stop when it is left.
final repositoryGlancesProvider =
    NotifierProvider.autoDispose<RepositoryGlances, GlancesState>(
      RepositoryGlances.new,
    );

/// The open repository and what the refresh of the app reloads of it.
final _openRepositoryProvider =
    Provider.autoDispose<
      ({RepoLocation repo, List<AsyncValue<Object?>> facts})?
    >(
      (ref) {
        final id = ref.watch(activeWorkspaceIdProvider);
        for (final workspace in ref.watch(workspaceManagerProvider)) {
          final repo = workspace.location;
          if (repo.id != id) continue;
          return (
            repo: repo,
            facts: [
              ref.watch(repoStatusProvider(repo)),
              ref.watch(localBranchesProvider(repo)),
              ref.watch(repoStateProvider(repo)),
            ],
          );
        }
        return null;
      },
    );

class RepositoryGlances extends Notifier<GlancesState> {
  final Set<StreamSubscription<RepoGlance>> _reading = {};

  /// Moved while they were being read, so what was read may be old.
  final Set<RepoId> _again = {};

  List<RepoLocation> get _repos => [
    for (final group in groupsOf(ref.read(repoOrganizerProvider)))
      ...group.repos,
  ];

  @override
  GlancesState build() {
    final known = ref.watch(_knownGlancesProvider);
    ref
      ..onDispose(() {
        for (final reading in _reading) {
          unawaited(reading.cancel());
        }
        _reading.clear();
        _again.clear();
      })
      ..listen(repoOrganizerProvider, (_, _) {
        read([
          for (final repo in _repos)
            if (!state.glances.containsKey(repo.id) &&
                !state.pending.contains(repo.id))
              repo,
        ]);
      })
      ..listen(_openRepositoryProvider, (before, now) {
        if (now == null || before?.repo != now.repo) return;
        if (now.facts.any((fact) => fact.isLoading)) return;
        read([now.repo]);
      })
      ..listen(fetchAllProvider, (before, now) {
        read([
          for (final repo in _repos)
            if (before?.rows[repo.id] is FetchRunning &&
                now.rows[repo.id] is! FetchRunning)
              repo,
        ]);
      });
    final repos = _repos;
    _listenTo(repos);
    return (
      glances: {
        for (final repo in repos) repo.id: ?known[repo.id],
      },
      pending: {for (final repo in repos) repo.id},
    );
  }

  void readAll() => read(_repos);

  void read(List<RepoLocation> repos) {
    final idle = [
      for (final repo in repos)
        if (!state.pending.contains(repo.id)) repo,
    ];
    _again.addAll([
      for (final repo in repos)
        if (state.pending.contains(repo.id)) repo.id,
    ]);
    if (idle.isEmpty) return;
    state = (
      glances: state.glances,
      pending: {...state.pending, for (final repo in idle) repo.id},
    );
    _listenTo(idle);
  }

  void _listenTo(List<RepoLocation> repos) {
    late final StreamSubscription<RepoGlance> reading;
    reading = ref
        .read(_readRepositoriesProvider)(repos)
        .listen(_take, onDone: () => _reading.remove(reading));
    _reading.add(reading);
  }

  void _take(RepoGlance glance) {
    final id = glance.repo.id;
    ref.read(_knownGlancesProvider)[id] = glance;
    state = (
      glances: {...state.glances, id: glance},
      pending: {...state.pending}..remove(id),
    );
    if (_again.remove(id)) read([glance.repo]);
  }
}
