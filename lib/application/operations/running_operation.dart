import 'package:equatable/equatable.dart';
import 'package:gitopen/application/git/git_command.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';

enum OpKind {
  fetch,
  pull,
  push,
  clone,
  commit,
  merge,
  cherryPick,
  stash,
  branch,
  reset,
  other,
}

enum OperationStatus { pending, running, success, failed, cancelled }

class RunningOperation extends Equatable {
  const RunningOperation({
    required this.id,
    required this.kind,
    required this.label,
    required this.startedAt,
    this.repo,
    this.status = OperationStatus.pending,
    this.progress,
    this.phase = '',
    this.stderrTail = const [],
    this.finishedAt,
    this.onCancel,
    this.onRetry,
    this.retryLabel = 'Retry',
    this.errorMessage,
    this.commands = const [],
    this.point,
    this.undone = false,
    this.quiet = false,
  });
  final String id;
  final OpKind kind;
  final String label;
  final RepoLocation? repo;
  final OperationStatus status;
  final double? progress;
  final String phase;
  final List<String> stderrTail;
  final DateTime startedAt;
  final DateTime? finishedAt;

  /// Aborts the underlying work when the user cancels the operation (e.g.
  /// kills the spawned process). Null for operations that can't be cancelled.
  final void Function()? onCancel;

  /// Re-runs the part that failed (typically the view refresh after a git
  /// command that itself succeeded). Null when there is nothing to retry.
  final void Function()? onRetry;

  /// What the button for [onRetry] says.
  final String retryLabel;
  final String? errorMessage;

  /// The git commands it ran, without secrets.
  final List<GitCommand> commands;

  /// The restore point that undoes it.
  final String? point;

  /// Whether it was undone since.
  final bool undone;

  /// Only listed in Activity: what it did is on screen already.
  final bool quiet;

  bool get canUndo =>
      point != null &&
      !undone &&
      repo != null &&
      status != OperationStatus.running &&
      status != OperationStatus.pending;

  /// Whether it took back an action, so undoing it is a redo.
  bool get isUndo => point != null && label.startsWith('Undo ');

  /// What the lists call it.
  String get title => isUndo
      ? 'Undone: ${label.substring('Undo '.length)}'
      : isRedo
      ? 'Done again: ${label.substring('Redo '.length)}'
      : label;

  /// Whether it did again what an undo took back.
  bool get isRedo => point != null && label.startsWith('Redo ');

  RunningOperation copyWith({
    String? label,
    OperationStatus? status,
    double? progress,
    bool unknownProgress = false,
    String? phase,
    List<String>? stderrTail,
    DateTime? finishedAt,
    void Function()? onCancel,
    void Function()? onRetry,
    String? retryLabel,
    String? errorMessage,
    List<GitCommand>? commands,
    String? point,
    bool? undone,
    bool? quiet,
  }) {
    return RunningOperation(
      id: id,
      kind: kind,
      repo: repo,
      startedAt: startedAt,
      label: label ?? this.label,
      status: status ?? this.status,
      progress: unknownProgress ? null : progress ?? this.progress,
      phase: phase ?? this.phase,
      stderrTail: stderrTail ?? this.stderrTail,
      finishedAt: finishedAt ?? this.finishedAt,
      onCancel: onCancel ?? this.onCancel,
      onRetry: onRetry ?? this.onRetry,
      retryLabel: retryLabel ?? this.retryLabel,
      errorMessage: errorMessage ?? this.errorMessage,
      commands: commands ?? this.commands,
      point: point ?? this.point,
      undone: undone ?? this.undone,
      quiet: quiet ?? this.quiet,
    );
  }

  @override
  List<Object?> get props => [
    id,
    status,
    progress,
    phase,
    finishedAt,
    label,
    undone,
    quiet,
  ];
}
