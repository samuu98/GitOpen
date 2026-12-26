import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/application/settings/app_settings.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/bottom_panel/changed_files.dart';
import 'package:gitopen/ui/bottom_panel/commit_details_view.dart';
import 'package:gitopen/ui/bottom_panel/diff_view.dart';
import 'package:gitopen/ui/bottom_panel/file_tree_view.dart';
import 'package:gitopen/ui/common/app_panel_state.dart';
import 'package:gitopen/ui/common/contained_wheel.dart';
import 'package:gitopen/ui/common/segmented_choice.dart';
import 'package:gitopen/ui/common/skeleton.dart';
import 'package:gitopen/ui/common/skeleton_handoff.dart';
import 'package:gitopen/ui/file_history/file_history_navigation.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// Whether the left side lists every file of the commit, or the changed ones.
final _allFilesProvider = StateProvider<bool>((_) => false);

/// A commit opened under its row: message and data above, files on the left,
/// their diff on the right. Its lower edge sets the height.
class OpenedCommit extends ConsumerStatefulWidget {
  const OpenedCommit({
    required this.repo,
    required this.sha,
    required this.onResize,
    super.key,
    this.passingBy = false,
  });

  static const double minHeight = 180;

  final RepoLocation repo;
  final CommitSha sha;

  /// The user goes through the commits without stopping: nothing is read.
  final bool passingBy;

  /// Asks for another height; `done` once the user has let the edge go.
  final void Function(double height, {required bool done}) onResize;

  @override
  ConsumerState<OpenedCommit> createState() => _OpenedCommitState();
}

class _OpenedCommitState extends ConsumerState<OpenedCommit> {
  /// The file the diff is at.
  final ValueNotifier<String?> _file = ValueNotifier(null);

  @override
  void initState() {
    super.initState();
    // A request the commit open before did not get to.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) ref.read(revealFilePathProvider.notifier).state = null;
    });
  }

  @override
  void dispose() {
    _file.dispose();
    super.dispose();
  }

  void _choose(String path) {
    _file.value = path;
    ref.read(revealFilePathProvider.notifier).state = path;
  }

  @override
  Widget build(BuildContext context) {
    final spacing = AppSpacing.of(context);
    return Semantics(
      container: true,
      explicitChildNodes: true,
      label: 'Commit ${widget.sha.short()}',
      child: FocusTraversalGroup(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: Padding(
                padding: EdgeInsets.only(top: spacing.xxs, right: spacing.lg),
                child: ClipRRect(
                  borderRadius: AppRadii.of(context).panelRadius,
                  child: ColoredBox(
                    color: AppPalette.of(context).bg2,
                    child: widget.passingBy
                        ? null
                        : ContainedWheel(
                            child: LayoutBuilder(
                              builder: (_, room) => Consumer(
                                builder: (context, ref, _) =>
                                    _content(context, ref, room),
                              ),
                            ),
                          ),
                  ),
                ),
              ),
            ),
            _Edge(onResize: widget.onResize),
          ],
        ),
      ),
    );
  }

  Widget _content(BuildContext context, WidgetRef ref, BoxConstraints room) {
    final key = (repo: widget.repo, sha: widget.sha);
    final spacing = AppSpacing.of(context);
    final details = ref.watch(commitDetailsProvider(key));
    final message = ref.watch(commitFullMessageProvider(key));
    final short = CommitDetailsView.shortHeight(context);
    // The message decides where the rest starts.
    final ready =
        (details.hasValue || details.hasError) &&
        (message.hasValue || message.hasError);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ConstrainedBox(
          constraints: BoxConstraints(
            minHeight: short,
            maxHeight: math.max(short, room.maxHeight * 0.4),
          ),
          child: SkeletonHandoff(
            skeleton: const _HeadSkeleton(),
            child: ready
                ? CommitDetailsView(repo: key.repo, sha: key.sha)
                : null,
          ),
        ),
        Expanded(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                width: math.min(250, room.maxWidth * 0.42),
                child: _Files(
                  repo: widget.repo,
                  sha: widget.sha,
                  ready: ready,
                  current: _file,
                  onChoose: _choose,
                ),
              ),
              Expanded(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(0, 0, spacing.xs, spacing.xs),
                  child: ClipRRect(
                    borderRadius: AppRadii.of(context).signRadius,
                    child: ColoredBox(
                      color: AppPalette.of(context).bg1,
                      child: DiffView(
                        repo: widget.repo,
                        sha: widget.sha,
                        ready: ready,
                        onFileInView: (path) => _file.value = path,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// The left side: how many files, which ones to list, and the list.
class _Files extends ConsumerWidget {
  const _Files({
    required this.repo,
    required this.sha,
    required this.ready,
    required this.current,
    required this.onChoose,
  });

  final RepoLocation repo;
  final CommitSha sha;
  final bool ready;
  final ValueListenable<String?> current;
  final ValueChanged<String> onChoose;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final key = (repo: repo, sha: sha);
    final files = ref.watch(commitFilesProvider(key));
    final all = ref.watch(_allFilesProvider);
    final count = files.value?.length;
    return Padding(
      padding: EdgeInsets.fromLTRB(spacing.xs, 0, spacing.xs, spacing.xs),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Visibility(
            visible: ready,
            maintainSize: true,
            maintainAnimation: true,
            maintainState: true,
            child: Row(
              children: [
                SizedBox(width: spacing.xs),
                Expanded(
                  child: Text(
                    !ready || count == null
                        ? ''
                        : all
                        ? 'All files'
                        : count == 0
                        ? 'No files changed'
                        : count == 1
                        ? '1 file changed'
                        : '$count files changed',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTypography.of(
                      context,
                    ).meta.copyWith(color: palette.fg2),
                  ),
                ),
                SegmentedChoice<bool>(
                  label: 'Files of the commit',
                  options: const {false: 'Changed files', true: 'All files'},
                  icons: const {
                    false: Icons.difference_outlined,
                    true: Icons.folder_outlined,
                  },
                  value: all,
                  onChanged: (all) =>
                      ref.read(_allFilesProvider.notifier).state = all,
                ),
              ],
            ),
          ),
          SizedBox(height: spacing.xxs),
          Expanded(
            child: all
                ? FileTreeViewWidget(repo: repo, sha: sha)
                : SkeletonHandoff(
                    skeleton: const _FilesSkeleton(),
                    child: !ready
                        ? null
                        : files.when(
                            skipLoadingOnReload: true,
                            loading: () => null,
                            error: (e, _) => AppErrorState(
                              message: 'Failed to load the changed files',
                              detail: '$e',
                              onRetry: () =>
                                  ref.invalidate(commitFilesProvider(key)),
                            ),
                            data: (files) => files.isEmpty
                                ? const SizedBox.shrink()
                                : ChangedFiles(
                                    files: files,
                                    current: current,
                                    onChoose: onChoose,
                                    onHistory: (path) => openFileHistory(
                                      ref,
                                      repo,
                                      path,
                                      at: sha,
                                    ),
                                  ),
                          ),
                  ),
          ),
        ],
      ),
    );
  }
}

/// The lower edge of the opened commit: dragged, or moved with the arrows, it
/// sets the height; a double click takes it back.
class _Edge extends StatefulWidget {
  const _Edge({required this.onResize});

  final void Function(double height, {required bool done}) onResize;

  @override
  State<_Edge> createState() => _EdgeState();
}

class _EdgeState extends State<_Edge> {
  static const _step = 24.0;

  bool _hovered = false;
  bool _dragging = false;
  bool _focused = false;

  /// Where the edge would be had the pointer been on it at the start.
  double _wanted = 0;

  double get _height =>
      context.findAncestorRenderObjectOfType<RenderFlex>()!.size.height;

  void _to(double height) => widget.onResize(height, done: true);

  KeyEventResult _onKey(FocusNode _, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    switch (event.logicalKey) {
      case LogicalKeyboardKey.arrowDown:
        _to(_height + _step);
      case LogicalKeyboardKey.arrowUp:
        _to(_height - _step);
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    return Semantics(
      container: true,
      slider: true,
      label: 'Height of the opened commit',
      onIncrease: () => _to(_height + _step),
      onDecrease: () => _to(_height - _step),
      child: Focus(
        onKeyEvent: _onKey,
        onFocusChange: (focused) => setState(() => _focused = focused),
        child: MouseRegion(
          cursor: SystemMouseCursors.resizeRow,
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onVerticalDragStart: (_) => setState(() {
              _dragging = true;
              _wanted = _height;
            }),
            onVerticalDragUpdate: (details) =>
                widget.onResize(_wanted += details.delta.dy, done: false),
            onVerticalDragEnd: (_) {
              setState(() => _dragging = false);
              _to(_height);
            },
            onDoubleTap: () => _to(AppSettingsState.defaultOpenedCommitHeight),
            child: SizedBox(
              height: spacing.md,
              child: Center(
                child: Container(
                  width: 32,
                  height: 3,
                  decoration: BoxDecoration(
                    color: _focused
                        ? palette.interactionFocusRing
                        : _dragging
                        ? palette.accentCurrent
                        : _hovered
                        ? palette.borderStrong
                        : palette.bg4,
                    borderRadius: AppRadii.of(context).signRadius,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _HeadSkeleton extends StatelessWidget {
  const _HeadSkeleton();

  @override
  Widget build(BuildContext context) {
    final spacing = AppSpacing.of(context);
    return SkeletonPulse(
      child: Padding(
        padding: spacing.panel,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.spaceAround,
          children: [
            const SkeletonBar(width: 260),
            Row(
              children: [
                const SkeletonBar(width: 120),
                SizedBox(width: spacing.lg),
                const SkeletonBar(width: 90),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _FilesSkeleton extends StatelessWidget {
  const _FilesSkeleton();

  @override
  Widget build(BuildContext context) =>
      const SkeletonList(rows: 5, rowHeight: 10, gap: 17, padding: _padding);

  static const _padding = EdgeInsets.fromLTRB(8, 9, 8, 0);
}
