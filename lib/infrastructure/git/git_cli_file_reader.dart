import 'dart:convert';
import 'dart:io';

import 'package:gitopen/application/diff/build_patch_for_selection.dart';
import 'package:gitopen/application/git/git_read_operations.dart'
    show GitReadException, kFilePreviewMaxBytes;
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/domain/blame/blame_line.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/diff/diff_result.dart';
import 'package:gitopen/domain/diff/diff_spec.dart';
import 'package:gitopen/domain/diff/file_diff.dart';
import 'package:gitopen/domain/files/file_content.dart';
import 'package:gitopen/domain/files/file_revision.dart';
import 'package:gitopen/domain/files/file_tree_entry.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/blame_parser.dart';
import 'package:gitopen/infrastructure/git/diff_parser.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';
import 'package:path/path.dart' as p;

/// Reads file-level data (diffs, trees, blame, working-tree bytes) for the
/// read-operations facade.
final class GitCliFileReader {
  GitCliFileReader(this._runner);
  final GitProcessRunner _runner;

  Future<DiffResult> getDiff(
    RepoLocation repo,
    DiffSpec spec, {
    String? path,
    bool ignoreWhitespace = false,
    Future<void>? cancel,
  }) async {
    const config = [
      '--literal-pathspecs',
      ...gitDiffConfig,
      '-c',
      'core.quotepath=false',
    ];
    const patch = [
      '--raw',
      '-p',
      ...gitDiffOptions,
    ];
    final args = switch (spec) {
      DiffSpecCommitVsParent(:final commitSha) => [
        // `--first-parent -m` makes merge commits emit a normal 2-way diff
        // against their first parent (Fork/GitKraken default) instead of a
        // combined diff (diff --cc / @@@) the unified parser can't read.
        // It is a no-op on normal and root commits, so it is safe for all
        // single-commit diffs.
        ...config,
        'show',
        commitSha.value,
        '--first-parent',
        '-m',
        '--format=',
        ...patch,
      ],
      DiffSpecCommitVsCommit(:final from, :final to) => [
        ...config,
        'diff',
        '${from.value}..${to.value}',
        ...patch,
      ],
      DiffSpecIndexVsHead() => [
        ...config,
        'diff',
        '--cached',
        ...patch,
      ],
      DiffSpecWorkingTreeVsIndex() => [
        ...config,
        'diff',
        ...patch,
      ],
    };
    final stdout = await _runner.run(repo.path, [
      ...args,
      if (ignoreWhitespace) '-w',
      if (path != null) ...['--', path],
    ], cancel: cancel);
    return DiffParser(stdout).parse();
  }

  /// The files of the diff [getDiff] gives for a commit, without its patch.
  Future<List<FileDiff>> getCommitFiles(
    RepoLocation repo,
    CommitSha sha, {
    Future<void>? cancel,
  }) async {
    final stdout = await _runner.run(repo.path, [
      'show',
      sha.value,
      '--first-parent',
      '-m',
      '--format=',
      '--raw',
      '--numstat',
      '-z',
      ...gitDiffOptions,
    ], cancel: cancel);
    return parseChangedFiles(stdout);
  }

  Future<FileDiff?> getPatchDiff(
    RepoLocation repo,
    String path, {
    required bool staged,
  }) async {
    try {
      final stdout = await _runner.runBytes(repo.path, [
        '--literal-pathspecs',
        ...gitDiffConfig,
        'diff',
        if (staged) '--cached',
        '--raw',
        '-p',
        '-U$wholeFilePatchContext',
        ...gitDiffOptions,
        '--',
        path,
      ]);
      final files = DiffParser(utf8.decode(stdout)).parse().files;
      return files.length == 1 && files.single.path == path
          ? files.single
          : null;
    } on GitProcessException catch (error) {
      throw GitReadException(GitErrorKind.other, error.stderr);
    } on FormatException {
      return null;
    }
  }

  /// The files in an untracked [folder], which `git status` names as one. A
  /// repository in it stays one path, with a slash at the end.
  Future<List<String>> untrackedFiles(RepoLocation repo, String folder) async {
    final stdout = await _runner.run(repo.path, [
      '--literal-pathspecs',
      'ls-files',
      '--others',
      '--exclude-standard',
      '-z',
      '--',
      folder,
    ]);
    return stdout.split('\u0000').where((path) => path.isNotEmpty).toList();
  }

  Future<DiffResult> getStashDiff(RepoLocation repo, CommitSha stash) async {
    final stdout = await _runner.run(repo.path, [
      ...gitDiffConfig,
      '-c',
      'core.quotepath=false',
      'stash',
      'show',
      '--raw',
      '-p',
      ...gitDiffOptions,
      stash.value,
    ]);
    return DiffParser(stdout).parse();
  }

  Future<List<FileTreeEntry>> getFileTree(
    RepoLocation repo,
    CommitSha sha,
    String path, {
    bool recursive = false,
  }) async {
    final ref = path.isEmpty ? sha.value : '${sha.value}:$path';
    final stdout = await _runner.run(repo.path, [
      'ls-tree',
      '-l',
      '-z',
      if (recursive) '-r',
      ref,
    ]);
    final entries = <FileTreeEntry>[];
    for (final line in stdout.split('\x00')) {
      if (line.isEmpty) continue;
      final tabIdx = line.indexOf('\t');
      if (tabIdx < 0) continue;
      final meta = line.substring(0, tabIdx).split(RegExp(r'\s+'));
      if (meta.length < 4) continue;
      final mode = meta[0];
      final type = meta[1];
      // meta[2] is object sha (not needed here)
      final sizeStr = meta[3];
      final filePath = line.substring(tabIdx + 1);
      final name = filePath.contains('/')
          ? filePath.substring(filePath.lastIndexOf('/') + 1)
          : filePath;
      final kind = _mapTreeKind(type, mode);
      final size = sizeStr == '-' ? null : int.tryParse(sizeStr);
      entries.add(
        FileTreeEntry(
          name: name,
          fullPath: path.isEmpty ? filePath : '$path/$filePath',
          kind: kind,
          sizeBytes: size,
          containingCommit: sha,
        ),
      );
    }
    return entries;
  }

  Future<List<BlameLine>> getBlame(
    RepoLocation repo,
    String path, {
    CommitSha? at,
  }) async {
    final args = <String>[
      '--literal-pathspecs',
      'blame',
      '--porcelain',
      '--encoding=UTF-8',
    ];
    if (at != null) args.add(at.value);
    args
      ..add('--')
      ..add(path);

    final stdout = await _runner.run(repo.path, args);
    return BlameParser(stdout).parse();
  }

  Future<FileContent> getFileBytes(
    RepoLocation repo,
    FileRevision revision,
    String path, {
    int maxBytes = kFilePreviewMaxBytes,
  }) async {
    if (revision is FileRevisionWorkingTree) {
      final file = File(p.join(repo.path, path));
      if (!file.existsSync()) return FileContent.missing;
      final size = await file.length();
      if (size > maxBytes) return FileContent(exists: true, sizeBytes: size);
      return FileContent(
        exists: true,
        sizeBytes: size,
        bytes: await file.readAsBytes(),
      );
    }
    final rev = switch (revision) {
      FileRevisionAtCommit(:final commitSha) => '${commitSha.value}:$path',
      FileRevisionParentOfCommit(:final commitSha) =>
        '${commitSha.value}^:$path',
      FileRevisionHead() => 'HEAD:$path',
      FileRevisionIndex() => ':$path',
      FileRevisionWorkingTree() => throw StateError('handled above'),
    };
    final int size;
    try {
      final out = await _runner.run(repo.path, ['cat-file', '-s', rev]);
      size = int.parse(out.trim());
    } on GitProcessException {
      // Any failure resolving the rev means "no blob there": unknown path,
      // root commit's missing parent, unborn HEAD. Callers render an
      // absent side, so this is a value, not an error.
      return FileContent.missing;
    }
    if (size > maxBytes) return FileContent(exists: true, sizeBytes: size);
    final bytes = await _runner.runBytes(repo.path, ['cat-file', 'blob', rev]);
    return FileContent(exists: true, sizeBytes: size, bytes: bytes);
  }

  Future<String> readWorkingFile(
    RepoLocation repo,
    String relativePath,
  ) async {
    // Reads straight from disk (not via git) so we get the exact working-tree
    // bytes including any conflict markers git wrote during a failed merge.
    final file = File(p.join(repo.path, relativePath));
    final bytes = await file.readAsBytes();
    try {
      final text = utf8.decode(bytes);
      final hasBom =
          bytes.length >= 3 &&
          bytes[0] == 0xEF &&
          bytes[1] == 0xBB &&
          bytes[2] == 0xBF;
      return hasBom ? '\uFEFF$text' : text;
    } on FormatException {
      throw const GitReadException(
        GitErrorKind.invalidArgument,
        'This file is not valid UTF-8.',
      );
    }
  }

  FileTreeKind _mapTreeKind(String type, String mode) {
    if (type == 'tree') return FileTreeKind.tree;
    if (type == 'commit') return FileTreeKind.submodule;
    if (mode == '120000') return FileTreeKind.symlink;
    return FileTreeKind.blob;
  }
}
