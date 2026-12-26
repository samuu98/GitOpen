import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/settings/settings_open_provider.dart';

enum MainView {
  graph,
  changes,
  github,
  activity,
  lfs,
  repositories,

  /// The work the branches no longer reach.
  recover,

  /// The history of one file, over the section it was opened from.
  fileHistory,
}

final mainViewProvider = StateProvider<MainView>((_) => MainView.graph);

/// Shows [view], leaving the settings if they are open. The branch drawer goes
/// away with the page it was over, unless it is pinned beside it.
void showView(WidgetRef ref, MainView view) {
  if ((ref.read(branchDrawerRequestProvider) ?? false) &&
      !ref.read(appSettingsProvider).branchDrawerPinned) {
    ref.read(branchDrawerRequestProvider.notifier).state = false;
  }
  ref.read(settingsOpenProvider.notifier).state = false;
  ref.read(mainViewProvider.notifier).state = view;
}

/// Sections of the branch drawer, top to bottom.
enum DrawerSection {
  pinned,
  local,
  remotes,
  tags,
  stashes,
  submodules,
  worktrees,
}

/// What the user last asked of the branch drawer: open, closed, or nothing yet.
final branchDrawerRequestProvider = StateProvider<bool?>((_) => null);

/// Whether the branch drawer is open. A pinned one is, until it is closed.
final branchDrawerOpenProvider = Provider<bool>(
  (ref) =>
      ref.watch(branchDrawerRequestProvider) ??
      ref.watch(appSettingsProvider.select((s) => s.branchDrawerPinned)),
);

/// The section the drawer must bring into view. The drawer consumes it.
final drawerSectionRequestProvider = StateProvider<DrawerSection?>(
  (_) => null,
);

/// Sections and folders of the drawer that are not in their initial state,
/// kept while the drawer is closed.
final drawerToggledProvider = StateProvider<Set<String>>((_) => const {});
