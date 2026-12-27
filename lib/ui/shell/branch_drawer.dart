import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/main_view_provider.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/settings/settings_open_provider.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/common/horizontal_splitter.dart';
import 'package:gitopen/ui/sidebar/sidebar.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// The drawer and the rail: a click in either does not close the drawer.
const Object branchDrawerRegion = 'branch drawer';

/// Opens the drawer, or closes it when it is in sight.
void toggleBranchDrawer(WidgetRef ref) {
  final inSight =
      ref.read(branchDrawerOpenProvider) && !ref.read(settingsOpenProvider);
  ref.read(settingsOpenProvider.notifier).state = false;
  ref.read(branchDrawerRequestProvider.notifier).state = !inSight;
}

/// Opens the drawer at the stashes.
void showStashes(WidgetRef ref) {
  ref.read(settingsOpenProvider.notifier).state = false;
  ref.read(drawerSectionRequestProvider.notifier).state = DrawerSection.stashes;
  ref.read(branchDrawerRequestProvider.notifier).state = true;
}

/// Lays the branch drawer over [child], or beside it while it is pinned.
class BranchDrawer extends ConsumerStatefulWidget {
  const BranchDrawer({required this.repo, required this.child, super.key});

  final RepoLocation repo;
  final Widget child;

  @override
  ConsumerState<BranchDrawer> createState() => _BranchDrawerState();
}

class _BranchDrawerState extends ConsumerState<BranchDrawer>
    with SingleTickerProviderStateMixin {
  static const double _width = 280;

  late final AnimationController _slide;

  // The content and the panel keep their state when the pin moves them.
  final GlobalKey _contentKey = GlobalKey();
  final GlobalKey _panelKey = GlobalKey();
  final FocusNode _panelFocus = FocusNode(
    debugLabel: 'drawer',
    canRequestFocus: false,
    skipTraversal: true,
  );
  final FocusNode _filterFocus = FocusNode(debugLabel: 'drawer filter');

  /// Had the focus before the drawer took it.
  FocusNode? _before;
  double? _pinnedWidth;

  @override
  void initState() {
    super.initState();
    _slide = AnimationController(
      vsync: this,
      value: ref.read(branchDrawerOpenProvider) ? 1 : 0,
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_slide.isAnimating && AppMotion.of(context).fast == Duration.zero) {
      _slide.value = ref.read(branchDrawerOpenProvider) ? 1 : 0;
    }
  }

  @override
  void dispose() {
    _slide.dispose();
    _panelFocus.dispose();
    _filterFocus.dispose();
    super.dispose();
  }

  void _onOpenChanged({required bool open}) {
    final motion = AppMotion.of(context);
    if (!open) {
      unawaited(
        _slide.animateBack(0, duration: motion.fast, curve: motion.curve),
      );
      _giveFocusBack();
      return;
    }
    unawaited(
      _slide.animateTo(1, duration: motion.normal, curve: motion.curve),
    );
    _before = FocusManager.instance.primaryFocus;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // The section asked for takes the focus itself.
      if (mounted &&
          ref.read(branchDrawerOpenProvider) &&
          ref.read(drawerSectionRequestProvider) == null) {
        _filterFocus.requestFocus();
      }
    });
  }

  void _giveFocusBack() {
    if (!_panelFocus.hasFocus) return;
    final before = _before;
    (before?.context == null ? _panelFocus.enclosingScope : before)
        ?.requestFocus();
  }

  void _close() => ref.read(branchDrawerRequestProvider.notifier).state = false;

  @override
  Widget build(BuildContext context) {
    ref.listen(
      branchDrawerOpenProvider,
      (_, open) => _onOpenChanged(open: open),
    );
    final open = ref.watch(branchDrawerOpenProvider);
    final pinned = ref.watch(
      appSettingsProvider.select((s) => s.branchDrawerPinned),
    );
    final content = KeyedSubtree(key: _contentKey, child: widget.child);
    final panel = CallbackShortcuts(
      key: _panelKey,
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): pinned
            ? _giveFocusBack
            : _close,
      },
      child: Focus(
        focusNode: _panelFocus,
        child: Semantics(
          container: true,
          explicitChildNodes: true,
          label: 'Branches',
          child: Sidebar(
            // What was opened on one repository ends with it.
            key: ValueKey(widget.repo.id),
            repo: widget.repo,
            filterFocus: _filterFocus,
          ),
        ),
      ),
    );
    if (pinned && open) {
      return HorizontalSplitter(
        defaultLeft: _width,
        minLeft: 220,
        minRight: 360,
        initialLeft: _pinnedWidth,
        onResized: (width) => _pinnedWidth = width,
        left: panel,
        right: content,
      );
    }
    return ClipRect(
      child: Stack(
        children: [
          Positioned.fill(child: content),
          AnimatedBuilder(
            animation: _slide,
            builder: (context, _) => _slide.isDismissed && !open
                ? const SizedBox.shrink()
                : Positioned(
                    top: 0,
                    bottom: 0,
                    left: 0,
                    width: _width,
                    child: SlideTransition(
                      position: _slide.drive(
                        Tween(begin: const Offset(-1.1, 0), end: Offset.zero),
                      ),
                      child: IgnorePointer(
                        ignoring: !open,
                        child: _floating(context, panel, open: open),
                      ),
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _floating(BuildContext context, Widget panel, {required bool open}) =>
      TapRegion(
        groupId: branchDrawerRegion,
        // Its menus and dialogs are outside too, but over the whole window.
        onTapOutside: (_) {
          if (open && (ModalRoute.of(context)?.isCurrent ?? true)) _close();
        },
        child: DecoratedBox(
          decoration: BoxDecoration(
            boxShadow: [
              BoxShadow(
                color: AppPalette.of(context).shadow,
                blurRadius: 24,
                offset: const Offset(6, 0),
              ),
            ],
          ),
          child: panel,
        ),
      );
}
