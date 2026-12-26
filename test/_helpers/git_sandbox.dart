import 'dart:convert';
import 'dart:io';

import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/refs/stash.dart';
import 'package:path/path.dart' as p;

/// Runs git in [dir] and returns its output, untrimmed.
Future<String> git(String dir, List<String> args) async {
  final result = await Process.run(
    'git',
    args,
    workingDirectory: dir,
    // A credential helper of the computer would open a window and wait.
    environment: const {
      'GIT_TERMINAL_PROMPT': '0',
      'GCM_INTERACTIVE': 'never',
    },
    stdoutEncoding: utf8,
    stderrEncoding: utf8,
  );
  if (result.exitCode != 0) {
    throw StateError('git ${args.join(' ')}: ${result.stderr}');
  }
  return result.stdout as String;
}

Future<String> sha(String dir, String revision) async =>
    (await git(dir, ['rev-parse', '--verify', revision])).trim();

void write(String dir, String path, String content) {
  final file = File(p.join(dir, path))
    ..parent.createSync(recursive: true)
    ..writeAsBytesSync(utf8.encode(content));
  // Outside Windows git skips a hook that is not executable.
  if (!Platform.isWindows && path.startsWith('.git/hooks/')) {
    Process.runSync('chmod', ['+x', file.path]);
  }
}

/// For a repository a test makes: the computer may have no identity set.
Future<void> identify(String dir) async {
  await git(dir, ['config', 'user.name', 'Test']);
  await git(dir, ['config', 'user.email', 'test@example.com']);
}

String read(String dir, String path) =>
    utf8.decode(File(p.join(dir, path)).readAsBytesSync());

bool exists(String dir, String path) =>
    FileSystemEntity.typeSync(p.join(dir, path)) !=
    FileSystemEntityType.notFound;

/// Whether the temporary folder is on a file system that ignores case.
bool ignoresCase() {
  final folder = Directory.systemTemp.createTempSync('gitopen-Case-');
  try {
    return Directory(folder.path.toUpperCase()).existsSync() &&
        Directory(folder.path.toLowerCase()).existsSync();
  } finally {
    folder.deleteSync();
  }
}

/// Adds [files] and commits them; returns the commit.
Future<String> commit(
  String dir,
  Map<String, String> files, [
  String message = 'change',
]) async {
  for (final MapEntry(key: path, value: content) in files.entries) {
    write(dir, path, content);
    await git(dir, ['add', '--', path]);
  }
  await git(dir, ['commit', '-q', '-m', message]);
  return sha(dir, 'HEAD');
}

/// Every file of the worktree at [dir] with its bytes.
Map<String, String> bytesOf(String dir) => {
  for (final file in Directory(
    dir,
  ).listSync(recursive: true, followLinks: false).whereType<File>())
    if (p.split(p.relative(file.path, from: dir)) case final parts
        when parts.first != '.git')
      p.posix.joinAll(parts): base64Encode(file.readAsBytesSync()),
};

/// What a user can see of the repository: refs, HEAD, index and files.
Future<Map<String, Object>> stateOf(String dir) async => {
  'refs': await git(dir, [
    'for-each-ref',
    '--format=%(refname) %(objectname)',
    '--exclude=refs/gitopen',
  ]),
  'head': File(
    p.join(
      (await git(dir, ['rev-parse', '--absolute-git-dir'])).trim(),
      'HEAD',
    ),
  ).readAsStringSync(),
  'index': await git(dir, ['ls-files', '-s', '-t']),
  'status': await git(dir, [
    '--no-optional-locks',
    'status',
    '--porcelain=v2',
    '--untracked-files=all',
  ]),
  'files': bytesOf(dir),
};

/// The stash at [index] as the app lists it.
Future<Stash> stashAt(String dir, [int index = 0]) async => Stash(
  index: index,
  sha: CommitSha(await sha(dir, 'stash@{$index}')),
  message: (await git(dir, [
    'log',
    '-g',
    '-1',
    '--format=%gs',
    'stash@{$index}',
  ])).trim(),
  createdAt: DateTime(2026),
);
