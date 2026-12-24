import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';

/// Reads and writes the per-repo `user.name` / `user.email` config.
class GitIdentityService {
  GitIdentityService({GitProcessRunner? runner})
      : _runner = runner ?? GitProcessRunner();
  final GitProcessRunner _runner;

  /// Returns the local (per-repo) identity, or null for either field if
  /// it has not been set in the repo's own config.
  Future<({String? name, String? email})> readLocal(RepoLocation repo) async {
    final name = await _readKey(repo, 'user.name');
    final email = await _readKey(repo, 'user.email');
    return (name: name, email: email);
  }

  /// Returns the effective identity git would use for a commit in this repo,
  /// with every configuration scope and conditional include applied.
  Future<({String? name, String? email})> readEffective(
      RepoLocation repo) async {
    final name = await _readKey(repo, 'user.name', local: false);
    final email = await _readKey(repo, 'user.email', local: false);
    return (name: name, email: email);
  }

  Future<void> setLocal(
      RepoLocation repo, String name, String email) async {
    await _runner.run(repo.path, ['config', '--local', 'user.name', name]);
    await _runner.run(repo.path, ['config', '--local', 'user.email', email]);
  }

  Future<String?> _readKey(RepoLocation repo, String key,
      {bool local = true}) async {
    try {
      final out = await _runner.run(
        repo.path,
        ['config', if (local) '--local', '--get', key],
      );
      final trimmed = out.trim();
      return trimmed.isEmpty ? null : trimmed;
    } on GitProcessException {
      return null;
    }
  }
}
