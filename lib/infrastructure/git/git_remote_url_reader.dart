import 'dart:convert';

import 'package:gitopen/application/auth/auth_resolver.dart';
import 'package:gitopen/application/auth/git_url.dart';
import 'package:gitopen/application/auth/remote_auth.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';

/// [RemoteUrlReader] over the git CLI. Any failure (missing remote, not a
/// repo, git missing) resolves to no URL — the resolver treats that as
/// "no host".
class GitRemoteUrlReader implements RemoteUrlReader {
  GitRemoteUrlReader({GitProcessRunner? runner})
      : _runner = runner ?? GitProcessRunner();
  final GitProcessRunner _runner;

  @override
  Future<String?> remoteUrl(RepoLocation repo, String remote) async {
    try {
      final out =
          await _runner.run(repo.path, ['remote', 'get-url', remote]);
      final url = out.trim();
      return url.isEmpty ? null : url;
    } on Object {
      return null;
    }
  }

  @override
  Future<List<String>> destinations(RemoteRequest request) async {
    final repo = request.repo;
    final ref = request.remoteRef;
    try {
      final remote =
          request.remote ??
          (ref == null
              ? null
              : remoteNameForBranch(ref, await _lines(repo, ['remote'])));
      if (request.push) {
        final name = remote ?? await defaultPushRemote(repo);
        return await _lines(
          repo,
          ['remote', 'get-url', '--push', '--all', name],
        );
      }
      if (remote != null && remoteHost(remote) != null) {
        return [await _rewritten(repo, remote)];
      }
      // Without a name git applies its own default for the current branch.
      return await _lines(repo, ['ls-remote', '--get-url', '--', ?remote]);
    } on GitProcessException {
      return const [];
    }
  }

  /// What git makes of [url] with the `insteadOf` settings. It is not asked,
  /// because a URL can hold a password and other programs can read arguments.
  Future<String> _rewritten(RepoLocation repo, String url) async {
    final result = await _runner.capture(repo.path, [
      ...['config', '-z', '--get-regexp', r'^url\..*\.insteadof$'],
    ]);
    var from = '';
    var to = '';
    for (final record in (result.stdout as String).split('\x00')) {
      final end = record.indexOf('\n');
      if (end < 0) continue;
      final prefix = record.substring(end + 1);
      // The longest one wins.
      if (prefix.length <= from.length || !url.startsWith(prefix)) continue;
      from = prefix;
      to = record.substring('url.'.length, end - '.insteadof'.length);
    }
    return '$to${url.substring(from.length)}';
  }

  /// The remote a bare push of the current branch contacts.
  Future<String> defaultPushRemote(RepoLocation repo) async {
    try {
      final head = await _lines(repo, ['symbolic-ref', '-q', 'HEAD']);
      final configured = await _lines(repo, [
        'for-each-ref',
        '--format=%(push:remotename)',
        head.single,
      ]);
      if (configured.isNotEmpty) return configured.first;
    } on GitProcessException {
      // Detached HEAD: no branch configuration applies.
    }
    final remotes = await _lines(repo, ['remote']);
    return remotes.length == 1 ? remotes.single : 'origin';
  }

  Future<List<String>> _lines(RepoLocation repo, List<String> args) async => [
    for (final line in const LineSplitter().convert(
      await _runner.run(repo.path, args),
    ))
      if (line.trim().isNotEmpty) line.trim(),
  ];
}
