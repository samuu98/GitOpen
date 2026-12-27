import 'dart:convert';
import 'dart:io';

import 'package:gitopen/application/error_sentence.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/working_copy/ignore_pattern.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:path/path.dart' as p;

/// The `.gitignore` at the top of a worktree.
class GitIgnoreFile {
  const GitIgnoreFile();

  /// Adds the line [pattern] at the end, with the line end of the last one.
  Future<GitResult<void>> add(RepoLocation repo, String pattern) async {
    final file = File(p.join(repo.path, ignoreFileName));
    try {
      if (FileSystemEntity.isLinkSync(file.path)) {
        return const GitFailure(
          GitErrorKind.invalidArgument,
          '$ignoreFileName is a link to another file, '
          'which git does not follow.',
        );
      }
      // Any byte is a character here: what is there is only looked at.
      final text = file.existsSync()
          ? latin1.decode(await file.readAsBytes())
          : '';
      if (text.startsWith('\xff\xfe') || text.startsWith('\xfe\xff')) {
        return const GitFailure(
          GitErrorKind.invalidArgument,
          '$ignoreFileName is saved as UTF-16, which git does not read. '
          'Save it as UTF-8 first.',
        );
      }
      final last = text.lastIndexOf('\n');
      final end = last > 0 && text[last - 1] == '\r' ? '\r\n' : '\n';
      final gap = text.isEmpty || last == text.length - 1 ? '' : end;
      await file.writeAsBytes(
        utf8.encode('$gap$pattern$end'),
        mode: FileMode.append,
        flush: true,
      );
      return const GitSuccess(null);
    } on FileSystemException catch (e) {
      return GitFailure(GitErrorKind.other, errorSentence(e));
    }
  }
}
