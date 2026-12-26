import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/auth/auth_profile.dart';
import 'package:gitopen/application/auth/auth_profile_store.dart';
import 'package:gitopen/application/auth/auth_spec.dart';
import 'package:gitopen/application/github/github_api.dart';
import 'package:gitopen/application/operations/operations_notifier.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/settings/app_settings_notifier.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/auth/github_user_service.dart';
import 'package:gitopen/ui/dialogs/auth_dialog.dart';
import 'package:gitopen/ui/dialogs/github_oauth_tab.dart';
import 'package:gitopen/ui/github/github_api_state.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

import '../../_helpers/fake_settings_store.dart';
import '../../_helpers/operations.dart';

const _repo = RepoLocation(RepoId('here'), 'unused', 'here');

void main() {
  late _Store store;
  late ProviderContainer container;

  /// Asks to sign in again with [expired] in a repository, where the browser,
  /// or the token typed, is of [login].
  Future<void> signIn(
    WidgetTester tester, {
    required AuthProfile expired,
    required String? login,
    Set<String> emails = const {},
    bool typed = false,
  }) async {
    store = _Store(expired);
    container = ProviderContainer(
      overrides: [
        authProfileStoreProvider.overrideWithValue(store),
        gitHubUserServiceProvider.overrideWithValue(_Users(login, emails)),
        repoActiveProfileProvider.overrideWith((ref, repo) async => expired),
        appSettingsProvider.overrideWith(
          (ref) => AppSettingsNotifier(FakeSettingsStore({})),
        ),
        operationsProvider.overrideWith(
          (ref) => OperationsNotifier(InMemoryActivityLog()),
        ),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: ThemeData(extensions: [AppPalette.dark()]),
          home: Scaffold(
            body: GitHubApiErrorView(
              repo: _repo,
              error: const GitHubApiException(GitHubApiErrorKind.auth, 'No.'),
              onRetry: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sign in again'));
    await tester.pumpAndSettle();
    if (typed) {
      await tester.enterText(find.byType(TextField).last, 'new');
      await tester.tap(find.text('Save'));
    } else {
      await tester.tap(find.text('GitHub Login'));
      await tester.pumpAndSettle();
      await tester
          .widget<GitHubOAuthTab>(find.byType(GitHubOAuthTab))
          .onToken('new');
    }
    await tester.pumpAndSettle();
    expect(find.byType(AuthDialog), findsNothing);
  }

  AuthProfile account(String username, {Set<String> emails = const {}}) =>
      AuthProfile(
        id: 'old',
        host: 'github.com',
        username: username,
        spec: const AuthGitHubOauth('refused'),
        emails: emails,
      );
  List<String> told() => [
    for (final op in container.read(operationsProvider)) op.label,
  ];

  void expectReplaced(String username) {
    expect(store.saved.keys, ['old']);
    expect(store.saved['old']!.username, username);
    expect(told(), isEmpty);
  }

  void expectAnother(AuthProfile expired, String username, String said) {
    expect(store.saved['old'], expired);
    expect(store.saved['new']!.username, username);
    // Or the accounts would be told apart by the emails of both.
    expect(
      store.saved['new']!.emails.intersection(expired.emails),
      isEmpty,
    );
    expect(container.read(appSettingsProvider).authRepoBindings, {
      'here|token': 'new',
    });
    expect(told().single, startsWith(said));
  }

  for (final typed in [false, true]) {
    final how = typed ? 'a typed token' : 'the browser';

    testWidgets('$how of the same person renews the account', (tester) async {
      await signIn(
        tester,
        expired: account('ada'),
        login: 'Ada',
        typed: typed,
      );
      expectReplaced(typed ? 'ada' : 'Ada');
    });

    testWidgets('$how of someone else leaves the account alone', (
      tester,
    ) async {
      final ada = account('ada', emails: {'ada@example.com'});
      await signIn(
        tester,
        expired: ada,
        login: 'bob',
        emails: {'bob@example.com'},
        typed: typed,
      );
      expectAnother(ada, 'bob', 'Signed in as bob');
    });

    testWidgets('$how of nobody GitHub names leaves it alone', (tester) async {
      final ada = account('ada');
      await signIn(tester, expired: ada, login: null, typed: typed);
      expectAnother(
        ada,
        typed ? 'ada' : '(github user)',
        'GitHub did not say who signed in',
      );
    });
  }

  testWidgets('two accounts without a name are not the same one', (
    tester,
  ) async {
    final nobody = account('(github user)');
    await signIn(tester, expired: nobody, login: null);
    expectAnother(nobody, '(github user)', 'GitHub did not say');
  });

  testWidgets('an account without a name is known by its emails', (
    tester,
  ) async {
    await signIn(
      tester,
      expired: account('(unknown)', emails: {'ada@example.com'}),
      login: 'ada',
      emails: {'ada@example.com'},
    );
    expectReplaced('ada');
  });

  testWidgets('an account without a name or emails may be anybody', (
    tester,
  ) async {
    final nobody = account('(unknown)');
    await signIn(
      tester,
      expired: nobody,
      login: 'bob',
      emails: {'bob@example.com'},
    );
    expectAnother(nobody, 'bob', 'Signed in as bob');
  });
}

class _Store implements AuthProfileStore {
  _Store(AuthProfile first) : saved = {first.id: first};
  final Map<String, AuthProfile> saved;

  @override
  Future<AuthProfile> upsert({
    required String host,
    required String username,
    required AuthSpec spec,
    String? id,
    Set<String> emails = const {},
  }) async => saved[id ?? 'new'] = AuthProfile(
    id: id ?? 'new',
    host: host,
    username: username,
    spec: spec,
    emails: emails,
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

class _Users implements GitHubUserService {
  _Users(this.login, this.emails);
  final String? login;
  final Set<String> emails;

  @override
  Future<String?> fetchLogin(String token) async => login;

  @override
  Future<({String? login, int? id, Set<String> emails})> fetchAccount(
    String token,
  ) async => (login: login, id: null, emails: emails);

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}
