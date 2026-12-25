import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git_identity/git_identity.dart';
import 'package:gitopen/application/settings/app_settings.dart';
import 'package:gitopen/application/settings/app_settings_notifier.dart';
import 'package:gitopen/infrastructure/persistence/settings_repository.dart';
import '../../_helpers/in_memory_db.dart';

void main() {
  group('AppTheme / DefaultPullStrategy enums', () {
    test('AppTheme has dark and light variants', () {
      expect(AppTheme.values, [AppTheme.dark, AppTheme.light]);
    });

    test('DefaultPullStrategy covers ffOnly, merge, rebase', () {
      expect(DefaultPullStrategy.values, [
        DefaultPullStrategy.ffOnly,
        DefaultPullStrategy.merge,
        DefaultPullStrategy.rebase,
      ]);
    });
  });

  group('AppSettingsState value object', () {
    test('applies all documented defaults', () {
      const state = AppSettingsState();
      expect(state.theme, AppTheme.dark);
      expect(state.externalEditorPath, isNull);
      expect(state.defaultPullStrategy, DefaultPullStrategy.merge);
      expect(state.commitSignoffDefault, isFalse);
      expect(state.gpgSignByDefault, isFalse);
      expect(state.fontSize, 12);
      expect(state.fontFamily, isNull);
      expect(state.githubClientId, isNull);
      expect(state.autoUpdateCheck, isTrue);
      expect(state.autoRefresh, isTrue);
      expect(state.confirmPushPull, isTrue);
      expect(state.fileListsAsTree, isFalse);
      expect(state.keybindings, isEmpty);
      expect(state.gitIdentities, isEmpty);
      expect(state.authRepoBindings, isEmpty);
    });

    test('copyWith overrides only provided fields', () {
      const state = AppSettingsState();
      final updated = state.copyWith(
        theme: AppTheme.light,
        defaultPullStrategy: DefaultPullStrategy.rebase,
        commitSignoffDefault: true,
        gpgSignByDefault: true,
        fontSize: 16,
        autoUpdateCheck: false,
      );
      expect(updated.theme, AppTheme.light);
      expect(updated.defaultPullStrategy, DefaultPullStrategy.rebase);
      expect(updated.commitSignoffDefault, isTrue);
      expect(updated.gpgSignByDefault, isTrue);
      expect(updated.fontSize, 16);
      expect(updated.autoUpdateCheck, isFalse);
      // Untouched fields retain their prior values.
      expect(updated.externalEditorPath, isNull);
      expect(updated.fontFamily, isNull);
      expect(updated.keybindings, isEmpty);
    });

    test('fileListsAsTree defaults to false and copyWith overrides it', () {
      const state = AppSettingsState();
      expect(state.fileListsAsTree, isFalse);
      expect(state.copyWith(fileListsAsTree: true).fileListsAsTree, isTrue);
      // Untouched by unrelated copyWith calls.
      expect(state.copyWith(fontSize: 14).fileListsAsTree, isFalse);
    });

    test('copyWith with no arguments is equal by value', () {
      const state = AppSettingsState(fontSize: 14, fontFamily: 'JetBrains');
      expect(state.copyWith(), equals(state));
    });

    test('copyWith null arguments keep existing values (?? semantics)', () {
      const state = AppSettingsState(
        externalEditorPath: '/usr/bin/code',
        githubClientId: 'client-123',
      );
      final copy = state.copyWith();
      expect(copy.externalEditorPath, '/usr/bin/code');
      expect(copy.githubClientId, 'client-123');
    });

    test('copyWith updates collection-valued fields', () {
      const state = AppSettingsState();
      const identity = GitIdentity(
        label: 'Work',
        name: 'Ada',
        email: 'ada@work.dev',
      );
      final updated = state.copyWith(
        gitIdentities: const [identity],
        authRepoBindings: const {'repo-1': 'profile-1'},
        keybindings: {
          'commit': LogicalKeySet(LogicalKeyboardKey.controlLeft),
        },
      );
      expect(updated.gitIdentities, const [identity]);
      expect(updated.authRepoBindings, {'repo-1': 'profile-1'});
      expect(updated.keybindings.containsKey('commit'), isTrue);
    });

    test('value equality holds for identical states', () {
      const a = AppSettingsState(theme: AppTheme.light, fontSize: 13);
      const b = AppSettingsState(theme: AppTheme.light, fontSize: 13);
      expect(a, equals(b));
      expect(a.hashCode, b.hashCode);
    });

    test('differs when any tracked field differs', () {
      const base = AppSettingsState();
      expect(base, isNot(const AppSettingsState(theme: AppTheme.light)));
      expect(base, isNot(const AppSettingsState(fontSize: 99)));
      expect(
        base,
        isNot(const AppSettingsState(commitSignoffDefault: true)),
      );
      expect(
        base,
        isNot(const AppSettingsState(gpgSignByDefault: true)),
      );
    });

    test('props enumerates all twenty-one fields', () {
      const state = AppSettingsState();
      expect(state.props, hasLength(21));
    });

    test('pinnedBranches defaults empty and copyWith overrides it', () {
      const state = AppSettingsState();
      expect(state.pinnedBranches, isEmpty);
      final updated = state.copyWith(
        pinnedBranches: const {
          'repo-1': ['refs/heads/main'],
        },
      );
      expect(updated.pinnedBranches['repo-1'], ['refs/heads/main']);
    });
  });

  test('default state is dark theme + merge strategy', () async {
    final db = newInMemoryDb();
    final notifier = AppSettingsNotifier(SettingsRepository(db));
    await notifier.loaded;
    expect(notifier.state.theme, AppTheme.dark);
    expect(notifier.state.defaultPullStrategy, DefaultPullStrategy.merge);
    expect(notifier.state.commitSignoffDefault, isFalse);
    expect(notifier.state.gpgSignByDefault, isFalse);
    await db.close();
  });

  test('graph density and reduced motion persist and re-load', () async {
    final db = newInMemoryDb();
    final notifier = AppSettingsNotifier(SettingsRepository(db));
    await notifier.loaded;
    expect(notifier.state.graphDensity, GraphDensity.comfortable);
    expect(notifier.state.reduceMotion, isFalse);
    await notifier.setGraphDensity(GraphDensity.compact);
    await notifier.setReduceMotion(true);

    final reloaded = AppSettingsNotifier(SettingsRepository(db));
    await reloaded.loaded;
    expect(reloaded.state.graphDensity, GraphDensity.compact);
    expect(reloaded.state.reduceMotion, isTrue);
    await db.close();
  });

  test('setGpgSignByDefault persists and re-loads', () async {
    final db = newInMemoryDb();
    final notifier = AppSettingsNotifier(SettingsRepository(db));
    await notifier.loaded;
    await notifier.setGpgSignByDefault(true);
    expect(notifier.state.gpgSignByDefault, isTrue);
    // New notifier on same DB hydrates the saved value.
    final fresh = AppSettingsNotifier(SettingsRepository(db));
    await fresh.loaded;
    expect(fresh.state.gpgSignByDefault, isTrue);
    await db.close();
  });

  test('setConfirmPushPull defaults true, persists and re-loads', () async {
    final db = newInMemoryDb();
    final notifier = AppSettingsNotifier(SettingsRepository(db));
    await notifier.loaded;
    expect(notifier.state.confirmPushPull, isTrue);
    await notifier.setConfirmPushPull(false);
    expect(notifier.state.confirmPushPull, isFalse);
    // New notifier on same DB hydrates the saved value.
    final fresh = AppSettingsNotifier(SettingsRepository(db));
    await fresh.loaded;
    expect(fresh.state.confirmPushPull, isFalse);
    await db.close();
  });

  test('pictures from Gravatar are on until turned off for good', () async {
    final db = newInMemoryDb();
    final notifier = AppSettingsNotifier(SettingsRepository(db));
    await notifier.loaded;
    expect(notifier.state.gravatarPictures, isTrue);
    await notifier.setGravatarPictures(false);
    expect(notifier.state.gravatarPictures, isFalse);

    final reloaded = AppSettingsNotifier(SettingsRepository(db));
    await reloaded.loaded;
    expect(reloaded.state.gravatarPictures, isFalse);
    await db.close();
  });

  test('setTheme persists and re-loads', () async {
    final db = newInMemoryDb();
    final notifier = AppSettingsNotifier(SettingsRepository(db));
    await notifier.loaded;
    await notifier.setTheme(AppTheme.light);
    expect(notifier.state.theme, AppTheme.light);
    // New notifier on same DB hydrates the saved value
    final fresh = AppSettingsNotifier(SettingsRepository(db));
    await fresh.loaded;
    expect(fresh.state.theme, AppTheme.light);
    await db.close();
  });

  test('clearing a value takes effect at once', () async {
    final db = newInMemoryDb();
    final notifier = AppSettingsNotifier(SettingsRepository(db));
    await notifier.loaded;
    await notifier.setExternalEditorPath(r'C:\code.exe');
    await notifier.setGithubClientId('client');
    await notifier.setFontFamily('Fira Code');
    // Changing something else keeps them.
    await notifier.setFontSize(14);
    expect(notifier.state.externalEditorPath, r'C:\code.exe');
    expect(notifier.state.githubClientId, 'client');
    expect(notifier.state.fontFamily, 'Fira Code');

    await notifier.setExternalEditorPath(null);
    await notifier.setGithubClientId(null);
    await notifier.setFontFamily(null);
    expect(notifier.state.externalEditorPath, isNull);
    expect(notifier.state.githubClientId, isNull);
    expect(notifier.state.fontFamily, isNull);
    await db.close();
  });

  test('setFileListsAsTree persists and re-loads', () async {
    final db = newInMemoryDb();
    final notifier = AppSettingsNotifier(SettingsRepository(db));
    await notifier.loaded;
    expect(notifier.state.fileListsAsTree, isFalse);
    await notifier.setFileListsAsTree(true);
    expect(notifier.state.fileListsAsTree, isTrue);
    // New notifier on same DB hydrates the saved value.
    final fresh = AppSettingsNotifier(SettingsRepository(db));
    await fresh.loaded;
    expect(fresh.state.fileListsAsTree, isTrue);
    await db.close();
  });

  test('setKeybinding stores key combo and round-trips', () async {
    final db = newInMemoryDb();
    final notifier = AppSettingsNotifier(SettingsRepository(db));
    await notifier.loaded;
    final combo = LogicalKeySet(
      LogicalKeyboardKey.controlLeft,
      LogicalKeyboardKey.keyS,
    );
    await notifier.setKeybinding('commit', combo);
    final fresh = AppSettingsNotifier(SettingsRepository(db));
    await fresh.loaded;
    expect(fresh.state.keybindings['commit'], combo);
    await db.close();
  });

  group('shortcuts saved by an older version', () {
    LogicalKeySet ctrl(LogicalKeyboardKey key) =>
        LogicalKeySet(LogicalKeyboardKey.controlLeft, key);

    /// The settings after a start with [saved] in the database.
    Future<Map<String, LogicalKeySet>> startedWith(
      Map<String, LogicalKeySet> saved,
    ) async {
      final db = newInMemoryDb();
      addTearDown(db.close);
      await SettingsRepository(db).put('keybindings', {
        for (final MapEntry(:key, :value) in saved.entries)
          key: [for (final k in value.keys) k.keyId],
      });
      final notifier = AppSettingsNotifier(SettingsRepository(db));
      await notifier.loaded;
      return notifier.state.keybindings;
    }

    test('keep working, and the new actions get theirs', () async {
      final bindings = await startedWith({
        'fetch': ctrl(LogicalKeyboardKey.keyG),
      });
      expect(bindings['fetch'], ctrl(LogicalKeyboardKey.keyG));
      expect(bindings['searchCommits'], ctrl(LogicalKeyboardKey.keyF));
      expect(bindings['toggleBranches'], ctrl(LogicalKeyboardKey.keyB));
      expect(bindings['viewHistory'], ctrl(LogicalKeyboardKey.digit1));
    });

    test('win over a new default with the same keys', () async {
      final bindings = await startedWith({
        // The right key counts as the left one.
        'fetch': LogicalKeySet(
          LogicalKeyboardKey.controlRight,
          LogicalKeyboardKey.keyF,
        ),
      });
      expect(bindings['fetch'], isNotNull);
      expect(bindings.containsKey('searchCommits'), isFalse);
      expect(bindings['toggleBranches'], isNotNull);
    });

    test('give way when they would take a plain key from typing', () async {
      final bindings = await startedWith({
        'fetch': LogicalKeySet(LogicalKeyboardKey.keyG),
        'refresh': LogicalKeySet(
          LogicalKeyboardKey.shiftLeft,
          LogicalKeyboardKey.keyR,
        ),
        'undo': LogicalKeySet(LogicalKeyboardKey.delete),
        'redo': LogicalKeySet(LogicalKeyboardKey.f7),
        'commandPalette': LogicalKeySet(
          LogicalKeyboardKey.altRight,
          LogicalKeyboardKey.keyP,
        ),
      });
      expect(bindings['fetch'], LogicalKeySet(LogicalKeyboardKey.f5));
      expect(bindings['refresh'], ctrl(LogicalKeyboardKey.keyR));
      expect(bindings['undo'], ctrl(LogicalKeyboardKey.keyZ));
      expect(bindings['redo'], LogicalKeySet(LogicalKeyboardKey.f7));
      expect(
        bindings['commandPalette']!.keys,
        contains(LogicalKeyboardKey.altRight),
      );
    });
  });

  test('a combination given to an action is taken from the other', () async {
    final db = newInMemoryDb();
    final notifier = AppSettingsNotifier(SettingsRepository(db));
    await notifier.loaded;
    final keys = notifier.state.keybindings['searchCommits']!;
    await notifier.setKeybinding('fetch', keys);
    expect(notifier.state.keybindings['fetch'], keys);
    expect(notifier.state.keybindings.containsKey('searchCommits'), isFalse);

    final fresh = AppSettingsNotifier(SettingsRepository(db));
    await fresh.loaded;
    expect(fresh.state.keybindings['fetch'], keys);
    expect(fresh.state.keybindings.containsKey('searchCommits'), isFalse);
    await db.close();
  });

  test('the pin of the branch drawer survives a restart', () async {
    final db = newInMemoryDb();
    final notifier = AppSettingsNotifier(SettingsRepository(db));
    await notifier.loaded;
    expect(notifier.state.branchDrawerPinned, isFalse);
    await notifier.toggleBranchDrawerPin();
    final fresh = AppSettingsNotifier(SettingsRepository(db));
    await fresh.loaded;
    expect(fresh.state.branchDrawerPinned, isTrue);
    await db.close();
  });

  test('the height of the opened commit survives a restart', () async {
    final db = newInMemoryDb();
    final notifier = AppSettingsNotifier(SettingsRepository(db));
    await notifier.loaded;
    expect(notifier.state.openedCommitHeight, 320);
    await notifier.setOpenedCommitHeight(412.5);
    final fresh = AppSettingsNotifier(SettingsRepository(db));
    await fresh.loaded;
    expect(fresh.state.openedCommitHeight, 412.5);
    await db.close();
  });

  test('togglePinnedBranch pins, persists, and unpins', () async {
    final db = newInMemoryDb();
    final notifier = AppSettingsNotifier(SettingsRepository(db));
    await notifier.loaded;
    await notifier.togglePinnedBranch('repo-1', 'refs/heads/main');
    expect(notifier.state.pinnedBranches['repo-1'], ['refs/heads/main']);
    // Persisted across a fresh notifier on the same DB.
    final fresh = AppSettingsNotifier(SettingsRepository(db));
    await fresh.loaded;
    expect(fresh.state.pinnedBranches['repo-1'], ['refs/heads/main']);
    // Toggling the same branch again unpins it and drops the empty repo key.
    await fresh.togglePinnedBranch('repo-1', 'refs/heads/main');
    expect(fresh.state.pinnedBranches.containsKey('repo-1'), isFalse);
    await db.close();
  });
}
