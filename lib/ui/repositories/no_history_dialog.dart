import 'package:flutter/material.dart';
import 'package:gitopen/application/workspaces/repository_validator.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

enum FolderChoice { startHere, another }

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
}) {
  final inside =
      error is RepositoryValidationException &&
      error.kind == RepositoryValidationError.insideRepository;
  return showDialog<FolderChoice>(
    context: context,
    builder: (context) => AppDialog(
      title: inside
          ? 'This folder is inside a repository'
          : 'This folder has no history yet',
      content: Text(
        inside ? '$error' : path,
        style: AppTypography.of(
          context,
        ).body.copyWith(color: AppPalette.of(context).fg2),
      ),
      actions: [
        AppButton.secondary(
          label: 'Cancel',
          onPressed: () => Navigator.pop(context),
        ),
        AppButton(
          label: 'Choose another folder',
          kind: inside ? AppButtonKind.primary : AppButtonKind.secondary,
          autofocus: inside,
          onPressed: () => Navigator.pop(context, FolderChoice.another),
        ),
        if (!inside)
          AppButton.primary(
            label: 'Start a repository here',
            autofocus: true,
            onPressed: () => Navigator.pop(context, FolderChoice.startHere),
          ),
      ],
    ),
  );
}
