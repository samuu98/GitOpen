import 'package:gitopen/application/auth/account_emails.dart';
import 'package:gitopen/application/auth/auth_profile.dart';
import 'package:gitopen/application/auth/auth_profile_store.dart';
import 'package:gitopen/application/auth/auth_spec.dart';
import 'package:gitopen/application/auth/git_url.dart';
import 'package:gitopen/application/auth/remote_auth.dart';
import 'package:gitopen/application/git/git_action_ports.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';

/// Reads the configured URL of a repo's remote, or null when the remote does
/// not exist. Implemented over the git CLI in infrastructure; injected so the
/// resolver itself never spawns processes.
abstract interface class RemoteUrlReader {
  Future<String?> remoteUrl(RepoLocation repo, String remote);

  /// Every URL git will contact for [request]; empty when it cannot be known.
  Future<List<String>> destinations(RemoteRequest request);
}

/// Reads the effective git `user.email` for a repo (local overrides global),
/// or null when unset. Implemented over GitIdentityService in infrastructure;
/// injected so the resolver itself never spawns processes.
// ignore: one_member_abstracts
abstract interface class RepoIdentityReader {
  Future<String?> effectiveEmail(RepoLocation repo);
}

/// What the choice of an account of the kind of [spec] is saved under for a
/// repository: a key for SSH and a token are chosen apart. Older versions saved
/// the one choice they had under the bare [repoId]; it counts for its own kind
/// until another is made.
String accountBindingKey(String repoId, AuthSpec spec) =>
    (_Use.ssh.serves(spec) ? _Use.ssh : _Use.https).bindingKey(repoId);

/// What an account is needed for.
enum _Use {
  ssh('ssh'),
  https('token'),
  gitHub('token');

  const _Use(this._kind);
  final String _kind;

  String bindingKey(String repoId) => '$repoId|$_kind';

  bool serves(AuthSpec spec) => switch (this) {
    ssh => spec is AuthSsh,
    https => spec is! AuthSsh,
    gitHub => githubApiToken(spec) != null,
  };
}

/// The accounts of [saved] that git can use for [url]: keys over SSH, the
/// others over HTTPS. Where there is no key, the others still serve the Git LFS
/// of an SSH remote.
List<AuthProfile> accountsForUrl(String url, List<AuthProfile> saved) {
  List<AuthProfile> serving(_Use use) =>
      saved.where((account) => use.serves(account.spec)).toList();
  final keys = isSsh(url) ? serving(_Use.ssh) : const <AuthProfile>[];
  return keys.isNotEmpty ? keys : serving(_Use.https);
}

/// Resolves which credential a git operation should use for a given host.
///
/// An SSH address takes a saved key, an HTTPS one and the GitHub pages a token.
/// Priority among the accounts of that kind:
///   1. Explicit per-repo binding ([accountBindingKey] → profileId) — what the
///      user picked in the account-switcher — when it belongs to that host.
///   2. Single saved profile for the remote host — implicit default.
///   3. None (caller falls back to system credential helper or prompts).
class AuthResolver {
  AuthResolver(
    this._store, {
    required RemoteUrlReader remoteUrl,
    String? Function(String key)? bindingLookup,
    RepoIdentityReader? identity,
    LoggerPort? log,
  }) : _remoteUrl = remoteUrl,
       _bindingLookup = bindingLookup ?? ((_) => null),
       _identity = identity,
       _log = log;
  final AuthProfileStore _store;
  final RemoteUrlReader _remoteUrl;
  final String? Function(String key) _bindingLookup;
  final RepoIdentityReader? _identity;
  final LoggerPort? _log;

  // Used by the account chip and the account dialogs. Network commands read
  // their destinations fresh through [resolve].
  final Map<String, String?> _remoteUrlCache = {};

  /// The saved account for every URL git contacts to serve [request].
  Future<RemoteAuth> resolve(RemoteRequest request) async => RemoteAuth({
    for (final url in await _remoteUrl.destinations(request))
      url: await _accountFor(request.repo, url, request.accounts),
  });

  /// The account git uses for [remote] of a repo, or null if no candidate can
  /// be picked unambiguously.
  Future<AuthProfile?> resolveForRepo(
    RepoLocation repo, {
    String remote = 'origin',
  }) async => _accountFor(repo, await _cachedRemoteUrl(repo, remote));

  /// The account the GitHub pages of [repo] use: one with a token, whatever
  /// git itself signs in with.
  Future<AuthProfile?> resolveForGitHub(RepoLocation repo) =>
      _orNone(() => _savedAccount(repo, 'github.com', _Use.gitHub));

  Future<AuthProfile?> _accountFor(
    RepoLocation repo,
    String? url, [
    Set<String> first = const {},
  ]) async {
    if (url == null) return null;
    final host = remoteHost(url);
    if (host == null) return null;
    return _orNone(() async {
      final key = isSsh(url)
          ? await _savedAccount(repo, host, _Use.ssh, first)
          : null;
      return key ?? await _savedAccount(repo, host, _Use.https, first);
    });
  }

  /// A store that cannot be read counts as having no account, so the command
  /// still runs with the system authentication.
  Future<AuthProfile?> _orNone(Future<AuthProfile?> Function() find) async {
    try {
      return await find();
    } on Object catch (error) {
      _log?.w('authResolver: saved accounts unavailable: $error');
      return null;
    }
  }

  /// The account of [host] for [use], with those with an id in [first] before
  /// any other.
  Future<AuthProfile?> _savedAccount(
    RepoLocation repo,
    String host,
    _Use use, [
    Set<String> first = const {},
  ]) async {
    final sw = Stopwatch()..start();
    // 1. The per-repo binding wins on its own host.
    final repoId = repo.id.value;
    for (final id in [
      ...first,
      ?_bindingLookup(use.bindingKey(repoId)),
      ?_bindingLookup(repoId),
    ]) {
      final chosen = await _store.get(id);
      if (chosen != null &&
          use.serves(chosen.spec) &&
          sameHost(chosen.host, host)) {
        return chosen;
      }
    }

    // 2. Everything below is scoped to the host.
    final candidates = [
      for (final account in await _store.forHost(host))
        if (use.serves(account.spec)) account,
    ];
    _log?.d(
      'authResolver: store.forHost done in '
      '${sw.elapsedMilliseconds}ms (candidates=${candidates.length})',
    );

    // 3. Identity (email) match — host-scoped. The repo's effective git
    // user.email (set per-folder via .gitconfig) selects the owning account.
    // Only matters when >1 candidate shares the host; otherwise the email read
    // (a git subprocess) can't change the result, so skip it.
    final identity = _identity;
    if (identity != null && candidates.length > 1) {
      final email = (await identity.effectiveEmail(repo))?.trim().toLowerCase();
      _log?.d(
        'authResolver: effectiveEmail="$email" '
        '(${sw.elapsedMilliseconds}ms)',
      );
      if (email != null && email.isNotEmpty) {
        final matches = candidates
            .where((p) => p.emails.contains(email))
            .toList(growable: false);
        if (matches.length == 1) return matches.first;
      }
    }

    // 4. Implicit single-profile-per-host fallback.
    if (candidates.length == 1) return candidates.first;
    // 5. Multiple profiles & no match → ambiguous; let the caller prompt.
    return null;
  }

  /// Convenience: just the host extracted from [remote]'s URL.
  Future<String?> hostFromRepo(
    RepoLocation repo,
    String remote,
  ) async {
    final url = await _cachedRemoteUrl(repo, remote);
    return url == null ? null : remoteHost(url);
  }

  Future<String?> _cachedRemoteUrl(RepoLocation repo, String remote) async {
    final key = '${repo.id.value}|$remote';
    if (_remoteUrlCache.containsKey(key)) return _remoteUrlCache[key];
    final url = await _remoteUrl.remoteUrl(repo, remote);
    _remoteUrlCache[key] = url;
    return url;
  }

  /// Drops the cached remote URLs for [repoId], or for all repos when null.
  /// Call after a remote-url change.
  void clearCache([String? repoId]) {
    if (repoId == null) {
      _remoteUrlCache.clear();
      return;
    }
    _remoteUrlCache.removeWhere((k, _) => k.startsWith('$repoId|'));
  }
}
