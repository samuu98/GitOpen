import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/error_sentence.dart';
import 'package:gitopen/application/github/github_models.dart';
import 'package:gitopen/application/github/github_pr_diff.dart';
import 'package:gitopen/application/github/review_thread_lines.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/common/app_animated_row.dart';
import 'package:gitopen/ui/common/app_empty_state.dart';
import 'package:gitopen/ui/common/app_icon_button.dart';
import 'package:gitopen/ui/common/diff_prefs.dart';
import 'package:gitopen/ui/common/diff_rows.dart';
import 'package:gitopen/ui/common/skeleton.dart';
import 'package:gitopen/ui/common/skeleton_handoff.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/github/github_api_state.dart';
import 'package:gitopen/ui/github/github_providers.dart';
import 'package:gitopen/ui/github/review_diff.dart';
import 'package:gitopen/ui/github/review_drafts.dart';
import 'package:gitopen/ui/github/review_thread_view.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// The changed files of a pull request, and one of them with its threads.
class PullRequestFilesView extends ConsumerStatefulWidget {
  const PullRequestFilesView({
    required this.repo,
    required this.slug,
    required this.token,
    required this.number,
    this.reviewing = false,
    super.key,
  });

  final RepoLocation repo;
  final RepoSlug slug;
  final String token;
  final int number;
  final bool reviewing;

  @override
  ConsumerState<PullRequestFilesView> createState() =>
      _PullRequestFilesViewState();
}

class _PullRequestFilesViewState extends ConsumerState<PullRequestFilesView> {
  String? _selectedPath;
  DiffViewMode? _reviewMode;
  ThreadReveal? _reveal;

  @override
  void didUpdateWidget(PullRequestFilesView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.reviewing || oldWidget.number != widget.number) {
      _reviewMode = null;
    }
  }

  /// The thread the last command went to.
  String? _at;

  GitHubPrKey get _key =>
      (slug: widget.slug, token: widget.token, number: widget.number);

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(githubPullRequestFilesProvider(_key));
    // The threads load with the files, so they come together.
    final threads = ref.watch(githubReviewThreadsProvider(_key));
    return SkeletonHandoff(
      skeleton: const _FilesSkeleton(),
      child: async.when(
        skipLoadingOnReload: true,
        loading: () => null,
        error: (e, _) => GitHubApiErrorView(
          repo: widget.repo,
          error: e,
          onRetry: () => ref.invalidate(githubPullRequestFilesProvider(_key)),
        ),
        data: (files) => _content(context, files, threads),
      ),
    );
  }

  Widget _content(
    BuildContext context,
    PullRequestFiles changes,
    AsyncValue<ReviewThreads> async,
  ) {
    final (:headSha, :files) = changes;
    final palette = AppPalette.of(context);
    final pull = (slug: widget.slug, number: widget.number);
    final byPath = <String, List<ReviewThread>>{};
    for (final thread in async.value?.threads ?? const <ReviewThread>[]) {
      (byPath[thread.path] ??= []).add(thread);
    }
    final byName = {for (final file in files) file.filename: file};
    // A comment stays in reach when its file leaves the pull request.
    final gone = {
      ...byPath.keys,
      ...ref
          .watch(
            reviewDraftsProvider(pull).select(
              (s) => s.drafts.values.map((d) => d.path).toSet().join('\n'),
            ),
          )
          .split('\n')
          .where((path) => path.isNotEmpty),
    }.where((path) => !byName.containsKey(path)).toList()..sort();
    final paths = [...byName.keys, ...gone];
    if (paths.isEmpty) {
      return const AppEmptyState(
        icon: Icons.difference_outlined,
        title: 'No changed files',
      );
    }
    final selected = paths.contains(_selectedPath)
        ? _selectedPath!
        : paths.first;
    final open = {
      for (final MapEntry(:key, :value) in byPath.entries)
        key: value.where((thread) => !thread.isResolved).length,
    };

    final list = _FilesList(
      paths: paths,
      files: byName,
      open: open,
      selected: selected,
      onSelect: _select,
      onStep: open.values.any((count) => count > 0)
          ? (step) => _step(step, paths, byName, byPath)
          : null,
    );
    final diff = ReviewDiff(
      reviewMode: _reviewMode,
      onReviewMode: widget.reviewing
          ? (mode) => setState(() => _reviewMode = mode)
          : null,
      key: ValueKey(selected),
      path: selected,
      file: byName[selected],
      threads: byPath[selected] ?? const [],
      canComment: async.hasValue && async.value!.closed == null,
      closed: async.value?.closed,
      pull: pull,
      token: widget.token,
      commitSha: headSha,
      reveal: _reveal,
    );
    return CallbackShortcuts(
      bindings: {
        if (list.onStep case final step?) ...{
          const SingleActivator(LogicalKeyboardKey.f8): () => step(1),
          const SingleActivator(LogicalKeyboardKey.f8, shift: true): () =>
              step(-1),
        },
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ?_note(context, async),
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final width = constraints.maxWidth;
                final above = width < 560;
                // One tree for both: the diff keeps its scroll and its focus
                // when the room for it changes.
                return Flex(
                  direction: above ? Axis.vertical : Axis.horizontal,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SizedBox(
                      width: above
                          ? null
                          : width < 1100
                          ? 230
                          : 300,
                      height: above
                          ? math.min(150, constraints.maxHeight / 3)
                          : null,
                      child: list,
                    ),
                    ColoredBox(
                      color: palette.border,
                      child: const SizedBox(width: 1, height: 1),
                    ),
                    Expanded(child: diff),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  void _select(String path) => setState(() {
    _selectedPath = path;
    _reveal = null;
    _at = null;
  });

  /// Goes [step] open threads on, over all the files and around.
  void _step(
    int step,
    List<String> paths,
    Map<String, PullRequestFile> files,
    Map<String, List<ReviewThread>> threads,
  ) {
    final open = [
      for (final path in paths)
        if (threads[path] case final here?)
          for (final thread in placeThreads(
            parseGitHubPatch(files[path]?.patch ?? ''),
            here,
          ).inOrder)
            if (!thread.isResolved) thread,
    ];
    final selected = paths.contains(_selectedPath) ? _selectedPath! : paths[0];
    var next = open.indexWhere((thread) => thread.id == _at);
    if (next >= 0) {
      next = (next + step) % open.length;
    } else {
      // The first one from the file on screen, or the last before it.
      final here = paths.indexOf(selected);
      bool isBefore(ReviewThread t) => paths.indexOf(t.path) < here;
      next = step > 0
          ? open.indexWhere((thread) => !isBefore(thread))
          : open.lastIndexWhere(isBefore);
      if (next < 0) next = step > 0 ? 0 : open.length - 1;
    }
    setState(() {
      _at = open[next].id;
      _selectedPath = open[next].path;
      _reveal = ThreadReveal(open[next].id);
    });
  }

  /// Why comments are missing or cannot be written.
  Widget? _note(BuildContext context, AsyncValue<ReviewThreads> async) {
    void reload() => ref.invalidate(githubReviewThreadsProvider(_key));
    if (async.isLoading && !async.hasValue) {
      return async.hasError ? null : const _Note(message: 'Loading comments…');
    }
    if (async.hasError) {
      final error = async.error!;
      return _Note(
        icon: Icons.warning_amber,
        message: async.hasValue
            ? 'The comments could not be read again. ${errorSentence(error)}'
            : 'The comments could not be read. ${errorSentence(error)}',
        onRetry: async.isLoading ? null : reload,
      );
    }
    return switch (async.value) {
      ReviewThreads(gap: ReviewThreadsGap.limited) => _Note(
        icon: Icons.warning_amber,
        message:
            'GitHub limits the requests for now: some comments are missing.',
        onRetry: async.isLoading ? null : reload,
      ),
      ReviewThreads(gap: ReviewThreadsGap.tooMany) => const _Note(
        icon: Icons.warning_amber,
        message:
            'There are more comments than shown here. The others are on '
            'GitHub.',
      ),
      ReviewThreads(:final closed?) => _Note(
        icon: Icons.lock_outline,
        message: commentsClosedReason(closed),
      ),
      _ => null,
    };
  }
}

/// A line over the files.
class _Note extends StatelessWidget {
  const _Note({required this.message, this.icon, this.onRetry});

  final String message;

  /// Null while there is nothing to worry about.
  final IconData? icon;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final isWarning = icon == Icons.warning_amber;
    final color = isWarning ? palette.accentWarn : palette.fg2;
    return Semantics(
      liveRegion: isWarning,
      container: true,
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: spacing.md,
          vertical: spacing.xs,
        ),
        decoration: BoxDecoration(
          color: isWarning ? palette.warnBg : palette.bg2,
          border: Border(bottom: BorderSide(color: palette.border)),
        ),
        child: Row(
          children: [
            if (icon != null) ...[
              Icon(icon, size: spacing.regularIconSize, color: color),
              SizedBox(width: spacing.xs),
            ],
            Expanded(
              child: Text(
                message,
                style: AppTypography.of(context).body.copyWith(color: color),
              ),
            ),
            if (onRetry != null) ...[
              SizedBox(width: spacing.sm),
              AppButton.secondary(
                label: 'Retry',
                icon: Icons.refresh,
                compact: true,
                onPressed: onRetry,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// One stop of the Tab key: the arrows go from file to file.
class _FilesList extends StatefulWidget {
  const _FilesList({
    required this.paths,
    required this.files,
    required this.open,
    required this.selected,
    required this.onSelect,
    required this.onStep,
  });

  final List<String> paths;
  final Map<String, PullRequestFile> files;

  /// Threads not resolved, by path.
  final Map<String, int> open;
  final String selected;
  final ValueChanged<String> onSelect;

  /// Goes to the next open thread, or to the previous with -1.
  final ValueChanged<int>? onStep;

  static double rowHeight(BuildContext context) {
    final typography = AppTypography.of(context);
    return DiffMetrics.heightOf(context, typography.body) +
        DiffMetrics.heightOf(context, typography.meta) +
        2 * AppSpacing.of(context).sm +
        1;
  }

  @override
  State<_FilesList> createState() => _FilesListState();
}

class _FilesListState extends State<_FilesList> {
  final ScrollController _scroll = ScrollController();
  final FocusNode _focus = FocusNode(debugLabel: 'changed files');

  @override
  void initState() {
    super.initState();
    _focus.addListener(_onFocus);
  }

  void _onFocus() => setState(() {});

  @override
  void didUpdateWidget(_FilesList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selected != widget.selected) _showSelected();
  }

  @override
  void dispose() {
    _scroll.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _showSelected() {
    final height = _FilesList.rowHeight(context);
    final top = widget.paths.indexOf(widget.selected) * height;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final position = _scroll.position;
      final last = math.max(0, top + height - position.viewportDimension);
      if (position.pixels > top) {
        position.jumpTo(top);
      } else if (position.pixels < last) {
        position.jumpTo(last.toDouble());
      }
    });
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final at = widget.paths.indexOf(widget.selected);
    final to = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowDown => at + 1,
      LogicalKeyboardKey.arrowUp => at - 1,
      LogicalKeyboardKey.home => 0,
      LogicalKeyboardKey.end => widget.paths.length - 1,
      _ => null,
    };
    if (to == null) return KeyEventResult.ignored;
    if (to >= 0 && to < widget.paths.length) widget.onSelect(widget.paths[to]);
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final height = _FilesList.rowHeight(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _heading(context),
        Expanded(
          child: Focus(
            focusNode: _focus,
            onKeyEvent: _onKey,
            child: ListView.builder(
              controller: _scroll,
              itemExtent: height,
              itemCount: widget.paths.length,
              itemBuilder: (context, i) => _row(context, widget.paths[i]),
            ),
          ),
        ),
      ],
    );
  }

  Widget _heading(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    final files = widget.files.length;
    final open = widget.open.values.fold(0, (sum, count) => sum + count);
    final step = widget.onStep;
    return Container(
      constraints: BoxConstraints(minHeight: spacing.regularControlHeight),
      padding: EdgeInsets.only(left: spacing.md, right: spacing.xxs),
      decoration: BoxDecoration(
        color: palette.bg2,
        border: Border(bottom: BorderSide(color: palette.border)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              '${files == 1 ? '1 file' : '$files files'}'
              '${open == 0 ? '' : ', $open open'}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              semanticsLabel: '$files changed files, $open open threads',
              style: typography.body.copyWith(color: palette.fg2),
            ),
          ),
          if (step != null) ...[
            AppIconButton(
              icon: Icons.keyboard_arrow_up,
              tooltip: 'Previous open thread (Shift+F8)',
              onPressed: () => step(-1),
            ),
            AppIconButton(
              icon: Icons.keyboard_arrow_down,
              tooltip: 'Next open thread (F8)',
              onPressed: () => step(1),
            ),
          ],
        ],
      ),
    );
  }

  Widget _row(BuildContext context, String path) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    final file = widget.files[path];
    final open = widget.open[path] ?? 0;
    final what = file == null
        ? 'not in the pull request any more'
        : '${file.status}, ${file.additions} added, ${file.deletions} removed';
    final slash = path.lastIndexOf('/');
    final isSelected = path == widget.selected;
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: palette.border)),
      ),
      child: AppAnimatedRow(
        selected: isSelected,
        focused: isSelected && _focus.hasFocus,
        visualStates: {
          if (isSelected && _focus.hasPrimaryFocus) WidgetState.focused,
        },
        onTap: () => widget.onSelect(path),
        tooltip: path,
        semanticLabel:
            '$path, $what'
            '${open == 0 ? '' : ', $open open threads'}',
        borderRadius: BorderRadius.zero,
        padding: EdgeInsets.symmetric(horizontal: spacing.md),
        child: ExcludeSemantics(
          child: Row(
            children: [
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      path.substring(slash + 1),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: typography.body.copyWith(color: palette.fg0),
                    ),
                    Text(
                      file == null
                          ? 'Not in the pull request any more'
                          : slash < 0
                          ? 'In the root'
                          : path.substring(0, slash),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: typography.meta.copyWith(color: palette.fg2),
                    ),
                  ],
                ),
              ),
              SizedBox(width: spacing.sm),
              Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  if (file != null)
                    LineCounts(
                      additions: file.additions,
                      deletions: file.deletions,
                    ),
                  if (open > 0)
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.chat_bubble_outline,
                          size: spacing.statusIconSize,
                          color: palette.fg0,
                        ),
                        SizedBox(width: spacing.xxs),
                        Text(
                          '$open',
                          style: typography.captionStrong.copyWith(
                            color: palette.fg0,
                          ),
                        ),
                      ],
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The rows of the files and the lines of the diff, before they come.
class _FilesSkeleton extends StatelessWidget {
  const _FilesSkeleton();

  @override
  Widget build(BuildContext context) {
    final spacing = AppSpacing.of(context);
    final height = _FilesList.rowHeight(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          width: 230,
          child: SkeletonList(
            gap: height - 12,
            padding: EdgeInsets.fromLTRB(
              spacing.md,
              spacing.regularControlHeight + height / 2 - 6,
              spacing.md,
              0,
            ),
          ),
        ),
        Expanded(
          child: SkeletonList(
            rows: 24,
            rowHeight: 10,
            gap: DiffMetrics.of(context).lineHeight - 10,
            padding: EdgeInsets.fromLTRB(
              spacing.md,
              spacing.regularControlHeight + spacing.sm,
              spacing.md,
              0,
            ),
          ),
        ),
      ],
    );
  }
}
