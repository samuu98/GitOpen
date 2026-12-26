import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/error_sentence.dart';
import 'package:gitopen/application/git/conflict_text.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/git/repo_state_provider.dart';
import 'package:gitopen/application/git/stopped_operation.dart';
import 'package:gitopen/application/launcher/repo_launcher.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/commits/commit_info.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/diff/merge_conflict.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/domain/status/repo_status.dart';
import 'package:gitopen/domain/status/working_file_entry.dart';
import 'package:gitopen/ui/commit_graph/commit_graph_providers.dart';
import 'package:gitopen/ui/commit_graph/stopped_graph.dart';
import 'package:gitopen/ui/conflicts/conflict_draft.dart';
import 'package:gitopen/ui/conflicts/conflict_file_view.dart';
import 'package:gitopen/ui/conflicts/conflict_side_card.dart';
import 'package:gitopen/ui/conflicts/conflict_words.dart';
import 'package:gitopen/ui/conflicts/operation_banner.dart';
import 'package:gitopen/ui/git/git_actions_controller.dart';
import 'package:gitopen/ui/operations/action_feedback.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:url_launcher/url_launcher.dart';

/// The labels git wrote in the first conflict of a file, when it has one.
final _markerLabelsProvider = FutureProvider.autoDispose
    .family<({String ours, String theirs})?, (RepoLocation, String)>((
      ref,
      key,
    ) async {
      final (repo, path) = key;
      final git = ref.watch(gitReadOperationsProvider);
      final bytes = await git.readWorkingFile(repo, path);
      if (bytes == null) return null;
      try {
        return conflictLabels(
          MergeConflictParser(
            markerSize: await git.conflictMarkerSize(repo, path),
          ).parse(ConflictText.decode(bytes).text),
        );
      } on FormatException {
        return null;
      }
    });

typedef _Sides = (RepoLocation, CommitSha? ours, CommitSha? theirs);

(int, int) _colorsIn(GraphData? graph, _Sides sides) {
  final [ours, theirs] = lineColors(graph?.nodes ?? const [], [
    sides.$2,
    sides.$3,
  ]);
  return (ours, theirs);
}

/// The colours the graph has for two sides, where it is not on screen. It is
/// read once and not kept: an action waits for a graph in use.
final _colorsProvider = FutureProvider.autoDispose.family<(int, int), _Sides>((
  ref,
  sides,
) {
  final graph = commitGraphDataProvider(sides.$1);
  if (ref.exists(graph)) {
    if (ref.read(graph).value case final now?) return _colorsIn(now, sides);
  }
  final reading = ref.listen(graph.future, (_, _) {});
  return reading
      .read()
      .then((now) => _colorsIn(now, sides))
      .whenComplete(reading.close);
}, retry: (_, _) => null);

/// The files in conflict one at a time, whatever left them there. When the
/// last one is resolved, the operation in progress goes on.
class ConflictResolutionPanel extends ConsumerStatefulWidget {
  const ConflictResolutionPanel({
    required this.repo,
    this.inGraph = false,
    super.key,
  });
  final RepoLocation repo;

  /// Whether the graph is on screen around it.
  final bool inGraph;

  @override
  ConsumerState<ConflictResolutionPanel> createState() =>
      _ConflictResolutionPanelState();
}

class _ConflictResolutionPanelState
    extends ConsumerState<ConflictResolutionPanel> {
  RepoLocation get _repo => widget.repo;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: AppPalette.of(context).bg1,
      child: ref
          .watch(stoppedOperationProvider(_repo))
          .when(
            // Keep the conflict on screen during background reloads.
            skipLoadingOnReload: true,
            loading: () => const SizedBox.expand(),
            error: (e, _) => Center(child: Text(errorSentence(e))),
            data: (stopped) => ref
                .watch(repoStatusProvider(_repo))
                .when(
                  skipLoadingOnReload: true,
                  loading: () => const SizedBox.expand(),
                  error: (e, _) => Center(child: Text(errorSentence(e))),
                  data: (status) => _file(status, stopped),
                ),
          ),
    );
  }

  /// The file last on screen, or the one after it when that is resolved.
  WorkingFileEntry _current(List<WorkingFileEntry> files) {
    final last = ref.read(conflictDraftsProvider).fileOf(_repo);
    if (last == null) return files.first;
    return files.where((entry) => entry.path == last).firstOrNull ??
        files.where((entry) => entry.path.compareTo(last) > 0).firstOrNull ??
        files.first;
  }

  Widget _file(RepoStatus status, StoppedOperation? stopped) {
    final files = [
      for (final entry in status.entries)
        if (entry.workingTreeState == WorkingFileState.conflicted) entry,
    ]..sort((a, b) => a.path.compareTo(b.path));
    if (files.isEmpty) return const SizedBox.expand();
    final entry = _current(files);
    final (ours, theirs) = _sides(status, stopped, entry);
    final stop = (_repo.id, status.headSha, stopped?.commit);
    final container = ProviderScope.containerOf(context, listen: false);
    return ConflictFileView(
      // The next commit of a rebase can stop on the same file.
      key: ValueKey((entry.path, stop)),
      repo: _repo,
      entry: entry,
      ours: ours,
      theirs: theirs,
      stopped: stopped,
      stop: stop,
      files: [for (final file in files) file.path],
      onFile: (path) => setState(
        () => ref.read(conflictDraftsProvider).show(_repo, path),
      ),
      onResolved: () => _goOn(
        container,
        _repo,
        entry.path,
        files.length == 1 ? stopped : null,
        status.headSha,
        // Nothing goes on after the files of a stash.
        isOver: files.length == 1 && stopped == null,
      ),
      onOpenExternal: () => _openInEditor(entry.path),
      onStep: stopped == null
          ? null
          : (step) => takeOperationStep(context, ref, _repo, stopped, step),
    );
  }

  (SideLook, SideLook) _sides(
    RepoStatus status,
    StoppedOperation? stopped,
    WorkingFileEntry entry,
  ) {
    final branch = status.currentBranch;
    final sides = conflictNames(
      stopped,
      branch: branch,
      labels: stopped != null
          ? null
          : ref.watch(_markerLabelsProvider((_repo, entry.path))).value,
    );
    final remotes = ref.watch(remoteBranchesProvider(_repo)).value ?? const [];
    final ours = stopped?.op == InProgressOp.rebase
        ? stopped?.onto
        : status.headSha;
    // What a revert puts back is no work of who wrote the commit.
    final theirs = stopped?.op == InProgressOp.revert ? null : stopped?.commit;
    final both = (_repo, ours, theirs);
    final colors = widget.inGraph
        ? ref.watch(
            commitGraphDataProvider(
              _repo,
            ).select((graph) => _colorsIn(graph.value, both)),
          )
        : ref.watch(_colorsProvider(both)).value ?? _colorsIn(null, both);
    CommitInfo? commit(CommitSha? sha) => sha == null
        ? null
        : ref.watch(conflictCommitProvider((_repo, sha))).value;
    SideLook look(ConflictSide side, int lane, CommitSha? sha) => SideLook(
      side,
      lane: lane,
      isBranch: side.title == stopped?.name || side.title == branch,
      isRemote: remotes.any((remote) => remote.name == side.title),
      commit: commit(sha),
      // The signs of two branches say it all.
      showDetail: stopped != null && stopped.op != InProgressOp.merge,
    );
    return (
      look(sides.ours, colors.$1, ours),
      look(sides.theirs, colors.$2, theirs),
    );
  }

  /// After the file at [path] was resolved: the operation goes on when that
  /// was the [last] thing it waited for, on [head]. It does not need this
  /// panel, which the refresh takes away.
  static Future<void> _goOn(
    ProviderContainer container,
    RepoLocation repo,
    String path,
    StoppedOperation? last,
    CommitSha? head, {
    required bool isOver,
  }) async {
    final drafts = container.read(conflictDraftsProvider)..show(repo, path);
    if (isOver || last != null) drafts.forgetAll(repo);
    if (isOver) await container.read(restorePointsProvider).settle(repo);
    if (last != null) {
      try {
        // With this file in, it can have nothing left to commit: then the user
        // chooses, in the banner.
        final now = await container
            .read(gitReadOperationsProvider)
            .getStoppedOperation(repo, last.op);
        if (now.commit != last.commit ||
            now.steps.contains(OperationStep.resume)) {
          if (!await isStillStopped(container, repo, last, head)) return;
          await container
              .read(gitActionsControllerProvider)
              .operationStep(repo, now, OperationStep.resume);
          return;
        }
      } on GitReadException {
        // The banner says where it is after the refresh.
      }
    }
    container
      ..invalidate(repoStatusProvider(repo))
      ..invalidate(repoStateProvider(repo));
  }

  Future<void> _openInEditor(String path) async {
    final settingsPath = ref.read(appSettingsProvider).externalEditorPath;
    final fullPath = '${_repo.path}/$path';
    if (settingsPath != null && settingsPath.isNotEmpty) {
      final launcher = ref.read(repoLauncherProvider);
      try {
        await launcher.openFileInEditor(settingsPath, fullPath);
      } on LauncherException catch (e) {
        if (!mounted) return;
        ref.read(actionFeedbackProvider).showActionFailure(e.message);
      }
    } else {
      await launchUrl(Uri.file(fullPath));
    }
  }
}
