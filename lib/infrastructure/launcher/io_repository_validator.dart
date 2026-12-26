import 'dart:async';
import 'dart:io';

import 'package:gitopen/application/workspaces/repository_validator.dart';
import 'package:path/path.dart' as p;

/// File-system validation for repositories selected in the open-folder flow.
final class IoRepositoryValidator implements RepositoryValidator {
  const IoRepositoryValidator({this.timeout = const Duration(seconds: 20)});

  /// How long the folder may take to answer.
  final Duration timeout;

  @override
  Future<String> validate(String path) async {
    final trimmed = path.trim();
    if (trimmed.isEmpty) {
      throw const RepositoryValidationException(
        RepositoryValidationError.missing,
        'Choose a repository folder.',
      );
    }
    try {
      return await _validate(trimmed).timeout(timeout);
    } on TimeoutException {
      throw RepositoryValidationException(
        RepositoryValidationError.slow,
        'The folder took too long to answer: $trimmed',
      );
    }
  }

  static Future<String> _validate(String path) async {
    Future<FileSystemEntityType> typeOf(String path) =>
        // A dead network folder must not hold the window.
        // ignore: avoid_slow_async_io
        FileSystemEntity.type(path);

    if (await typeOf(path) != FileSystemEntityType.directory) {
      throw RepositoryValidationException(
        RepositoryValidationError.missing,
        'The folder no longer exists: $path',
      );
    }

    final directory = Directory(path);
    final absolute = p.normalize(directory.absolute.path);
    if (await typeOf(p.join(absolute, '.git')) ==
        FileSystemEntityType.notFound) {
      for (
        var folder = p.dirname(absolute);
        folder != p.dirname(folder);
        folder = p.dirname(folder)
      ) {
        if (await typeOf(p.join(folder, '.git')) !=
            FileSystemEntityType.notFound) {
          throw RepositoryValidationException(
            RepositoryValidationError.insideRepository,
            'It belongs to the repository in $folder',
            repository: folder,
          );
        }
      }
      throw RepositoryValidationException(
        RepositoryValidationError.notRepository,
        'The selected folder is not a Git repository: $absolute',
      );
    }

    // Resolving links prevents the same checkout being added twice through a
    // junction/symlink. Some network filesystems cannot resolve links; the
    // already-normalized absolute path remains a safe fallback there.
    try {
      return p.normalize(await directory.resolveSymbolicLinks());
    } on FileSystemException {
      return absolute;
    }
  }
}
