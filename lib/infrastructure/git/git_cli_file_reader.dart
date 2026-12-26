import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:gitopen/application/diff/build_patch_for_selection.dart';
import 'package:gitopen/application/git/conflict_text.dart';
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
import 'package:gitopen/infrastructure/git/git_cli_status_reader.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';
import 'package:gitopen/infrastructure/git/git_result_runner.dart';
import 'package:path/path.dart' as p;

/// Reads a file in one go: read piece by piece it stays open while other work
/// goes on, and on Windows git cannot replace an open file.
Future<Uint8List> _readAtOnce(String path) =>
    Isolate.run(() => File(path).readAsBytesSync());

/// The bytes of the file at [path], or null when there is no regular file.
Future<Uint8List?> readRegularFile(String path) async =>
    FileSystemEntity.typeSync(path, followLinks: false) ==
        FileSystemEntityType.file
    ? _readAtOnce(path)
    : null;

/// Reads file-level data (diffs, trees, blame, working-tree bytes) for the
/// read-operations facade.
final class GitCliFileReader {
  GitCliFileReader(this._runner);
  final GitProcessRunner _runner;

  Future<DiffResult> getDiff(
    RepoLocation repo,
    DiffSpec spec, {
    List<String> paths = const [],
    bool ignoreWhitespace = false,
    Future<void>? cancel,
  }) async {
    const config = [
      // Without it a diff may write the index, in the way of who stages.
      '--no-optional-locks',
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
      if (paths.isNotEmpty) ...['--', ...paths],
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

  /// The changes of [paths] in the index, or on disk since then.
  /// Git is stopped when [cancel] completes, and the read then fails.
  Future<List<FileDiff>> getFileDiffs(
    RepoLocation repo, {
    required bool staged,
    required List<String> paths,
    Future<void>? cancel,
  }) async {
    try {
      final result = await getDiff(
        repo,
        staged
            ? const DiffSpecIndexVsHead()
            : const DiffSpecWorkingTreeVsIndex(),
        paths: paths,
        cancel: cancel,
      );
      return result.files;
    } on GitProcessException catch (error) {
      throw GitReadException(GitErrorKind.other, error.stderr);
    }
  }

  Future<FileDiff?> getPatchDiff(
    RepoLocation repo,
    String path, {
    required bool staged,
  }) async {
    try {
      final stdout = await _runner.runBytes(repo.path, [
        '--no-optional-locks',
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

  /// How many lines changed in each file, in the index or on disk since then.
  /// Git is stopped when [cancel] completes, and the read then fails.
  Future<Map<String, int>> countChanges(
    RepoLocation repo, {
    required bool staged,
    Future<void>? cancel,
  }) async {
    final stdout = await _runner.run(repo.path, [
      '--no-optional-locks',
      ...gitDiffConfig,
      'diff',
      if (staged) '--cached',
      '--raw',
      '--numstat',
      '-z',
      ...gitDiffOptions,
    ], cancel: cancel);
    return {
      for (final file in parseChangedFiles(stdout))
        file.path: file.linesAdded + file.linesDeleted,
    };
  }

  /// The files in the untracked [folders], which `git status` names as one. A
  /// repository in them stays one path, with a slash at the end.
  Future<List<String>> untrackedFiles(
    RepoLocation repo,
    List<String> folders,
  ) async {
    const args = [
      '--literal-pathspecs',
      'ls-files',
      '--others',
      '--exclude-standard',
      '-z',
      '--',
    ];
    return [
      for (final batch in pathBatches(args, folders))
        ...(await _runner.run(repo.path, [
          ...args,
          ...batch,
        ])).split('\u0000').where((path) => path.isNotEmpty),
    ];
  }

  Future<DiffResult> getStashDiff(RepoLocation repo, CommitSha stash) async {
    // The commit, HEAD, the index and, when it has them, the untracked files:
    // `stash show` gives those only since git 2.32.
    final commits = (await _runner.run(repo.path, [
      ...['rev-list', '--parents', '--max-count=1', stash.value, '--'],
    ])).trim().split(' ');
    final stdout = await _runner.run(repo.path, [
      ...gitDiffConfig,
      '-c',
      'core.quotepath=false',
      // The untracked files are a first commit, the rest is a merge: settings
      // can hide either.
      '-c',
      'log.showRoot=true',
      '-c',
      'log.diffMerges=separate',
      'show',
      '--first-parent',
      '-m',
      '--format=',
      '--raw',
      '-p',
      ...gitDiffOptions,
      stash.value,
      ...commits.skip(3),
      '--',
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
        bytes: await _readAtOnce(file.path),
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

  Future<Uint8List?> readWorkingFile(
    RepoLocation repo,
    String relativePath,
  ) => readRegularFile(p.join(repo.path, relativePath));

  Future<Uint8List?> readConflictSide(
    RepoLocation repo,
    String path, {
    required bool ours,
  }) async {
    try {
      return await _runner.runBytes(repo.path, [
        'cat-file',
        'blob',
        ':${ours ? 2 : 3}:$path',
      ]);
    } on GitProcessException {
      return null;
    }
  }

  Future<int> conflictMarkerSize(RepoLocation repo, String path) async =>
      (await _markerSizes(repo, [path])).single;

  Future<Map<String, int?>> conflictMarkersLeft(
    RepoLocation repo,
    List<String> paths,
  ) async {
    if (paths.isEmpty) return const {};
    final sizes = await _markerSizes(repo, paths);
    final result = <String, int?>{};
    for (final (i, path) in paths.indexed) {
      final full = p.join(repo.path, path);
      final bytes = await readRegularFile(full);
      result[path] = bytes != null
          ? countConflictMarkers(bytes, sizes[i])
          : FileSystemEntity.typeSync(full, followLinks: false) ==
                FileSystemEntityType.notFound
          ? null
          : 0;
    }
    return result;
  }

  Future<List<int>> _markerSizes(RepoLocation repo, List<String> paths) async {
    final out = await _runner.runWithStdin(repo.path, [
      'check-attr',
      '-z',
      '--stdin',
      'conflict-marker-size',
    ], paths.map((path) => '$path\x00').join());
    // `<path> NUL <attribute> NUL <value> NUL` for each path, in order.
    final fields = out.split('\x00');
    return [
      for (var i = 0; i < paths.length; i++)
        switch (int.tryParse(fields[i * 3 + 2])) {
          final size? when size > 0 => size,
          _ => 7,
        },
    ];
  }

  Future<bool> isConflictEdited(RepoLocation repo, String path) async {
    final type = FileSystemEntity.typeSync(
      p.join(repo.path, path),
      followLinks: false,
    );
    if (type == FileSystemEntityType.notFound) return false;
    if (type != FileSystemEntityType.file) return true;
    final written = {
      for (final stage in (await unmergedStages(
        _runner,
        repo,
        path,
      )).values)
        stage.sha,
    };
    // The tree git writes with the files as it left them, markers included.
    final merged = await _runner.capture(repo.path, [
      'rev-parse',
      '--verify',
      '--quiet',
      'AUTO_MERGE:$path',
    ]);
    if (merged.exitCode == 0) written.add((merged.stdout as String).trim());
    final now = await _runner.capture(repo.path, [
      'hash-object',
      '--path=$path',
      '--',
      path,
    ]);
    return now.exitCode != 0 ||
        !written.contains((now.stdout as String).trim());
  }

  FileTreeKind _mapTreeKind(String type, String mode) {
    if (type == 'tree') return FileTreeKind.tree;
    if (type == 'commit') return FileTreeKind.submodule;
    if (mode == '120000') return FileTreeKind.symlink;
    return FileTreeKind.blob;
  }
}
