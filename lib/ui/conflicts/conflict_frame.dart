import 'package:flutter/material.dart';
import 'package:gitopen/application/git/stopped_operation.dart';
import 'package:gitopen/ui/common/app_context_menu.dart';
import 'package:gitopen/ui/common/app_icon_button.dart';
import 'package:gitopen/ui/common/app_interactive_surface.dart';
import 'package:gitopen/ui/conflicts/conflict_side_card.dart';
import 'package:gitopen/ui/conflicts/conflict_words.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// The top of the conflict view: which file and conflict, and the ways out.
class ConflictHeader extends StatelessWidget {
  const ConflictHeader({
    required this.path,
    required this.position,
    required this.files,
    required this.menu,
    required this.stacked,
    super.key,
    this.explanation,
    this.stopped,
    this.onFile,
    this.onPrevious,
    this.onNext,
    this.onSkip,
    this.onAbort,
  });

  final String path;

  /// "Conflict 1 of 2, one file left after this".
  final String position;

  /// Every file in conflict.
  final List<String> files;
  final ValueChanged<String>? onFile;
  final StoppedOperation? stopped;

  /// What happened to the file, when that is not two texts to put together.
  final String? explanation;

  /// The rest of what can be done with the file. An item without an action
  /// cannot be chosen now.
  final List<(String, VoidCallback?)> menu;

  /// The conflicts before and after in the file.
  final VoidCallback? onPrevious;
  final VoidCallback? onNext;
  final VoidCallback? onSkip;
  final VoidCallback? onAbort;
  final bool stacked;

  Widget _name(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final name = Text(
      path,
      maxLines: stacked ? 3 : 1,
      overflow: TextOverflow.ellipsis,
      style: AppTypography.of(context).title.copyWith(color: palette.fg0),
    );
    if (files.length < 2 || onFile == null) {
      return Tooltip(message: path, child: name);
    }
    return Builder(
      builder: (context) => AppInteractiveSurface(
        semanticLabel: '$path, choose another file',
        tooltip: '$path\nChoose another file',
        alignment: null,
        hoverColor: palette.bg3,
        padding: EdgeInsets.symmetric(vertical: spacing.xxs),
        onTap: () async {
          final chosen = await AppContextMenu.showFor<String>(
            context,
            entries: [
              for (final file in files)
                AppMenuItem(value: file, label: file, selected: file == path),
            ],
          );
          if (chosen != null) onFile!(chosen);
        },
        child: (context, visual) => Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(child: name),
            Icon(
              Icons.expand_more,
              size: spacing.lg,
              color: palette.fg2,
            ),
          ],
        ),
      ),
    );
  }

  Widget _position(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Flexible(
        child: Text(
          position,
          maxLines: stacked ? 2 : 1,
          overflow: TextOverflow.ellipsis,
          style: AppTypography.of(
            context,
          ).body.copyWith(color: AppPalette.of(context).fg2),
        ),
      ),
      if (onPrevious != null && onNext != null) ...[
        SizedBox(width: AppSpacing.of(context).xxs),
        AppIconButton(
          icon: Icons.keyboard_arrow_up,
          iconSize: AppSpacing.of(context).lg,
          tooltip: 'Previous conflict (Alt+Up)',
          onPressed: onPrevious,
        ),
        AppIconButton(
          icon: Icons.keyboard_arrow_down,
          iconSize: AppSpacing.of(context).lg,
          tooltip: 'Following conflict (Alt+Down)',
          onPressed: onNext,
        ),
      ],
    ],
  );

  Widget _actions(BuildContext context) {
    final stopped = this.stopped;
    return Wrap(
      spacing: AppSpacing.of(context).sm,
      runSpacing: AppSpacing.of(context).xxs,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (onSkip != null)
          QuietButton(
            label: 'Skip for now',
            tooltip: 'Go to the next one, and come back to this later',
            onPressed: onSkip,
          ),
        if (stopped != null)
          AppButton.secondary(
            compact: true,
            label: stepLabel(stopped, OperationStep.abort),
            tooltip: stepLine(stopped, OperationStep.abort),
            onPressed: onAbort,
          ),
        Builder(
          builder: (context) => AppIconButton(
            icon: Icons.more_horiz,
            iconSize: AppSpacing.of(context).lg,
            tooltip: 'More for this file',
            onPressed: () async {
              final chosen = await AppContextMenu.showFor<VoidCallback>(
                context,
                entries: [
                  for (final (label, action) in menu)
                    AppMenuItem(
                      value: action ?? () {},
                      label: label,
                      enabled: action != null,
                    ),
                ],
              );
              chosen?.call();
            },
          ),
        ),
      ],
    );
  }

  /// What the abort button does to the commits, where there are some to lose.
  Widget? _abortLine(BuildContext context) => switch (stopped) {
    null || StoppedOperation(op: InProgressOp.merge) => null,
    final stopped => Text(
      stepLine(stopped, OperationStep.abort),
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      textAlign: stacked ? TextAlign.start : TextAlign.end,
      style: AppTypography.of(
        context,
      ).meta.copyWith(color: AppPalette.of(context).fg2),
    ),
  };

  @override
  Widget build(BuildContext context) {
    final spacing = AppSpacing.of(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide =
            constraints.maxWidth >= MediaQuery.textScalerOf(context).scale(900);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: spacing.xxs,
          children: [
            if (stacked) ...[
              _name(context),
              _position(context),
              _actions(context),
              ?_abortLine(context),
            ] else ...[
              Row(
                spacing: spacing.md,
                children: [
                  Expanded(
                    child: Row(
                      spacing: spacing.md,
                      children: [
                        Flexible(child: _name(context)),
                        if (wide) _position(context),
                      ],
                    ),
                  ),
                  _actions(context),
                ],
              ),
              if (!wide || _abortLine(context) != null)
                Row(
                  spacing: spacing.md,
                  children: [
                    if (!wide) _position(context),
                    Expanded(child: _abortLine(context) ?? const SizedBox()),
                  ],
                ),
            ],
            if (explanation case final text?)
              Text(
                text,
                style: AppTypography.of(
                  context,
                ).body.copyWith(color: AppPalette.of(context).fg0),
              ),
          ],
        );
      },
    );
  }
}

/// Something about the file the user has to know, with what to do about it.
class ConflictNotice extends StatelessWidget {
  const ConflictNotice({
    required this.text,
    super.key,
    this.actions = const [],
  });
  final String text;
  final List<(String, VoidCallback)> actions;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    return Semantics(
      liveRegion: true,
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: spacing.md,
          vertical: spacing.sm,
        ),
        decoration: BoxDecoration(
          color: palette.warnBg,
          borderRadius: AppRadii.of(context).panelRadius,
        ),
        child: Wrap(
          spacing: spacing.md,
          runSpacing: spacing.xs,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              text,
              style: AppTypography.of(
                context,
              ).body.copyWith(color: palette.fg0),
            ),
            for (final (label, action) in actions)
              AppButton.secondary(
                compact: true,
                label: label,
                onPressed: action,
              ),
          ],
        ),
      ),
    );
  }
}

/// The bottom of the conflict view: the steps of the operation, each with what
/// it does to the commit, and the way on.
class ConflictFooter extends StatelessWidget {
  const ConflictFooter({
    required this.stacked,
    required this.label,
    required this.onGo,
    super.key,
    this.line,
    this.safety,
    this.stopped,
    this.onStep,
  });

  final bool stacked;

  /// That a restore point was taken before the operation.
  final String? safety;

  /// The way on, and what it does.
  final String label;
  final String? line;
  final VoidCallback? onGo;
  final StoppedOperation? stopped;

  /// Skips the commit or commits it empty.
  final ValueChanged<OperationStep>? onStep;

  @override
  Widget build(BuildContext context) {
    final spacing = AppSpacing.of(context);
    final stopped = this.stopped;
    final steps = [
      if (stopped != null)
        for (final step in stopped.steps)
          if (step == OperationStep.skip || step == OperationStep.commitEmpty)
            StepWithLine(
              stopped: stopped,
              step: step,
              onPressed: onStep == null ? null : () => onStep!(step),
            ),
      if (safety case final safety?)
        Text(
          safety,
          style: AppTypography.of(
            context,
          ).caption.copyWith(color: AppPalette.of(context).fg2),
        ),
    ];
    final note = line == null
        ? null
        : Text(
            line!,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            textAlign: stacked ? TextAlign.start : TextAlign.end,
            style: AppTypography.of(
              context,
            ).body.copyWith(color: AppPalette.of(context).fg2),
          );
    final go = AppButton.primary(
      compact: true,
      label: label,
      tooltip: 'Ctrl+Enter',
      onPressed: onGo,
    );
    if (stacked) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: spacing.sm,
        children: [...steps, ?note, go],
      );
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      spacing: spacing.md,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: spacing.xs,
            children: steps,
          ),
        ),
        if (note != null)
          Expanded(
            child: Container(
              constraints: BoxConstraints(
                minHeight: spacing.compactControlHeight,
              ),
              alignment: Alignment.centerRight,
              child: note,
            ),
          ),
        go,
      ],
    );
  }
}

/// The button of a step, and beside it what it does to the commit.
class StepWithLine extends StatelessWidget {
  const StepWithLine({
    required this.stopped,
    required this.step,
    required this.onPressed,
    super.key,
  });
  final StoppedOperation stopped;
  final OperationStep step;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final line = stepLine(stopped, step);
    final button = AppButton(
      compact: true,
      kind: step == OperationStep.resume
          ? AppButtonKind.primary
          : AppButtonKind.secondary,
      label: stepLabel(stopped, step),
      onPressed: onPressed,
    );
    final words = Tooltip(
      message: line,
      child: Text(
        line,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: AppTypography.of(
          context,
        ).body.copyWith(color: AppPalette.of(context).fg2),
      ),
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final spacing = AppSpacing.of(context);
        return constraints.maxWidth <
                MediaQuery.textScalerOf(context).scale(320)
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: spacing.xxs,
                children: [button, words],
              )
            : Row(
                spacing: spacing.sm,
                children: [
                  button,
                  Flexible(child: words),
                ],
              );
      },
    );
  }
}
