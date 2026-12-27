import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/operations/running_operation.dart';
import 'package:gitopen/application/operations/unlisted_work.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/updates/update_controller.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/services/app_quitter.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:gitopen/ui/working_copy/staging.dart';

/// Something that closing the window would cut in two.
typedef RunningWork = ({String name, String? repo});

@immutable
class ClosingState {
  const ClosingState({this.asks = false, this.work = const []});

  /// Whether the question is on screen.
  final bool asks;
  final List<RunningWork> work;
}

/// The navigator of the window, to know whether something is open over it.
final windowNavigatorProvider = Provider(
  (_) => GlobalKey<NavigatorState>(debugLabel: 'window'),
);

final closingProvider = NotifierProvider<Closing, ClosingState>(Closing.new);

/// Keeps the window open while work runs in it, then closes it.
class Closing extends Notifier<ClosingState> {
  static const _step = Duration(milliseconds: 200);

  bool _decided = false;

  /// The wait for the end of the work, unless it was called off.
  Object? _waiting;
  bool _updateSeen = false;

  @override
  ClosingState build() => const ClosingState();

  /// Whether the window may close now. When it may not, it asks, and the window
  /// closes by itself once the work is over.
  bool mayClose() {
    if (_decided) return true;
    // An update closes the window when nobody expects it: also between two
    // steps of an action, or while a question about one is open.
    final unexpected =
        !_updateSeen &&
        ref.read(updateControllerProvider).phase == UpdatePhase.restarting;
    _updateSeen = _updateSeen || unexpected;
    final work = _running();
    if (work.isEmpty && !unexpected) return true;
    state = ClosingState(asks: work.isNotEmpty, work: work);
    if (_waiting == null) unawaited(_closeAfterWork());
    return false;
  }

  void wait() => state = ClosingState(work: state.work);

  /// The window stays, also once the work is over.
  void keepOpen() {
    _waiting = null;
    state = const ClosingState();
    ref.read(updateControllerProvider.notifier).finishLater();
  }

  void closeAnyway() {
    wait();
    unawaited(_close());
  }

  Future<void> _close() async {
    _decided = true;
    await ref.read(appQuitterProvider)();
  }

  Future<void> _closeAfterWork() async {
    final waiting = _waiting = Object();
    final failedBefore = _failed();
    // One action can be over a moment before the next one of the same request
    // begins.
    for (var quiet = 0; quiet < 2;) {
      await Future<void>.delayed(_step);
      if (!ref.mounted || _decided || _waiting != waiting) return;
      if (_failed().difference(failedBefore).isNotEmpty) {
        // Whoever asked has to see what went wrong.
        return keepOpen();
      }
      final work = _running();
      if (!listEquals(work, state.work)) {
        state = ClosingState(asks: state.asks, work: work);
      }
      quiet = work.isEmpty && !_isAsking ? quiet + 1 : 0;
    }
    state = const ClosingState();
    await _close();
  }

  bool get _isAsking =>
      ref.read(windowNavigatorProvider).currentState?.canPop() ?? false;

  Set<String> _failed() => {
    for (final op in ref.read(operationsProvider))
      if (op.status == OperationStatus.failed) op.id,
  };

  List<RunningWork> _running() {
    final repos = [
      for (final workspace in ref.read(workspaceManagerProvider))
        workspace.location,
    ];
    final operations = ref
        .read(operationsProvider)
        .where((op) => op.status == OperationStatus.running)
        .toList();
    final told = {for (final op in operations) ?op.repo?.id.value};
    return [
      for (final op in operations)
        (name: _name(op.label), repo: op.repo?.displayName),
      for (final action in ref.read(busyProvider).actions)
        if (action.running && !told.contains(action.key.split('/').first))
          (
            name: _name(
              action.label ??
                  (action.key.endsWith('/fetch') ? 'Fetching' : 'Git action'),
            ),
            repo: repos
                .where((repo) => action.key.startsWith('${repo.id.value}/'))
                .firstOrNull
                ?.displayName,
          ),
      for (final repo in repos)
        if (ref.exists(stagingProvider(repo)) &&
            ref.read(stagingProvider(repo)).asked.isNotEmpty)
          (name: 'Staging changes', repo: repo.displayName),
      for (final (:name, :repo) in ref.read(unlistedWorkProvider).running)
        (name: name, repo: repo.displayName),
    ];
  }

  static String _name(String label) =>
      label.endsWith('…') ? label.substring(0, label.length - 1) : label;
}

/// Asks whether to wait for the work the window would cut.
///
/// A layer over the navigator, not a route: a dialog that closes itself at the
/// end of its work would take a route above it away instead.
class ClosingQuestion extends ConsumerStatefulWidget {
  const ClosingQuestion({super.key});

  @override
  ConsumerState<ClosingQuestion> createState() => _ClosingQuestionState();
}

class _ClosingQuestionState extends ConsumerState<ClosingQuestion> {
  final FocusScopeNode _scope = FocusScopeNode(debugLabel: 'closing');

  /// Had the focus before the question took it.
  FocusNode? _before;

  @override
  void dispose() {
    _scope.dispose();
    super.dispose();
  }

  void _followFocus(ClosingState? before, ClosingState now) {
    if (now.asks == (before?.asks ?? false)) return;
    if (now.asks) {
      _before = FocusManager.instance.primaryFocus;
      return;
    }
    final last = _before;
    _before = null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (last?.context != null) last!.requestFocus();
    });
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(closingProvider, _followFocus);
    final (:asks, :work) = ref.watch(
      closingProvider.select((s) => (asks: s.asks, work: s.work)),
    );
    if (!asks) return const SizedBox.shrink();
    final palette = AppPalette.of(context);
    final spacing = AppSpacing.of(context);
    final body = AppTypography.of(context).body;
    final closing = ref.read(closingProvider.notifier);
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): closing.keepOpen,
      },
      child: FocusScope(
        node: _scope,
        autofocus: true,
        child: Stack(
          children: [
            ModalBarrier(dismissible: false, color: palette.scrim),
            Semantics(
              scopesRoute: true,
              namesRoute: true,
              explicitChildNodes: true,
              label: 'GitOpen is still working',
              child: AppDialog(
                title: 'GitOpen is still working',
                width: AppDialog.narrow,
                content: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final (:name, :repo) in work)
                      Padding(
                        padding: EdgeInsets.only(bottom: spacing.xs),
                        child: Text.rich(
                          TextSpan(
                            text: name,
                            children: [
                              if (repo != null)
                                TextSpan(
                                  text: '  $repo',
                                  style: TextStyle(color: palette.fg2),
                                ),
                            ],
                          ),
                          style: body.copyWith(
                            color: palette.fg0,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    SizedBox(height: spacing.sm),
                    Text(
                      'The window closes by itself when this is done. Closing '
                      'it now can leave the work half done.',
                      style: body.copyWith(color: palette.fg2),
                    ),
                  ],
                ),
                actions: [
                  AppButton.danger(
                    quiet: true,
                    label: 'Close anyway',
                    onPressed: closing.closeAnyway,
                  ),
                  AppButton.secondary(
                    label: 'Keep open',
                    onPressed: closing.keepOpen,
                  ),
                  AppButton.primary(
                    label: 'Wait',
                    autofocus: true,
                    onPressed: closing.wait,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
