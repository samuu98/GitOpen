import 'package:collection/collection.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/application/operations/busy_notifier.dart';
import 'package:gitopen/application/operations/running_operation.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';

/// Time to read a finished notice before it moves to Activity alone.
const noticeDuration = Duration(seconds: 10);

/// The buttons of the bar that show the network operations they start. A fetch
/// is in the menu of Pull, so Pull shows it.
enum SyncButton {
  pull({OpKind.fetch, OpKind.pull}),
  push({OpKind.push});

  const SyncButton(this.kinds);
  final Set<OpKind> kinds;
}

/// The kinds of action, as `GitActionsController` begins their keys, that a
/// button of the bar shows.
const _syncActions = {
  'fetch': OpKind.fetch,
  'pull': OpKind.pull,
  'push': OpKind.push,
  'push-tag': OpKind.push,
};

/// What follows the repository in the key of a pending action.
String? _actionOf(String key) {
  final slash = key.indexOf('/');
  return slash < 0 ? null : key.substring(slash + 1);
}

OpKind? _kindOf(String? action) => _syncActions[action?.split(':').first];

/// Whether a pending action is one the bar shows, by its [key].
bool isSyncAction(String key) => _kindOf(_actionOf(key)) != null;

/// The action of the user that [op] is part of, such as "push:origin/main".
/// Null for the ones the bar does not show, a fetch that started by itself
/// among them.
String? syncActionOf(RunningOperation op, BusyState busy) {
  final repo = op.repo;
  if (repo == null) return null;
  for (final pending in busy.actions.reversed) {
    final action = _actionOf(pending.key);
    if (pending.running &&
        pending.key.startsWith('${repo.id.value}/') &&
        _kindOf(action) == op.kind) {
      return action;
    }
  }
  return null;
}

/// One operation in its button.
typedef SyncOperation = ({
  RunningOperation operation,

  /// What the user asked for: see [syncActionOf].
  String action,

  /// The operation is over, or was stopped, and the views are catching up.
  bool settling,
});

typedef SyncState = ({
  Map<SyncButton, SyncOperation> buttons,

  /// The operations whose story the buttons tell, so nothing else repeats it.
  Set<String> told,
});

/// What Pull and Push of the open repository show.
final syncOperationsProvider = NotifierProvider<SyncOperations, SyncState>(
  SyncOperations.new,
);

class SyncOperations extends Notifier<SyncState> {
  RepoId? _repo;

  /// The actions of the operations seen running in the bar, by operation.
  final Map<String, String> _actions = {};
  final Set<String> _dismissed = {};

  @override
  SyncState build() {
    final repo = ref.watch(activeWorkspaceIdProvider);
    final operations = ref.watch(operationsProvider);
    final busy = ref.watch(busyProvider);
    if (repo != _repo) {
      _repo = repo;
      // What still runs in the repository just left is told by the toast.
      for (final op in operations) {
        if (op.status == OperationStatus.running) _actions.remove(op.id);
      }
    }
    final here = operations.where((op) => op.repo?.id == repo).toList();
    for (final op in here) {
      if (op.status != OperationStatus.running) continue;
      final action = syncActionOf(op, busy);
      if (action != null) _actions[op.id] = action;
    }
    return (
      buttons: {
        for (final button in SyncButton.values)
          button: ?_shownBy(button, here, busy),
      },
      told: {..._actions.keys},
    );
  }

  SyncOperation? _shownBy(
    SyncButton button,
    List<RunningOperation> operations,
    BusyState busy,
  ) {
    // The newest comes first.
    final known = operations.where(
      (op) => button.kinds.contains(op.kind) && _actions.containsKey(op.id),
    );
    final op =
        known.firstWhereOrNull((op) => op.status == OperationStatus.running) ??
        known.firstOrNull;
    if (op == null || _dismissed.contains(op.id)) return null;
    final settling =
        op.status != OperationStatus.running && syncActionOf(op, busy) != null;
    return (operation: op, action: _actions[op.id]!, settling: settling);
  }

  /// The user has read how [operation] ended.
  void dismiss(RunningOperation operation) {
    _dismissed.add(operation.id);
    ref.invalidateSelf();
  }
}
