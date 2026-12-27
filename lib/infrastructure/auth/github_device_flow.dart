import 'dart:async';
import 'dart:convert';
import 'dart:io' show HttpException;

import 'package:gitopen/application/auth/device_flow_controller.dart';
import 'package:http/http.dart' as http;

/// GitHub OAuth Device Flow client.
///
/// Usage:
///   1. Call [requestDeviceCode] to get a [DeviceCodeResponse] containing
///      `userCode` and `verificationUri`.
///   2. Show `userCode` to the user and open `verificationUri` in a browser
///      (e.g. via `url_launcher`).
///   3. Call [pollForToken] in the background.  It resolves to an access
///      token string once the user completes authorisation on GitHub.
///
/// **Client ID:**
/// Register a public OAuth App at https://github.com/settings/applications/new
/// (select "OAuth Apps", NOT "GitHub Apps").  Set the callback URL to
/// `http://localhost` (unused for Device Flow).  Copy the generated
/// `client_id` and pass it to the constructor.
class GitHubDeviceFlow {

  GitHubDeviceFlow({
    required this.clientId,
    http.Client? client,
    this.requestTimeout = const Duration(seconds: 30),
  }) : _client = client ?? http.Client();
  final String clientId;
  final http.Client _client;

  /// The most one request may take, up to the last byte of the answer.
  final Duration requestTimeout;
  final _cancelled = Completer<void>();

  /// Stops the request in flight and the poll.
  void cancel() {
    if (!_cancelled.isCompleted) _cancelled.complete();
  }

  /// Sends one form and reads the whole answer within [limit].
  Future<http.Response> _post(
    Uri uri,
    Map<String, String> form,
    Duration limit,
  ) async {
    final stop = Completer<void>();
    final request =
        http.AbortableRequest(
            'POST',
            uri,
            abortTrigger: Future.any([stop.future, _cancelled.future]),
          )
          ..headers['Accept'] = 'application/json'
          ..bodyFields = form;
    try {
      return await _client
          .send(request)
          .then(http.Response.fromStream)
          .timeout(limit);
    } on TimeoutException {
      throw TimeoutException('GitHub did not respond in time. Try again.');
    } finally {
      stop.complete();
    }
  }

  /// Requests a device + user code from GitHub.
  ///
  /// [scope] defaults to `'repo read:org user:email'`: repository access for
  /// fetch/push, org-repo visibility, and `user:email` so the per-folder
  /// identity resolver can match the account by its verified emails.
  Future<DeviceCodeResponse> requestDeviceCode({
    String scope = 'repo read:org user:email',
  }) async {
    if (clientId.isEmpty) {
      throw StateError(
        'Add a GitHub client ID in Settings > Authentication.',
      );
    }
    final r = await _post(
      Uri.parse('https://github.com/login/device/code'),
      {'client_id': clientId, 'scope': scope},
      requestTimeout,
    );
    if (r.statusCode != 200) {
      throw HttpException(
        'device/code returned ${r.statusCode}: ${r.body}',
        uri: Uri.parse('https://github.com/login/device/code'),
      );
    }
    final m = jsonDecode(r.body) as Map<String, dynamic>;
    return DeviceCodeResponse(
      deviceCode: m['device_code'] as String,
      userCode: m['user_code'] as String,
      verificationUri: m['verification_uri'] as String,
      expiresIn: Duration(seconds: m['expires_in'] as int),
      interval: Duration(seconds: m['interval'] as int),
    );
  }

  /// Polls GitHub until the user completes authorisation or the code expires.
  ///
  /// Returns the access token string on success.
  /// Throws [TimeoutException] if the device code expires before authorisation.
  /// Throws [StateError] for unexpected error responses from GitHub.
  ///
  /// Transient transport failures (a dropped connection, a proxy hiccup, an
  /// unparsable body) do NOT abort the poll — the user is mid-authorisation
  /// in the browser; the loop keeps retrying until the code expires. Only an
  /// explicit error response from GitHub is fatal.
  Future<String> pollForToken(DeviceCodeResponse resp) async {
    final deadline = DateTime.now().add(resp.expiresIn);
    var pollInterval = resp.interval;

    while (true) {
      await Future.any([
        Future<void>.delayed(pollInterval),
        _cancelled.future,
      ]);
      if (_cancelled.isCompleted) throw StateError('Sign-in cancelled.');
      final left = deadline.difference(DateTime.now());
      if (left <= Duration.zero) break;
      final Map<String, dynamic> m;
      try {
        final response = await _post(
          Uri.parse('https://github.com/login/oauth/access_token'),
          {
            'client_id': clientId,
            'device_code': resp.deviceCode,
            'grant_type': 'urn:ietf:params:oauth:grant-type:device_code',
          },
          left < requestTimeout ? left : requestTimeout,
        );
        m = jsonDecode(response.body) as Map<String, dynamic>;
      } on Object {
        continue; // transient — retry on the next tick
      }
      final error = m['error'] as String?;
      if (error == 'authorization_pending') continue;
      if (error == 'slow_down') {
        // GitHub requests we back off; add 5 s on top of the current interval.
        pollInterval += const Duration(seconds: 5);
        continue;
      }
      if (error != null) {
        throw StateError('GitHub Device Flow error: $error');
      }
      final token = m['access_token'];
      if (token is String) return token;
    }
    throw TimeoutException(
      'GitHub Device Flow timed out — the device code expired.',
    );
  }
}

/// Adapts [GitHubDeviceFlow] to the application's [DeviceFlowPort] so the
/// device-flow state machine can be driven without the UI touching
/// infrastructure (or tests touching HTTP).
class GitHubDeviceFlowPort implements DeviceFlowPort {
  GitHubDeviceFlowPort(this._flow);
  final GitHubDeviceFlow _flow;

  @override
  Future<DeviceFlowSession> requestDeviceCode() async {
    final resp = await _flow.requestDeviceCode();
    return _GitHubDeviceFlowSession(_flow, resp);
  }

  @override
  void cancel() => _flow.cancel();
}

class _GitHubDeviceFlowSession implements DeviceFlowSession {
  _GitHubDeviceFlowSession(this._flow, this._resp);
  final GitHubDeviceFlow _flow;
  final DeviceCodeResponse _resp;

  @override
  String get userCode => _resp.userCode;

  @override
  String get verificationUri => _resp.verificationUri;

  @override
  Future<String> pollForToken() => _flow.pollForToken(_resp);
}

/// Response from the initial device-code request.
class DeviceCodeResponse {

  const DeviceCodeResponse({
    required this.deviceCode,
    required this.userCode,
    required this.verificationUri,
    required this.expiresIn,
    required this.interval,
  });
  final String deviceCode;
  final String userCode;
  final String verificationUri;
  final Duration expiresIn;
  final Duration interval;
}
