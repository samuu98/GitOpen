import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/auth/auth_resolver.dart';
import 'package:gitopen/application/auth/auth_spec.dart';
import 'package:gitopen/application/auth/remote_auth.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/github/github_api.dart';
import 'package:gitopen/application/github/github_models.dart';
import 'package:gitopen/application/operations/operations_notifier.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/settings/app_settings_notifier.dart';
import 'package:gitopen/domain/refs/branch.dart';
import 'package:gitopen/domain/refs/remote.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/github/github_providers.dart';
import 'package:gitopen/ui/shell/refresh_shown.dart';
import 'package:gitopen/ui/sidebar/remotes_section.dart';
import 'package:gitopen/ui/sidebar/sidebar_shared.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

import '../../_helpers/fake_settings_store.dart';
import '../../_helpers/memory_auth_storage.dart';
import '../../_helpers/operations.dart';

const _repo = RepoLocation(RepoId('repo'), 'unused', 'repo');

void main() {
  late _Origin origin;
  late _Counter api;
  late ProviderContainer container;

  setUp(() {
    origin = _Origin('https://github.com/o/fork.git');
    api = _Counter();
    final storage = MemoryAuthStorage();
    container = ProviderContainer(
      overrides: [
        authStorageProvider.overrideWithValue((
          secrets: storage,
          index: storage,
        )),
        remoteUrlReaderProvider.overrideWithValue(origin),
        repoIdentityReaderProvider.overrideWithValue(_NoEmail()),
        gitWriteOperationsProvider.overrideWithValue(_Write(origin)),
        gitReadOperationsProvider.overrideWithValue(_Read(origin)),
        gitHubApiProvider.overrideWithValue(api),
        lastFetchProvider.overrideWith((_, _) async => null),
        sidebarDataProvider.overrideWith(
          (_, _) async => SidebarData([], [], [], [], [], []),
        ),
        appSettingsProvider.overrideWith(
          (_) => AppSettingsNotifier(FakeSettingsStore({})),
        ),
        operationsProvider.overrideWith(
          (_) => OperationsNotifier(InMemoryActivityLog()),
        ),
      ],
    );
    addTearDown(container.dispose);
  });

  Future<String> save(String username, String token, {String? id}) async =>
      (await container
              .read(authProfileStoreProvider)
              .upsert(
                id: id,
                host: 'github.com',
                username: username,
                spec: AuthGitHubOauth(token),
              ))
          .id;

  /// Keeps what the rail, the pages and the menus of the repository show.
  void show() => container
    ..listen(githubOpenPullsProvider(_repo), (_, _) {})
    ..listen(repoActiveProfileProvider(_repo), (_, _) {})
    ..listen(repoGitProfileProvider(_repo), (_, _) {})
    ..listen(githubSlugProvider(_repo), (_, _) {});

  group('an account changed in Settings', () {
    Future<void> expectUsed(String? username, String? token) async {
      final page = await container.read(
        repoActiveProfileProvider(_repo).future,
      );
      final menu = await container.read(repoGitProfileProvider(_repo).future);
      final count = await container.read(githubOpenPullsProvider(_repo).future);
      expect(page?.username, username);
      expect(menu?.username, username);
      expect(count, token == null ? isNull : 1);
      if (token != null) expect(api.asked.last.token, token);
    }

    test('added, renewed and deleted, it is seen at once', () async {
      show();
      await expectUsed(null, null);
      final id = await save('ada', 'first');
      await expectUsed('ada', 'first');
      await save('ada', 'second', id: id);
      await expectUsed('ada', 'second');
      await container.read(authProfileStoreProvider).delete(id);
      final before = api.asked.length;
      await expectUsed(null, null);
      expect(api.asked, hasLength(before));
    });

    test('a deleted account leaves its place to the one left', () async {
      show();
      final ada = await save('ada', 'a');
      await save('bob', 'b');
      await container
          .read(appSettingsProvider.notifier)
          .setAuthBinding(
            accountBindingKey('repo', const AuthGitHubOauth('a')),
            ada,
          );
      await expectUsed('ada', 'a');
      await container.read(authProfileStoreProvider).delete(ada);
      await expectUsed('bob', 'b');
    });
  });

  group('an origin that changes', () {
    late WidgetRef ref;
    late BuildContext context;

    Future<void> pump(WidgetTester tester) async {
      await save('ada', 'a');
      show();
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: ThemeData(extensions: [AppPalette.dark()]),
            home: Scaffold(
              body: Consumer(
                builder: (c, r, _) {
                  context = c;
                  ref = r;
                  return CustomScrollView(
                    slivers: [
                      RemoteGroup(
                        remote: Remote(
                          name: 'origin',
                          url: origin.url ?? '',
                          branches: const [],
                        ),
                        repo: _repo,
                        onChanged: () {},
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    void expectShown(RepoSlug? slug) {
      expect(container.read(githubSlugProvider(_repo)).value, slug);
      if (slug != null) expect(api.asked.last.slug, slug);
    }

    Future<void> choose(WidgetTester tester, String item) async {
      await tester.tap(find.text('origin'), buttons: kSecondaryButton);
      await tester.pumpAndSettle();
      await tester.tap(find.text(item).last);
      await tester.pumpAndSettle();
    }

    testWidgets('edited in the app', (tester) async {
      await pump(tester);
      expectShown((owner: 'o', repo: 'fork'));
      await choose(tester, 'Edit URL…');
      await tester.enterText(
        find.byType(TextField),
        'https://github.com/main/project.git',
      );
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expectShown((owner: 'main', repo: 'project'));

      // The menus name the account of the server it is on now.
      await choose(tester, 'Edit URL…');
      await tester.enterText(
        find.byType(TextField),
        'https://git.example.org/main/project.git',
      );
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expectShown(null);
      expect(container.read(repoGitProfileProvider(_repo)).value, isNull);
    });

    testWidgets('removed, then added', (tester) async {
      await pump(tester);
      await choose(tester, 'Remove');
      await tester.tap(find.text('Remove').last);
      await tester.pumpAndSettle();
      expectShown(null);

      final added = addRemote(context, ref, _repo);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, 'origin');
      await tester.enterText(
        find.byType(TextField).last,
        'git@github.com:main/project.git',
      );
      await tester.pump();
      await tester.tap(find.text('Add').last);
      await tester.pumpAndSettle();
      await added;
      expectShown((owner: 'main', repo: 'project'));
    });

    testWidgets('renamed', (tester) async {
      await pump(tester);
      await choose(tester, 'Rename…');
      await tester.enterText(find.byType(TextField), 'fork');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expectShown(null);
    });

    testWidgets('in a terminal, then Refresh', (tester) async {
      await pump(tester);
      origin.url = 'https://github.com/main/project.git';
      refreshShown(ref, _repo);
      await tester.pumpAndSettle();
      expectShown((owner: 'main', repo: 'project'));

      origin.url = 'https://git.example.org/main/project.git';
      refreshShown(ref, _repo);
      await tester.pumpAndSettle();
      expectShown(null);
      expect(container.read(repoGitProfileProvider(_repo)).value, isNull);
    });
  });
}

class _Origin implements RemoteUrlReader {
  _Origin(this.url);
  String? url;

  @override
  Future<String?> remoteUrl(RepoLocation repo, String remote) async => url;

  @override
  Future<List<String>> destinations(RemoteRequest request) async => [?url];
}

class _NoEmail implements RepoIdentityReader {
  @override
  Future<String?> effectiveEmail(RepoLocation repo) async => null;
}

class _Write implements GitWriteOperations {
  _Write(this.origin);
  final _Origin origin;

  Future<GitResult<void>> _set(String? url) async {
    origin.url = url;
    return const GitSuccess(null);
  }

  @override
  Future<GitResult<void>> addRemote(
    RepoLocation repo,
    String name,
    String url,
  ) => _set(url);

  @override
  Future<GitResult<void>> setRemoteUrl(
    RepoLocation repo,
    String name,
    String url,
  ) => _set(url);

  @override
  Future<GitResult<void>> renameRemote(
    RepoLocation repo,
    String oldName,
    String newName,
  ) => _set(null);

  @override
  Future<GitResult<void>> removeRemote(RepoLocation repo, String name) =>
      _set(null);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Read implements GitReadOperations {
  _Read(this._origin);
  final _Origin _origin;

  @override
  Future<List<Remote>> getRemotes(
    RepoLocation repo, {
    Future<List<Branch>>? branches,
  }) async => [
    if (_origin.url case final url?)
      Remote(name: 'origin', url: url, branches: const []),
  ];

  @override
  Future<List<Branch>> getLocalBranches(RepoLocation repo) async => const [];

  @override
  Future<List<Branch>> getRemoteBranches(RepoLocation repo) async => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Counts one open pull request, and keeps what it was asked with.
class _Counter implements GitHubApi {
  final asked = <({RepoSlug slug, String token})>[];

  @override
  Future<int> countOpenPullRequests(
    RepoSlug slug, {
    required String token,
  }) async {
    asked.add((slug: slug, token: token));
    return 1;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
