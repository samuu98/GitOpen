import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/error_sentence.dart';
import 'package:gitopen/application/git/branch_preview.dart';
import 'package:gitopen/application/git/merge_outcome.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/commits/commit_info.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/common/app_context_menu.dart';
import 'package:gitopen/ui/common/app_icon_button.dart';
import 'package:gitopen/ui/common/app_interactive_surface.dart';
import 'package:gitopen/ui/common/magnetic.dart';
import 'package:gitopen/ui/common/segmented_choice.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/merge_preview/open_preview.dart';
import 'package:gitopen/ui/merge_preview/preview_words.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:gitopen/ui/toolbar/branch_picker_dialog.dart';

/// Where the card comes and goes. A click anywhere else puts it away.
class PreviewCardPlace extends StatelessWidget {
  const PreviewCardPlace({
    required this.card,
    required this.onTapElsewhere,
    super.key,
  });

  final Widget? card;
  final VoidCallback onTapElsewhere;

  @override
  Widget build(BuildContext context) {
    return TapRegion(
      enabled: card != null,
      onTapUpOutside: (_) {
        // Not a click in a menu or a dialog that the card itself opened.
        if (ModalRoute.isCurrentOf(context) ?? true) onTapElsewhere();
      },
      child: ReversibleSurface(
        builder: (context, t, child) => Opacity(
          opacity: t,
          child: Transform.translate(
            offset: Offset(0, 6 * (1 - t)),
            child: child,
          ),
        ),
        child: card,
      ),
    );
  }
}

/// The card itself: it takes the keyboard, and Escape puts it away.
class PreviewFrame extends StatefulWidget {
  const PreviewFrame({
    required this.label,
    required this.startInside,
    required this.onClose,
    required this.child,
    required this.actions,
    this.onEnter,
    super.key,
  });

  static const double width = 318;

  final String label;

  /// Opened with the keys: they start from its first control.
  final bool startInside;
  final VoidCallback? onEnter;
  final VoidCallback onClose;
  final Widget child;

  /// Always in sight, below what scrolls.
  final Widget actions;

  @override
  State<PreviewFrame> createState() => _PreviewFrameState();
}

class _PreviewFrameState extends State<PreviewFrame> {
  final FocusScopeNode _focus = FocusScopeNode(debugLabel: 'preview');

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _focus.requestFocus();
      if (widget.startInside) _focus.nextFocus();
    });
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): widget.onClose,
      },
      child: FocusScope(
        node: _focus,
        onKeyEvent: (node, event) {
          final enter = widget.onEnter;
          if (enter != null &&
              node.hasPrimaryFocus &&
              event is KeyDownEvent &&
              (event.logicalKey == LogicalKeyboardKey.enter ||
                  event.logicalKey == LogicalKeyboardKey.numpadEnter) &&
              HardwareKeyboard.instance.logicalKeysPressed.length == 1) {
            enter();
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: Semantics(
          container: true,
          explicitChildNodes: true,
          label: widget.label,
          child: Container(
            width: PreviewFrame.width,
            decoration: BoxDecoration(
              color: palette.bg1,
              borderRadius: AppRadii.of(context).dialogRadius,
              border: Border.all(color: palette.border),
              boxShadow: [
                BoxShadow(
                  color: palette.shadow,
                  offset: const Offset(0, 18),
                  blurRadius: 36,
                  spreadRadius: -14,
                ),
              ],
            ),
            child: Material(
              type: MaterialType.transparency,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
                      child: widget.child,
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                    child: widget.actions,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// What would happen to the branches, before it does.
class PreviewCard extends ConsumerStatefulWidget {
  const PreviewCard({
    required this.repo,
    required this.open,
    required this.preview,
    required this.onConfirm,
    required this.onClose,
    super.key,
  });

  final RepoLocation repo;
  final OpenPreview open;

  /// Null while it is worked out.
  final AsyncValue<BranchPreview> preview;
  final ValueChanged<BranchPreview> onConfirm;
  final VoidCallback onClose;

  @override
  ConsumerState<PreviewCard> createState() => _PreviewCardState();
}

class _PreviewCardState extends ConsumerState<PreviewCard> {
  PreviewController get _controller =>
      ref.read(openPreviewProvider(widget.repo.id).notifier);

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    final request = widget.open.request;
    final preview = widget.preview.value;
    final ready = preview?.canConfirm ?? false;
    final confirm = ready ? () => widget.onConfirm(preview!) : null;
    final pushed = (preview?.pushed ?? 0) > 0;
    final notes = preview == null ? const <String>[] : previewNotes(preview);
    final small = typography.meta.copyWith(color: palette.fg2);
    return PreviewFrame(
      label: 'Preview: ${previewTitle(request)}',
      startInside: widget.open.chooses,
      onEnter: request.action == PreviewAction.addTo ? confirm : null,
      onClose: widget.onClose,
      actions: Row(
        children: [
          Expanded(
            child: Magnetic(
              enabled: ready,
              child: AppButton.primary(
                label: previewVerb(request.action),
                onPressed: confirm,
              ),
            ),
          ),
          SizedBox(width: spacing.sm),
          AppButton.secondary(label: 'Cancel', onPressed: widget.onClose),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            previewTitle(request),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: typography.title.copyWith(color: palette.fg0),
          ),
          const SizedBox(height: 4),
          if (widget.preview.hasError || preview?.refusal != null)
            const SizedBox.shrink()
          else
            // One child: a control below that moved would lose the focus.
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  preview == null
                      ? 'Working out what changes…'
                      : previewChange(preview),
                  style: typography.body.copyWith(
                    color: pushed ? palette.accentWarn : palette.fg2,
                    fontWeight: pushed ? FontWeight.w600 : null,
                  ),
                ),
                if (ready && request.action != PreviewAction.addTo)
                  Text(nothingMovedYet, style: small),
              ],
            ),
          if (widget.open.chooses) ...[
            SizedBox(height: spacing.sm),
            _Ends(
              request: request,
              onChoose: () => unawaited(_chooseTarget()),
              onSwap: _controller.swap,
            ),
          ],
          if (request.action == PreviewAction.addTo && ready) ...[
            SizedBox(height: spacing.xs),
            _MadeAgain(commits: preview!.replayed),
          ],
          if (const {
            PreviewAction.merge,
            PreviewAction.rebase,
          }.contains(request.action)) ...[
            const SizedBox(height: 10),
            _choices(request),
          ],
          if (widget.open.moved)
            PreviewStrip(
              ground: palette.warnBg,
              ink: palette.accentWarn,
              text: request.action == PreviewAction.addTo
                  ? 'Something changed in the meantime. This is how it is '
                        'now: confirm again.'
                  : 'A branch moved in the meantime. This is how it is '
                        'now: confirm again.',
            ),
          const SizedBox(height: 10),
          _outcome(palette, preview),
          for (final note in notes) ...[
            SizedBox(height: spacing.sm),
            Text(note, style: small),
          ],
          if (ready && preview!.commands.isNotEmpty) ...[
            SizedBox(height: spacing.sm),
            PreviewCommands(commands: preview.commands),
          ],
        ],
      ),
    );
  }

  Widget _choices(PreviewRequest request) => Row(
    mainAxisAlignment: MainAxisAlignment.spaceBetween,
    children: [
      Flexible(
        child: SegmentedChoice<PreviewAction>(
          label: 'How to join the branches',
          options: {
            for (final action in const [
              PreviewAction.merge,
              PreviewAction.rebase,
            ])
              action: previewVerb(action),
          },
          value: request.action,
          onChanged: _controller.act,
        ),
      ),
      if (request.action == PreviewAction.merge)
        Builder(
          builder: (button) => AppIconButton(
            icon: Icons.tune,
            tooltip: 'How to merge: ${_strategies[request.strategy]}',
            selected: request.strategy != MergeStrategy.defaultStrategy,
            onPressed: () => unawaited(_chooseStrategy(button, request)),
          ),
        ),
    ],
  );

  static const _strategies = {
    MergeStrategy.defaultStrategy: 'Fast-forward if possible',
    MergeStrategy.noFF: 'Always make a merge commit',
    MergeStrategy.squash: 'Squash: stage the changes, no commit',
    MergeStrategy.noCommit: 'Prepare the merge, do not commit',
  };

  Future<void> _chooseStrategy(
    BuildContext button,
    PreviewRequest request,
  ) async {
    final picked = await AppContextMenu.showFor<MergeStrategy>(
      button,
      entries: [
        for (final MapEntry(key: strategy, value: name) in _strategies.entries)
          AppMenuItem(
            value: strategy,
            label: name,
            selected: strategy == request.strategy,
          ),
      ],
    );
    if (picked != null && mounted) _controller.mergeBy(picked);
  }

  Future<void> _chooseTarget() async {
    final branches = await ref.read(branchesProvider(widget.repo).future);
    if (!mounted) return;
    final source = widget.open.request.source;
    final ends = {
      for (final branch in branches)
        if (endOf(branch) != source) branch.name: endOf(branch),
    };
    final picked = await showDialog<String>(
      context: context,
      builder: (_) => BranchPickerDialog(
        title: 'Choose the other branch',
        branches: ends.keys.toList(),
      ),
    );
    if (picked != null && mounted) _controller.choose(ends[picked]!);
  }

  /// What git would meet on the way, or why it cannot start.
  Widget _outcome(AppPalette palette, BranchPreview? preview) {
    if (widget.preview.hasError && preview == null) {
      return PreviewStrip(
        ground: palette.warnBg,
        ink: palette.accentWarn,
        text:
            'This cannot be worked out: '
            '${errorSentence(widget.preview.error!)}',
      );
    }
    if (preview?.refusal case final refusal?) {
      return PreviewStrip(
        ground: palette.warnBg,
        ink: palette.accentWarn,
        text: refusal,
      );
    }
    if (preview?.result == PreviewResult.upToDate) {
      return const SizedBox.shrink();
    }
    return switch (preview?.conflicts ?? const ConflictsPending()) {
      ConflictsPending() => PreviewStrip(
        ground: palette.bg2,
        ink: palette.fg2,
        text: 'Looking for conflicts…',
      ),
      NoConflicts() => PreviewStrip(
        ground: palette.addedBg,
        ink: palette.onAdded,
        text: 'No conflicts expected',
      ),
      final ConflictsExpected conflicts => PreviewStrip(
        ground: palette.warnBg,
        ink: palette.accentWarn,
        text: conflictWords(conflicts),
        more: conflictPlace(conflicts),
      ),
      ConflictsUnknown(:final reason) => PreviewStrip(
        ground: palette.bg2,
        ink: palette.fg0,
        text: 'Conflicts cannot be foreseen',
        more: reason,
      ),
    };
  }
}

/// The two branches, where they are not chosen by a drag.
class _Ends extends StatelessWidget {
  const _Ends({
    required this.request,
    required this.onChoose,
    required this.onSwap,
  });

  final PreviewRequest request;
  final VoidCallback onChoose;
  final VoidCallback onSwap;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    final PreviewRequest(:action, :source, :target) = request;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '${source.name} ${action == PreviewAction.rebase ? 'onto' : 'into'}',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: typography.meta.copyWith(color: palette.fg2),
        ),
        SizedBox(height: spacing.xs),
        Row(
          children: [
            Expanded(
              child: AppInteractiveSurface(
                onTap: onChoose,
                semanticLabel: 'Other branch: ${target.name}',
                height: spacing.compactControlHeight,
                alignment: null,
                padding: EdgeInsets.only(left: spacing.sm, right: spacing.xs),
                baseColor: palette.bg1,
                hoverColor: palette.bg3,
                borderColor: palette.borderStrong,
                child: (context, visual) => Row(
                  children: [
                    Expanded(
                      child: Text(
                        target.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: typography.body.copyWith(color: palette.fg0),
                      ),
                    ),
                    Icon(Icons.unfold_more, size: 16, color: palette.fg2),
                  ],
                ),
              ),
            ),
            if (!source.isCommit && !source.isHead) ...[
              SizedBox(width: spacing.xs),
              AppIconButton(
                icon: Icons.swap_vert,
                tooltip: 'Swap the branches',
                onPressed: onSwap,
              ),
            ],
          ],
        ),
      ],
    );
  }
}

/// The commits that are made again, the target of the addition first.
class _MadeAgain extends StatelessWidget {
  const _MadeAgain({required this.commits});

  final List<CommitInfo> commits;

  /// How many fit without a scroll.
  static const _most = 5;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    final style = typography.body.copyWith(color: palette.fg0);
    final shown = commits.length > _most ? _most - 1 : commits.length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final commit in commits.take(shown))
          Padding(
            padding: EdgeInsets.only(top: spacing.xs),
            child: Row(
              children: [
                Text(
                  commit.sha.short(),
                  style: typography.monoSmall.copyWith(color: palette.fg2),
                ),
                SizedBox(width: spacing.sm),
                Expanded(
                  child: Text(
                    commit.summary.isEmpty ? 'No message' : commit.summary,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: style,
                  ),
                ),
              ],
            ),
          ),
        if (shown < commits.length)
          Padding(
            padding: EdgeInsets.only(top: spacing.xs),
            child: Text(
              'and ${commits.length - shown} more commits after them',
              style: typography.meta.copyWith(color: palette.fg2),
            ),
          ),
      ],
    );
  }
}

/// One thing to know before confirming.
class PreviewStrip extends StatelessWidget {
  const PreviewStrip({
    required this.ground,
    required this.ink,
    required this.text,
    this.more,
    super.key,
  });

  final Color ground;
  final Color ink;
  final String text;
  final String? more;

  @override
  Widget build(BuildContext context) {
    final typography = AppTypography.of(context);
    return Semantics(
      liveRegion: true,
      child: Container(
        width: double.infinity,
        margin: const EdgeInsets.only(top: 2),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: ground,
          borderRadius: AppRadii.of(context).controlRadius,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(text, style: typography.bodyStrong.copyWith(color: ink)),
            if (more case final more?)
              Text(more, style: typography.meta.copyWith(color: ink)),
          ],
        ),
      ),
    );
  }
}

/// The commands git is given, to read or to copy.
class PreviewCommands extends StatelessWidget {
  const PreviewCommands({required this.commands, super.key});

  final List<List<String>> commands;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final text = [
      for (final command in commands)
        commandLine(
          command,
          windows: Theme.of(context).platform == TargetPlatform.windows,
        ),
    ].join('\n');
    return Container(
      decoration: BoxDecoration(
        color: palette.bg2,
        borderRadius: AppRadii.of(context).controlRadius,
      ),
      padding: const EdgeInsets.fromLTRB(10, 2, 2, 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 7),
              child: Text(
                text,
                style: AppTypography.of(
                  context,
                ).monoSmall.copyWith(color: palette.fg0),
              ),
            ),
          ),
          AppIconButton(
            icon: Icons.copy,
            iconSize: 15,
            tooltip: 'Copy the commands',
            onPressed: () =>
                unawaited(Clipboard.setData(ClipboardData(text: text))),
          ),
        ],
      ),
    );
  }
}
