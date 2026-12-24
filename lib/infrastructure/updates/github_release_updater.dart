import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:gitopen/application/launcher/process_runner.dart';
import 'package:gitopen/application/updates/app_release.dart';
import 'package:gitopen/application/updates/update_controller.dart';
import 'package:gitopen/infrastructure/launcher/system_process_runner.dart';
import 'package:gitopen/infrastructure/persistence/path_provider_helper.dart';
import 'package:gitopen/infrastructure/updates/windows_update_helper.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:url_launcher/url_launcher.dart';

/// Thrown when the update check cannot reach GitHub (non-200). Distinguishes a
/// failed check from "no newer version" so the UI never reports a failure as
/// "up to date".
class UpdateCheckException implements Exception {
  UpdateCheckException(this.statusCode);
  final int statusCode;

  @override
  String toString() => statusCode == 403
      ? 'GitHub rate limit reached (HTTP 403) — try again later, or sign in '
            'to GitHub in Settings so checks are authenticated.'
      : 'update check failed (HTTP $statusCode)';
}

/// Actionable timeout reported by update checks and installer downloads.
class UpdateTimeoutException implements Exception {
  const UpdateTimeoutException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Why an update was refused or not installed.
class UpdateInstallException implements Exception {
  const UpdateInstallException(this.message, {this.keepFile = false});

  final String message;

  /// The user can still install the downloaded, verified file.
  final bool keepFile;

  @override
  String toString() => message;
}

/// Checks GitHub Releases for a newer version of GitOpen and can download +
/// launch the platform installer in-app, so the user never has to open the
/// browser to update.
class GitHubReleaseUpdater implements AppUpdater {
  GitHubReleaseUpdater({
    this.owner = 'samuu98',
    this.repo = 'GitOpen',
    this.requestTimeout = const Duration(seconds: 30),
    http.Client? client,
    Future<String?> Function()? token,
    InstallerPlatform? platform,
    Future<String> Function() failurePath = GitOpenPaths.updateFailurePath,
    Future<ProcessResult> Function(String, List<String>) run = Process.run,
    ProcessRunner? launcher,
    int? appPid,
    String? appExecutable,
  }) : _client = client ?? http.Client(),
       _token = token,
       _platform = platform ?? _currentPlatform(),
       _failurePath = failurePath,
       _run = run,
       _launcher = launcher ?? SystemProcessRunner(),
       _appPid = appPid ?? pid,
       // Read now: once the package manager has replaced the running file,
       // Linux reports its path as deleted.
       _appExecutable = appExecutable ?? Platform.resolvedExecutable;
  final String owner;
  final String repo;
  final Duration requestTimeout;
  final http.Client _client;
  final InstallerPlatform _platform;
  final Future<String> Function() _failurePath;
  final Future<ProcessResult> Function(String, List<String>) _run;
  final ProcessRunner _launcher;
  final int _appPid;
  final String _appExecutable;

  /// Resolves a GitHub token to authenticate the API call (5000 req/h instead
  /// of the shared 60/h unauthenticated per-IP limit — important on corporate
  /// NAT). Null/absent → unauthenticated.
  final Future<String?> Function()? _token;

  static final _sha256Pattern = RegExp(r'^sha256:([0-9a-fA-F]{64})$');

  /// Fetches the latest GitHub release (version + assets). Returns null only
  /// when the response has no tag; transport and malformed-response failures
  /// are surfaced to the UI.
  Future<AppRelease?> fetchLatestRelease() async {
    final uri = Uri.parse(
      'https://api.github.com/repos/$owner/$repo/releases/latest',
    );
    final headers = {'Accept': 'application/vnd.github+json'};
    final token = await _token?.call();
    if (token != null && token.isNotEmpty) {
      headers['Authorization'] = 'Bearer $token';
    }
    late http.Response response;
    try {
      response = await _client
          .get(uri, headers: headers)
          .timeout(
            requestTimeout,
          );
      // A revoked or restricted token must not stop a public lookup.
      if (headers.containsKey('Authorization') &&
          (response.statusCode == 401 || response.statusCode == 403)) {
        headers.remove('Authorization');
        response = await _client
            .get(uri, headers: headers)
            .timeout(requestTimeout);
      }
    } on TimeoutException {
      throw const UpdateTimeoutException(
        'GitHub did not respond in time. Try the update check again.',
      );
    }
    // A non-200 (rate limit, offline, server error) is a CHECK FAILURE, not
    // "up to date" — throw so the UI reports it honestly instead of pretending
    // the app is current.
    if (response.statusCode != 200) {
      throw UpdateCheckException(response.statusCode);
    }

    final body = jsonDecode(response.body) as Map<String, dynamic>;
    final tag = body['tag_name'] as String?;
    if (tag == null) return null;
    final version = tag.startsWith('v') ? tag.substring(1) : tag;

    final rawAssets = (body['assets'] as List<dynamic>?) ?? const [];
    final assets = <ReleaseAsset>[];
    for (final raw in rawAssets) {
      if (raw is! Map<String, dynamic>) continue;
      final name = raw['name'] as String?;
      final url = raw['browser_download_url'] as String?;
      if (name == null || url == null) continue;
      assets.add(
        ReleaseAsset(
          name: name,
          downloadUrl: url,
          sizeBytes: (raw['size'] as int?) ?? 0,
          sha256: _sha256Pattern
              .firstMatch('${raw['digest']}')
              ?.group(1)!
              .toLowerCase(),
        ),
      );
    }
    return AppRelease(version: version, assets: assets);
  }

  /// Returns the latest release when it is newer than [currentVersion], or
  /// null when the app is up-to-date. Check failures are thrown so callers do
  /// not mistake an unavailable service for an up-to-date installation.
  @override
  Future<AppRelease?> checkForUpdate(String currentVersion) async {
    final release = await fetchLatestRelease();
    if (release == null) return null;
    return _isNewer(release.version, currentVersion) ? release : null;
  }

  /// Backwards-compatible shim: the newer version string, or null.
  Future<String?> checkForUpdates(String currentVersion) async =>
      (await checkForUpdate(currentVersion))?.version;

  /// The installer asset for the current OS, or null (→ fall back to the
  /// release page).
  @override
  ReleaseAsset? installerAssetFor(AppRelease release) =>
      selectInstallerAsset(release.assets, _platform);

  /// Downloads [asset] into a fresh private folder, checks its size and
  /// SHA-256 against what GitHub publishes, then installs it.
  @override
  Future<void> downloadAndInstall(
    ReleaseAsset asset, {
    void Function(double progress)? onProgress,
    void Function(UpdatePhase phase)? onPhase,
  }) async {
    final digest = asset.sha256;
    if (digest == null) {
      throw const UpdateInstallException(
        'GitHub publishes no checksum for this file. Install it from the '
        'release page.',
      );
    }
    final uri = Uri.parse(asset.downloadUrl);
    final fileName = p.basename(asset.name);
    if (uri.scheme != 'https' ||
        fileName.isEmpty ||
        fileName == '.' ||
        fileName == '..' ||
        fileName != asset.name) {
      throw const FormatException('Invalid installer asset.');
    }
    final dir = await Directory.systemTemp.createTemp('gitopen_update_');
    var keepFile = false;
    try {
      final file = File(p.join(dir.path, fileName));
      await _download(uri, asset.sizeBytes, file, onProgress);
      onPhase?.call(UpdatePhase.verifying);
      final actual = await sha256.bind(file.openRead()).single;
      if (actual.toString() != digest) {
        throw const UpdateInstallException(
          'The downloaded file does not match the checksum published by '
          'GitHub. It was deleted.',
        );
      }
      onPhase?.call(UpdatePhase.installing);
      if (_platform == InstallerPlatform.windows) {
        await _handOverToHelper(file);
        keepFile = true;
      } else {
        await _installPackage(file);
      }
    } on UpdateInstallException catch (e) {
      keepFile = e.keepFile;
      rethrow;
    } finally {
      if (!keepFile) {
        try {
          await dir.delete(recursive: true);
        } on FileSystemException {
          // A leftover in the temporary folder must not hide the outcome.
        }
      }
    }
  }

  Future<void> _download(
    Uri uri,
    int size,
    File file,
    void Function(double)? onProgress,
  ) async {
    late final http.StreamedResponse response;
    try {
      response = await _client
          .send(http.Request('GET', uri))
          .timeout(requestTimeout);
    } on TimeoutException {
      throw const UpdateTimeoutException(
        'The installer download did not start in time. Try again.',
      );
    }
    if (response.statusCode != 200) {
      throw Exception('Download failed: HTTP ${response.statusCode}');
    }
    var received = 0;
    final sink = file.openWrite();
    try {
      await for (final chunk in response.stream.timeout(requestTimeout)) {
        received += chunk.length;
        if (received > size) break;
        sink.add(chunk);
        onProgress?.call(received / size);
      }
    } on TimeoutException {
      throw const UpdateTimeoutException(
        'The installer download stalled. Try again.',
      );
    } finally {
      await sink.close();
    }
    if (received != size) {
      throw UpdateInstallException(
        'The download is not the size GitHub publishes ($size bytes). It was '
        'deleted.',
      );
    }
  }

  /// The installer aborts while GitOpen runs, so a helper waits for this
  /// process to exit, runs it, and on failure leaves the reason in a file and
  /// starts GitOpen again. Returns once the helper is waiting.
  Future<void> _handOverToHelper(File setup) async {
    final failure = File(await _failurePath());
    if (failure.existsSync()) await failure.delete();
    final ready = File(p.join(setup.parent.path, 'ready'));
    // Not `detached`: PowerShell does not run without a console, and Dart only
    // gives a hidden one to a normal child. It outlives this process anyway.
    await Process.start(
      p.join(
        Platform.environment['SystemRoot'] ?? r'C:\Windows',
        r'System32\WindowsPowerShell\v1.0\powershell.exe',
      ),
      ['-NoProfile', '-NonInteractive', '-Command', windowsUpdateHelperScript],
      // Neither the folder it deletes nor the one the installer replaces.
      workingDirectory: Directory.systemTemp.path,
      environment: {
        'GITOPEN_UPDATE_PID': '$_appPid',
        'GITOPEN_UPDATE_SETUP': setup.path,
        'GITOPEN_UPDATE_FLAGS': installerLaunchArgs(_platform).join(' '),
        'GITOPEN_UPDATE_DIR': setup.parent.path,
        'GITOPEN_UPDATE_READY': ready.path,
        'GITOPEN_UPDATE_FAILURE': failure.path,
        'GITOPEN_UPDATE_APP': _appExecutable,
      },
    );
    final waited = Stopwatch()..start();
    while (!ready.existsSync()) {
      if (waited.elapsed > requestTimeout) {
        // The caller deletes the folder, which stops a helper starting late.
        throw const UpdateInstallException(
          'The update helper did not start, so nothing was installed.',
        );
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }

  /// Installs [package] with its dependencies and schedules a relaunch for
  /// when this process exits. Throws when it is not installed.
  Future<void> _installPackage(File package) async {
    int? code;
    try {
      final result = await _run('pkexec', [
        ...['apt-get', 'install', '-y', package.path],
      ]);
      code = result.exitCode;
    } on ProcessException {
      code = null;
    }
    if (code == 0) {
      await _launcher.startDetached('sh', [
        '-c',
        linuxRelaunchScript(_appPid, _appExecutable),
      ]);
      return;
    }
    if (code == 126) {
      throw const UpdateInstallException(
        'The authorization was cancelled, so nothing was installed.',
      );
    }
    final reason = code == null
        ? 'pkexec is not available'
        : 'the package manager stopped with code $code';
    final opened = await _launcher.startDetached('xdg-open', [package.path]);
    throw UpdateInstallException(
      opened
          ? '$reason; the package was opened in the system installer instead.'
          : '$reason. The package is ${package.path}. Install it from a '
                "terminal with: sudo apt install '${package.path}'",
      keepFile: true,
    );
  }

  /// Why the installer started by the previous run failed, or null. The
  /// reason is reported once.
  Future<String?> takeInstallFailure() async {
    final file = File(await _failurePath());
    if (!file.existsSync()) return null;
    final reason = await file.readAsString();
    await file.delete();
    return 'GitOpen was not updated. $reason';
  }

  static InstallerPlatform _currentPlatform() {
    if (Platform.isWindows) return InstallerPlatform.windows;
    if (Platform.isLinux) return InstallerPlatform.linux;
    return InstallerPlatform.other;
  }

  /// Opens the GitHub Releases page in the default browser (fallback when no
  /// installer asset matches the platform).
  Future<void> openReleasesPage() async {
    final uri = Uri.parse('https://github.com/$owner/$repo/releases/latest');
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  /// True when [candidate] is strictly newer than [current] (semver MAJOR.
  /// MINOR.PATCH, compared numerically).
  bool _isNewer(String candidate, String current) {
    final c = _parse(candidate);
    final v = _parse(current);
    for (var i = 0; i < 3; i++) {
      if (c[i] > v[i]) return true;
      if (c[i] < v[i]) return false;
    }
    return false;
  }

  List<int> _parse(String version) {
    final parts = version.split('.');
    return List.generate(
      3,
      (i) => i < parts.length ? (int.tryParse(parts[i]) ?? 0) : 0,
    );
  }
}
