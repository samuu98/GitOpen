import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/workspaces/repository_validator.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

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
  late final bool _inside = switch (widget.error) {
    RepositoryValidationException(:final kind) =>
      kind == RepositoryValidationError.insideRepository,
    _ => false,
  };

  /// Until the search for repositories in the folder ends.
  late bool _searching = !_inside;
  bool _stopped = false;
  List<String> _found = const [];

  @override
  void initState() {
    super.initState();
    if (_searching) unawaited(_search());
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
          .findRepositories(widget.path, isStopped: () => _stopped);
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
            : 'Looking for repositories in it…'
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
    return AppDialog(
      title: _inside
          ? 'This folder is inside a repository'
          : 'This folder has no history yet',
      busy: _searching,
      width: AppDialog.wide,
      content: _inside
          ? Text('${widget.error}', style: style)
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(widget.path, style: style),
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
        AppButton(
          label: 'Choose another folder',
          kind: _inside ? AppButtonKind.primary : AppButtonKind.secondary,
          autofocus: _inside,
          onPressed: () => Navigator.pop(context, const AnotherFolder()),
        ),
        // Enter does nothing until it is known which of the two is meant.
        if (!_inside)
          AppButton(
            key: ValueKey(_searching),
            label: 'Start a repository here',
            kind: hasFound ? AppButtonKind.secondary : AppButtonKind.primary,
            autofocus: !_searching && !hasFound,
            onPressed: () => Navigator.pop(context, const StartHere()),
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
