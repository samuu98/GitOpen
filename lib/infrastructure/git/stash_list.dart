import 'dart:convert';

import 'package:gitopen/infrastructure/git/git_process_runner.dart';

typedef StashEntry = ({String sha, String message});

/// Stashes addressed by commit: `stash@{n}` can name another one by the time
/// git reads it.
final class StashList {
  const StashList(this._runner);
  final GitProcessRunner _runner;

  /// A successful push can leave this ref unchanged, even when it is absent.
  Future<String?> tip(String dir) async {
    const args = ['rev-parse', '--verify', '--quiet', 'refs/stash'];
    final result = await _runner.capture(dir, args);
    if (result.exitCode == 1) return null;
    if (result.exitCode != 0) {
      throw GitProcessException(args, result.exitCode, result.stderr as String);
    }
    return (result.stdout as String).trim();
  }

  Future<List<StashEntry>> read(String dir) async => [
    for (final line in const LineSplitter().convert(
      await _runner.run(dir, ['stash', 'list', '--format=%H %gs']),
    ))
      if (line.indexOf(' ') case final space when space > 0)
        (sha: line.substring(0, space), message: line.substring(space + 1)),
  ];

  /// Drops the stash [sha]. When the same commit is stored more than once,
  /// only the entry at [shown], where the user saw it, can be meant.
  Future<void> drop(String dir, String sha, {int? shown}) async {
    final before = await read(dir);
    final index = _find(before, sha, shown);
    await _runner.run(dir, ['stash', 'drop', '--quiet', 'stash@{$index}']);
    final expected = [...before]..removeAt(index);
    final after = await read(dir);
    final added = after.length - expected.length;
    if (added < 0 || after.skip(added).join('\n') != expected.join('\n')) {
      throw GitProcessException(
        ['stash', 'drop'],
        -1,
        'Another program changed the stashes during the drop, so a different '
        'one may be gone. A restore point holds the stashes as they were.',
      );
    }
  }

  /// Position of the stash [sha] now, or a refusal when it is not clear.
  Future<int> locate(String dir, String sha, {int? shown}) async =>
      _find(await read(dir), sha, shown);

  int _find(List<StashEntry> entries, String sha, int? shown) {
    if (shown != null && shown < entries.length && entries[shown].sha == sha) {
      return shown;
    }
    final index = entries.indexWhere((entry) => entry.sha == sha);
    if (index < 0 || entries.lastIndexWhere((e) => e.sha == sha) != index) {
      throw GitProcessException(
        ['stash', 'drop'],
        -1,
        index < 0
            ? 'This stash is no longer in the list. Reload the stashes.'
            : 'The stashes changed and this one is there more than once. '
                  'Reload the stashes.',
      );
    }
    return index;
  }

  /// Puts [entry] back on top of the list, with its message.
  Future<void> store(String dir, StashEntry entry) => _runner.run(dir, [
    'stash',
    'store',
    '-m',
    entry.message,
    entry.sha,
  ]);
}
