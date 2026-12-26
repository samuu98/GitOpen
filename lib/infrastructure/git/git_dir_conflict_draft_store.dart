import 'dart:convert';
import 'dart:io';

import 'package:gitopen/application/git/conflict_draft_store.dart';
import 'package:gitopen/domain/diff/merge_conflict.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';
import 'package:gitopen/infrastructure/git/worktree_snapshot.dart';
import 'package:gitopen/infrastructure/logging/app_logger.dart';
import 'package:path/path.dart' as p;

/// One file in the folder git has for the worktree. What it holds is of the
/// person, and never gets in the log.
final class GitDirConflictDraftStore implements ConflictDraftStore {
  GitDirConflictDraftStore(this._runner);
  final GitProcessRunner _runner;

  static const file = 'gitopen-conflicts.json';

  /// One write at a time: each has the drafts of all the files.
  Future<void> _last = Future.value();

  @override
  Future<({String? versions, KeptDraft? draft})> read(
    RepoLocation repo,
    String path,
  ) async {
    String? versions;
    KeptDraft? draft;
    await _next(() async {
      final now = await _versions(repo);
      versions = now[path];
      final file = await _file(repo);
      final kept = await _read(file);
      // Those of a conflict that is over, here or in a terminal.
      final before = kept.length;
      kept.removeWhere((path, entry) => entry['versions'] != now[path]);
      if (kept.length != before) await _write(file, kept);
      if (kept[path] case final entry?) draft = _draft(entry);
    });
    return (versions: versions, draft: draft);
  }

  @override
  Future<void> write(
    RepoLocation repo,
    String path,
    String versions,
    KeptDraft? draft,
  ) => _next(() async {
    final file = await _file(repo);
    final kept = await _read(file);
    if (draft == null && !kept.containsKey(path)) return;
    kept.remove(path);
    if (draft != null) {
      kept[path] = {
        'versions': versions,
        'source': base64Encode(draft.source),
        'disk': draft.disk == null ? null : base64Encode(draft.disk!),
        'markerSize': draft.markerSize,
        'current': draft.current,
        'choices': {
          for (final MapEntry(:key, :value) in draft.choices.entries)
            '$key': value.name,
        },
        'typed': {
          for (final MapEntry(:key, :value) in draft.typed.entries)
            '$key': value,
        },
      };
    }
    await _write(file, kept);
  });

  @override
  Future<void> clear(RepoLocation repo) => _next(() async {
    final file = await _file(repo);
    if (file.existsSync()) await file.delete();
  });

  Future<void> _next(Future<void> Function() step) =>
      _last = _last.then((_) => step()).onError<Exception>((error, _) {
        appLog.w('the work on a conflict is not kept: ${_reason(error)}');
      });

  static String _reason(Exception error) => switch (error) {
    FileSystemException(:final message) => message,
    GitProcessException(:final stderr) => stderr,
    _ => '${error.runtimeType}',
  };

  Future<File> _file(RepoLocation repo) async => File(
    p.join(
      (await WorktreeSnapshotReader(_runner).gitDirs(repo.path)).own,
      file,
    ),
  );

  /// What is in conflict in each file: the mode, the hash and the stage of its
  /// versions.
  Future<Map<String, String>> _versions(RepoLocation repo) async {
    final out = await _runner.run(repo.path, ['ls-files', '--unmerged', '-z']);
    final versions = <String, String>{};
    for (final entry in out.split('\x00')) {
      final tab = entry.indexOf('\t');
      if (tab < 0) continue;
      versions.update(
        entry.substring(tab + 1),
        (others) => '$others, ${entry.substring(0, tab)}',
        ifAbsent: () => entry.substring(0, tab),
      );
    }
    return versions;
  }

  /// The entries of [file] by path; none when it cannot be read.
  Future<Map<String, Map<String, dynamic>>> _read(File file) async {
    if (!file.existsSync()) return {};
    try {
      if (jsonDecode(await file.readAsString()) case {
        'version': 1,
        'files': final Map<String, dynamic> files,
      }) {
        return {
          for (final MapEntry(:key, :value) in files.entries)
            if (value is Map<String, dynamic>) key: value,
        };
      }
    } on FormatException {
      // Not whole, or edited by hand.
    }
    return {};
  }

  Future<void> _write(
    File file,
    Map<String, Map<String, dynamic>> files,
  ) async {
    if (files.isEmpty) {
      if (file.existsSync()) await file.delete();
      return;
    }
    final next = File('${file.path}.new');
    await next.writeAsString(
      jsonEncode({'version': 1, 'files': files}),
      flush: true,
    );
    await next.rename(file.path);
  }

  static KeptDraft? _draft(Map<String, dynamic> entry) {
    try {
      if (entry case {
        'source': final String source,
        'disk': final String? disk,
        'markerSize': final int markerSize,
        'current': final int current,
        'choices': final Map<String, dynamic> choices,
        'typed': final Map<String, dynamic> typed,
      }) {
        final sides = Choice.values.asNameMap();
        return (
          source: base64Decode(source),
          disk: disk == null ? null : base64Decode(disk),
          markerSize: markerSize,
          current: current,
          choices: {
            for (final MapEntry(:key, :value) in choices.entries)
              int.parse(key): ?sides[value],
          },
          typed: {
            for (final MapEntry(:key, :value) in typed.entries)
              if (value is List)
                int.parse(key): value.whereType<String>().toList(),
          },
        );
      }
    } on FormatException {
      // Edited by hand.
    }
    return null;
  }
}
