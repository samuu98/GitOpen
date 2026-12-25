import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/github/github_api.dart';
import 'package:gitopen/infrastructure/github/github_rest_api.dart';

const _slug = (owner: 'o', repo: 'r');

void main() {
  late HttpServer server;
  late void Function(HttpResponse) serveLog;

  /// Completes when the client has dropped the connection of a log.
  late Completer<void> disconnected;

  setUp(() async {
    disconnected = Completer<void>();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) {
      final response = request.response..bufferOutput = false;
      if (request.uri.path != '/blob') {
        response
          ..statusCode = 302
          ..headers.set('location', 'http://localhost:${server.port}/blob');
        unawaited(response.close());
        return;
      }
      unawaited(
        response.done.then<void>((_) {}, onError: (_) {}).whenComplete(() {
          if (!disconnected.isCompleted) disconnected.complete();
        }),
      );
      serveLog(response);
    });
  });

  GitHubRestApi api({Duration timeout = const Duration(seconds: 20)}) =>
      GitHubRestApi(
        baseUrl: 'http://localhost:${server.port}',
        logTimeout: timeout,
        maxLogBytes: 1000,
      );

  /// Sends a byte now and then, for ever: only a deadline on the whole answer
  /// ends it.
  void trickle(HttpResponse response) {
    final timer = Timer.periodic(
      const Duration(milliseconds: 20),
      (_) => response.write('.'),
    );
    unawaited(disconnected.future.then((_) => timer.cancel()));
  }

  test('the deadline covers the whole answer', () async {
    serveLog = trickle;
    await expectLater(
      api(
        timeout: const Duration(milliseconds: 400),
      ).jobLogs(_slug, 5, token: 't'),
      throwsA(
        isA<GitHubApiException>().having(
          (e) => e.message,
          'message',
          contains('in time'),
        ),
      ),
    );
    await disconnected.future.timeout(const Duration(seconds: 10));
  });

  test('cancelling stops the download', () async {
    final serving = Completer<void>();
    serveLog = (response) {
      trickle(response);
      serving.complete();
    };
    final cancelled = Completer<void>();
    final log = api().jobLogs(
      _slug,
      5,
      token: 't',
      cancelled: cancelled.future,
    );
    final failed = expectLater(log, throwsA(isA<GitHubApiException>()));
    await serving.future;
    cancelled.complete();
    await failed;
    await disconnected.future.timeout(const Duration(seconds: 10));
  });

  test('a very large log keeps its end, with a note', () async {
    serveLog = (response) {
      for (var i = 0; i < 1000; i++) {
        response.write('line $i.\n');
      }
      unawaited(response.close());
    };
    final lines = (await api().jobLogs(_slug, 5, token: 't')).split('\n');
    expect(lines.first, contains('only the last'));
    expect(lines[1], matches(RegExp(r'^line \d+\.$')));
    expect(lines[lines.length - 2], 'line 999.');
    expect(lines.length, lessThan(120));
  });
}
