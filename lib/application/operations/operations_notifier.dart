import 'dart:async';
import 'dart:math';

import 'package:flutter_riverpod/legacy.dart';
import 'package:gitopen/application/auth/git_url.dart';
import 'package:gitopen/application/error_sentence.dart';
import 'package:gitopen/application/operations/action_record.dart';
import 'package:gitopen/application/operations/activity_log_store.dart';
import 'package:gitopen/application/operations/running_operation.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';

/// Every label, phase and message is redacted here, before it is shown or
/// stored: git and the user may put credentials in a URL.
class OperationsNotifier extends StateNotifier<List<RunningOperation>> {
  OperationsNotifier(this._log) : super(const []) {
    unawaited(_hydrate());
  }
  final ActivityLogStore _log;

  /// Finished ones the user cleared from the list, which can still be undone.
  List<RunningOperation> _cleared = const [];

  /// The ones of the times the app ran before.
  Set<String> _earlier = const {};

  Future<void> _hydrate() async {
    final recent = await _log.recent();
    if (!mounted) return;
    // Any "running" row from a previous session is stale — mark failed.
    final cleaned = recent.map((stored) {
      // Labels saved by earlier versions may still hold a credential.
      final label = redactSecrets(stored.label);
      final op = stored.copyWith(
        label: label,
        errorMessage: switch (stored.errorMessage) {
          // They wrote the class of the error too.
          final message? => redactSecrets(errorWords(message)),
          null => null,
        },
      );
      if (op.status == OperationStatus.running ||
          op.status == OperationStatus.pending) {
        final interrupted = op.copyWith(
          status: OperationStatus.failed,
          errorMessage: 'Interrupted by app close',
          finishedAt: DateTime.now(),
        );
        unawaited(_log.upsert(interrupted));
        return interrupted;
      }
      if (label != stored.label || op.errorMessage != stored.errorMessage) {
        unawaited(_log.upsert(op));
      }
      return op;
    }).toList();
    _earlier = {for (final op in cleaned) op.id};
    // An operation can start while the asynchronous read above is in flight.
    // Keep those live entries and merge history behind them instead of
    // replacing state (which would make finishSuccess/finishFailure lose the
    // operation they are completing).
    final liveIds = state.map((op) => op.id).toSet();
    state = [...state, ...cleaned.where((op) => !liveIds.contains(op.id))];
  }

  String start(
    OpKind kind,
    String label, {
    RepoLocation? repo,
    void Function()? onCancel,
    void Function()? onRetry,
    String retryLabel = 'Retry',
  }) {
    final id = _id();
    final op = RunningOperation(
      id: id,
      kind: kind,
      label: redactSecrets(label),
      repo: repo,
      status: OperationStatus.running,
      startedAt: DateTime.now(),
      onCancel: onCancel,
      onRetry: onRetry,
      retryLabel: retryLabel,
    );
    state = [op, ...state];
    unawaited(_log.upsert(op));
    return id;
  }

  /// Lists an action that has ended, with what [record] holds of it. A null
  /// [error] says that it succeeded. A [quiet] one shows no toast.
  String add(
    String label,
    ActionRecord record, {
    required RepoLocation repo,
    required DateTime startedAt,
    required bool quiet,
    String? error,
  }) {
    final op = RunningOperation(
      id: _id(),
      kind: OpKind.other,
      label: redactSecrets(label),
      repo: repo,
      status: error == null ? OperationStatus.success : OperationStatus.failed,
      startedAt: startedAt,
      finishedAt: DateTime.now(),
      commands: record.commands,
      point: record.point,
      quiet: quiet,
    ).saying(error);
    state = [op, ...state];
    unawaited(_log.upsert(op));
    return op.id;
  }

  /// Gives the operation [id] what [record] holds of the action it was for.
  void attach(String id, ActionRecord record) => _update(
    id,
    (op) => op.copyWith(commands: record.commands, point: record.point),
  );

  /// Shows the toast of the finished operation [id], with [label] or, when it
  /// failed, with [error] in words for the user.
  void tell(
    String id, {
    String? label,
    String? error,
    void Function()? onRetry,
    String? retryLabel,
  }) => _update(
    id,
    (op) => op
        .copyWith(
          label: label == null ? null : redactSecrets(label),
          onRetry: onRetry,
          retryLabel: retryLabel,
          quiet: false,
        )
        .saying(error),
  );

  /// Takes away the toast of the finished operation [id].
  void hush(String id) => _update(id, (op) => op.copyWith(quiet: true));

  /// The failure listed last, when it is the one [message] tells about and
  /// nothing has told it yet.
  String? untold(String message) => switch (state.firstOrNull) {
    RunningOperation(
      :final id,
      status: OperationStatus.failed,
      quiet: true,
      :final errorMessage?,
    )
        when errorMessage.isNotEmpty &&
            (redactSecrets(message).contains(errorMessage) ||
                remoteTroubleIn(message) == errorMessage) =>
      id,
    _ => null,
  };

  /// The operation the undo of [id] took back.
  void markUndone(String id) {
    _cleared = [
      for (final op in _cleared) op.id == id ? op.copyWith(undone: true) : op,
    ];
    if (state.any((op) => op.id == id)) {
      _update(id, (op) => op.copyWith(undone: true));
    }
  }

  Iterable<RunningOperation> _inRepo(RepoLocation repo) => [
    ...state,
    ..._cleared,
  ].where((op) => op.repo?.id == repo.id);

  /// The latest action in [repo] that can be undone.
  RunningOperation? undoable(RepoLocation repo) =>
      _inRepo(repo).where((op) => op.canUndo && !op.isUndo).firstOrNull;

  /// The latest undo in [repo] that can be taken back: none after a new action.
  RunningOperation? redoable(RepoLocation repo) {
    for (final op in _inRepo(repo)) {
      if (op.point == null || op.isRedo) continue;
      if (!op.isUndo) return null;
      if (op.canUndo) return op;
    }
    return null;
  }

  /// Whether something was done in the repository of [op] after it that an
  /// undo of [op] does not take back, or can have been: the app was closed.
  bool isFollowed(RunningOperation op) =>
      _earlier.contains(op.id) ||
      _inRepo(op.repo!)
          .takeWhile((other) => other.id != op.id)
          .any(
            (other) =>
                other.kind != OpKind.fetch &&
                other.status == OperationStatus.success &&
                other.commands.isNotEmpty &&
                !other.undone &&
                !other.isUndo,
          );

  /// A null [fraction] says that how much of [phase] is done is not known.
  /// Neither is stored, so a step costs no write.
  void updateProgress(String id, double? fraction, String phase) {
    _change(
      id,
      (op) => op.copyWith(
        progress: fraction,
        unknownProgress: fraction == null,
        phase: redactSecrets(phase),
      ),
    );
  }

  void finishSuccess(String id) {
    _update(
      id,
      (op) => op.copyWith(
        status: OperationStatus.success,
        finishedAt: DateTime.now(),
      ),
    );
  }

  /// A [quiet] one shows no toast: something else on screen tells it.
  void finishFailure(
    String id,
    String message, {
    String? folder,
    void Function()? onRetry,
    bool quiet = false,
  }) {
    _update(
      id,
      (op) => op
          .copyWith(
            label: folder == null
                ? null
                : '${op.label} · ${redactSecrets(folder)}',
            status: OperationStatus.failed,
            finishedAt: DateTime.now(),
            onRetry: onRetry,
            quiet: quiet,
          )
          .saying(errorWords(message)),
    );
  }

  void cancel(String id) {
    final op = state.firstWhere(
      (o) => o.id == id,
      orElse: () => throw StateError('no op $id'),
    );
    if (op.status != OperationStatus.running) return;
    op.onCancel?.call();
    _update(
      id,
      (o) => o.copyWith(
        status: OperationStatus.cancelled,
        finishedAt: DateTime.now(),
      ),
    );
  }

  Future<void> clearCompleted() async {
    _cleared = [...state.where((op) => op.point != null), ..._cleared];
    state = state
        .where(
          (o) =>
              o.status == OperationStatus.running ||
              o.status == OperationStatus.pending,
        )
        .toList();
    await _log.clearCompleted();
  }

  void _update(String id, RunningOperation Function(RunningOperation) f) =>
      unawaited(_log.upsert(_change(id, f)));

  /// Changes the operation [id] on screen only.
  RunningOperation _change(
    String id,
    RunningOperation Function(RunningOperation) f,
  ) {
    state = state.map((o) => o.id == id ? f(o) : o).toList();
    return state.firstWhere(
      (o) => o.id == id,
      orElse: () => throw StateError('no op $id'),
    );
  }

  String _id() =>
      '${DateTime.now().microsecondsSinceEpoch}_'
      '${Random().nextInt(1 << 32).toRadixString(16)}';
}

extension on RunningOperation {
  /// With [error] as what went wrong. Where a sentence takes the place of what
  /// git said, that goes under it in Activity.
  RunningOperation saying(String? error) {
    if (error == null) return this;
    final words = redactSecrets(error);
    final sentence = remoteTroubleIn(words);
    if (sentence == null) return copyWith(errorMessage: words);
    final said = words.trim().split('\n');
    return copyWith(
      errorMessage: sentence,
      stderrTail: [
        ...stderrTail,
        if (!stderrTail.join('\n').contains(said.join('\n'))) ...said,
      ],
    );
  }
}
