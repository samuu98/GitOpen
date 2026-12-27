import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/application/operations/running_operation.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/ui/operations/action_feedback.dart';

final reposFolderProvider = Provider<ReposFolder>(ReposFolder.new);

/// Whether a folder is being asked for, looked through or opened.
final openingReposFolderProvider = StateProvider<bool>((_) => false);

/// Opens all the repositories of a folder. A provider, because what asks for it
/// goes away before it ends.
class ReposFolder {
  ReposFolder(this._ref);
  final Ref _ref;

  /// The operation of the last one that failed.
  String? _failed;

  /// Asks for a folder, looks for repositories in it and opens them.
  Future<void> pick() async {
    final running = _ref.read(openingReposFolderProvider.notifier);
    if (running.state) {
      _ref
          .read(actionFeedbackProvider)
          .showActionFailure(
            'Another folder is still being opened. Stop that first.',
            label: 'Open folder of repositories',
          );
      return;
    }
    running.state = true;
    try {
      final parent = await _ref
          .read(folderPickerProvider)
          .pickFolder('Open folder of repositories');
      if (parent == null) return;
      final scanner = _ref.read(repoFolderScannerProvider);
      final label = 'Open the repositories in $parent';
      await _run(label, (isStopped, progress) async {
        final paths = await scanner.findRepositories(
          parent,
          isStopped: isStopped,
          onProgress: progress,
        );
        if (paths.isEmpty && !isStopped()) {
          throw StateError('No git repositories found in $parent');
        }
        return paths;
      });
    } finally {
      running.state = false;
    }
  }

  /// Opens the repositories at [paths], found already.
  Future<void> open(List<String> paths) =>
      _run('Open ${_count(paths.length)}', (_, _) async => paths);

  Future<void> _run(
    String label,
    Future<List<String>> Function(
      bool Function() isStopped,
      void Function(int, String) progress,
    ) find,
  ) async {
    final ops = _ref.read(operationsProvider.notifier);
    final manager = _ref.read(workspaceManagerProvider.notifier);
    final organizer = _ref.read(repoOrganizerProvider.notifier);
    final active = _ref.read(activeWorkspaceIdProvider.notifier);
    final awaited = askForRepository(_ref.container);
    // What the last one said is not about this one.
    if (_ref.read(operationsProvider).any((op) => op.id == _failed)) {
      ops.hush(_failed!);
    }
    var stopped = false;
    final id = ops.start(OpKind.other, label, onCancel: () => stopped = true);
    void fail(Object error) {
      if (stopped) return;
      ops.finishFailure(id, '$error');
      _failed = id;
    }

    final List<String> paths;
    try {
      ops.updateProgress(id, null, 'Looking for repositories…');
      paths = await find(() => stopped, (found, folder) {
        if (stopped) return;
        ops.updateProgress(id, null, '$found found\nReading $folder');
      });
    } on Object catch (error) {
      return fail(error);
    }
    RepoId? first;
    Object? failure;
    var opened = 0;
    for (final (i, path) in paths.indexed) {
      if (stopped) break;
      ops.updateProgress(
        id,
        i / paths.length,
        '${i + 1} of ${paths.length}\nOpening $path',
      );
      try {
        final workspace = await manager.open(path);
        first ??= workspace.location.id;
        opened++;
      } on Object catch (error) {
        // One that cannot be opened does not hold the others.
        failure = error;
      }
    }
    if (first == null) {
      if (failure != null) fail(failure);
      return;
    }
    await organizer.refresh();
    // With a repository on screen, or one asked for meanwhile, the window stays
    // where it is.
    if (active.state == null && awaited()) active.state = first;
    if (stopped) return;
    ops
      ..tell(
        id,
        label: opened == paths.length
            ? 'Opened ${_count(opened)}'
            : 'Opened $opened of ${_count(paths.length)}',
      )
      ..hush(id)
      ..finishSuccess(id);
  }

  String _count(int repositories) =>
      repositories == 1 ? '1 repository' : '$repositories repositories';
}
