import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/infrastructure/updates/github_release_updater.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

http.Response _jsonResponse(Map<String, dynamic> body, {int status = 200}) =>
    http.Response(
      jsonEncode(body),
      status,
      headers: {'content-type': 'application/json'},
    );

GitHubReleaseUpdater _makeUpdater(http.Client client) => GitHubReleaseUpdater(
  owner: 'test-owner',
  repo: 'test-repo',
  client: client,
);

void main() {
  test('defaults to the canonical release repository', () {
    final updater = GitHubReleaseUpdater();
    expect(updater.owner, 'samuu98');
    expect(updater.repo, 'GitOpen');
  });

  group('GitHubReleaseUpdater.checkForUpdate', () {
    test('returns version string when remote is newer', () async {
      final client = MockClient(
        (_) async => _jsonResponse({'tag_name': 'v1.2.0'}),
      );
      final updater = _makeUpdater(client);
      expect((await updater.checkForUpdate('1.1.0'))?.version, '1.2.0');
    });

    test('returns null when remote is same version', () async {
      final client = MockClient(
        (_) async => _jsonResponse({'tag_name': 'v1.1.0'}),
      );
      final updater = _makeUpdater(client);
      expect(await updater.checkForUpdate('1.1.0'), isNull);
    });

    test('returns null when remote is older', () async {
      final client = MockClient(
        (_) async => _jsonResponse({'tag_name': 'v1.0.0'}),
      );
      final updater = _makeUpdater(client);
      expect(await updater.checkForUpdate('1.1.0'), isNull);
    });

    test('throws on a non-200 response (not silently "up to date")', () {
      final client = MockClient((_) async => _jsonResponse({}, status: 403));
      final updater = _makeUpdater(client);
      expect(
        updater.checkForUpdate('1.0.0'),
        throwsA(isA<UpdateCheckException>()),
      );
    });

    test('reports an actionable timeout instead of hanging', () {
      final client = MockClient(
        (_) => Completer<http.Response>().future,
      );
      final updater = GitHubReleaseUpdater(
        owner: 'o',
        repo: 'r',
        client: client,
        requestTimeout: const Duration(milliseconds: 1),
      );
      expect(
        updater.checkForUpdate('1.0.0'),
        throwsA(isA<UpdateTimeoutException>()),
      );
    });

    test('sends the Authorization header when a token is provided', () async {
      String? sentAuth;
      final client = MockClient((req) async {
        sentAuth = req.headers['Authorization'];
        return _jsonResponse({'tag_name': 'v1.0.0'});
      });
      final updater = GitHubReleaseUpdater(
        owner: 'o',
        repo: 'r',
        client: client,
        token: () async => 'gho_x',
      );
      await updater.checkForUpdate('1.0.0');
      expect(sentAuth, 'Bearer gho_x');
    });

    test('a revoked token does not stop the check', () async {
      final sent = <String?>[];
      final client = MockClient((req) async {
        final auth = req.headers['Authorization'];
        sent.add(auth);
        return auth == null
            ? _jsonResponse({'tag_name': 'v1.2.0'})
            : _jsonResponse({'message': 'Bad credentials'}, status: 401);
      });
      final updater = GitHubReleaseUpdater(
        client: client,
        token: () async => 'gho_revoked',
      );
      expect((await updater.checkForUpdate('1.0.0'))?.version, '1.2.0');
      expect(sent, ['Bearer gho_revoked', null]);
    });

    test('returns null when tag_name is absent', () async {
      final client = MockClient(
        (_) async => _jsonResponse({'name': 'no tag here'}),
      );
      final updater = _makeUpdater(client);
      expect(await updater.checkForUpdate('1.0.0'), isNull);
    });

    test('handles tag without v-prefix', () async {
      final client = MockClient(
        (_) async => _jsonResponse({'tag_name': '2.0.0'}),
      );
      final updater = _makeUpdater(client);
      expect((await updater.checkForUpdate('1.9.9'))?.version, '2.0.0');
    });
  });

  group('GitHubReleaseUpdater.checkForUpdate', () {
    test('returns the release with parsed assets when newer', () async {
      final client = MockClient(
        (_) async => _jsonResponse({
          'tag_name': 'v2.0.0',
          'assets': [
            {
              'name': 'GitOpen-Setup-2.0.0.exe',
              'browser_download_url': 'https://example.com/win',
              'size': 123,
              'digest': 'sha256:${'AB' * 32}',
            },
            {
              'name': 'gitopen_2.0.0_amd64.deb',
              'browser_download_url': 'https://example.com/deb',
              'size': 456,
              'digest': 'md5:abcd',
            },
          ],
        }),
      );
      final release = await _makeUpdater(client).checkForUpdate('1.0.0');
      expect(release, isNotNull);
      expect(release!.version, '2.0.0');
      expect(release.assets, hasLength(2));
      expect(release.assets.first.name, 'GitOpen-Setup-2.0.0.exe');
      expect(release.assets.first.downloadUrl, 'https://example.com/win');
      expect(release.assets.first.sizeBytes, 123);
      expect(release.assets.first.sha256, 'ab' * 32);
      expect(release.assets.last.sha256, isNull);
    });

    test('returns null when the remote is not newer', () async {
      final client = MockClient(
        (_) async =>
            _jsonResponse({'tag_name': 'v1.0.0', 'assets': <dynamic>[]}),
      );
      expect(await _makeUpdater(client).checkForUpdate('1.0.0'), isNull);
    });

    test('tolerates a release with no assets', () async {
      final client = MockClient(
        (_) async => _jsonResponse({'tag_name': 'v2.0.0'}),
      );
      final release = await _makeUpdater(client).checkForUpdate('1.0.0');
      expect(release!.assets, isEmpty);
    });
  });
}
