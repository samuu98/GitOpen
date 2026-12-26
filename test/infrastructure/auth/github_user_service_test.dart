import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/infrastructure/auth/github_user_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test('a server that never answers does not hold the sign-in', () async {
    var asked = 0;
    final service = GitHubUserService(
      client: MockClient((_) {
        asked++;
        return Completer<http.Response>().future;
      }),
      requestTimeout: const Duration(milliseconds: 1),
    );
    expect(await service.fetchLogin('t'), isNull);
    final account = await service.fetchAccount('t');
    expect(account.login, isNull);
    expect(account.emails, isEmpty);
    // The emails would only be waited for as long again.
    expect(asked, 2);
  });

  test('fetchAccount reads the account and its emails', () async {
    final service = GitHubUserService(
      client: MockClient(
        (request) async => http.Response(
          request.url.path == '/user'
              ? '{"login":"Ada","id":7,"email":"ada@example.org"}'
              : '[{"email":"work@example.org"}]',
          200,
        ),
      ),
    );
    final account = await service.fetchAccount('t');
    expect(account.login, 'Ada');
    expect(
      account.emails,
      containsAll(['ada@example.org', 'work@example.org']),
    );
  });

  group('githubNoreplyEmails', () {
    test('produces modern and legacy forms, lowercased', () {
      expect(
        githubNoreplyEmails(id: 583231, login: 'Octocat'),
        {
          '583231+octocat@users.noreply.github.com',
          'octocat@users.noreply.github.com',
        },
      );
    });
  });

  group('accountEmails', () {
    test('unions public, verified and noreply, all normalized', () {
      final e = accountEmails(
        id: 42,
        login: 'Alice',
        publicEmail: 'Alice@Example.COM ',
        verified: ['alice@work.com', ''],
      );
      expect(e, {
        'alice@example.com',
        'alice@work.com',
        '42+alice@users.noreply.github.com',
        'alice@users.noreply.github.com',
      });
    });

    test('returns empty when nothing is provided', () {
      expect(accountEmails(), isEmpty);
    });

    test('skips noreply forms when id or login is missing', () {
      expect(accountEmails(login: 'alice'), isEmpty);
      expect(accountEmails(id: 1), isEmpty);
    });
  });
}
