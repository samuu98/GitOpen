import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/git/branch_preview.dart';
import 'package:gitopen/application/git/merge_outcome.dart';
import 'package:gitopen/application/git/repo_state_provider.dart';
import 'package:gitopen/application/main_view_provider.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/refs/branch.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/git/repo_on_screen.dart';
import 'package:gitopen/ui/operations/action_feedback.dart';

/// The preview card on screen: what it is about, and how far it got.
final class OpenPreview {
  const OpenPreview({
    required this.request,
    this.chooses = false,
    this.applying,
    this.moved = false,
  });

  final PreviewRequest request;

  /// Opened without a drag, so the other branch can be chosen in it.
  final bool chooses;

  /// What was confirmed and is running now: the card is away, and the graph
  /// keeps the drawing until the real one is there.
  final BranchPreview? applying;

  /// A branch moved after the person read the card.
  final bool moved;
}

final openPreviewProvider =
    NotifierProvider.family<PreviewController, OpenPreview?, RepoId>(
      PreviewController.new,
    );

/// The card of Changes, about adding what is staged to a commit.
final openAdditionProvider =
    NotifierProvider.family<PreviewController, OpenPreview?, RepoId>(
      PreviewController.new,
    );

class PreviewController extends Notifier<OpenPreview?> {
  PreviewController(RepoId _);

  @override
  OpenPreview? build() => null;

  void open(PreviewRequest request, {bool chooses = false}) =>
      state = OpenPreview(request: request, chooses: chooses);

  void close() => state = null;

  bool isCurrent(OpenPreview open) => ref.mounted && identical(state, open);

  void _ask(PreviewRequest request) =>
      state = OpenPreview(request: request, chooses: state!.chooses);

  void act(PreviewAction action) {
    final now = state!.request;
    _ask(
      PreviewRequest(
        action: action,
        source: now.source,
        target: now.target,
        strategy: now.strategy,
      ),
    );
  }

  void mergeBy(MergeStrategy strategy) {
    final now = state!.request;
    _ask(
      PreviewRequest(
        action: now.action,
        source: now.source,
        target: now.target,
        strategy: strategy,
      ),
    );
  }

  void choose(PreviewEnd target) {
    final now = state!.request;
    _ask(
      PreviewRequest(
        action: now.action,
        source: now.source,
        target: target,
        strategy: now.strategy,
      ),
    );
  }

  void swap() {
    final now = state!.request;
    _ask(
      PreviewRequest(
        action: now.action,
        source: now.target,
        target: now.source,
        strategy: now.strategy,
      ),
    );
  }

  void tellMoved() => state = OpenPreview(
    request: state!.request,
    chooses: state!.chooses,
    moved: true,
  );

  /// Puts the card away while [confirmed] runs, or brings it back with null.
  OpenPreview apply(BranchPreview? confirmed) => state = OpenPreview(
    request: state!.request,
    chooses: state!.chooses,
    applying: confirmed,
  );
}

/// The future of a request, worked out again whenever the branches, the files
/// or an operation in progress change.
final branchPreviewProvider = StreamProvider.autoDispose
    .family<BranchPreview, (RepoLocation, PreviewRequest)>((ref, key) {
      final (repo, request) = key;
      ref
        ..watch(
          branchesProvider(repo).select(
            (branches) => branches.value
                ?.map((b) => '${b.fullName} ${b.tipSha}')
                .join('\n'),
          ),
        )
        ..watch(repoStatusProvider(repo).select((status) => status.value))
        ..watch(repoStateProvider(repo).select((state) => state.value));
      return ref.watch(branchPreviewReaderProvider).foresee(repo, request);
    }, retry: (_, _) => null);

/// The preview to draw in the graph: the one of the card, or the last one while
/// the next is worked out. It tells only what changes the drawing, because to
/// draw every row again takes longer than a frame should.
final drawnPreviewProvider = NotifierProvider.autoDispose
    .family<DrawnPreview, BranchPreview?, RepoLocation>(DrawnPreview.new);

class DrawnPreview extends Notifier<BranchPreview?> {
  DrawnPreview(this._repo);

  final RepoLocation _repo;
  BranchPreview? _last;

  @override
  BranchPreview? build() {
    final open = ref.watch(openPreviewProvider(_repo.id));
    if (open == null) return _last = null;
    final next =
        open.applying ??
        ref.watch(branchPreviewProvider((_repo, open.request))).value;
    return _last = next ?? _last;
  }

  @override
  bool updateShouldNotify(BranchPreview? previous, BranchPreview? next) =>
      !sameDrawing(previous, next);
}

/// Whether the graph has just become what the preview said, while the rest of
/// the window is still read again: the motion is the feedback, and nothing
/// should cover it.
final previewLandingProvider =
    NotifierProvider.family<PreviewLanding, bool, RepoId>(PreviewLanding.new);

class PreviewLanding extends Notifier<bool> {
  PreviewLanding(RepoId _);

  @override
  bool build() {
    ref.listen(busyProvider, (_, busy) {
      if (busy.actions.isEmpty) state = false;
    });
    return false;
  }

  void start() => state = ref.read(busyProvider).actions.isNotEmpty;
}

/// Whether the graph looks the same with [a] and with [b].
bool sameDrawing(BranchPreview? a, BranchPreview? b) =>
    a?.request == b?.request &&
    a?.tips == b?.tips &&
    a?.canConfirm == b?.canConfirm &&
    a?.result == b?.result &&
    identical(a?.replayed, b?.replayed);

/// The end that stands for [branch].
PreviewEnd endOf(Branch branch) => branch.isRemote
    ? PreviewEnd.remote(branch.name)
    : PreviewEnd.local(branch.name);

/// Opens the card on History without a drag. Without a [source] it is about
/// the current branch, and without a [target] the other end is the current
/// branch, or the main one when [source] is the current branch itself.
Future<void> openBranchPreview(
  WidgetRef ref,
  RepoLocation repo, {
  PreviewEnd? source,
  PreviewEnd? target,
  PreviewAction? action,
}) async {
  final branches = await ref.read(branchesProvider(repo).future);
  if (!ref.context.mounted || !isOnScreen(ref.context, repo)) return;
  final current = switch (branches.where((b) => b.isCurrent).firstOrNull) {
    final branch? => endOf(branch),
    null => const PreviewEnd.head(),
  };
  final from = source ?? current;
  final to = target ?? (from == current ? _mainOf(branches, from) : current);
  if (to == null) {
    ref
        .read(actionFeedbackProvider)
        .showActionFailure('There is no other branch in this repository.');
    return;
  }
  if (!await showGraphForPreview(ref, repo)) return;
  ref
      .read(openPreviewProvider(repo.id).notifier)
      .open(
        PreviewRequest(
          action: action ?? firstPossible(from, to),
          source: from,
          target: to,
        ),
        chooses: true,
      );
}

/// Goes to History, unless an operation in progress takes its place.
Future<bool> showGraphForPreview(WidgetRef ref, RepoLocation repo) async {
  final running = await ref.read(repoStateProvider(repo).future);
  if (!ref.context.mounted || !isOnScreen(ref.context, repo)) return false;
  if (running != InProgressOp.none && running != InProgressOp.bisect) {
    ref
        .read(actionFeedbackProvider)
        .showActionFailure(
          'Another operation is in progress: finish it or abort it first.',
        );
    return false;
  }
  if (!ref.read(appSettingsProvider).branchDrawerPinned) {
    ref.read(branchDrawerRequestProvider.notifier).state = false;
  }
  showView(ref, MainView.graph);
  return true;
}

/// A merge, unless only a rebase can join the two.
PreviewAction firstPossible(PreviewEnd source, PreviewEnd target) =>
    whyNever(PreviewAction.merge, source, target) != null &&
        whyNever(PreviewAction.rebase, source, target) == null
    ? PreviewAction.rebase
    : PreviewAction.merge;

PreviewEnd? _mainOf(List<Branch> branches, PreviewEnd but) {
  final others = [
    for (final branch in branches)
      if (endOf(branch) != but) branch,
  ];
  for (final name in const ['main', 'master', 'develop']) {
    for (final branch in others) {
      if (!branch.isRemote && branch.name == name) return endOf(branch);
    }
  }
  final first = others.where((b) => !b.isRemote).followedBy(others).firstOrNull;
  return first == null ? null : endOf(first);
}
