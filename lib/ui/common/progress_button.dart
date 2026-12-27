import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:gitopen/ui/common/app_context_menu.dart';
import 'package:gitopen/ui/common/app_icon_button.dart';
import 'package:gitopen/ui/common/app_interactive_surface.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// The work a [ProgressButton] shows.
@immutable
class ButtonWork {
  const ButtonWork({
    required this.name,
    this.phase = '',
    this.fraction,
    this.onCancel,
    this.cancelLabel = 'Cancel',
  });

  /// What is going on: "Pulling".
  final String name;

  /// Where it is now: "Receiving objects". Empty before it says.
  final String phase;

  /// How much of [phase] is done. Null when it is not known: no bar then.
  final double? fraction;

  /// Null when it cannot be stopped.
  final VoidCallback? onCancel;

  /// What [onCancel] is called.
  final String cancelLabel;
}

/// Why the work of a [ProgressButton] ended badly.
@immutable
class ButtonFailure {
  const ButtonFailure({
    required this.title,
    required this.repository,
    required this.actionLabel,
    required this.actionIcon,
    required this.expires,
    required this.reason,
    required this.onAction,
    required this.onDismiss,
  });

  final String title;
  final String repository;
  final String actionLabel;
  final IconData actionIcon;
  final DateTime expires;
  final String reason;
  final VoidCallback onAction;
  final VoidCallback onDismiss;
}

/// A button that turns into the progress of its own work, in the same place
/// and with the same width, then says "Done" and is a button again.
class ProgressButton extends StatefulWidget {
  const ProgressButton({
    required this.child,
    required this.work,
    required this.succeeded,
    super.key,
    this.failure,
  });

  /// How long it says "Done".
  static const doneFor = Duration(seconds: 1);

  /// The button at rest. While it is covered it keeps the look it had.
  final Widget child;

  /// Null at rest.
  final ButtonWork? work;

  /// Whether the last work ended well.
  final bool succeeded;

  /// Shown under the button once it is back.
  final ButtonFailure? failure;

  @override
  State<ProgressButton> createState() => _ProgressButtonState();
}

class _ProgressButtonState extends State<ProgressButton>
    with SingleTickerProviderStateMixin {
  /// Where the caret of a split button is, so a double click on the button
  /// does not cancel what its first click started.
  static const double _cancelWidth = 21;

  /// How much the progress covers the button.
  late final AnimationController _cover = AnimationController(
    vsync: this,
    value: widget.work == null ? 0 : 1,
  );

  // Shown only with a failure: Flutter cannot move a shown card along with its
  // button while a list is laid out.
  final OverlayPortalController _card = OverlayPortalController();
  final FocusNode _rest = FocusNode(
    debugLabel: 'button at rest',
    canRequestFocus: false,
    skipTraversal: true,
  );
  final FocusNode _status = FocusNode(
    debugLabel: 'progress',
    skipTraversal: true,
  );
  final FocusNode _progress = FocusNode(
    debugLabel: 'progress and cancel',
    canRequestFocus: false,
    skipTraversal: true,
  );

  late Widget _button = widget.child;
  late ButtonWork? _lastWork = widget.work;

  /// The last known fraction: the bar fades from there.
  late double _filled = widget.work?.fraction ?? 0;

  /// Counts the works, so each one starts with an empty bar.
  int _run = 0;
  Timer? _done;
  Timer? _expiry;
  FocusNode? _before;

  bool get _working => widget.work != null;
  bool get _covered => _working || _done != null;

  @override
  void initState() {
    super.initState();
    if (widget.failure != null) {
      _card.show();
      _expireFailure();
    }
  }

  void _expireFailure() {
    _expiry?.cancel();
    if (widget.failure case final failure?) {
      _expiry = Timer(
        failure.expires.difference(DateTime.now()),
        failure.onDismiss,
      );
    }
  }

  @override
  void didUpdateWidget(ProgressButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.failure?.expires != oldWidget.failure?.expires) {
      _expireFailure();
    }
    if (widget.failure != null && !_card.isShowing) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && widget.failure != null) _card.show();
      });
    }
    final work = widget.work;
    if (work != null) {
      if (oldWidget.work == null) _start();
      _lastWork = work;
      _filled = work.fraction ?? _filled;
    } else if (oldWidget.work != null) {
      _end();
    }
    if (!_covered) _button = widget.child;
  }

  void _start() {
    _done?.cancel();
    _done = null;
    _run++;
    _filled = 0;
    _takeFocus();
    _coverUp(up: true);
  }

  void _end() {
    if (_progress.hasFocus) {
      // The button takes the focus again only once it is built as itself.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        (_before?.context == null
                ? _rest.traversalDescendants.firstOrNull
                : _before)
            ?.requestFocus();
        _before = null;
      });
    }
    if (widget.succeeded) {
      _done = Timer(ProgressButton.doneFor, () {
        setState(() {
          _done = null;
          _button = widget.child;
        });
        _coverUp(up: false);
      });
    } else {
      _coverUp(up: false);
    }
  }

  void _coverUp({required bool up}) {
    final motion = AppMotion.of(context);
    (up
            ? _cover.animateTo(1, duration: motion.fast, curve: motion.curve)
            : _cover.animateBack(0, duration: motion.fast, curve: motion.curve))
        .ignore();
  }

  /// The focus of the button goes to its progress, also when it only comes
  /// back once the work is on: from the dialog that asked first.
  void _takeFocus() {
    if (!_working || !_rest.hasFocus) return;
    _before = FocusManager.instance.primaryFocus;
    _status.requestFocus();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_cover.isAnimating && AppMotion.of(context).fast == Duration.zero) {
      _cover.value = _covered ? 1 : 0;
    }
  }

  @override
  void dispose() {
    _done?.cancel();
    _expiry?.cancel();
    _cover.dispose();
    _rest.dispose();
    _status.dispose();
    _progress.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => OverlayPortal.overlayChildLayoutBuilder(
    controller: _card,
    overlayChildBuilder: _buildCard,
    child: Stack(
      children: [
        AnimatedBuilder(
          animation: _cover,
          // Unseen under its progress, whose edges would show it.
          builder: (context, button) => Opacity(
            opacity: _cover.value == 1 ? 0 : 1,
            alwaysIncludeSemantics: true,
            child: button,
          ),
          child: ExcludeSemantics(
            excluding: _working,
            child: Focus(
              focusNode: _rest,
              canRequestFocus: false,
              skipTraversal: true,
              descendantsAreTraversable: !_working,
              onFocusChange: (_) => _takeFocus(),
              child: _button,
            ),
          ),
        ),
        Positioned.fill(
          child: IgnorePointer(
            // "Done" is only seen: the button under it already answers.
            ignoring: !_working,
            child: AnimatedBuilder(
              animation: _cover,
              builder: (context, _) => _cover.isDismissed
                  ? const SizedBox.shrink()
                  : FadeTransition(
                      opacity: _cover,
                      child: _buildProgress(context),
                    ),
            ),
          ),
        ),
      ],
    ),
  );

  Widget _buildProgress(BuildContext context) {
    final palette = AppPalette.of(context);
    final motion = AppMotion.of(context);
    final work = _lastWork!;
    final onCancel = _working ? work.onCancel : null;
    final radius = AppRadii.of(context).controlRadius;
    return Semantics(
      container: true,
      explicitChildNodes: true,
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.escape): ?onCancel,
        },
        child: Focus(
          focusNode: _progress,
          child: ClipRRect(
            borderRadius: radius,
            child: ColoredBox(
              color: palette.bg3,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  AnimatedOpacity(
                    opacity: _working && work.fraction != null ? 1 : 0,
                    duration: motion.fast,
                    curve: motion.curve,
                    child: TweenAnimationBuilder<double>(
                      key: ValueKey(_run),
                      tween: Tween(begin: 0, end: _filled),
                      duration: motion.normal,
                      curve: motion.curve,
                      builder: (context, filled, child) => Transform.scale(
                        scaleX: filled,
                        alignment: Alignment.centerLeft,
                        child: child,
                      ),
                      child: ColoredBox(color: _fillOf(palette)),
                    ),
                  ),
                  // The words of one face never lie over those of the other.
                  FadeTransition(
                    opacity: _cover.drive(
                      CurveTween(curve: Interval(0.9, 1, curve: motion.curve)),
                    ),
                    child: AnimatedSwitcher(
                      duration: motion.fast,
                      switchInCurve: motion.curve,
                      switchOutCurve: motion.curve.flipped,
                      child: _done != null
                          ? _buildDone(context)
                          : _buildRunning(context, work, onCancel),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildRunning(
    BuildContext context,
    ButtonWork work,
    VoidCallback? onCancel,
  ) => Row(
    key: const ValueKey('running'),
    children: [
      Expanded(child: _buildStatus(context, work)),
      SizedBox(
        width: _cancelWidth,
        child: onCancel == null
            ? null
            : AppInteractiveSurface(
                onTap: onCancel,
                tooltip: work.cancelLabel,
                semanticLabel: '${work.cancelLabel} ${work.name.toLowerCase()}',
                height: double.infinity,
                hoverColor: AppPalette.of(context).bg4,
                borderRadius: AppRadii.of(context).controlRadius,
                child: (context, visual) => Icon(
                  Icons.close,
                  size: AppSpacing.of(context).compactIconSize,
                  color: visual.foreground,
                ),
              ),
      ),
    ],
  );

  Widget _buildStatus(BuildContext context, ButtonWork work) {
    final palette = AppPalette.of(context);
    final fraction = work.fraction;
    final phase = work.phase.isEmpty ? work.name : work.phase;
    final percent = fraction == null ? null : '${(fraction * 100).round()}%';
    return Tooltip(
      message: percent == null ? phase : '$phase, $percent',
      excludeFromSemantics: true,
      child: Focus(
        focusNode: _status,
        includeSemantics: false,
        child: Semantics(
          container: true,
          label: phase == work.name ? work.name : '${work.name}, $phase',
          value: percent,
          excludeSemantics: true,
          child: ListenableBuilder(
            listenable: _status,
            builder: (context, text) => DecoratedBox(
              position: DecorationPosition.foreground,
              decoration: BoxDecoration(
                borderRadius: AppRadii.of(context).controlRadius,
                border: Border.all(
                  color: _status.hasFocus
                      ? palette.interactionFocusRing
                      : Colors.transparent,
                  width: 1.5,
                ),
              ),
              child: text,
            ),
            child: Center(
              child: Padding(
                padding: const EdgeInsets.only(left: 6, right: 4, top: 1),
                child: Text(
                  // The first word is what fits: "Updating", of "Updating
                  // views…".
                  percent ?? phase.split(' ').first,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTypography.of(context).body.copyWith(
                    color: palette.fg0,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildDone(BuildContext context) {
    final palette = AppPalette.of(context);
    return Semantics(
      key: const ValueKey('done'),
      liveRegion: true,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            Icons.check,
            size: AppSpacing.of(context).regularIconSize,
            color: palette.onAdded,
          ),
          SizedBox(width: AppSpacing.of(context).xxs),
          Flexible(
            child: Padding(
              padding: const EdgeInsets.only(top: 1),
              child: Text(
                'Done',
                maxLines: 1,
                style: AppTypography.of(
                  context,
                ).body.copyWith(color: palette.fg0),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCard(BuildContext context, OverlayChildLayoutInfo button) {
    final failure = widget.failure;
    final middle = MatrixUtils.transformPoint(
      button.childPaintTransform,
      button.childSize.center(Offset.zero),
    );
    return GrowUnder(
      opener: button,
      gap: AppSpacing.of(context).xs,
      // Towards the side of the window with more room.
      toLeft: middle.dx > button.overlaySize.width / 2,
      onHidden: () {
        if (mounted && widget.failure == null) _card.hide();
      },
      child: failure == null ? null : _FailureCard(failure: failure),
    );
  }
}

/// The part of the bar that is done: the text on both grounds is the same, and
/// readable on both.
Color _fillOf(AppPalette palette) =>
    Color.lerp(palette.bg3, palette.accentCurrent, 0.3)!;

class _FailureCard extends StatelessWidget {
  const _FailureCard({required this.failure});

  final ButtonFailure failure;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final typography = AppTypography.of(context);
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): failure.onDismiss,
      },
      child: Container(
        width: 340,
        decoration: floatingDecoration(context),
        padding: EdgeInsets.fromLTRB(spacing.md, spacing.xs, spacing.xs, 0),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  Icons.error_outline,
                  size: spacing.lg,
                  color: palette.accentErr,
                ),
                SizedBox(width: spacing.xs),
                Expanded(
                  child: Text(
                    failure.title,
                    style: typography.bodyStrong.copyWith(color: palette.fg0),
                  ),
                ),
                AppIconButton(
                  icon: Icons.close,
                  tooltip: 'Dismiss',
                  onPressed: failure.onDismiss,
                ),
              ],
            ),
            Text(
              'In ${failure.repository}',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: typography.caption.copyWith(color: palette.fg2),
            ),
            Semantics(
              liveRegion: true,
              child: Text(
                failure.reason,
                maxLines: 8,
                overflow: TextOverflow.ellipsis,
                style: typography.body.copyWith(color: palette.fg2),
              ),
            ),
            Padding(
              padding: EdgeInsets.fromLTRB(0, spacing.sm, spacing.xs, 10),
              child: Align(
                alignment: Alignment.centerRight,
                child: AppButton.secondary(
                  label: failure.actionLabel,
                  icon: failure.actionIcon,
                  compact: true,
                  onPressed: failure.onAction,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
