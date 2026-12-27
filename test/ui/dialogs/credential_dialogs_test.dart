import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/auth/auth_profile.dart';
import 'package:gitopen/application/auth/auth_profile_store.dart';
import 'package:gitopen/application/auth/auth_resolver.dart';
import 'package:gitopen/application/auth/auth_spec.dart';
import 'package:gitopen/application/auth/credential_tester.dart';
import 'package:gitopen/application/auth/git_url.dart';
import 'package:gitopen/application/auth/remote_auth.dart';
import 'package:gitopen/application/git/auth_failure_classifier.dart';
import 'package:gitopen/application/operations/operations_notifier.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/settings/app_settings_notifier.dart';
import 'package:gitopen/domain/refs/remote.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/persistence/settings_repository.dart';
import 'package:gitopen/main.dart' show appContainer;
import 'package:gitopen/ui/dialogs/account_switcher_dialog.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/dialogs/auth_dialog.dart';
import 'package:gitopen/ui/dialogs/remote_dialog.dart';
import 'package:gitopen/ui/git/git_action_bridges.dart';
import 'package:gitopen/ui/settings/sections/authentication_section.dart';
import 'package:gitopen/ui/sidebar/remotes_section.dart';
import 'package:gitopen/ui/sidebar/sidebar_shared.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

import '../../_helpers/in_memory_db.dart';
import '../../_helpers/operations.dart';

const _repo = RepoLocation(RepoId('repo'), 'unused', 'repo');
const _secretUrl = 'https://user:token@github.com/o/r.git';
const _account = AuthProfile(
  id: 'p',
  host: 'github.com',
  username: 'octocat',
  spec: AuthHttpsBasic(username: 'octocat', password: 'p'),
);

void main() {
  late _Store store;
  late ProviderContainer container;
  late Completer<CredentialTestResult> accountTest;

  Future<void> pump(WidgetTester tester, Widget child) async {
    store = _Store();
    accountTest = Completer();
    final db = newInMemoryDb();
    container = appContainer(
      overrides: [
        authProfileStoreProvider.overrideWithValue(store),
        remoteUrlReaderProvider.overrideWithValue(_Remotes()),
        credentialTesterProvider.overrideWithValue(_Tester(accountTest.future)),
        appSettingsProvider.overrideWith(
          (ref) => AppSettingsNotifier(SettingsRepository(db)),
        ),
        operationsProvider.overrideWith(
          (ref) => OperationsNotifier(InMemoryActivityLog()),
        ),
      ],
    );
    addTearDown(db.close);
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: ThemeData(extensions: [AppPalette.dark()]),
          home: Scaffold(body: child),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('add remote refuses a URL with a password', (tester) async {
    await pump(tester, const RemoteDialog(mode: RemoteDialogMode.add));
    await tester.enterText(find.byType(TextField).first, 'origin');
    await tester.enterText(find.byType(TextField).last, _secretUrl);
    await tester.pump();
    expect(find.text(urlCredentialMessage), findsOneWidget);
    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();
    expect(find.byType(RemoteDialog), findsOneWidget);

    await tester.enterText(
      find.byType(TextField).last,
      'https://user@github.com/o/r.git',
    );
    await tester.pump();
    expect(find.text(urlCredentialMessage), findsNothing);
  });

  testWidgets('the sidebar and the edit dialog hide a stored password', (
    tester,
  ) async {
    await pump(
      tester,
      CustomScrollView(
        slivers: [
          RemoteGroup(
            remote: const Remote(name: 'origin', url: _secretUrl, branches: []),
            repo: _repo,
            onChanged: () {},
          ),
        ],
      ),
    );
    final row = tester.widget<SidebarRowSurface>(
      find.byType(SidebarRowSurface),
    );
    expect(row.tooltip, 'https://github.com/o/r.git');
    await tester.tap(find.text('origin'), buttons: 2);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Edit URL…'));
    await tester.pumpAndSettle();
    expect(find.text('https://github.com/o/r.git'), findsOneWidget);
    expect(find.textContaining('token'), findsNothing);
  });

  testWidgets('a chosen account becomes the default of its own host only', (
    tester,
  ) async {
    late DialogAuthPrompt prompt;
    final prompts = Provider((ref) => ref);
    late BuildContext context;
    await pump(
      tester,
      Builder(
        builder: (c) {
          context = c;
          return const SizedBox();
        },
      ),
    );
    prompt = DialogAuthPrompt(context, container.read(prompts));

    Future<AuthProfile?> choose(String host) async {
      final chosen = prompt.forAccount(
        _repo,
        AuthFailureReason.authRequired,
        host: host,
      );
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<AccountSwitcherDialog>(find.byType(AccountSwitcherDialog))
            .host,
        host,
      );
      await tester.tap(find.text('octocat'));
      await tester.pumpAndSettle();
      return chosen;
    }

    Map<String, String> bindings() =>
        container.read(appSettingsProvider).authRepoBindings;
    expect(await choose('gitlab.com'), _account);
    expect(bindings(), isEmpty);
    expect(await choose('github.com'), _account);
    expect(bindings(), {'repo|token': 'p'});
  });

  testWidgets('an unavailable store is reported when saving a token', (
    tester,
  ) async {
    await pump(tester, const AuthDialog(host: 'gitlab.com'));
    store.failure = Exception('no secret service');
    await tester.enterText(find.byType(TextField).first, 'octocat');
    await tester.enterText(find.byType(TextField).last, ' tok\n');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.textContaining('no secret service'), findsOneWidget);

    store.failure = null;
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(
      store.saved,
      const AuthHttpsPat(username: 'octocat', token: 'tok'),
    );
  });

  testWidgets('Save is there only where there is something to save', (
    tester,
  ) async {
    await pump(tester, const AuthDialog(host: 'github.com'));
    expect(find.text('Save'), findsOneWidget);
    await tester.tap(find.text('GitHub Login'));
    await tester.pumpAndSettle();
    expect(find.text('Sign in with GitHub'), findsOneWidget);
    expect(find.text('Save'), findsNothing);
    await tester.tap(find.text('SSH Key'));
    await tester.pumpAndSettle();
    expect(find.text('Save'), findsOneWidget);
  });

  for (final typed in ['GitHub.com', 'https://github.com']) {
    testWidgets('an account added for $typed can sign in to GitHub', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await pump(tester, const AuthenticationSection());
      await tester.tap(find.text('Add account'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.descendant(
          of: find.byType(AppDialog),
          matching: find.byType(TextField),
        ),
        typed,
      );
      await tester.tap(find.text('Next'));
      await tester.pumpAndSettle();
      expect(find.text('Add credential for github.com'), findsOneWidget);
      expect(find.text('GitHub Login'), findsOneWidget);
    });
  }

  testWidgets('Test is off while it waits, and says what it cannot tell', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await pump(tester, const AuthenticationSection());
    AppButton button() =>
        tester.widget<AppButton>(find.widgetWithText(AppButton, 'Test'));

    await tester.tap(find.text('Test'));
    await tester.pump();
    expect(button().onPressed, isNull);

    accountTest.complete((ok: null, message: 'Not GitHub.'));
    await tester.pumpAndSettle();
    expect(button().onPressed, isNotNull);
    final told = container.read(operationsProvider).first;
    expect(told.label, 'Account not tested');
    expect(told.errorMessage, 'Not GitHub.');
  });

  testWidgets('a list that cannot be read is told at once', (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await pump(tester, const AuthenticationSection());
    store.failure = Exception('no secret service');
    await container
        .read(appSettingsProvider.notifier)
        .setAuthBinding('repo', 'p');
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('no secret service'), findsOneWidget);
  });

  testWidgets('account settings report an unavailable store', (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await pump(tester, const AuthenticationSection());
    await container
        .read(appSettingsProvider.notifier)
        .setAuthBinding('repo', 'p');
    await tester.pumpAndSettle();
    store.failure = Exception('no secret service');

    await tester.tap(find.text('Emails…'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.textContaining('no secret service'), findsOneWidget);
    store.failure = null;
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    store.failure = Exception('no secret service');
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete').last);
    await tester.pumpAndSettle();
    expect(
      container.read(operationsProvider).first.errorMessage,
      contains('no secret service'),
    );
    // The account still exists, so the repo keeps using it.
    expect(container.read(appSettingsProvider).authRepoBindings, {'repo': 'p'});
  });
}

class _Store implements AuthProfileStore {
  Exception? failure;
  AuthSpec? saved;

  T _answer<T>(T value) => failure == null ? value : throw failure!;

  @override
  Future<List<AuthProfile>> list() async => _answer(const [_account]);

  @override
  Future<List<AuthProfile>> forHost(String host) => list();

  @override
  Future<void> delete(String id) async => _answer(null);

  @override
  Future<AuthProfile> upsert({
    required String host,
    required String username,
    required AuthSpec spec,
    String? id,
    Set<String> emails = const {},
  }) async {
    _answer(null);
    saved = spec;
    return _account;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Tester implements CredentialTester {
  _Tester(this.result);
  final Future<CredentialTestResult> result;

  @override
  Future<CredentialTestResult> test(AuthProfile profile) => result;
}

class _Remotes implements RemoteUrlReader {
  @override
  Future<String?> remoteUrl(RepoLocation repo, String remote) async =>
      'https://github.com/o/r.git';

  @override
  Future<List<String>> destinations(RemoteRequest request) async => const [];
}
