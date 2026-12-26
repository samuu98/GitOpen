import 'package:gitopen/application/auth/auth_profile.dart';
import 'package:gitopen/application/auth/auth_spec.dart';
import 'package:gitopen/application/auth/git_url.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';

/// The remote a network command talks to: [remote], or the one holding
/// [remoteRef] (`<remote>/<branch>`). With neither, git picks it from the
/// current branch. The saved accounts with an id in [accounts] come first, each
/// on its own host.
final class RemoteRequest {
  const RemoteRequest(
    this.repo, {
    this.remote,
    this.remoteRef,
    this.push = false,
    this.accounts = const {},
  });
  final RepoLocation repo;
  final String? remote;
  final String? remoteRef;
  final bool push;
  final Set<String> accounts;
}

/// The saved account, if any, for each URL a network command contacts.
final class RemoteAuth {
  const RemoteAuth(this.accounts);
  final Map<String, AuthProfile?> accounts;

  AuthSpec? get spec {
    final saved = accounts.values.nonNulls;
    if (saved.isEmpty) return null;
    final keys = saved.any((account) => account.spec is AuthSsh);
    return AuthPerUrl({
      for (final MapEntry(key: url, value: account) in accounts.entries)
        if (account != null)
          url: account.spec
        // Next to a saved key, this server keeps the ssh of the system.
        else if (keys && isSsh(url))
          url: const AuthSystemDefault(),
    });
  }

  /// The host that refused the command, given git's [error].
  String? failedHost(String error) {
    final hosts = accounts.keys.map(remoteHost).nonNulls;
    final text = error.toLowerCase();
    // Other lines name the servers that did answer.
    final refusals = text
        .split('\n')
        .where((l) => l.startsWith('fatal:') || l.contains('permission denied'))
        .join('\n');
    return [refusals, text]
            .expand((part) => hosts.where((host) => _names(part, host)))
            .firstOrNull ??
        hosts.firstOrNull;
  }

  /// Whether [text] has [host] itself, not a longer name or another port.
  static bool _names(String text, String host) => RegExp(
    '(?<![\\w.-])${RegExp.escape(host)}(?![\\w-]|\\.\\w|:\\d)',
  ).hasMatch(text);

  /// Whether the server that refused the command cannot receive an account.
  bool failedOnPlainHttp(String error) {
    final host = failedHost(error);
    return accounts.keys.any(
      (url) => remoteHost(url) == host && isPlainHttp(url),
    );
  }

  /// These destinations with [account] used for its own host. A key is for SSH
  /// only, and nothing else takes its place.
  RemoteAuth withAccount(AuthProfile account) => RemoteAuth({
    for (final MapEntry(key: url, value: current) in accounts.entries)
      url:
          sameHost(account.host, remoteHost(url) ?? '') &&
              (account.spec is AuthSsh ? isSsh(url) : current?.spec is! AuthSsh)
          ? account
          : current,
  });
}
