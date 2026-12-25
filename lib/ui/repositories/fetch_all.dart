import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/application/auth/auth_profile.dart';
import 'package:gitopen/application/error_sentence.dart';
import 'package:gitopen/application/git/auth_failure_classifier.dart';
import 'package:gitopen/application/git/git_action_ports.dart';
import 'package:gitopen/application/git/git_actions_service.dart';
import 'package:gitopen/application/operations/running_operation.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/workspaces/bounded_queue.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/git/action_runner.dart';

/// Where the fetch of one repository is.
sealed class RowFetch {
  const RowFetch();
}

final class FetchWaiting extends RowFetch {
  const FetchWaiting();
}

final class FetchRunning extends RowFetch {
  const FetchRunning([this.phase = '', this.fraction]);
  final String phase;
  final double? fraction;
}

final class FetchFailed extends RowFetch {
  const FetchFailed(this.reason, this.detail);

  /// In a few words.
  final String reason;

  /// Everything git said, or what to do.
  final String detail;
}

/// Skipped: it has nowhere to fetch from.
final class FetchWithoutRemote extends RowFetch {
  const FetchWithoutRemote();
}

@immutable
final class FetchAllState {
  const FetchAllState({
    this.rows = const {},
    this.total = 0,
    this.done = 0,
    this.succeeded = false,
  });

  /// Nothing for a repository that was fetched, or never asked for.
  final Map<RepoId, RowFetch> rows;

  /// How many this run fetches, and how many of them ended.
  final int total;
  final int done;

  /// Whether the last run ended with no failure.
  final bool succeeded;

  bool get isRunning => done < total;
}

final fetchAllProvider = NotifierProvider<FetchAll, FetchAllState>(
  FetchAll.new,
);

/// Fetches many repositories, three at a time. Each goes through the fetch of
/// one repository, with the account it would use, but nothing asks anything.
/// It goes on when its page is left.
class FetchAll extends Notifier<FetchAllState> {
  final BoundedQueue _queue = BoundedQueue(3);

  /// Stops the fetches running now, by repository.
  final Map<RepoId, Completer<void>> _stops = {};

  /// The fetches that did not end yet, stopped ones too.
  final Map<RepoId, Future<void>> _ending = {};

  /// Moves on with every stop, so what was asked before it does nothing more.
  int _run = 0;

  @override
  FetchAllState build() => const FetchAllState();

  void fetch(List<RepoLocation> repos) {
    final idle = [
      for (final repo in repos)
        if (state.rows[repo.id]
            case null || FetchFailed() || FetchWithoutRemote())
          repo,
    ];
    if (idle.isEmpty) return;
    final running = state.isRunning;
    state = FetchAllState(
      rows: {
        ...state.rows,
        for (final repo in idle) repo.id: const FetchWaiting(),
      },
      total: idle.length + (running ? state.total : 0),
      done: running ? state.done : 0,
    );
    final run = _run;
    for (final repo in idle) {
      _queue.add(() async {
        // Stopped, and asked for again before git was gone.
        await _ending[repo.id];
        if (run != _run) return;
        final ending = _ending[repo.id] = _fetch(repo, run);
        await ending;
        unawaited(_ending.remove(repo.id));
      });
    }
  }

  /// Stops the fetches running and forgets the ones waiting.
  void stop() {
    _run++;
    state = FetchAllState(
      rows: {
        for (final MapEntry(:key, :value) in state.rows.entries)
          if (value is FetchFailed || value is FetchWithoutRemote) key: value,
      },
    );
    for (final stop in _stops.values) {
      stop.complete();
    }
    _stops.clear();
  }

  Future<void> _fetch(RepoLocation repo, int run) async {
    // The key of its own Fetch: the two never run at once.
    final key = '${repo.id.value}/fetch';
    if (ref.read(busyProvider).isRunning(key)) return _end(repo, run, null);
    final busy = ref.read(busyProvider.notifier)..begin(key);
    RowFetch? end;
    try {
      end = await _outcomeOf(repo, run);
    } on Object catch (error) {
      final said = ref.read(gitErrorTextProvider)(error);
      end = FetchFailed(fetchFailureInWords(said), said.trim());
    } finally {
      busy.end(key);
    }
    if (end == null && ref.read(activeWorkspaceIdProvider) == repo.id) {
      // Not the graph: it reloads with the rest, but waiting for it would never
      // end while its view is not shown.
      unawaited(
        ref.read(actionRunnerProvider).refreshOnly(repo, const {
          RefreshScope.status,
          RefreshScope.branches,
          RefreshScope.sidebar,
          RefreshScope.repoState,
        }),
      );
    }
    _end(repo, run, end);
  }

  /// Null when the fetch ended well, or was stopped.
  Future<RowFetch?> _outcomeOf(RepoLocation repo, int run) async {
    _show(repo, run, const FetchRunning());
    if (!await ref.read(repoGlanceReaderProvider).hasRemote(repo)) {
      return const FetchWithoutRemote();
    }
    if (run != _run) return null;
    final stop = _stops[repo.id] = Completer<void>();
    final row = _Row((now) => _show(repo, run, now));
    try {
      final result = await ref
          .read(unattendedGitActionsProvider)(stop.future)
          .fetch(repo, prompt: row, progress: row);
      if (result.outcome == ActionOutcome.success || run != _run) return null;
      return row.failed ?? const FetchFailed('Fetch failed', '');
    } finally {
      _stops.remove(repo.id);
    }
  }

  void _show(RepoLocation repo, int run, RowFetch now) {
    if (run != _run) return;
    state = FetchAllState(
      rows: {...state.rows, repo.id: now},
      total: state.total,
      done: state.done,
    );
  }

  void _end(RepoLocation repo, int run, RowFetch? end) {
    if (run != _run) return;
    final rows = {...state.rows}..remove(repo.id);
    if (end != null) rows[repo.id] = end;
    final done = state.done + 1;
    state = FetchAllState(
      rows: rows,
      total: state.total,
      done: done,
      succeeded:
          done == state.total && !rows.values.any((row) => row is FetchFailed),
    );
  }
}

/// Carries one fetch to its row, and answers that nobody can sign in.
class _Row implements ProgressSink, AuthPrompt {
  _Row(this.onProgress);

  final void Function(FetchRunning now) onProgress;
  FetchFailed? failed;

  @override
  String start(
    OpKind kind,
    String label, {
    RepoLocation? repo,
    void Function()? onCancel,
  }) => label;

  @override
  void progress(String id, double? fraction, String phase) =>
      onProgress(FetchRunning(phase, fraction));

  @override
  void success(String id) {}

  @override
  void failure(String id, String message) =>
      failed = FetchFailed(fetchFailureInWords(message), message);

  @override
  Future<AuthProfile?> forAccount(
    RepoLocation repo,
    AuthFailureReason reason, {
    required String? host,
  }) async {
    failed = FetchFailed(
      switch (reason) {
        AuthFailureReason.authRequired => 'Sign in needed',
        AuthFailureReason.wrongAccount => 'Not found with this account',
      },
      'Open the repository and fetch it there to choose an account.',
    );
    return null;
  }
}

/// The sentence for what went wrong, or the line in which git says it, without
/// its prefix and the address, which the reason follows.
String fetchFailureInWords(String message) {
  if (remoteTroubleIn(message) case final sentence?) return sentence;
  final lines = [
    for (final line in message.split('\n'))
      if (line.trim().isNotEmpty) line.trim(),
  ];
  for (final line in lines) {
    final reason = RegExp(r'(?:^|: )(?:fatal|error): (.+)$').firstMatch(line);
    if (reason != null) {
      return reason[1]!.replaceFirst(RegExp("^unable to access '[^']*': "), '');
    }
  }
  return lines.lastOrNull ?? 'Git did not say why';
}
