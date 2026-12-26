import 'package:gitopen/application/auth/auth_spec.dart';

const _remoteSchemes = {'http', 'https', 'ssh', 'git', 'git+ssh', 'ssh+git'};
const _loopback = {'127.0.0.1', 'localhost', '[::1]'};

final _userInfo = RegExp(
  r'^([a-z][a-z0-9+.-]*://)[^/\s]*@',
  caseSensitive: false,
);
final _scpHost = RegExp(r'^(?:[^@/\s]+@)?(\[[^\]\s]+\]|[^:/\\@\s]{2,}):');
final _port = RegExp(r':\d+$');

/// Parses a remote [url], scp form included, without its user info. Null for
/// a local path or anything else that names no host.
Uri? _parse(String url) {
  final text = url.trim();
  if (!text.contains('://')) {
    // A one-letter "host" is a Windows drive.
    final host = _scpHost.firstMatch(text)?.group(1);
    return host == null ? null : Uri.tryParse('ssh://$host');
  }
  final uri = Uri.tryParse(
    text.replaceFirstMapped(_userInfo, (match) => match[1]!),
  );
  return uri != null &&
          uri.host.isNotEmpty &&
          _remoteSchemes.contains(uri.scheme)
      ? uri
      : null;
}

/// The host a saved account for [url] belongs to: `host`, or `host:port` for
/// an HTTP server on its own port. An SSH port does not name another server.
String? remoteHost(String url) {
  final uri = _parse(url);
  if (uri == null) return null;
  final isHttp = uri.scheme == 'http' || uri.scheme == 'https';
  return isHttp ? uri.authority : uri.authority.replaceFirst(_port, '');
}

/// Whether git contacts [url] through ssh.
bool isSsh(String url) => _parse(url)?.scheme.contains('ssh') ?? false;

final _sshHost = RegExp(
  r'^(?:[a-z][a-z0-9+.-]*://)?(?:[^@/\s]*@)?(?:\[([^\]\s]+)\]|([^:/\s]+))',
  caseSensitive: false,
);

/// The host of [url] as git spells it to ssh: in the case it was written in,
/// without the port.
String? sshHost(String url) {
  final match = _sshHost.firstMatch(url.trim());
  return match?[1] ?? match?[2];
}

/// What comes after the host in a remote [url], scp form included.
String remotePath(String url) {
  final text = url.trim();
  final scheme = text.indexOf('://');
  if (scheme < 0) {
    return text.substring(text.indexOf(':', text.indexOf('@') + 1) + 1);
  }
  final slash = text.indexOf('/', scheme + 3);
  return slash < 0 ? '' : text.substring(slash);
}

/// The name git gives the folder it clones [url] into: the last part of its
/// path. Empty for an address that has none yet.
String repositoryNameOf(String url) {
  var path = url.trim();
  final scheme = path.indexOf('://');
  if (scheme >= 0) {
    final slash = path.indexOf('/', scheme + 3);
    path = slash < 0 ? '' : path.substring(slash);
  }
  path = path
      .replaceFirst(RegExp(r'[/\\]+$'), '')
      .replaceFirst(RegExp(r'[/\\]?\.git$'), '');
  final from = path.lastIndexOf(RegExp(r'[/\\:]'));
  return from < 0 ? '' : path.substring(from + 1);
}

/// Whether [a] and [b], typed for an account or read from a URL, are one host.
bool sameHost(String a, String b) {
  final host = accountHost(a);
  return host != null && host == accountHost(b);
}

/// A host as [remoteHost] spells it, from what was [typed] for it: a name or an
/// address. Null when it names none.
String? accountHost(String typed) =>
    remoteHost(typed.contains('://') ? typed : 'https://${typed.trim()}');

/// The origin git may ask credentials for when it contacts [url]. HTTPS only,
/// except on this machine; an SSH remote still reaches Git LFS over HTTPS.
String? credentialOrigin(String url) {
  final uri = _parse(url);
  if (uri == null) return null;
  if (uri.scheme == 'http') {
    final local = _loopback.contains(uri.authority.replaceFirst(_port, ''));
    return local ? 'http://${uri.authority}' : null;
  }
  return 'https://${remoteHost(url)}';
}

/// Whether [url] would carry a saved credential unencrypted, so git gets none.
bool isPlainHttp(String url) =>
    _parse(url)?.scheme == 'http' && credentialOrigin(url) == null;

/// Shown when a server on plain HTTP asks for an account.
const plainHttpMessage =
    'This server uses plain HTTP, so GitOpen does not send it a saved '
    'account. Use its https:// address.';

final _httpUserInfo = RegExp(
  r'^(https?://)([^/\s]*)@(.*)$',
  caseSensitive: false,
);
final _knownToken = RegExp('^(?:gh[a-z]_|github_pat_|glpat-|ATBB)');

/// Splits the credential off an HTTP remote [url]. A plain user name is not a
/// secret and stays: it tells the system helper which account to use.
({String url, AuthSpec? auth}) splitUrlCredential(String url) {
  final match = _httpUserInfo.firstMatch(url.trim());
  if (match == null) return (url: url, auth: null);
  final info = match[2]!;
  final colon = info.indexOf(':');
  final user = _decode(colon < 0 ? info : info.substring(0, colon));
  final password = colon < 0 ? '' : _decode(info.substring(colon + 1));
  if (password.isEmpty && !_knownToken.hasMatch(user)) {
    return (url: url, auth: null);
  }
  return (
    url: '${match[1]}${match[3]}',
    auth: AuthHttpsBasic(username: user, password: password),
  );
}

/// Shown where a remote URL with a credential is refused.
const urlCredentialMessage =
    'Remove the password or token from the URL and save the account in '
    'Settings > Authentication.';

String _decode(String text) {
  try {
    return Uri.decodeComponent(text);
  } on Object {
    // A stray `%` is not an escape; git reads it literally too.
    return text;
  }
}

final _urlUserInfo = RegExp(
  r'\b([a-z][a-z0-9+.-]*)://([^/\s]*)@',
  caseSensitive: false,
);
final _querySecret = RegExp(
  r'([?&](?:access_token|private_token|token|password)=)[^&\s]+',
  caseSensitive: false,
);
final _authorization = RegExp(
  r'(authorization: *(?:basic|bearer|token) +)\S+',
  caseSensitive: false,
);
final _bareToken = RegExp(r'\b(?:gh[a-z]_|github_pat_|glpat-)\w[\w-]{9,}');

/// Removes URL user info and other secrets from text that is shown, logged or
/// stored.
String redactSecrets(String text) => text
    .replaceAllMapped(_urlUserInfo, (match) {
      final scheme = match[1]!;
      if (scheme.toLowerCase().startsWith('http')) return '$scheme://';
      // The SSH user is part of the address, a password is not.
      return '$scheme://${match[2]!.split(':').first}@';
    })
    .replaceAllMapped(_querySecret, (match) => '${match[1]}<redacted>')
    .replaceAllMapped(_authorization, (match) => '${match[1]}<redacted>')
    .replaceAll(_bareToken, '<redacted>');
