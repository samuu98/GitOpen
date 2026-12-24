import 'dart:async';
import 'dart:math';

import 'package:flutter_riverpod/legacy.dart';
import 'package:gitopen/application/auth/git_url.dart';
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
  static const _stderrMax = 50;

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
          final message? => redactSecrets(message),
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
    void Function()? onUndo,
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
      onUndo: onUndo,
    );
    state = [op, ...state];
    unawaited(_log.upsert(op));
    return id;
  }

  /// A null [fraction] says that how much of [phase] is done is not known.
  void updateProgress(String id, double? fraction, String phase) {
    _update(
      id,
      (op) => op.copyWith(
        progress: fraction,
        unknownProgress: fraction == null,
        phase: redactSecrets(phase),
      ),
    );
  }

  void appendStderr(String id, String line) {
    _update(id, (op) {
      final next = [...op.stderrTail, redactSecrets(line)];
      if (next.length > _stderrMax) next.removeAt(0);
      return op.copyWith(stderrTail: next);
    });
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

  void finishFailure(String id, String message, {void Function()? onRetry}) {
    _update(
      id,
      (op) => op.copyWith(
        status: OperationStatus.failed,
        finishedAt: DateTime.now(),
        errorMessage: redactSecrets(message),
        onRetry: onRetry,
      ),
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
    state = state
        .where(
          (o) =>
              o.status == OperationStatus.running ||
              o.status == OperationStatus.pending,
        )
        .toList();
    await _log.clearCompleted();
  }

  void _update(String id, RunningOperation Function(RunningOperation) f) {
    state = state.map((o) => o.id == id ? f(o) : o).toList();
    final updated = state.firstWhere(
      (o) => o.id == id,
      orElse: () => throw StateError('no op $id'),
    );
    unawaited(_log.upsert(updated));
  }

  String _id() =>
      '${DateTime.now().microsecondsSinceEpoch}_'
      '${Random().nextInt(1 << 32).toRadixString(16)}';
}
