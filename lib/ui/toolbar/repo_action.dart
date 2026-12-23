import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/ui/common/app_context_menu.dart';

/// What a menu entry or a palette command does. The caller gives the live
/// context and ref, because the menu it was picked from is gone by then.
typedef RepoAction = Future<void> Function(BuildContext context, WidgetRef ref);

typedef RepoActionEntry = AppContextMenuEntry<RepoAction>;

/// Opens [entries] from the button of [context] and runs the chosen one.
Future<void> showActionMenu(
  BuildContext context,
  WidgetRef ref,
  List<RepoActionEntry> entries,
) async {
  final run = await AppContextMenu.showFor<RepoAction>(
    context,
    entries: entries,
  );
  if (run == null || !context.mounted) return;
  await run(context, ref);
}
