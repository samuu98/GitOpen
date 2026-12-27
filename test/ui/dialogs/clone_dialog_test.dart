import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/application/auth/auth_profile.dart';
import 'package:gitopen/application/auth/auth_profile_store.dart';
import 'package:gitopen/application/auth/auth_resolver.dart';
import 'package:gitopen/application/auth/auth_spec.dart';
import 'package:gitopen/application/git/git_progress.dart';
import 'package:gitopen/application/git/git_write_operations.dart';
import 'package:gitopen/application/launcher/folder_picker.dart';
import 'package:gitopen/application/operations/activity_log_store.dart';
import 'package:gitopen/application/operations/operations_notifier.dart';
import 'package:gitopen/application/operations/running_operation.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/settings/app_settings_notifier.dart';
import 'package:gitopen/application/workspaces/repository_registry.dart';
import 'package:gitopen/application/workspaces/repository_validator.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/domain/status/repo_status.dart';
import 'package:gitopen/ui/commit_graph/commit_graph_providers.dart';
import 'package:gitopen/ui/common/progress_button.dart';
import 'package:gitopen/ui/dialogs/clone_dialog.dart';
import 'package:gitopen/ui/sidebar/sidebar_shared.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:path/path.dart' as p;

import '../../_helpers/auth_profiles.dart';
import '../../_helpers/fake_settings_store.dart';
import '../../_helpers/repo_list.dart';

void main() {
  for (final choice in ['sea', 'wind', 'None']) {
    testWidgets('clone with two accounts, choosing $choice', (tester) async {
      const accounts = [
        AuthProfile(
          id: 'a',
          host: 'github.com',
          username: 'wind',
          spec: AuthGitHubOauth('one'),
        ),
        AuthProfile(
          id: 'b',
          host: 'github.com',
          username: 'sea',
          spec: AuthGitHubOauth('two'),
        ),
      ];
      final write = _CloneWrite(() => const Stream.empty());
      final container = ProviderContainer(
        overrides: [
          gitWriteOperationsProvider.overrideWithValue(write),
          authProfileStoreProvider.overrideWithValue(FakeProfiles(accounts)),
          folderTakenProvider.overrideWith((ref, path) => false),
          operationsProvider.overrideWith(
            (ref) => OperationsNotifier(_ActivityStore()),
          ),
          appSettingsProvider.overrideWith(
            (_) => AppSettingsNotifier(FakeSettingsStore()),
          ),
          repositoryRegistryProvider.overrideWithValue(_Registry()),
          repoTreeStoreProvider.overrideWithValue(FakeRepoList({})),
          repositoryValidatorProvider.overrideWithValue(const _Validator()),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: ThemeData(extensions: [AppPalette.dark()]),
            home: const Scaffold(body: CloneDialog()),
          ),
        ),
      );
      final url = find.byType(TextField).first;
      await tester.enterText(url, 'https://github.com/o/tides');
      await tester.pumpAndSettle();
      expect(find.text('Account'), findsOneWidget);
      expect(find.text('wind on github.com'), findsOneWidget);
      await tester.enterText(url, 'https://sea@github.com/o/tides');
      await tester.pumpAndSettle();
      expect(find.text('sea on github.com'), findsOneWidget);
      if (choice != 'sea') {
        await tester.tap(find.text('sea on github.com'));
        await tester.pumpAndSettle();
        final item = choice == 'None' ? choice : 'wind on github.com';
        await tester.tap(find.text(item));
        await tester.pumpAndSettle();
      }
      await tester.enterText(find.byType(TextField).at(1), 'work');
      await tester.tap(find.text('Open after clone'));
      await tester.tap(find.text('Clone'));
      await tester.pump();
      final account = accounts.where((p) => p.username == choice).firstOrNull;
      expect(write.calls, 1);
      expect(write.auth, account?.spec);
      final bindings = container.read(appSettingsProvider).authRepoBindings;
      expect(bindings, {
        if (account != null)
          accountBindingKey('repo', account.spec): account.id,
      });
      expect(container.read(activeWorkspaceIdProvider), isNull);
      await tester.pumpAndSettle(const Duration(seconds: 1));
    });
  }

  testWidgets('clone waits for initial views and retries a graph load error', (
    tester,
  ) async {
    final stream = StreamController<GitProgress>();
    final graph = Completer<GraphData>();
    final retryGraph = Completer<GraphData>();
    var graphLoads = 0;
    final container = ProviderContainer(
      overrides: [
        gitWriteOperationsProvider.overrideWithValue(
          _CloneWrite(() => stream.stream),
        ),
        folderTakenProvider.overrideWith((ref, path) => false),
        authProfileStoreProvider.overrideWithValue(_Profiles()),
        operationsProvider.overrideWith(
          (ref) => OperationsNotifier(_ActivityStore()),
        ),
        repositoryRegistryProvider.overrideWithValue(_Registry()),
        repoTreeStoreProvider.overrideWithValue(FakeRepoList({})),
        repositoryValidatorProvider.overrideWithValue(const _Validator()),
        repoStatusProvider.overrideWith(
          (ref, repo) async =>
              const RepoStatus(isDetached: false, isBare: false, entries: []),
        ),
        sidebarDataProvider.overrideWith(
          (ref, repo) async => SidebarData([], [], [], [], [], []),
        ),
        commitGraphDataProvider.overrideWith((ref, repo) {
          graphLoads++;
          return graphLoads == 1 ? graph.future : retryGraph.future;
        }),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: ThemeData(extensions: [AppPalette.dark()]),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => CloneDialog.show(context),
                child: const Text('Open clone'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open clone'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byType(TextField).at(0),
      'https://github.com/u/r.git',
    );
    await tester.enterText(find.byType(TextField).at(1), 'C:/repo');
    await tester.tap(find.text('Clone'));
    await tester.pump();
    await stream.close();
    await tester.pump();
    expect(find.text('Clone repository'), findsOneWidget);
    expect(container.read(activeWorkspaceIdProvider), isNull);
    graph.completeError(StateError('git log failed'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Could not load repository'), findsOneWidget);
    await tester.tap(find.text('Retry').first);
    await tester.pump();
    expect(container.read(activeWorkspaceIdProvider), isNull);
    retryGraph.complete(GraphData([], {}, 0, hasMore: false));
    await tester.pump();
    expect(container.read(activeWorkspaceIdProvider), const RepoId('repo'));
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.text('Clone repository'), findsNothing);
  });

  testWidgets('Retry only opens a clone that is there', (tester) async {
    final stream = StreamController<GitProgress>();
    final write = _CloneWrite(() => stream.stream);
    final registry = _LockedRegistry();
    final container = ProviderContainer(
      overrides: [
        gitWriteOperationsProvider.overrideWithValue(write),
        // The folder is there once git made it.
        folderTakenProvider.overrideWith((ref, path) => write.calls > 0),
        folderPickerProvider.overrideWithValue(const _Picker('elsewhere')),
        authProfileStoreProvider.overrideWithValue(_Profiles()),
        operationsProvider.overrideWith(
          (ref) => OperationsNotifier(_ActivityStore()),
        ),
        repositoryRegistryProvider.overrideWithValue(registry),
        repoTreeStoreProvider.overrideWithValue(FakeRepoList({})),
        repositoryValidatorProvider.overrideWithValue(const _Validator()),
        repoStatusProvider.overrideWith(
          (ref, repo) async =>
              const RepoStatus(isDetached: false, isBare: false, entries: []),
        ),
        sidebarDataProvider.overrideWith(
          (ref, repo) async => SidebarData([], [], [], [], [], []),
        ),
        commitGraphDataProvider.overrideWith(
          (ref, repo) async => GraphData([], {}, 0, hasMore: false),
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
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => CloneDialog.show(context),
                child: const Text('Open clone'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open clone'));
    await tester.pumpAndSettle();
    final fields = find.byType(TextField);
    const typed = ['https://github.com/u/tides.git', 'work', 'tides'];
    await tester.enterText(fields.at(0), typed[0]);
    await tester.enterText(fields.at(1), typed[1]);

    /// Tries to change each field, and gives what they hold.
    Future<List<String>> changed() async {
      for (var i = 0; i < 3; i++) {
        if (tester.widget<TextField>(fields.at(i)).readOnly) continue;
        await tester.enterText(fields.at(i), 'other');
      }
      await tester.tap(find.byTooltip('Browse…'));
      await tester.pump();
      return [
        for (var i = 0; i < 3; i++)
          tester.widget<TextField>(fields.at(i)).controller!.text,
      ];
    }

    await tester.tap(find.text('Clone'));
    await tester.pump();
    expect(await changed(), typed, reason: 'while git runs');
    await stream.close();
    await tester.pumpAndSettle();
    expect(find.textContaining('the list is locked'), findsOneWidget);
    expect(await changed(), typed, reason: 'once the clone is there');
    expect(find.textContaining('is already there'), findsNothing);

    registry.locked = false;
    await tester.tap(find.text('Retry'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(write.calls, 1);
    expect(registry.added, [p.join('work', 'tides')]);
    expect(container.read(activeWorkspaceIdProvider), const RepoId('repo'));
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.text('Clone repository'), findsNothing);
    expect(find.text('Open clone'), findsOneWidget);
  });

  testWidgets('busy clone ignores barrier and Escape; Cancel stops git', (
    tester,
  ) async {
    final stream = StreamController<GitProgress>();
    var stopped = false;
    stream.onCancel = () => stopped = true;
    final write = _CloneWrite(() => stream.stream);
    final ops = OperationsNotifier(_ActivityStore());
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          gitWriteOperationsProvider.overrideWithValue(write),
          folderTakenProvider.overrideWith((ref, path) => false),
          authProfileStoreProvider.overrideWithValue(_Profiles()),
          operationsProvider.overrideWith((ref) => ops),
        ],
        child: MaterialApp(
          theme: ThemeData(extensions: [AppPalette.dark()]),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => CloneDialog.show(context),
                child: const Text('Open clone'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open clone'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byType(TextField).at(0),
      'https://github.com/u/r.git',
    );
    await tester.enterText(find.byType(TextField).at(1), 'C:/repo');
    await tester.tap(find.text('Clone'));
    await tester.pump();
    expect(write.calls, 1);
    expect(write.auth, const AuthHttpsPat(username: 'u', token: 'secret'));
    await tester.tapAt(const Offset(2, 2));
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(find.text('Clone repository'), findsOneWidget);

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(stopped, isTrue);
    expect(ops.state.single.status, OperationStatus.cancelled);
    expect(find.text('Clone repository'), findsNothing);
  });

  testWidgets('the button turns into the progress of the clone, then Done', (
    tester,
  ) async {
    var stream = StreamController<GitProgress>();
    final write = _CloneWrite(() => stream.stream);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          gitWriteOperationsProvider.overrideWithValue(write),
          folderTakenProvider.overrideWith((ref, path) => false),
          authProfileStoreProvider.overrideWithValue(_Profiles()),
          operationsProvider.overrideWith(
            (ref) => OperationsNotifier(_ActivityStore()),
          ),
        ],
        child: MaterialApp(
          theme: ThemeData(extensions: [AppPalette.dark()]),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => CloneDialog.show(context),
                child: const Text('Open clone'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open clone'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).at(0), 'https://x.org/r');
    await tester.enterText(find.byType(TextField).at(1), 'dest');
    await tester.tap(find.text('Open after clone'));
    await tester.pumpAndSettle();
    final button = find.byType(ProgressButton);
    final atRest = tester.getSize(button);

    await tester.tap(find.text('Clone'));
    await tester.pump();
    stream.add(
      const GitProgress(
        phase: 'Receiving objects',
        rawLine: '',
        fraction: 0.42,
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('42%'), findsOneWidget);
    expect(tester.getSize(button), atRest);

    stream.addError(StateError('no route to host'));
    await tester.pumpAndSettle();
    expect(find.textContaining('no route to host'), findsOneWidget);
    expect(find.text('42%'), findsNothing);

    stream = StreamController<GitProgress>();
    await tester.tap(find.text('Retry'));
    await tester.pump();
    expect(write.calls, 2);
    expect(find.textContaining('no route to host'), findsNothing);
    await stream.close();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Done'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.text('Clone repository'), findsNothing);
    expect(find.text('Open clone'), findsOneWidget);
  });

  testWidgets('clone starts when saved accounts cannot be read', (
    tester,
  ) async {
    final stream = StreamController<GitProgress>();
    final write = _CloneWrite(() => stream.stream);
    final ops = OperationsNotifier(_ActivityStore());
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          gitWriteOperationsProvider.overrideWithValue(write),
          folderTakenProvider.overrideWith((ref, path) => false),
          authProfileStoreProvider.overrideWithValue(_Profiles(locked: true)),
          operationsProvider.overrideWith((ref) => ops),
        ],
        child: MaterialApp(
          theme: ThemeData(extensions: [AppPalette.dark()]),
          home: const Scaffold(body: CloneDialog()),
        ),
      ),
    );
    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), 'https://u:tok@github.com/o/r.git');
    await tester.enterText(fields.at(1), 'dest');
    await tester.tap(find.text('Clone'));
    await tester.pump();
    expect(write.calls, 1);
    expect(write.auth, isNull);
    expect(ops.state.single.label, 'Cloning https://github.com/o/r.git');
    ops.cancel(ops.state.single.id);
    await tester.pumpAndSettle();
  });

  for (final (url, account) in const [
    (
      'git@github.com:o/r.git',
      AuthSsh(privateKeyPath: '/keys/id'),
    ),
    (
      'https://github.com/o/r.git',
      AuthHttpsPat(username: 'u', token: 'secret'),
    ),
  ]) {
    testWidgets('with a key and a token saved, $url takes its own', (
      tester,
    ) async {
      final stream = StreamController<GitProgress>();
      final write = _CloneWrite(() => stream.stream);
      final ops = OperationsNotifier(_ActivityStore());
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            gitWriteOperationsProvider.overrideWithValue(write),
            folderTakenProvider.overrideWith((ref, path) => false),
            authProfileStoreProvider.overrideWithValue(
              _Profiles(withKey: true),
            ),
            operationsProvider.overrideWith((ref) => ops),
          ],
          child: MaterialApp(
            theme: ThemeData(extensions: [AppPalette.dark()]),
            home: const Scaffold(body: CloneDialog()),
          ),
        ),
      );
      final fields = find.byType(TextField);
      await tester.enterText(fields.at(0), url);
      await tester.enterText(fields.at(1), 'dest');
      await tester.tap(find.text('Clone'));
      await tester.pump();
      expect(write.auth, account);
      ops.cancel(ops.state.single.id);
      await tester.pumpAndSettle();
    });
  }

  group('where it goes', () {
    late _CloneWrite write;
    late Set<String> taken;

    Future<void> open(WidgetTester tester) async {
      write = _CloneWrite(() => const Stream.empty());
      taken = {};
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            gitWriteOperationsProvider.overrideWithValue(write),
            authProfileStoreProvider.overrideWithValue(_Profiles()),
            folderPickerProvider.overrideWithValue(const _Picker('work')),
            folderTakenProvider.overrideWith(
              (ref, path) => taken.contains(path),
            ),
            operationsProvider.overrideWith(
              (ref) => OperationsNotifier(_ActivityStore()),
            ),
          ],
          child: MaterialApp(
            theme: ThemeData(extensions: [AppPalette.dark()]),
            home: const Scaffold(body: CloneDialog()),
          ),
        ),
      );
    }

    final url = find.byType(TextField).at(0);
    final name = find.byType(TextField).at(2);
    String nameOf(WidgetTester tester) =>
        tester.widget<TextField>(name).controller!.text;

    testWidgets('the address names the folder until a name is typed', (
      tester,
    ) async {
      await open(tester);
      await tester.enterText(url, 'https://github.com/meridian/tides.git');
      expect(nameOf(tester), 'tides');
      await tester.tap(find.byTooltip('Browse…'));
      await tester.pump();
      expect(
        find.text('It will be in ${p.join('work', 'tides')}'),
        findsOneWidget,
      );
      await tester.enterText(name, 'sea');
      await tester.enterText(url, 'https://github.com/meridian/winds.git');
      await tester.pump();
      expect(nameOf(tester), 'sea');
      await tester.tap(find.text('Open after clone'));
      await tester.pump();
      await tester.tap(find.text('Clone'));
      await tester.pump();
      expect(write.destination, p.join('work', 'sea'));
      await tester.pumpAndSettle(const Duration(seconds: 1));
    });

    testWidgets('Clone leads to what is missing and says it', (tester) async {
      await open(tester);
      final parent = find.byType(TextField).at(1);
      const words = [
        'Enter the address of the repository.',
        'Choose the folder to put it in.',
        'Enter the name of the new folder.',
      ];
      Future<void> expectAsked(int field) async {
        await tester.tap(find.text('Clone'));
        await tester.pumpAndSettle();
        for (final (i, said) in words.indexed) {
          expect(find.text(said), i == field ? findsOneWidget : findsNothing);
          expect(
            tester
                .widget<TextField>(find.byType(TextField).at(i))
                .focusNode!
                .hasFocus,
            i == field,
          );
        }
        expect(write.calls, 0);
      }

      // The focus is elsewhere first.
      await tester.tap(name);
      await tester.pump();
      await expectAsked(0);
      await tester.enterText(url, 'https://github.com/meridian/tides.git');
      await tester.pump();
      expect(find.text(words[0]), findsNothing);
      await expectAsked(1);
      await tester.enterText(parent, 'work');
      await tester.pump();
      await tester.enterText(name, ' ');
      await tester.pump();
      await expectAsked(2);
      await tester.enterText(name, 'sea');
      await tester.pump();
      expect(find.text(words[2]), findsNothing);
      await tester.tap(find.text('Open after clone'));
      await tester.tap(find.text('Clone'));
      await tester.pump();
      expect(write.calls, 1);
      await tester.pumpAndSettle(const Duration(seconds: 1));
    });

    testWidgets('an address with nothing behind it is said once, in words', (
      tester,
    ) async {
      write = _CloneWrite(
        () => Stream.error(
          Exception(
            "fatal: 'work/none' does not appear to be a git repository\n"
            'fatal: Could not read from remote repository.',
          ),
        ),
      );
      final ops = OperationsNotifier(_ActivityStore());
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            gitWriteOperationsProvider.overrideWithValue(write),
            authProfileStoreProvider.overrideWithValue(_Profiles()),
            folderTakenProvider.overrideWith((ref, path) => false),
            operationsProvider.overrideWith((ref) => ops),
          ],
          child: MaterialApp(
            theme: ThemeData(extensions: [AppPalette.dark()]),
            home: const Scaffold(body: CloneDialog()),
          ),
        ),
      );
      await tester.enterText(url, 'work/none');
      await tester.enterText(find.byType(TextField).at(1), 'work');
      await tester.tap(find.text('Clone'));
      await tester.pumpAndSettle();
      expect(
        find.text('There is no repository at this address.'),
        findsOneWidget,
      );
      expect(find.textContaining('fatal'), findsNothing);
      final op = ops.state.single;
      expect(op.quiet, isTrue);
      expect(op.stderrTail.first, contains('does not appear to be a git'));
    });

    testWidgets('a folder with something in it is told before git starts', (
      tester,
    ) async {
      await open(tester);
      taken.add(p.join('work', 'tides'));
      await tester.enterText(url, 'https://github.com/meridian/tides.git');
      await tester.tap(find.byTooltip('Browse…'));
      await tester.pump();
      await tester.pump();
      final warning = find.textContaining('already there and is not empty');
      expect(warning, findsOneWidget);
      await tester.tap(find.text('Clone'));
      await tester.pump();
      await tester.pump();
      expect(write.calls, 0);
      expect(warning, findsOneWidget);

      await tester.enterText(name, 'tides-2');
      await tester.pump();
      await tester.pump();
      expect(warning, findsNothing);
    });
  });
}

final class _Picker implements FolderPicker {
  const _Picker(this.folder);
  final String folder;
  @override
  Future<String?> pickFolder(String title) async => folder;
}

final class _LockedRegistry extends _Registry {
  bool locked = true;
  final added = <String>[];

  @override
  Future<RepoLocation> add(String path) {
    if (locked) throw StateError('the list is locked');
    added.add(path);
    return super.add(path);
  }
}

final class _Registry implements RepositoryRegistry {
  @override
  Future<RepoLocation> add(String path) async =>
      const RepoLocation(RepoId('repo'), 'C:/repo', 'repo');
  @override
  Future<void> touchLastOpened(RepoId id) async {}
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} not faked');
}

final class _Validator implements RepositoryValidator {
  const _Validator();
  @override
  Future<String> validate(String path) async => path;
}

final class _CloneWrite implements GitWriteOperations {
  _CloneWrite(this.start);
  final Stream<GitProgress> Function() start;
  int calls = 0;
  AuthSpec? auth;
  String? destination;

  @override
  Stream<GitProgress> clone(String url, String destination, {AuthSpec? auth}) {
    calls++;
    this.auth = auth;
    this.destination = destination;
    return start();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} not faked');
}

final class _Profiles implements AuthProfileStore {
  _Profiles({this.locked = false, this.withKey = false});
  final bool locked;
  final bool withKey;

  @override
  Future<List<AuthProfile>> forHost(String host) async => [
    if (locked) throw StateError('locked'),
    const AuthProfile(
      id: 'profile',
      host: 'github.com',
      username: 'u',
      spec: AuthHttpsPat(username: 'u', token: 'secret'),
    ),
    if (withKey)
      const AuthProfile(
        id: 'key',
        host: 'github.com',
        username: 'u',
        spec: AuthSsh(privateKeyPath: '/keys/id'),
      ),
  ];

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} not faked');
}

final class _ActivityStore implements ActivityLogStore {
  @override
  Future<void> upsert(RunningOperation operation) async {}

  @override
  Future<List<RunningOperation>> recent({int limit = 50}) async => [];

  @override
  Future<void> clearCompleted() async {}
}
