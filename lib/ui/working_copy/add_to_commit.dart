import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:gitopen/application/git/branch_preview.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/commits/commit_info.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/merge_preview/confirm_preview.dart';
import 'package:gitopen/ui/merge_preview/open_preview.dart';
import 'package:gitopen/ui/merge_preview/preview_card.dart';
import 'package:gitopen/ui/operations/action_feedback.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:gitopen/ui/working_copy/commit_action.dart';
import 'package:gitopen/ui/working_copy/staging.dart';

const _notReady = 'Not added: some of what was taken is not ready.';
const _label = 'Add to commit';

/// How the person knows [commit].
String nameOfCommit(CommitInfo commit) =>
    commit.summary.isEmpty ? commit.sha.short() : commit.summary;

/// Opens the card that says what adding the lines taken to [commit] would do.
Future<void> askToAdd(
  WidgetRef ref,
  RepoLocation repo,
  CommitInfo commit,
) async {
  final cards = ref.read(openAdditionProvider(repo.id).notifier);
  final feedback = ref.read(actionFeedbackProvider);
  // What was just taken goes with the rest.
  if (!await ref.read(stagingProvider(repo).notifier).settled) {
    feedback.showActionFailure(_notReady, label: _label);
    return;
  }
  cards.open(
    PreviewRequest(
      action: PreviewAction.addTo,
      source: const PreviewEnd.head(),
      target: PreviewEnd.commit(commit.sha, name: nameOfCommit(commit)),
    ),
  );
}

/// The card of an addition, at the bottom of the commit being built.
class AdditionCard extends ConsumerWidget {
  const AdditionCard({required this.repo, super.key});
  final RepoLocation repo;

  Future<void> _confirm(
    BuildContext context,
    WidgetRef ref,
    BranchPreview shown,
  ) => ref.read(commitActionProvider.notifier).hold(repo, () async {
    final feedback = ref.read(actionFeedbackProvider);
    if (!await ref.read(stagingProvider(repo).notifier).settled) {
      feedback.showActionFailure(_notReady, label: _label);
      return;
    }
    if (!context.mounted) return;
    await confirmPreview(
      context,
      ref,
      repo,
      shown,
      sign:
          ref.read(commitDraftsProvider.notifier).of(repo.id).sign ??
          ref.read(appSettingsProvider).gpgSignByDefault,
    );
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final open = ref.watch(openAdditionProvider(repo.id));
    final cards = ref.read(openAdditionProvider(repo.id).notifier);
    return PreviewCardPlace(
      onTapElsewhere: cards.close,
      card: open == null || open.applying != null
          ? null
          : PreviewCard(
              key: ValueKey(open.request),
              repo: repo,
              open: open,
              preview: ref.watch(branchPreviewProvider((repo, open.request))),
              onConfirm: (shown) => unawaited(_confirm(context, ref, shown)),
              onClose: cards.close,
            ),
    );
  }
}

/// What a drag from the commit box carries: whatever is taken when it lands.
final class TakenLoad {
  const TakenLoad();
}

/// Whether the lines taken are held over the window. Escape lets them go.
final takenHeldProvider = StateProvider<bool>((_) => false);

/// Lets the lines taken be dragged with the mouse out of [child].
class TakenDrag extends ConsumerStatefulWidget {
  const TakenDrag({
    required this.enabled,
    required this.words,
    required this.child,
    super.key,
  });
  final bool enabled;

  /// What is held, next to the pointer.
  final ValueGetter<String> words;
  final Widget child;

  @override
  ConsumerState<TakenDrag> createState() => _TakenDragState();
}

class _TakenDragState extends ConsumerState<TakenDrag> {
  late final StateController<bool> _held = ref.read(takenHeldProvider.notifier);
  bool _listens = false;

  @override
  void dispose() {
    if (_listens) HardwareKeyboard.instance.removeHandler(_onKey);
    super.dispose();
  }

  bool _onKey(KeyEvent event) {
    if (event.logicalKey != LogicalKeyboardKey.escape || !_held.state) {
      return false;
    }
    _held.state = false;
    return true;
  }

  void _start() {
    HardwareKeyboard.instance.addHandler(_onKey);
    _listens = true;
    _held.state = true;
  }

  void _end() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    _listens = false;
    _held.state = false;
  }

  @override
  Widget build(BuildContext context) => _MouseDraggable(
    data: const TakenLoad(),
    maxSimultaneousDrags: widget.enabled ? 1 : 0,
    dragAnchorStrategy: pointerDragAnchorStrategy,
    onDragStarted: _start,
    // The commit box can go away under a drag, which still ends.
    onDragEnd: (_) => _end(),
    feedback: _HeldLines(words: widget.words),
    child: MouseRegion(
      cursor: widget.enabled ? SystemMouseCursors.grab : MouseCursor.defer,
      child: widget.child,
    ),
  );
}

/// A finger scrolls the lines instead.
class _MouseDraggable extends Draggable<TakenLoad> {
  const _MouseDraggable({
    required super.child,
    required super.feedback,
    super.data,
    super.maxSimultaneousDrags,
    super.dragAnchorStrategy,
    super.onDragStarted,
    super.onDragEnd,
  });

  @override
  MultiDragGestureRecognizer createRecognizer(
    GestureMultiDragStartCallback onStart,
  ) => ImmediateMultiDragGestureRecognizer(
    supportedDevices: const {PointerDeviceKind.mouse},
  )..onStart = onStart;
}

/// Above the pointer, so the commit under it can be read.
class _HeldLines extends ConsumerWidget {
  const _HeldLines({required this.words});
  final ValueGetter<String> words;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(takenHeldProvider)) return const SizedBox.shrink();
    final palette = AppPalette.of(context);
    return FractionalTranslation(
      translation: const Offset(-.5, -1),
      child: Padding(
        padding: const EdgeInsets.only(bottom: 32),
        child: Material(
          type: MaterialType.transparency,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: palette.bg1,
              borderRadius: AppRadii.of(context).controlRadius,
              border: Border.all(color: palette.borderStrong),
              boxShadow: [
                BoxShadow(
                  color: palette.shadow,
                  offset: const Offset(0, 8),
                  blurRadius: 18,
                  spreadRadius: -8,
                ),
              ],
            ),
            child: Text(
              words(),
              style: AppTypography.of(
                context,
              ).bodyStrong.copyWith(color: palette.fg0),
            ),
          ),
        ),
      ),
    );
  }
}

/// A place the lines taken can be dropped on, lit while they are over it.
class TakenTarget extends ConsumerWidget {
  const TakenTarget({required this.onDrop, required this.builder, super.key});
  final VoidCallback onDrop;
  final Widget Function(BuildContext context, {required bool lit}) builder;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final held = ref.watch(takenHeldProvider);
    return DragTarget<TakenLoad>(
      onAcceptWithDetails: (_) {
        if (ref.read(takenHeldProvider)) onDrop();
      },
      builder: (context, over, _) =>
          builder(context, lit: held && over.isNotEmpty),
    );
  }
}
