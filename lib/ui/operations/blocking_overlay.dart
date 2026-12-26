import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/application/operations/busy_notifier.dart';
import 'package:gitopen/application/operations/running_operation.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/merge_preview/open_preview.dart';
import 'package:gitopen/ui/operations/sync_operations.dart';
import 'package:gitopen/ui/shell/closing.dart';
import 'package:gitopen/ui/shell/top_bar.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// Full-screen modal shown while a git operation runs. Absorbs all input so
/// the user can't navigate or start another action mid-operation. Shows a
/// Cancel button when a cancelable (network) operation is running.
///
/// Fetch, Pull and Push show themselves in the bar instead. A pull still keeps
/// the rest of the window shut: it ends in the branch that is current then.
///
/// The keyboard is shut from the first moment, before anything is shown.
class BlockingOverlay extends ConsumerStatefulWidget {
  const BlockingOverlay({super.key});

  @override
  ConsumerState<BlockingOverlay> createState() => _BlockingOverlayState();
}

class _BlockingOverlayState extends ConsumerState<BlockingOverlay> {
  final FocusScopeNode _panel = FocusScopeNode(debugLabel: 'blocking');

  /// Had the focus before Cancel took it.
  FocusNode? _before;

  @override
  void initState() {
    super.initState();
    // Ahead of whatever has the focus: buttons, lists and shortcuts alike.
    FocusManager.instance.addEarlyKeyEventHandler(_onKey);
  }

  @override
  void dispose() {
    FocusManager.instance.removeEarlyKeyEventHandler(_onKey);
    _panel.dispose();
    super.dispose();
  }

  static final _confirmKeys = {
    LogicalKeyboardKey.enter,
    LogicalKeyboardKey.numpadEnter,
    LogicalKeyboardKey.space,
  };
  static final _movingKeys = {
    LogicalKeyboardKey.tab,
    LogicalKeyboardKey.arrowUp,
    LogicalKeyboardKey.arrowDown,
    LogicalKeyboardKey.arrowLeft,
    LogicalKeyboardKey.arrowRight,
    LogicalKeyboardKey.home,
    LogicalKeyboardKey.end,
    LogicalKeyboardKey.pageUp,
    LogicalKeyboardKey.pageDown,
  };

  KeyEventResult _onKey(KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final busy = ref.read(busyProvider);
    final isWhole = busy.actions.any((a) => !isSyncAction(a.key));
    final isShut = isWhole || busy.actions.any(_isPullHere);
    // What asks something over the window keeps its keys.
    if (!isShut ||
        !(ModalRoute.of(context)?.isCurrent ?? true) ||
        ref.read(closingProvider).asks) {
      return KeyEventResult.ignored;
    }
    return _isFree(event, isWhole: isWhole, isShown: busy.isVisible)
        ? KeyEventResult.ignored
        : KeyEventResult.handled;
  }

  bool _isPullHere(PendingAction action) =>
      action.key == '${ref.read(activeWorkspaceIdProvider)?.value}/pull';

  /// Whether a key can do no more than the pointer, with the window shut.
  bool _isFree(KeyEvent event, {required bool isWhole, required bool isShown}) {
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isControlPressed ||
        keyboard.isAltPressed ||
        keyboard.isMetaPressed) {
      return false;
    }
    final key = event.logicalKey;
    if (_panel.hasFocus) {
      return key == LogicalKeyboardKey.tab || _confirmKeys.contains(key);
    }
    final focus = FocusManager.instance.primaryFocus;
    final at = focus?.context;
    final isTyping = at?.findAncestorWidgetOfExactType<EditableText>() != null;
    // The bar and what hangs from it stay open during a pull, which is stopped
    // from there.
    if (!isWhole &&
        at != null &&
        (focus!.rect.bottom <= TopBar.height ||
            at.findAncestorWidgetOfExactType<TopBar>() != null)) {
      return _movingKeys.contains(key) ||
          _confirmKeys.contains(key) ||
          key == LogicalKeyboardKey.escape ||
          isTyping && event.character != null;
    }
    if (isWhole && isShown) {
      // Only Cancel is left to go to.
      if (key == LogicalKeyboardKey.tab && _panel.context != null) {
        _before = FocusManager.instance.primaryFocus;
        _panel
          ..requestFocus()
          ..nextFocus();
      }
      return false;
    }
    return _movingKeys.contains(key) ||
        isTyping &&
            event.character != null &&
            key != LogicalKeyboardKey.enter &&
            key != LogicalKeyboardKey.numpadEnter;
  }

  void _giveFocusBack() {
    final before = _before;
    if (before == null) return;
    _before = null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (before.context != null) before.requestFocus();
    });
  }

  @override
  Widget build(BuildContext context) {
    final busy = ref.watch(busyProvider);
    // Visible, not busy: an action that beats the show delay never flashes an
    // overlay, and one that got shown keeps it for the minimum window.
    final shown = busy.actions.where((a) => a.visible);
    final blocking = shown.where((a) => !isSyncAction(a.key));
    final palette = AppPalette.of(context);
    final repo = ref.watch(activeWorkspaceIdProvider);
    if (blocking.isEmpty) {
      _giveFocusBack();
      if (!shown.any((a) => a.key == '${repo?.value}/pull')) {
        return const SizedBox.shrink();
      }
      return Positioned.fill(
        top: TopBar.height,
        child: ModalBarrier(dismissible: false, color: palette.scrim),
      );
    }

    // The graph is showing what was done: keep the window shut, not covered.
    if (repo != null && ref.watch(previewLandingProvider(repo))) {
      _giveFocusBack();
      return const Positioned.fill(child: ModalBarrier(dismissible: false));
    }

    // Cancel comes from a running network op that registered an onCancel.
    final cancelable = ref
        .watch(operationsProvider)
        .firstWhereOrNull(
          (o) =>
              o.status == OperationStatus.running &&
              o.onCancel != null &&
              syncActionOf(o, busy) == null,
        );
    if (cancelable == null) _giveFocusBack();
    final label = blocking.last.label ?? cancelable?.label ?? 'Working…';

    return Positioned.fill(
      child: Stack(
        children: [
          ModalBarrier(dismissible: false, color: palette.scrim),
          Center(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
              decoration: BoxDecoration(
                color: palette.bg2,
                borderRadius: AppRadii.of(context).dialogRadius,
                border: Border.all(color: palette.border),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    label,
                    style: AppTypography.of(
                      context,
                    ).body.copyWith(color: palette.fg0),
                  ),
                  if (cancelable != null) ...[
                    const SizedBox(height: 14),
                    FocusScope(
                      node: _panel,
                      child: AppButton.secondary(
                        label: 'Cancel',
                        onPressed: () => ref
                            .read(operationsProvider.notifier)
                            .cancel(cancelable.id),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
