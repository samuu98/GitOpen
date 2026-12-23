import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/ui/common/app_context_menu.dart';

/// What a menu entry or a palette command does. The caller gives the live
/// context and ref, because the menu it was picked from is gone by then.
typedef RepoAction = Future<void> Function(BuildContext context, WidgetRef ref);

typedef RepoActionEntry = AppContextMenuEntry<RepoAction>;

/// Opens [entries] under the widget of [context] and runs the chosen one.
Future<void> showActionMenu(
  BuildContext context,
  WidgetRef ref,
  List<RepoActionEntry> entries,
) async {
  final box = context.findRenderObject()! as RenderBox;
  final run = await AppContextMenu.show<RepoAction>(
    context,
    globalPosition: box.localToGlobal(Offset(0, box.size.height)),
    entries: entries,
  );
  if (run == null || !context.mounted) return;
  await run(context, ref);
}
