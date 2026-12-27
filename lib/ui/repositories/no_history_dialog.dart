import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/workspaces/repository_validator.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:path/path.dart' as p;

/// What to do about a folder that is no repository.
sealed class FolderChoice {
  const FolderChoice();
}

final class StartHere extends FolderChoice {
  const StartHere();
}

final class AnotherFolder extends FolderChoice {
  const AnotherFolder();
}

/// Open the repositories at [paths], which are in it.
final class OpenFound extends FolderChoice {
  const OpenFound(this.paths);
  final List<String> paths;
}

/// Open the repository at [path], which the folder is inside of.
final class OpenOuter extends FolderChoice {
  const OpenOuter(this.path);
  final String path;
}

/// Whether the folder is there and only lacks a repository of its own.
bool lacksHistory(Object error) =>
    error is RepositoryValidationException &&
    (error.kind == RepositoryValidationError.notRepository ||
        error.kind == RepositoryValidationError.insideRepository);

/// What to do with the folder at [path], that could not be opened because of
/// [error]: see [lacksHistory].
Future<FolderChoice?> askFolderWithoutHistory(
  BuildContext context, {
  required String path,
  required Object error,
}) => showDialog<FolderChoice>(
  context: context,
  builder: (_) => _NoHistoryDialog(path: path, error: error),
);

class _NoHistoryDialog extends ConsumerStatefulWidget {
  const _NoHistoryDialog({required this.path, required this.error});
  final String path;
  final Object error;

  @override
  ConsumerState<_NoHistoryDialog> createState() => _NoHistoryDialogState();
}

class _NoHistoryDialogState extends ConsumerState<_NoHistoryDialog> {
  /// The repository the folder is inside of, if any.
  late final String? _outer = switch (widget.error) {
    RepositoryValidationException(:final repository) => repository,
    _ => null,
  };

  /// Until the search for repositories in the folder ends.
  bool _searching = true;
  String? _progress;
  bool _stopped = false;
  List<String> _found = const [];

  @override
  void initState() {
    super.initState();
    unawaited(_search());
  }

  @override
  void dispose() {
    _stopped = true;
    super.dispose();
  }

  Future<void> _search() async {
    var found = const <String>[];
    try {
      found = await ref
          .read(repoFolderScannerProvider)
          .findRepositories(
            widget.path,
            isStopped: () => _stopped,
            onProgress: (found, folder) {
              if (_stopped) return;
              setState(() => _progress = '$found found, reading $folder');
            },
          );
    } on Object {
      // The other choices do not depend on it.
    }
    if (!mounted) return;
    setState(() {
      _searching = false;
      _found = found;
    });
  }

  String get _searchText => _searching
      ? _stopped
          ? 'Stopping…'
          : _progress ?? 'Looking for repositories in it…'
      : switch (_found.length) {
          0 when _stopped => 'The search was stopped.',
          0 => 'There are no repositories in it.',
          final count when _stopped => 'Stopped with $count found.',
          1 => 'There is 1 repository in it.',
          final count => 'There are $count repositories in it.',
        };

  @override
  Widget build(BuildContext context) {
    final spacing = AppSpacing.of(context);
    final style = AppTypography.of(
      context,
    ).body.copyWith(color: AppPalette.of(context).fg2);
    final hasFound = _found.isNotEmpty;
    final outer = _outer;
    return AppDialog(
      title: outer != null
          ? 'This folder is inside a repository'
          : 'This folder has no history yet',
      busy: _searching,
      width: AppDialog.wide,
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(widget.path, style: style),
          if (outer != null) Text('${widget.error}', style: style),
          SizedBox(height: spacing.sm),
          // As high with the button as without.
          ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: spacing.compactControlHeight,
            ),
            child: Row(
              children: [
                Expanded(
                  child: Semantics(
                    liveRegion: true,
                    child: Text(_searchText, style: style),
                  ),
                ),
                if (_searching)
                  AppButton.secondary(
                    label: 'Stop',
                    compact: true,
                    onPressed: _stopped
                        ? null
                        : () => setState(() => _stopped = true),
                  ),
              ],
            ),
          ),
        ],
      ),
      actions: [
        AppButton.secondary(
          label: 'Cancel',
          onPressed: () => Navigator.pop(context),
        ),
        AppButton.secondary(
          label: 'Choose another folder',
          onPressed: () => Navigator.pop(context, const AnotherFolder()),
        ),
        // Enter does nothing until it is known which of them is meant.
        AppButton(
          key: ValueKey(('start', _searching)),
          label: 'Start a repository here',
          kind: hasFound || outer != null
              ? AppButtonKind.secondary
              : AppButtonKind.primary,
          autofocus: !_searching && !hasFound && outer == null,
          onPressed: () => Navigator.pop(context, const StartHere()),
        ),
        if (outer != null)
          AppButton(
            key: ValueKey(('outer', _searching)),
            label: 'Open ${p.basename(outer)}',
            kind: hasFound ? AppButtonKind.secondary : AppButtonKind.primary,
            autofocus: !_searching && !hasFound,
            onPressed: () => Navigator.pop(context, OpenOuter(outer)),
          ),
        if (hasFound)
          AppButton.primary(
            label: 'Open the repositories in it (${_found.length})',
            autofocus: true,
            onPressed: () => Navigator.pop(context, OpenFound(_found)),
          ),
      ],
    );
  }
}
