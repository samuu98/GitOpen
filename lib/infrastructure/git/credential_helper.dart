import 'dart:io';

import 'package:gitopen/application/auth/auth_spec.dart';
import 'package:gitopen/application/auth/git_url.dart';

/// Produces the environment variables and extra `-c` arguments needed to make
/// a git subprocess authenticate without an interactive prompt.
///
/// For HTTPS credentials (PAT / Basic / GitHub OAuth) it replaces the
/// credential helpers of the remote's own origin with one that prints the
/// saved values. Git, and git-lfs through `git credential`, ask it only for
/// that origin: a second remote, a redirect or an LFS storage host gets
/// nothing from it and keeps the system helpers. The values travel in the
/// child environment, never in the arguments, which other processes can read.
///
/// For SSH it sets `GIT_SSH_COMMAND` with the chosen private key.
abstract final class CredentialHelper {
  /// `env` is merged into the subprocess environment and `extraArgs` are
  /// prepended to the git argv. A credential that is not already tied to a URL
  /// belongs to [url]; without one, it is not used.
  static ({Map<String, String> env, List<String> extraArgs}) setup(
    AuthSpec? auth, {
    String? url,
  }) {
    final specs = switch (auth) {
      AuthPerUrl(:final specs) => specs,
      final AuthSpec spec when url != null => {url: spec},
      _ => const <String, AuthSpec>{},
    };
    final env = <String, String>{};
    final extraArgs = <String>[];
    final origins = <String>{};
    final sshKeys = <String>{};
    for (final MapEntry(key: target, value: spec) in specs.entries) {
      final (String, String) account;
      switch (spec) {
        case AuthHttpsPat(:final username, :final token):
          account = (username, token);
        case AuthHttpsBasic(:final username, :final password):
          account = (username, password);
        case AuthGitHubOauth(:final accessToken):
          account = ('x-access-token', accessToken);
        case AuthSsh(:final privateKeyPath):
          sshKeys.add(privateKeyPath);
          continue;
        case AuthSystemDefault():
          continue;
      }
      final origin = credentialOrigin(target);
      if (origin == null || !origins.add(origin)) continue;
      final n = origins.length == 1 ? '' : '_${origins.length}';
      env['GITOPEN_CRED_USER$n'] = account.$1;
      env['GITOPEN_CRED_SECRET$n'] = account.$2;
      final helper =
          r'!f() { test "$1" = get && '
          r'printf "username=%s\npassword=%s\n" '
          '"\$GITOPEN_CRED_USER$n" "\$GITOPEN_CRED_SECRET$n"; }; f';
      extraArgs.addAll([
        // An empty value drops the helpers configured so far (e.g. GCM).
        '-c',
        'credential.$origin.helper=',
        '-c',
        'credential.$origin.helper=$helper',
      ]);
    }
    // Surface a real error instead of hanging on a terminal prompt.
    if (origins.isNotEmpty) env['GIT_TERMINAL_PROMPT'] = '0';
    if (sshKeys.isNotEmpty) {
      env['GIT_SSH_COMMAND'] = [
        'ssh',
        for (final key in sshKeys) '-i ${_shellQuote(key)}',
        '-F /dev/null -o IdentitiesOnly=yes -o BatchMode=yes',
      ].join(' ');
    }
    return (env: env, extraArgs: extraArgs);
  }

  /// Git hands `GIT_SSH_COMMAND` to a POSIX shell on every platform.
  static String _shellQuote(String path) {
    final portable = Platform.isWindows ? path.replaceAll(r'\', '/') : path;
    return "'${portable.replaceAll("'", r"'\''")}'";
  }
}
