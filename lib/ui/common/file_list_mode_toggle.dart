import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/ui/common/segmented_choice.dart';

/// Flat/tree choice for file lists, backed by the persisted
/// `fileListsAsTree` setting (shared by the working-copy list and the
/// commit file list).
class FileListModeToggle extends ConsumerWidget {
  const FileListModeToggle({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) => SegmentedChoice<bool>(
    label: 'File list',
    options: const {false: 'Flat list', true: 'Tree view'},
    icons: const {
      false: Icons.format_list_bulleted,
      true: Icons.account_tree_outlined,
    },
    value: ref.watch(appSettingsProvider.select((s) => s.fileListsAsTree)),
    onChanged: (asTree) => unawaited(
      ref.read(appSettingsProvider.notifier).setFileListsAsTree(asTree),
    ),
  );
}
