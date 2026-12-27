import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:gitopen/application/file_history/file_history_reader.dart';
import 'package:gitopen/application/git/git_read_operations.dart'
    show GitReadException;
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/diff/file_diff.dart';
import 'package:gitopen/domain/files/file_content.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/diff_parser.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';
import 'package:path/path.dart' as p;

final class GitCliFileHistoryReader implements FileHistoryReader {
  GitCliFileHistoryReader(this._runner);
  final GitProcessRunner _runner;

  @override
  Future<FileHistory> versions(
    RepoLocation repo,
    String path, {
    CommitSha? at,
    String? committedPath,
    Future<void>? cancel,
  }) => _guard(() async {
    var from = ['HEAD', ?at?.value];
    var name = committedPath ?? path;
    List<FileVersion> versions;
    try {
      versions = await _log(repo, from, name, cancel);
    } on GitProcessException {
      // Asked only now: before the first commit there is no HEAD to read.
      final head = await _runner.capture(repo.path, [
        'rev-parse',
        '--quiet',
        '--verify',
        'HEAD^{commit}',
      ]);
      if (head.exitCode == 0) rethrow;
      if (at == null) return FileHistory(path: path, versions: const []);
      from = [at.value];
      versions = await _log(repo, from, name, cancel);
    }
    // A file asked for by an old name goes on under the new one.
    final names = {name};
    while (versions.isNotEmpty &&
        versions.first.change == FileChangeKind.deleted) {
      final next = await _renamedTo(repo, versions.first.sha, name, cancel);
      if (next == null || !names.add(next)) break;
      name = next;
      versions = await _log(repo, from, name, cancel);
    }
    versions = versions.reversed.toList();
    final (start, startsAt) = at == null
        ? (versions.length - 1, FileHistoryStart.asked)
        : await _startOf(repo, at, path, versions, cancel);
    return FileHistory(
      path: committedPath == null ? name : path,
      versions: versions,
      start: start,
      startsAt: startsAt,
    );
  });

  /// The version commit [at] has of [path]: the last one made up to it.
  Future<(int, FileHistoryStart)> _startOf(
    RepoLocation repo,
    CommitSha at,
    String path,
    List<FileVersion> versions,
    Future<void>? cancel,
  ) async {
    int find(String sha) =>
        versions.indexWhere((version) => version.sha.value == sha);
    final asked = find(at.value);
    if (asked >= 0) return (asked, FileHistoryStart.asked);
    final last = (await _runner.run(repo.path, [
      '--literal-pathspecs',
      'log',
      '-1',
      '--format=%H',
      at.value,
      '--',
      path,
    ], cancel: cancel)).trim();
    final index = find(last);
    return index < 0
        ? (versions.length - 1, FileHistoryStart.missing)
        : (index, FileHistoryStart.unchanged);
  }

  /// What [parseFileVersions] reads. A merge is a version when its result
  /// differs from every parent, and gives the name in each of them.
  static const _asVersions = [
    '-c',
    '--combined-all-paths',
    '-M',
    '-z',
    '--raw',
    '--no-abbrev',
    '--encoding=UTF-8',
    '--format=%x01%H%x00%an%x00%ae%x00%at%x00%s',
  ];

  /// Newest first.
  Future<List<FileVersion>> _log(
    RepoLocation repo,
    List<String> from,
    String path,
    Future<void>? cancel,
  ) async {
    // Git follows one name at a time, and is silent about a merge with another
    // name in a parent: this one is asked for those around a rename by every
    // name. It waits for them from now on, as git takes longer to start than
    // to answer.
    const args = [
      '--literal-pathspecs',
      'log',
      '--no-walk=unsorted',
      '--stdin',
      ..._asVersions,
    ];
    final byNames = await _runner.start(repo.path, args);
    unawaited(cancel?.then((_) => _runner.end(byNames)));
    final answer = (
      byNames.stdout.transform(gitOutputDecoder).join(),
      byNames.stderr.transform(gitOutputDecoder).join(),
      byNames.exitCode,
    ).wait;
    final List<FileVersion> versions;
    var asked = const <String, int>{};
    var question = '';
    IOException? unsent;
    try {
      final merges = <String, int>{};
      versions = parseFileVersions(
        await _runner.run(repo.path, [
          '--literal-pathspecs',
          'log',
          '--follow',
          // By date alone, commits of one second come out in any order.
          '--topo-order',
          ..._asVersions,
          ...from,
          '--',
          path,
        ], cancel: cancel),
        merges: merges,
      );
      asked = _aroundRenames(path, versions, merges);
      if (asked.isNotEmpty) {
        final names = {
          path,
          for (final version in versions) ...[
            version.path,
            ?version.previousPath,
          ],
        };
        question = '${[...asked.keys, '--', ...names].join('\n')}\n';
      }
    } finally {
      // Without a question it ends by itself.
      unsent = await writeGitInput(byNames, utf8.encode(question));
      await answer;
    }
    if (asked.isEmpty) return versions;

    final (out, err, exit) = await answer;
    if (exit != 0 || unsent != null) {
      throw GitProcessException(args, exit, exit != 0 ? err : '$unsent');
    }
    final found = <int, List<FileVersion>>{};
    for (final version in parseFileVersions(out)) {
      final at = asked[version.sha.value]!;
      if (version.path == _nameBefore(at, versions, path)) {
        (found[at] ??= []).add(version);
      }
    }
    return [
      for (var i = 0; i <= versions.length; i++) ...[
        ...?found[i],
        if (i < versions.length) versions[i],
      ],
    ];
  }

  /// The [merges] newer than the oldest rename among [versions].
  static Map<String, int> _aroundRenames(
    String path,
    List<FileVersion> versions,
    Map<String, int> merges,
  ) {
    var oldest = versions.length;
    while (oldest > 0 &&
        versions[oldest - 1].previousPath == null &&
        versions[oldest - 1].path == _nameBefore(oldest - 1, versions, path)) {
      oldest--;
    }
    return {
      for (final MapEntry(:key, :value) in merges.entries)
        if (value < oldest) key: value,
    };
  }

  /// The name the file had just before the first [count] of [versions], which
  /// has the name [path] now.
  static String _nameBefore(
    int count,
    List<FileVersion> versions,
    String path,
  ) => count == 0
      ? path
      : versions[count - 1].previousPath ?? versions[count - 1].path;

  /// The name [path] got in the commit [sha] that took it away.
  Future<String?> _renamedTo(
    RepoLocation repo,
    CommitSha sha,
    String path,
    Future<void>? cancel,
  ) async {
    final fields = (await _runner.run(repo.path, [
      'diff-tree',
      '-r',
      '-m',
      '-M',
      '-z',
      '--raw',
      '--no-commit-id',
      sha.value,
    ], cancel: cancel)).split('\x00');
    for (var i = 0; i + 2 < fields.length; i++) {
      if (fields[i].startsWith(':') &&
          fields[i].split(' ').last.startsWith('R') &&
          fields[i + 1] == path) {
        return fields[i + 2];
      }
    }
    return null;
  }

  @override
  Future<FileDiff?> compareWithDisk(
    RepoLocation repo,
    FileVersion version,
    String path, {
    Future<void>? cancel,
  }) => _guard(() async {
    final files = DiffParser(
      await _runner.run(repo.path, [
        '--no-optional-locks',
        ...gitDiffConfig,
        '-c',
        'core.quotepath=false',
        'diff',
        '--raw',
        '-p',
        ...gitDiffOptions,
        '${version.sha.value}:${version.path}',
        '--',
        path,
      ], cancel: cancel),
    ).parse().files;
    return files.firstOrNull;
  });

  @override
  Future<FileOnDisk> onDisk(RepoLocation repo, String path) => _guard(() async {
    final type = FileSystemEntity.typeSync(
      p.join(repo.path, path),
      followLinks: false,
    );
    if (type == FileSystemEntityType.notFound) {
      return const FileOnDisk(exists: false);
    }
    final status = await _runner.run(repo.path, [
      '--no-optional-locks',
      '--literal-pathspecs',
      'status',
      '--porcelain=v2',
      '-z',
      '--untracked-files=all',
      '--ignored',
      '--',
      path,
    ]);
    // Git reports no change of a file it was told not to look at.
    final flags = await _runner.run(repo.path, [
      '--literal-pathspecs',
      'ls-files',
      '-v',
      '-z',
      '--',
      path,
    ]);
    final unwatched = RegExp('^[a-zS] ').hasMatch(flags);
    final ignored = status.startsWith('! ');
    return FileOnDisk(
      exists: true,
      changed: status.isNotEmpty || unwatched,
      untracked: status.startsWith('? ') || ignored,
      unprotected: ignored || unwatched,
    );
  });

  @override
  BlobReader openBlobs(RepoLocation repo) => _GitBlobReader(_runner, repo);

  Future<T> _guard<T>(Future<T> Function() read) async {
    try {
      return await read();
    } on GitProcessException catch (error) {
      throw GitReadException(GitErrorKind.other, error.stderr.trim());
    } on FileSystemException catch (error) {
      throw GitReadException(GitErrorKind.other, error.message);
    }
  }
}

/// Parses `log -c --combined-all-paths -z --raw` with a leading `\x01` before
/// the sha of each commit. A commit without a raw line, as a merge that took
/// one side, has no version: [merges] gets its sha, and how many versions are
/// before it.
List<FileVersion> parseFileVersions(
  String stdout, {
  Map<String, int>? merges,
}) {
  final fields = stdout.split('\x00');
  final versions = <FileVersion>[];
  for (var i = 0; i + 4 < fields.length;) {
    if (!fields[i].startsWith('\x01')) {
      i++;
      continue;
    }
    final [sha, name, email, seconds, summary] = fields.sublist(i, i + 5);
    i += 5;
    // An empty field comes before the raw lines of a merge, a line feed before
    // that of any other commit.
    if (i < fields.length && fields[i].isEmpty) i++;
    final before = versions.length;
    while (i < fields.length && fields[i].trimLeft().startsWith(':')) {
      // ":<old mode> <new mode> <old blob> <new blob> <status>", and with a
      // colon, a mode, a blob and a letter for each parent in a merge.
      final line = fields[i].trimLeft();
      final parents = line.length - line.replaceFirst(RegExp('^:+'), '').length;
      final raw = line.substring(parents).split(' ');
      final status = raw.last;
      final isMerge = parents > 1;
      final moved = !isMerge && (status[0] == 'R' || status[0] == 'C');
      final names = isMerge ? parents + 1 : (moved ? 2 : 1);
      if (i + names >= fields.length) break;
      final paths = fields.sublist(i + 1, i + 1 + names);
      i += 1 + names;
      final path = paths.last;
      // In the parents of a merge that have the file.
      final from = [
        for (var p = 0; isMerge && p < parents; p++)
          if (status[p] != 'A') paths[p],
      ];
      final change = !isMerge
          ? switch (status[0]) {
              'A' => FileChangeKind.added,
              'D' => FileChangeKind.deleted,
              'R' => FileChangeKind.renamed,
              'C' => FileChangeKind.copied,
              'T' => FileChangeKind.typeChanged,
              _ => FileChangeKind.modified,
            }
          : status.contains('D')
          ? FileChangeKind.deleted
          : from.isEmpty
          ? FileChangeKind.added
          : from.contains(path)
          ? FileChangeKind.modified
          : FileChangeKind.renamed;
      final deleted = change == FileChangeKind.deleted;
      versions.add(
        FileVersion(
          sha: CommitSha(sha.substring(1)),
          path: path,
          previousPath: moved
              ? paths.first
              : change == FileChangeKind.renamed
              ? from.first
              : null,
          change: change,
          blob: deleted ? null : raw[2 * parents + 1],
          parentBlob: raw[0] == '000000' ? null : raw[parents + 1],
          kind: switch (raw[deleted ? 0 : parents]) {
            '100755' => FileVersionKind.executable,
            '120000' => FileVersionKind.symlink,
            '160000' => FileVersionKind.submodule,
            _ => FileVersionKind.file,
          },
          summary: summary,
          authorName: name,
          authorEmail: email,
          when: DateTime.fromMillisecondsSinceEpoch(
            int.parse(seconds) * 1000,
            isUtc: true,
          ),
        ),
      );
    }
    if (versions.length == before) merges?[sha.substring(1)] = before;
  }
  return versions;
}

/// One `git cat-file --batch`, started by the first read and ended when it has
/// had nothing to do for a while: it keeps the packs of the repository open.
final class _GitBlobReader implements BlobReader {
  _GitBlobReader(this._runner, this._repo);

  static const _args = ['cat-file', '--batch'];
  static const _idle = Duration(seconds: 5);

  final GitProcessRunner _runner;
  final RepoLocation _repo;

  Process? _process;
  StreamSubscription<List<int>>? _output;
  Timer? _rest;
  bool _closed = false;

  Completer<FileContent>? _reading;
  int _maxBytes = 0;

  /// The line before the content, until it is complete.
  final BytesBuilder _header = BytesBuilder();
  Uint8List? _bytes;
  int _filled = 0;

  @override
  Future<FileContent> read(String blob, {required int maxBytes}) {
    if (_closed) throw StateError('Closed');
    if (_reading != null) throw StateError('One read at a time');
    final reading = _reading = Completer<FileContent>();
    _rest?.cancel();
    _maxBytes = maxBytes;
    unawaited(_ask(blob, reading));
    return reading.future;
  }

  Future<void> _ask(String blob, Completer<FileContent> reading) async {
    try {
      final process = _process ?? await _start(reading);
      process?.stdin.writeln(blob);
    } on GitProcessException catch (error) {
      if (identical(_reading, reading)) {
        _fail(GitReadException(GitErrorKind.other, error.stderr.trim()));
      }
    }
  }

  /// Null when [reading] was stopped in the meantime.
  Future<Process?> _start(Completer<FileContent> reading) async {
    final process = await _runner.start(_repo.path, _args);
    final errors = process.stderr.transform(gitOutputDecoder).join();
    // Its end is told by the output; a write after it must not be an error
    // of its own.
    process.stdin.done.ignore();
    if (!identical(_reading, reading)) {
      _kill(process);
      return null;
    }
    _process = process;
    _output = process.stdout.listen(
      _take,
      onDone: () async {
        final message = (await errors).trim();
        if (!identical(_process, process)) return;
        _end();
        _fail(
          GitReadException(
            GitErrorKind.other,
            message.isEmpty ? 'Git stopped before the end.' : message,
          ),
        );
      },
    );
    return process;
  }

  void _take(List<int> data) {
    var from = 0;
    while (from < data.length && _reading != null) {
      final bytes = _bytes;
      if (bytes == null) {
        final end = data.indexOf(0x0a, from);
        _header.add(data.sublist(from, end < 0 ? data.length : end));
        if (end < 0) return;
        from = end + 1;
        _startContent(utf8.decode(_header.takeBytes()));
        continue;
      }
      // A line feed follows the content.
      final room = bytes.length + 1 - _filled;
      final part = data.length - from < room ? data.length - from : room;
      for (var i = 0; i < part && _filled + i < bytes.length; i++) {
        bytes[_filled + i] = data[from + i];
      }
      _filled += part;
      from += part;
      if (_filled > bytes.length) {
        _bytes = null;
        _finish(
          FileContent(exists: true, sizeBytes: bytes.length, bytes: bytes),
        );
      }
    }
  }

  /// "`<id> blob <size>`", or "`<id> missing`".
  void _startContent(String header) {
    final parts = header.split(' ');
    final size = parts.length == 3 ? int.tryParse(parts[2]) : null;
    if (size == null) {
      _finish(FileContent.missing);
    } else if (size > _maxBytes) {
      // Not read to the end: the next read starts another process.
      _end();
      _finish(FileContent(exists: true, sizeBytes: size));
    } else {
      _bytes = Uint8List(size);
      _filled = 0;
    }
  }

  void _finish(FileContent content) {
    final reading = _reading;
    _reading = null;
    if (!_closed) _rest = Timer(_idle, _end);
    reading?.complete(content);
  }

  void _fail(Exception error) {
    final reading = _reading;
    _reading = null;
    reading?.completeError(error);
  }

  void _end() {
    _rest?.cancel();
    final process = _process;
    _process = null;
    unawaited(_output?.cancel());
    _output = null;
    _header.clear();
    _bytes = null;
    if (process != null) _kill(process);
  }

  /// On Windows `git` is a launcher: the end of the input reaches the process
  /// behind it too.
  void _kill(Process process) {
    process.stdin.close().ignore();
    process.kill();
  }

  @override
  void stop() {
    if (_reading == null) return;
    _end();
    _fail(const GitReadException(GitErrorKind.other, 'The read was stopped.'));
  }

  @override
  void close() {
    _closed = true;
    _end();
    stop();
  }
}
