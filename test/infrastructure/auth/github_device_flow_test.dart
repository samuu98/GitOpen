import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/infrastructure/auth/github_device_flow.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

DeviceCodeResponse _resp({
  Duration expiresIn = const Duration(milliseconds: 400),
}) =>
    DeviceCodeResponse(
      deviceCode: 'dev-1',
      userCode: 'ABCD-1234',
      verificationUri: 'https://github.com/login/device',
      expiresIn: expiresIn,
      interval: Duration.zero,
    );

/// Answers the headers of every request and then nothing, until aborted.
class _StallingClient extends http.BaseClient {
  int requests = 0;
  final started = Completer<void>();
  final aborted = Completer<void>();

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requests++;
    if (!started.isCompleted) started.complete();
    final body = StreamController<List<int>>();
    unawaited(
      (request as http.Abortable).abortTrigger!.then((_) {
        body.addError(http.RequestAbortedException(request.url));
        unawaited(body.close());
        if (!aborted.isCompleted) aborted.complete();
      }),
    );
    return http.StreamedResponse(body.stream, 200);
  }
}

void main() {
  group('GitHubDeviceFlow.requestDeviceCode', () {
    test('requests repo, read:org and user:email scopes', () async {
      String? sentScope;
      final client = MockClient((request) async {
        sentScope = request.bodyFields['scope'];
        return http.Response(
          jsonEncode({
            'device_code': 'dev-1',
            'user_code': 'ABCD-1234',
            'verification_uri': 'https://github.com/login/device',
            'expires_in': 900,
            'interval': 5,
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      });
      final flow = GitHubDeviceFlow(clientId: 'cid', client: client);
      await flow.requestDeviceCode();
      expect(sentScope, 'repo read:org user:email');
    });
  });

  group('GitHubDeviceFlow.pollForToken robustness', () {
    test('a transient network failure does not abort the poll', () async {
      var calls = 0;
      final client = MockClient((request) async {
        calls++;
        if (calls == 1) {
          throw http.ClientException('connection reset');
        }
        return http.Response(
          jsonEncode({'access_token': 'tok_ok'}),
          200,
          headers: {'content-type': 'application/json'},
        );
      });
      final flow = GitHubDeviceFlow(clientId: 'cid', client: client);
      final token = await flow.pollForToken(_resp());
      expect(token, 'tok_ok');
      expect(calls, 2);
    });

    test('authorization_pending keeps polling until the token arrives',
        () async {
      var calls = 0;
      final client = MockClient((request) async {
        calls++;
        if (calls < 3) {
          return http.Response(
            jsonEncode({'error': 'authorization_pending'}),
            200,
          );
        }
        return http.Response(jsonEncode({'access_token': 'tok_ok'}), 200);
      });
      final flow = GitHubDeviceFlow(clientId: 'cid', client: client);
      final token = await flow.pollForToken(_resp());
      expect(token, 'tok_ok');
      expect(calls, 3);
    });

    test('a fatal provider error still aborts immediately', () async {
      final client = MockClient((request) async {
        return http.Response(jsonEncode({'error': 'access_denied'}), 200);
      });
      final flow = GitHubDeviceFlow(clientId: 'cid', client: client);
      await expectLater(
        flow.pollForToken(_resp()),
        throwsA(isA<StateError>()),
      );
    });

    test('persistent network failure times out at the code expiry', () async {
      final client = MockClient((request) async {
        throw http.ClientException('still down');
      });
      final flow = GitHubDeviceFlow(clientId: 'cid', client: client);
      await expectLater(
        flow.pollForToken(_resp(expiresIn: const Duration(milliseconds: 150))),
        throwsA(isA<TimeoutException>()),
      );
    });
  });

  group('deadline and cancellation', () {
    test('an answer that stalls after its headers times out', () async {
      final client = _StallingClient();
      final flow = GitHubDeviceFlow(
        clientId: 'cid',
        client: client,
        requestTimeout: const Duration(milliseconds: 50),
      );
      await expectLater(
        flow.requestDeviceCode(),
        throwsA(isA<TimeoutException>()),
      );
      await client.aborted.future;
    });

    test('a hung poll ends when the code expires', () async {
      final client = _StallingClient();
      final flow = GitHubDeviceFlow(clientId: 'cid', client: client);
      final clock = Stopwatch()..start();
      await expectLater(
        flow.pollForToken(_resp()),
        throwsA(isA<TimeoutException>()),
      );
      expect(clock.elapsed, lessThan(const Duration(seconds: 5)));
      expect(client.requests, 1);
    });

    test('no request is sent after the code expired', () async {
      final client = _StallingClient();
      final flow = GitHubDeviceFlow(clientId: 'cid', client: client);
      await expectLater(
        flow.pollForToken(
          const DeviceCodeResponse(
            deviceCode: 'dev-1',
            userCode: 'c',
            verificationUri: 'u',
            expiresIn: Duration(milliseconds: 20),
            interval: Duration(milliseconds: 40),
          ),
        ),
        throwsA(isA<TimeoutException>()),
      );
      expect(client.requests, 0);
    });

    test('cancel stops the request in flight and the poll', () async {
      final client = _StallingClient();
      final flow = GitHubDeviceFlow(clientId: 'cid', client: client);
      final poll = flow.pollForToken(
        _resp(expiresIn: const Duration(hours: 1)),
      );
      final ended = expectLater(poll, throwsStateError);
      await client.started.future;
      flow.cancel();
      await client.aborted.future;
      await ended;
      expect(client.requests, 1);
    });
  });
}
