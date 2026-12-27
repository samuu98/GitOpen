import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/application/launcher/folder_picker.dart';
import 'package:gitopen/application/operations/activity_log_store.dart';
import 'package:gitopen/application/operations/operations_notifier.dart';
import 'package:gitopen/application/operations/running_operation.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/workspaces/repo_tree_node.dart';
import 'package:gitopen/application/workspaces/repo_tree_store.dart';
import 'package:gitopen/application/workspaces/repository_registry.dart';
import 'package:gitopen/application/workspaces/repository_validator.dart';
import 'package:gitopen/application/workspaces/workspace_manager.dart';
import 'package:gitopen/domain/repositories/folder.dart';
import 'package:gitopen/domain/repositories/folder_id.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/common/app_interactive_surface.dart';
import 'package:gitopen/ui/shell/repo_tree_popover.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import '../../_helpers/repository_validator.dart';

RepoNode _repo(String id) =>
    RepoNode(RepoLocation(RepoId(id), '/p/$id', id), 0);

/// In-memory store for widget tests; only the methods the popover exercises
/// during these tests do real work.
class _FakeTreeStore implements RepoTreeStore {
  _FakeTreeStore(this.folders, this.repos);
  final List<Folder> folders;
  final List<PlacedRepo> repos;
  final moves = <(String, int, String?)>[];

  @override
  Future<List<Folder>> loadFolders() async => List.of(folders);
  @override
  Future<List<PlacedRepo>> loadPlacedRepos() async => List.of(repos);

  @override
  Future<void> setCollapsed(FolderId id, {required bool collapsed}) async {
    final i = folders.indexWhere((f) => f.id == id);
    if (i >= 0) folders[i] = folders[i].copyWith(collapsed: collapsed);
  }

  @override
  Future<Folder> createFolder({required String name, FolderId? parentId}) =>
      throw UnimplementedError();
  @override
  Future<void> renameFolder(FolderId id, String name) async {}
  @override
  Future<void> removeFolder(FolderId id) async {}
  @override
  Future<void> moveRepo(
    RepoId id, {
    required int atIndex,
    FolderId? toParent,
  }) async => moves.add((id.value, atIndex, toParent?.value));
  @override
  Future<void> moveFolder(
    FolderId id, {
    required int atIndex,
    FolderId? toParent,
  }) async => moves.add((id.value, atIndex, toParent?.value));
}

/// Folder picker whose result the test completes manually, so the popover can
/// be dismissed *during* the pick (the exact timing that triggered the bug).
class _FakePicker implements FolderPicker {
  final Completer<String?> completer = Completer<String?>();
  @override
  Future<String?> pickFolder(String title) => completer.future;
}

/// Registry that records the paths it was asked to add.
class _RecordingRegistry implements RepositoryRegistry {
  final List<String> added = [];
  final List<RepoId> touched = [];
  @override
  Future<RepoLocation> add(String path) async {
    added.add(path);
    final name = path.split(RegExp(r'[\\/]')).last;
    return RepoLocation(RepoId('id-$path'), path, name);
  }

  @override
  Future<List<RepoLocation>> list() async => const [];
  @override
  Future<void> remove(RepoId id) async {}
  @override
  Future<void> touchLastOpened(RepoId id) async => touched.add(id);
}

/// Answers for a folder when the test completes it.
class _SlowValidator implements RepositoryValidator {
  final Map<String, Completer<String>> folders = {};
  @override
  Future<String> validate(String path) =>
      (folders[path] = Completer<String>()).future;
}

class _FakeLogStore implements ActivityLogStore {
  @override
  Future<void> clearCompleted() async {}

  @override
  Future<List<RunningOperation>> recent({int limit = 50}) async => const [];

  @override
  Future<void> upsert(RunningOperation op) async {}
}

Future<ProviderContainer> _pumpPopover(
  WidgetTester tester,
  _FakeTreeStore store,
) async {
  final container = ProviderContainer(
    overrides: [repoTreeStoreProvider.overrideWithValue(store)],
  );
  addTearDown(container.dispose);
  await container.read(repoOrganizerProvider.notifier).refresh();
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: ThemeData(extensions: [AppPalette.dark()]),
        home: Scaffold(body: RepoTreePopover(onDismiss: () {})),
      ),
    ),
  );
  return container;
}

void main() {
  group('flattenVisible', () {
    test('hides descendants of a collapsed folder', () {
      final collapsed = FolderNode(
        const Folder(
          id: FolderId('f'),
          name: 'Work',
          parentId: null,
          sortOrder: 0,
          collapsed: true,
        ),
        [_repo('r')],
      );
      final rows = flattenVisible([collapsed]);
      expect(rows, hasLength(1)); // folder only, child hidden
      expect((rows.single.node as FolderNode).folder.name, 'Work');
    });

    test('shows descendants of an expanded folder with depth', () {
      final expanded = FolderNode(
        const Folder(
          id: FolderId('f'),
          name: 'Work',
          parentId: null,
          sortOrder: 0,
          collapsed: false,
        ),
        [_repo('r')],
      );
      final rows = flattenVisible([expanded]);
      expect(rows, hasLength(2));
      expect(rows[0].depth, 0);
      expect(rows[1].depth, 1);
    });

    test('records parent and sibling index for each row', () {
      final tree = [
        _repo('a'),
        FolderNode(
          const Folder(
            id: FolderId('f'),
            name: 'Work',
            parentId: null,
            sortOrder: 1,
            collapsed: false,
          ),
          [_repo('b'), _repo('c')],
        ),
      ];
      final rows = flattenVisible(tree);
      expect(rows.map((r) => r.indexInParent), [0, 1, 0, 1]);
      expect(rows[0].parentId, isNull); // root repo a
      expect(rows[2].parentId, const FolderId('f')); // b inside Work
      expect(rows[3].indexInParent, 1); // c is second child
    });
  });

  group('RepoTreePopover', () {
    testWidgets('renders a folder and its repo', (tester) async {
      final store = _FakeTreeStore(
        [
          const Folder(
            id: FolderId('f'),
            name: 'Work',
            parentId: null,
            sortOrder: 0,
            collapsed: false,
          ),
        ],
        const [
          PlacedRepo(
            location: RepoLocation(RepoId('a'), '/tmp/a', 'alpha'),
            parentId: FolderId('f'),
            sortOrder: 0,
          ),
        ],
      );
      await _pumpPopover(tester, store);
      expect(find.text('Work'), findsOneWidget);
      expect(find.text('alpha'), findsOneWidget);
    });

    testWidgets('tapping a folder collapses it and hides the repo', (
      tester,
    ) async {
      final store = _FakeTreeStore(
        [
          const Folder(
            id: FolderId('f'),
            name: 'Work',
            parentId: null,
            sortOrder: 0,
            collapsed: false,
          ),
        ],
        const [
          PlacedRepo(
            location: RepoLocation(RepoId('a'), '/tmp/a', 'alpha'),
            parentId: FolderId('f'),
            sortOrder: 0,
          ),
        ],
      );
      await _pumpPopover(tester, store);
      expect(find.text('alpha'), findsOneWidget);
      await tester.tap(find.text('Work'));
      await tester.pumpAndSettle();
      expect(find.text('alpha'), findsNothing); // child hidden when collapsed
    });

    testWidgets('selecting a repository records it as recently opened', (
      tester,
    ) async {
      final registry = _RecordingRegistry();
      final store = _FakeTreeStore(
        [],
        const [
          PlacedRepo(
            location: RepoLocation(RepoId('a'), '/tmp/a', 'alpha'),
            parentId: null,
            sortOrder: 0,
          ),
        ],
      );
      final container = ProviderContainer(
        overrides: [
          repoTreeStoreProvider.overrideWithValue(store),
          workspaceManagerProvider.overrideWith(
            (ref) => WorkspaceManager(
              registry,
              const PassThroughRepositoryValidator(),
            ),
          ),
          operationsProvider.overrideWith(
            (ref) => OperationsNotifier(_FakeLogStore()),
          ),
        ],
      );
      addTearDown(container.dispose);
      await container.read(repoOrganizerProvider.notifier).refresh();
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: ThemeData(extensions: [AppPalette.dark()]),
            home: Scaffold(body: RepoTreePopover(onDismiss: () {})),
          ),
        ),
      );

      await tester.tap(find.text('alpha'));
      await tester.pumpAndSettle();

      expect(registry.added, ['/tmp/a']);
      expect(registry.touched, [const RepoId('id-/tmp/a')]);
      expect(container.read(operationsProvider).single.quiet, isTrue);
      expect(
        container.read(activeWorkspaceIdProvider),
        const RepoId('id-/tmp/a'),
      );
    });
  });

  group('open flows survive the popover being dismissed', () {
    testWidgets('Open repository still adds the repo after onDismiss', (
      tester,
    ) async {
      // Repro: onDismiss() hides the OverlayPortal (disposing the popover)
      // BEFORE the folder picker resolves. The continuation must not depend
      // on the disposed widget's `ref`, or the repo is silently never added.
      final picker = _FakePicker();
      final registry = _RecordingRegistry();
      final store = _FakeTreeStore([], []);
      final container = ProviderContainer(
        overrides: [
          repoTreeStoreProvider.overrideWithValue(store),
          folderPickerProvider.overrideWithValue(picker),
          workspaceManagerProvider.overrideWith(
            (ref) => WorkspaceManager(
              registry,
              const PassThroughRepositoryValidator(),
            ),
          ),
          operationsProvider.overrideWith(
            (ref) => OperationsNotifier(_FakeLogStore()),
          ),
        ],
      );
      addTearDown(container.dispose);
      await container.read(repoOrganizerProvider.notifier).refresh();

      var show = true;
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: ThemeData(extensions: [AppPalette.dark()]),
            home: Scaffold(
              body: StatefulBuilder(
                builder: (context, setState) => show
                    ? RepoTreePopover(
                        onDismiss: () => setState(() => show = false),
                      )
                    : const SizedBox.shrink(),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open repository…'));
      // _openRepo ran up to the await; onDismiss fired -> rebuild disposes it.
      await tester.pump();
      expect(find.byType(RepoTreePopover), findsNothing); // popover is gone
      // Now the picker resolves — the continuation must still add the repo.
      picker.completer.complete(r'C:\repos\demo');
      await tester.pumpAndSettle();

      expect(registry.added, contains(r'C:\repos\demo'));
      expect(container.read(operationsProvider).single.quiet, isTrue);
    });
  });

  testWidgets('a folder that answers late does not take over the window', (
    tester,
  ) async {
    final validator = _SlowValidator();
    final container = ProviderContainer(
      overrides: [
        repoTreeStoreProvider.overrideWithValue(
          _FakeTreeStore([], [
            for (final (index, name) in ['slow', 'quick'].indexed)
              PlacedRepo(
                location: RepoLocation(RepoId(name), '/p/$name', name),
                parentId: null,
                sortOrder: index,
              ),
          ]),
        ),
        workspaceManagerProvider.overrideWith(
          (ref) => WorkspaceManager(_RecordingRegistry(), validator),
        ),
        operationsProvider.overrideWith(
          (ref) => OperationsNotifier(_FakeLogStore()),
        ),
      ],
    );
    addTearDown(container.dispose);
    await container.read(repoOrganizerProvider.notifier).refresh();
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: ThemeData(extensions: [AppPalette.dark()]),
          home: Scaffold(body: RepoTreePopover(onDismiss: () {})),
        ),
      ),
    );
    Future<void> answer(String name) async {
      validator.folders['/p/$name']!.complete('/p/$name');
      await tester.pumpAndSettle();
    }

    RepoId? shown() => container.read(activeWorkspaceIdProvider);

    // Whichever answers first, the one asked for last is shown.
    await tester.tap(find.text('slow'));
    await tester.tap(find.text('quick'));
    await answer('slow');
    expect(shown(), isNull);
    await answer('quick');
    expect(shown(), const RepoId('id-/p/quick'));

    await tester.tap(find.text('slow'));
    container.read(activeWorkspaceIdProvider.notifier).state = const RepoId(
      'elsewhere',
    );
    await answer('slow');
    expect(shown(), const RepoId('elsewhere'));
  });

  testWidgets('the row that has the keys is marked, in view and read out', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final names = [for (var i = 10; i < 50; i++) 'repo-$i'];
    final container = ProviderContainer(
      overrides: [
        repoTreeStoreProvider.overrideWithValue(
          _FakeTreeStore([], [
            for (final (index, name) in names.indexed)
              PlacedRepo(
                location: RepoLocation(RepoId(name), '/p/$name', name),
                parentId: null,
                sortOrder: index,
              ),
          ]),
        ),
      ],
    );
    addTearDown(container.dispose);
    await container.read(repoOrganizerProvider.notifier).refresh();
    container.read(activeWorkspaceIdProvider.notifier).state = const RepoId(
      'repo-40',
    );
    final palette = AppPalette.dark();
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: ThemeData(extensions: [palette]),
          home: Scaffold(body: RepoTreePopover(onDismiss: () {})),
        ),
      ),
    );
    await tester.pumpAndSettle();

    void expectKeysOn(String name, {String words = ''}) {
      final row = find.ancestor(
        of: find.text(name),
        matching: find.byType(AppInteractiveSurface),
      );
      final box = tester.widget<AnimatedContainer>(
        find
            .descendant(of: row, matching: find.byType(AnimatedContainer))
            .first,
      );
      final border = (box.decoration! as BoxDecoration).border! as Border;
      expect(border.top.color, palette.interactionFocusRing, reason: name);
      final list = tester.getRect(find.byType(SingleChildScrollView));
      expect(list.contains(tester.getRect(row).topLeft), isTrue, reason: name);
      expect(
        tester.getRect(row).bottom,
        lessThanOrEqualTo(list.bottom),
        reason: name,
      );
      expect(
        tester.getSemantics(row),
        isSemantics(
          label: '$name$words, /p/$name',
          isButton: true,
          isFocusable: true,
          isFocused: true,
        ),
      );
    }

    expectKeysOn('repo-40', words: ', current repository');
    for (final next in [
      'repo-41',
      'repo-42',
      'repo-43',
      'repo-44',
      'repo-45',
    ]) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      expectKeysOn(next);
    }
    semantics.dispose();
  });

  testWidgets('Alt and the arrows do what dragging does', (tester) async {
    const top = FolderId('top');
    PlacedRepo placed(String id, {FolderId? parent, int at = 0}) => PlacedRepo(
      location: RepoLocation(RepoId(id), '/p/$id', id),
      parentId: parent,
      sortOrder: at,
    );
    final store = _FakeTreeStore(
      [
        const Folder(
          id: top,
          name: 'Work',
          parentId: null,
          sortOrder: 0,
          collapsed: false,
        ),
      ],
      [placed('inside', parent: top), placed('a', at: 1), placed('b', at: 2)],
    );
    await _pumpPopover(tester, store);
    await tester.pumpAndSettle();

    Future<void> move(String row, LogicalKeyboardKey key) async {
      Focus.of(tester.element(find.text(row))).requestFocus();
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyEvent(key);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await tester.pumpAndSettle();
    }

    await move('b', LogicalKeyboardKey.arrowUp);
    await move('a', LogicalKeyboardKey.arrowDown);
    await move('a', LogicalKeyboardKey.arrowRight);
    await move('inside', LogicalKeyboardKey.arrowLeft);
    // The first of the folder has nowhere further up to go.
    await move('inside', LogicalKeyboardKey.arrowUp);
    expect(store.moves, [
      ('b', 1, null),
      ('a', 2, null),
      ('a', 1 << 20, 'top'),
      ('inside', 1, null),
    ]);
  });
}
