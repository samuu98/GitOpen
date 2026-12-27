import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/operations/running_operation.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';

/// The one surface every action outside a dialog reports to.
///
/// Policy (audit F20/F21): network and long operations already own a progress
/// toast and end on a success toast; short local writes get a success toast
/// only when they can be undone, for its Undo — otherwise the refreshed view is
/// the feedback — and every failure outside a dialog shows git's own message
/// here.
/// Errors raised inside an open dialog stay inline in that dialog.
final actionFeedbackProvider = Provider<ActionFeedback>(ActionFeedback.new);

class ActionFeedback {
  ActionFeedback(this._ref);
  final Ref _ref;

  /// Reports a failed action. [retry] adds a button to the toast, Retry unless
  /// [retryLabel] says otherwise — used for a refresh that failed after the
  /// command itself succeeded. An action the runner has listed already keeps
  /// its entry, with the commands it ran. The toast names [repo] when it is not
  /// the one on screen.
  void showActionFailure(
    String message, {
    String label = 'Action failed',
    RepoLocation? repo,
    void Function()? retry,
    String retryLabel = 'Retry',
  }) {
    final ops = _ref.read(operationsProvider.notifier);
    if (ops.untold(message) case final listed?) {
      ops.tell(listed, error: message, onRetry: retry, retryLabel: retryLabel);
      return;
    }
    final id = ops.start(
      OpKind.other,
      label,
      repo: repo,
      onRetry: retry,
      retryLabel: retryLabel,
    );
    ops.finishFailure(id, message, onRetry: retry);
  }

  /// Confirms a completed action. Reserve it for work the refreshed view does
  /// not already make obvious. [operation] is the entry the runner has listed
  /// it with, whose toast then says [message] and has its Undo.
  void showActionSuccess(
    String message, {
    String? operation,
    RepoLocation? repo,
  }) {
    final ops = _ref.read(operationsProvider.notifier);
    if (operation != null) return ops.tell(operation, label: message);
    ops.finishSuccess(ops.start(OpKind.other, message, repo: repo));
  }
}
