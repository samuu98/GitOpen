import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/git/conflict_text.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/git/repo_state_provider.dart';
import 'package:gitopen/application/git/stopped_operation.dart';
import 'package:gitopen/application/launcher/repo_launcher.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/diff/merge_conflict.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/domain/status/repo_status.dart';
import 'package:gitopen/domain/status/working_file_entry.dart';
import 'package:gitopen/ui/conflicts/conflict_questions.dart';
import 'package:gitopen/ui/conflicts/inline_merge_resolver.dart';
import 'package:gitopen/ui/conflicts/operation_banner.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/git/git_actions_controller.dart';
import 'package:gitopen/ui/git/restore_point_prompt.dart';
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

/// The files in conflict, whatever left them there, and the steps of the
/// operation in progress when there is one.
class ConflictResolutionPanel extends ConsumerWidget {
  const ConflictResolutionPanel({required this.repo, super.key});
  final RepoLocation repo;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = AppPalette.of(context);
    return ColoredBox(
      color: palette.bg1,
      child: ref
          .watch(stoppedOperationProvider(repo))
          .when(
            // Keep the conflict panel visible during background reloads.
            skipLoadingOnReload: true,
            loading: () => const SizedBox.shrink(),
            error: (e, _) => Center(child: Text('$e')),
            data: (stopped) => ref
                .watch(repoStatusProvider(repo))
                .when(
                  skipLoadingOnReload: true,
                  loading: () => const SizedBox.shrink(),
                  error: (e, _) => Center(child: Text('$e')),
                  data: (status) => _files(status, stopped, palette),
                ),
          ),
    );
  }

  Widget _files(
    RepoStatus status,
    StoppedOperation? stopped,
    AppPalette palette,
  ) {
    final files = [
      for (final entry in status.entries)
        if (entry.workingTreeState == WorkingFileState.conflicted) entry,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Header(
          label: stopped == null
              ? 'Changes to solve'
              : '${stopped.label} in progress',
          conflictCount: files.length,
          palette: palette,
        ),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            children: [
              for (final entry in files)
                _ConflictCard(
                  // The next commit of a rebase can stop on the same file.
                  key: ValueKey((entry.path, status.headSha, stopped?.commit)),
                  repo: repo,
                  entry: entry,
                  stopped: stopped,
                  branch: status.currentBranch,
                  initiallyExpanded: files.length == 1,
                ),
            ],
          ),
        ),
        if (stopped != null)
          Padding(
            padding: const EdgeInsets.all(8),
            child: OperationActions(
              repo: repo,
              stopped: stopped,
              hasConflicts: files.isNotEmpty,
            ),
          ),
      ],
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({
    required this.label,
    required this.conflictCount,
    required this.palette,
  });

  final String label;
  final int conflictCount;
  final AppPalette palette;

  @override
  Widget build(BuildContext context) {
    final noun = conflictCount == 1 ? 'conflict' : 'conflicts';
    return Container(
      color: palette.accentWarn.withValues(alpha: 0.15),
      padding: const EdgeInsets.all(12),
      child: Row(
        children: [
          Icon(Icons.warning_amber, color: palette.accentTag, size: 16),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '$label — $conflictCount $noun',
              style: TextStyle(color: palette.fg0, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }
}

/// A single conflicted file as an expandable card: what happened to it and the
/// ways to resolve it as a whole; expanding reveals the inline 3-way resolver.
class _ConflictCard extends ConsumerStatefulWidget {
  const _ConflictCard({
    required this.repo,
    required this.entry,
    required this.stopped,
    required this.branch,
    required this.initiallyExpanded,
    super.key,
  });

  final RepoLocation repo;
  final WorkingFileEntry entry;
  final StoppedOperation? stopped;
  final String? branch;
  final bool initiallyExpanded;

  @override
  ConsumerState<_ConflictCard> createState() => _ConflictCardState();
}

class _ConflictCardState extends ConsumerState<_ConflictCard> {
  late bool _expanded = widget.initiallyExpanded;
  bool _busy = false;

  String get _path => widget.entry.path;
  UnmergedKind get _kind => widget.entry.unmerged ?? UnmergedKind.bothModified;
  GitActionsController get _actions => ref.read(gitActionsControllerProvider);

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Takes the version of a side, or its deletion. Asks [question] when that
  /// would lose something git did not write.
  Future<void> _takeSide(ConflictQuestion question, {required bool ours}) =>
      _run(() async {
        final submodule = widget.entry.isSubmodule;
        final edited = !submodule && await _isEdited();
        if (!mounted || edited && !await ask(context, question)) return;
        await _actions.takeConflictSide(
          widget.repo,
          _path,
          ours: ours,
          edited: edited,
          submodule: submodule,
          confirmUncovered: (files) => confirmUncoveredFiles(context, files),
        );
      });

  Future<bool> _isEdited() async {
    try {
      return await ref
          .read(gitReadOperationsProvider)
          .isConflictEdited(widget.repo, _path);
    } on GitReadException {
      return true;
    }
  }

  Future<void> _stage(
    Future<void> Function(RepoLocation repo, String path) stage,
    String label,
  ) => _run(() async {
    final onDisk = _kind.hasBothSides || !await _isMissing();
    if (!mounted) return;
    // Without a file, "Keep file" brings one back.
    if (onDisk &&
        !await confirmMarkersLeft(
          context,
          ref.read(gitReadOperationsProvider),
          widget.repo,
          [widget.entry],
          confirmLabel: label,
        )) {
      return;
    }
    await stage(widget.repo, _path);
  });

  Future<bool> _isMissing() async {
    try {
      final left = await ref
          .read(gitReadOperationsProvider)
          .conflictMarkersLeft(widget.repo, [_path]);
      return left[_path] == null;
    } on GitReadException {
      return false;
    }
  }

  Future<void> _openInEditor() async {
    final settingsPath = ref.read(appSettingsProvider).externalEditorPath;
    final fullPath = '${widget.repo.path}/$_path';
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

  List<Widget> _wholeFileActions(ConflictSides sides) {
    final op = widget.stopped?.op;
    Widget button(String label, VoidCallback action, {String? tooltip}) =>
        AppButton.secondary(
          label: label,
          tooltip: tooltip,
          onPressed: _busy ? null : action,
          compact: true,
        );
    Widget take(ConflictSide side, {required bool ours}) => button(
      'Take ${shortSideName(side.phrase)}',
      () => _takeSide(replaceQuestion(_path, side, op), ours: ours),
      tooltip: side.label,
    );
    return [
      if (_kind.hasBothSides) ...[
        take(sides.ours, ours: true),
        take(sides.theirs, ours: false),
        button(
          'Mark resolved',
          () => _stage(_actions.markResolved, 'Mark resolved'),
        ),
      ] else ...[
        button(
          'Keep file',
          () => _stage(_actions.keepConflictedFile, 'Keep file'),
        ),
        button(
          'Delete file',
          // The side that does not have the file.
          () => _takeSide(
            deleteQuestion(_path, op),
            ours:
                _kind == UnmergedKind.deletedByUs ||
                _kind == UnmergedKind.addedByThem,
          ),
        ),
      ],
      button('Open', _openInEditor),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final sides = conflictSides(
      widget.stopped,
      branch: widget.branch,
      labels: widget.stopped != null
          ? null
          : ref.watch(_markerLabelsProvider((widget.repo, _path))).value,
    );
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: palette.bg2,
        border: Border.all(color: palette.border),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            onTap: () => setState(() => _expanded = !_expanded),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(8, 8, 8, 4),
              child: Row(
                children: [
                  Icon(
                    _expanded ? Icons.expand_more : Icons.chevron_right,
                    size: 18,
                    color: palette.fg2,
                  ),
                  const SizedBox(width: 4),
                  Icon(Icons.error_outline, color: palette.accentErr, size: 16),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _path,
                      style: TextStyle(color: palette.fg0, fontSize: 12.5),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  describeConflict(_kind, sides),
                  style: TextStyle(color: palette.fg2, fontSize: 12),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: _wholeFileActions(sides),
                ),
              ],
            ),
          ),
          if (_expanded) ...[
            Divider(height: 1, thickness: 1, color: palette.border),
            Padding(
              padding: const EdgeInsets.all(10),
              child: widget.entry.isSubmodule
                  ? Text(
                      'This is a submodule: a side is one of its commits. Its '
                      'folder is not moved.',
                      style: TextStyle(color: palette.fg1, fontSize: 12.5),
                    )
                  : InlineMergeResolver(
                      repo: widget.repo,
                      relativePath: _path,
                      sides: sides,
                      hasBothSides: _kind.hasBothSides,
                      onResolved: () => ref
                        ..invalidate(repoStatusProvider(widget.repo))
                        ..invalidate(repoStateProvider(widget.repo)),
                      onOpenExternal: _openInEditor,
                    ),
            ),
          ],
        ],
      ),
    );
  }
}
