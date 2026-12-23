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
/// For SSH it sets `GIT_SSH_COMMAND` with the chosen private key, by server
/// when a command contacts several. A passphrase can only be asked for in a
/// window, by an askpass program.
abstract final class CredentialHelper {
  /// `env` is merged into the subprocess environment and `extraArgs` are
  /// prepended to the git argv. A credential that is not already tied to a URL
  /// belongs to [url]; without one, it is not used. [host] is the environment
  /// the app runs in.
  static ({Map<String, String> env, List<String> extraArgs}) setup(
    AuthSpec? auth, {
    String? url,
    Map<String, String>? host,
  }) {
    final specs = switch (auth) {
      AuthPerUrl(:final specs) => specs,
      final AuthSpec spec when url != null => {url: spec},
      _ => const <String, AuthSpec>{},
    };
    final env = <String, String>{};
    final extraArgs = <String>[];
    final origins = <String>{};
    final sshKeys = <String, Set<String>>{};
    for (final MapEntry(key: target, value: spec) in specs.entries) {
      // A server without a key, whatever its account is for, keeps its own ssh.
      final keys = isSsh(target) ? sshKeys[sshHost(target) ?? ''] ??= {} : null;
      final (String, String) account;
      switch (spec) {
        case AuthHttpsPat(:final username, :final token):
          account = (username, token);
        case AuthHttpsBasic(:final username, :final password):
          account = (username, password);
        case AuthGitHubOauth(:final accessToken):
          account = ('x-access-token', accessToken);
        case AuthSsh(:final privateKeyPath):
          (keys ?? (sshKeys[sshHost(target) ?? ''] ??= {})).add(privateKeyPath);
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
    if (sshKeys.values.any((keys) => keys.isNotEmpty)) {
      final askpass = _askpass(host);
      if (askpass != null) env['SSH_ASKPASS'] = askpass;
      final commands = {
        for (final MapEntry(key: server, value: keys) in sshKeys.entries)
          if (keys.isNotEmpty) server: _sshWith(keys, askpass),
      };
      if (commands.length == sshKeys.length &&
          commands.values.toSet().length == 1) {
        env['GIT_SSH_COMMAND'] = commands.values.first;
      } else {
        // Git cannot tell the program behind a function.
        env['GIT_SSH_VARIANT'] = 'ssh';
        env['GIT_SSH_COMMAND'] = _sshByServer(commands);
      }
    }
    return (env: env, extraArgs: extraArgs);
  }

  static String _sshWith(Set<String> keys, String? askpass) => [
    'ssh',
    for (final key in keys) '-i ${_shellQuote(key)}',
    '-F /dev/null -o IdentitiesOnly=yes',
    if (askpass == null)
      '-o BatchMode=yes'
    else
      // The app asks for another account when the server refuses the key.
      '-o PasswordAuthentication=no -o KbdInteractiveAuthentication=no',
  ].join(' ');

  /// Runs the one of [commands] for the server git names, which comes with or
  /// without a user, and what git would run by itself for any other server.
  static String _sshByServer(Map<String, String> commands) => [
    r'f() { for a in "$@"; do case "$a" in',
    for (final MapEntry(key: server, value: command) in commands.entries)
      '${_quoted(server)}|*@${_quoted(server)}) $command "\$@"; return;;',
    r'esac; done; eval "$(git config core.sshCommand || echo ssh) \"\$@\""; }; f',
  ].join(' ');

  /// The program that can ask for a passphrase in a window, if there is one.
  static String? _askpass(Map<String, String>? host) {
    final env = host ?? Platform.environment;
    bool isSet(String name) => env[name]?.isNotEmpty ?? false;
    if (isSet('SSH_ASKPASS')) return env['SSH_ASKPASS'];
    const standard = '/usr/bin/ssh-askpass';
    return Platform.isLinux &&
            (isSet('DISPLAY') || isSet('WAYLAND_DISPLAY')) &&
            File(standard).existsSync()
        ? standard
        : null;
  }

  /// What to do when ssh failed with [error] on a key of [auth] whose
  /// passphrase nothing could ask for; null for any other failure.
  static String? explainPassphrase(
    AuthSpec? auth,
    String error, {
    Map<String, String>? host,
  }) {
    if (!error.contains('Permission denied (') ||
        !error.contains('publickey') ||
        _askpass(host) != null) {
      return null;
    }
    final key = [
      for (final spec in auth is AuthPerUrl ? auth.specs.values : [?auth])
        if (spec is AuthSsh) spec.privateKeyPath,
    ].where(_hasPassphrase).firstOrNull;
    if (key == null) return null;
    final load = 'ssh-add ${_shellQuote(key)}';
    final agent =
        (host ?? Platform.environment)['SSH_AUTH_SOCK']?.isNotEmpty ?? false;
    final advice = agent
        ? 'Load the key with $load, then try again. If it is loaded already,'
        // Git's own ssh does not use the agent of Windows.
        : 'Close GitOpen, open a terminal (Git Bash on Windows), run '
              'eval "\$(ssh-agent)" and then $load, and start GitOpen from '
              'there. Or';
    return 'The server did not accept the SSH key "$key". The key has a '
        'passphrase, and there is no program that can ask for it in a window. '
        '$advice choose another account in Settings > Authentication.';
  }

  static bool _hasPassphrase(String path) {
    try {
      final key = File(path).readAsStringSync();
      return key.contains('ENCRYPTED') ||
          // An OpenSSH key begins with the name of its cipher, here "none".
          key.contains('BEGIN OPENSSH') &&
              !key.contains('b3BlbnNzaC1rZXktdjEAAAAABG5v');
    } on Exception {
      return false;
    }
  }

  /// Git hands `GIT_SSH_COMMAND` to a POSIX shell on every platform.
  static String _shellQuote(String path) {
    return _quoted(Platform.isWindows ? path.replaceAll(r'\', '/') : path);
  }

  static String _quoted(String text) => "'${text.replaceAll("'", r"'\''")}'";
}
