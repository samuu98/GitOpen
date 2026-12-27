import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/application/commit_search_provider.dart';
import 'package:gitopen/application/main_view_provider.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/common/search_box.dart';
import 'package:gitopen/ui/common/shortcut_label.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:intl/intl.dart';

const commitFilterHint =
    'author:name finds a person. touches:text finds lines added or removed. '
    'after:2026-12-26 includes that day. before:today excludes today. '
    'You can also use yesterday, 7d, 2w or 3m.';

final _focusProvider = Provider<FocusNode>((ref) {
  final node = FocusNode(debugLabel: 'commit search');
  ref.onDispose(node.dispose);
  return node;
});

/// Goes to the commit search, from the shortcut or the palette.
void focusCommitSearch(WidgetRef ref) =>
    ref.read(_focusProvider).requestFocus();

/// The repository whose first result was asked for from the field. The list
/// takes it once the search is over; whatever is pressed until then drops it.
final firstResultRequestProvider = StateProvider<RepoId?>((ref) {
  ref.watch(activeWorkspaceIdProvider);
  return null;
});

/// Searches the commits of [repo] from any view, and shows History as soon as
/// there is something to look for. The text belongs to its repository and
/// stays in the field across the views.
class CommitGraphSearchField extends ConsumerStatefulWidget {
  const CommitGraphSearchField({required this.repo, super.key});

  /// Null while no repository is open: the field is off then.
  final RepoLocation? repo;

  @override
  ConsumerState<CommitGraphSearchField> createState() =>
      _CommitGraphSearchFieldState();
}

class _CommitGraphSearchFieldState
    extends ConsumerState<CommitGraphSearchField> {
  final TextEditingController _text = TextEditingController();
  final _hint = OverlayPortalController();
  // An empty Tooltip drops its wrappers. Keep the editor and its focus.
  final _editor = GlobalKey();

  /// Runs while the last keystrokes are not in the provider yet, so that
  /// typing doesn't fire a `git log` per character.
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onAnyKey);
    GestureBinding.instance.pointerRouter.addGlobalRoute(_onAnyPointer);
    _load();
  }

  @override
  void didUpdateWidget(CommitGraphSearchField oldWidget) {
    super.didUpdateWidget(oldWidget);
    final old = oldWidget.repo;
    if (old?.id == widget.repo?.id) return;
    if (old != null && (_debounce?.isActive ?? false)) {
      _debounce!.cancel();
      final notifier = ref.read(commitSearchTextProvider(old.id).notifier);
      final typed = _text.text;
      // A provider cannot change while the widgets build.
      scheduleMicrotask(() => notifier.state = typed);
    }
    _load();
  }

  void _load() {
    final repo = widget.repo;
    _text.text = repo == null
        ? ''
        : ref.read(commitSearchTextProvider(repo.id));
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onAnyKey);
    GestureBinding.instance.pointerRouter.removeGlobalRoute(_onAnyPointer);
    _debounce?.cancel();
    _text.dispose();
    super.dispose();
  }

  void _onChanged(String text) {
    _debounce?.cancel();
    if (text.isEmpty) return _apply();
    if (text.trim().isNotEmpty) showView(ref, MainView.graph);
    _debounce = Timer(const Duration(milliseconds: 120), _apply);
  }

  void _apply() {
    _debounce?.cancel();
    ref.read(commitSearchTextProvider(widget.repo!.id).notifier).state =
        _text.text;
  }

  bool _onAnyKey(KeyEvent event) {
    if (event is KeyDownEvent) _dropRequest();
    return false;
  }

  void _onAnyPointer(PointerEvent event) {
    if (event is PointerDownEvent) _dropRequest();
  }

  void _dropRequest() {
    final request = ref.read(firstResultRequestProvider.notifier);
    if (request.state != null) request.state = null;
  }

  void _toResults() {
    if (_text.text.trim().isEmpty) return;
    _apply();
    showView(ref, MainView.graph);
    ref.read(firstResultRequestProvider.notifier).state = widget.repo!.id;
  }

  void _onEnter() {
    if (_text.text.trim().isNotEmpty) return _toResults();
    _apply();
    ref.read(_focusProvider).unfocus();
  }

  void _onEscape() {
    if (_text.text.isEmpty) {
      ref.read(_focusProvider).unfocus();
      return;
    }
    _text.clear();
    _apply();
  }

  @override
  Widget build(BuildContext context) {
    final repo = widget.repo;
    if (repo != null) {
      // Revealing a commit the search leaves out clears the search.
      ref.listen(commitSearchTextProvider(repo.id), (_, text) {
        if (text == _text.text || (_debounce?.isActive ?? false)) return;
        _text.text = text;
      });
    }
    final count = repo == null
        ? null
        : ref.watch(commitCountProvider(repo)).value;
    final binding = ref.watch(
      appSettingsProvider.select((s) => s.keybindings['searchCommits']),
    );
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): _onEscape,
        const SingleActivator(LogicalKeyboardKey.arrowDown): _toResults,
        // Before the field, which would leave the focus nowhere.
        const SingleActivator(LogicalKeyboardKey.enter): _onEnter,
        const SingleActivator(LogicalKeyboardKey.numpadEnter): _onEnter,
      },
      child: Focus(
        canRequestFocus: false,
        onFocusChange: (focused) {
          setState(() => focused ? _hint.show() : _hint.hide());
        },
        child: OverlayPortal.overlayChildLayoutBuilder(
          controller: _hint,
          overlayChildBuilder: (context, field) {
            final anchor = MatrixUtils.transformPoint(
              field.childPaintTransform,
              field.childSize.bottomCenter(Offset.zero),
            );
            final palette = AppPalette.of(context);
            final width = field.overlaySize.width.clamp(0.0, 380.0);
            return Positioned(
              top: anchor.dy + 4,
              left: (anchor.dx - width / 2).clamp(
                0.0,
                field.overlaySize.width - width,
              ),
              width: width,
              child: IgnorePointer(
                child: ValueListenableBuilder(
                  valueListenable: _text,
                  builder: (context, value, child) =>
                      value.text.isEmpty ? child! : const SizedBox.shrink(),
                  child: Material(
                    color: palette.bg2,
                    shape: RoundedRectangleBorder(
                      borderRadius: AppRadii.of(context).controlRadius,
                      side: BorderSide(color: palette.border),
                    ),
                    child: Padding(
                      padding: EdgeInsets.all(AppSpacing.of(context).sm),
                      child: Text(
                        commitFilterHint,
                        textAlign: TextAlign.center,
                        style: AppTypography.of(
                          context,
                        ).body.copyWith(color: palette.fg0),
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
          child: Tooltip(
            message: _hint.isShowing
                ? ''
                : '${withShortcut('Search the messages', binding)}\n'
                      '$commitFilterHint',
            child: SearchBox(
              key: _editor,
              controller: _text,
              focusNode: ref.watch(_focusProvider),
              enabled: repo != null,
              hint: switch (count) {
                null => 'Search commits',
                1 => 'Search 1 commit',
                _ =>
                  'Search ${NumberFormat.decimalPattern('en').format(count)} '
                      'commits',
              },
              onChanged: _onChanged,
              onSubmitted: _onEnter,
            ),
          ),
        ),
      ),
    );
  }
}
