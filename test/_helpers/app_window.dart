import 'dart:io';

// The app gets it through bitsdojo_window; only this fake names it directly.
// ignore: depend_on_referenced_packages
import 'package:bitsdojo_window_platform_interface/bitsdojo_window_platform_interface.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/application/auth/auth_profile.dart';
import 'package:gitopen/application/auth/auth_profile_store.dart';
import 'package:gitopen/application/github/github_api.dart';
import 'package:gitopen/application/launcher/repo_launcher.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/settings/app_settings.dart';
import 'package:gitopen/infrastructure/updates/github_release_updater.dart';
import 'package:gitopen/main.dart';
import 'package:gitopen/ui/common/line_icon.dart';
import 'package:gitopen/ui/common/skeleton.dart';
import 'package:gitopen/ui/common/skeleton_handoff.dart';

import 'in_memory_db.dart';
import 'screenshot.dart';

/// The real GitOpen window in a widget test: the production app root and git
/// providers over a real repository, with persistence, secure storage, GitHub
/// and the updater replaced by in-memory fakes, and the native window faked so
/// the real title bar renders.
class AppWindow {
  AppWindow._(this.tester, this.container);

  final WidgetTester tester;
  final ProviderContainer container;

  /// What the app asked the native window to do, by method name.
  List<String> get nativeCalls => _FakeWindow.calls;

  static Future<AppWindow> open(
    WidgetTester tester, {
    required Size size,
    required AppTheme theme,
    String? repoPath,
    GitHubApi? gitHub,
    AuthProfileStore? accounts,
    GitHubReleaseUpdater? updater,
    List<Override> overrides = const [],
  }) async {
    BitsdojoWindowPlatform.instance = _FakeWindowPlatform();
    _FakeWindow.calls.clear();
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final db = newInMemoryDb();
    final container = appContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        authProfileStoreProvider.overrideWithValue(accounts ?? _NoProfiles()),
        gitHubApiProvider.overrideWithValue(gitHub ?? _NoGitHub()),
        updaterProvider.overrideWithValue(updater ?? _NoUpdater()),
        appVersionProvider.overrideWith((ref) async => '1.14.1'),
        // Asking this computer goes on after the window is closed.
        availableEditorsProvider.overrideWith(
          (ref) async => const [
            EditorTarget(
              id: 'vscode',
              displayName: 'VS Code',
              executable: 'code',
            ),
          ],
        ),
        ...overrides,
      ],
    );
    subscribeRepoSwitch(container);
    final window = AppWindow._(tester, container);

    await tester.runAsync(() async {
      // Stored first: the notifier's own load would overwrite a set theme.
      await container.read(settingsRepositoryProvider).put('theme', theme.name);
      container.read(appSettingsProvider);
      while (container.read(appSettingsProvider).theme != theme) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      if (repoPath != null) {
        final workspace = await container
            .read(workspaceManagerProvider.notifier)
            .open(repoPath);
        await container.read(repoOrganizerProvider.notifier).refresh();
        container.read(activeWorkspaceIdProvider.notifier).state =
            workspace.location.id;
      }
    });
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const GitOpenApp(),
      ),
    );
    return window;
  }

  /// Lets real git processes finish until [finder] is on screen and no
  /// loading indicator is left, then lets animations complete. A [brief]
  /// thing, such as a toast, can go before the loading ends: seeing it is
  /// enough.
  Future<void> waitFor(Finder finder, {bool brief = false}) async {
    final watch = Stopwatch()..start();
    var quiet = 0;
    while (quiet < 20) {
      if (watch.elapsed > const Duration(seconds: 90)) {
        throw TestFailure(
          'Timed out waiting for $finder '
          '(found ${finder.evaluate().length}, '
          'loading: ${_loading.evaluate().length})',
        );
      }
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await tester.pump(const Duration(milliseconds: 20));
      final seen = finder.evaluate().isNotEmpty;
      if (brief && seen) break;
      final ready = seen && _loading.evaluate().isEmpty;
      quiet = ready ? quiet + 1 : 0;
    }
    await tester.pump(const Duration(milliseconds: 600));
  }

  static final Finder _loading = find.byWidgetPredicate(
    (w) =>
        w is ProgressIndicator && w.value == null ||
        w is SkeletonList ||
        w is SkeletonHandoff && w.child == null,
  );

  Future<void> tap(Finder finder, {int buttons = kPrimaryButton}) async {
    await waitFor(finder);
    await tester.tap(finder.first, buttons: buttons);
    await settle();
  }

  /// Lets what was just done show: its animations start with the first frame.
  Future<void> settle() async {
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
  }

  Future<void> press(
    LogicalKeyboardKey key, {
    bool control = false,
    bool shift = false,
  }) async {
    if (control) await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(key);
    if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    if (control) await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await settle();
  }

  /// Whether the focus is on the item of the rail with this [icon].
  bool hasFocus(LineIcons icon) =>
      FocusManager.instance.primaryFocus?.debugLabel == 'rail ${icon.name}';

  Future<void> rightClick(Finder finder) =>
      tap(finder, buttons: kSecondaryButton);

  /// Does what the Windows engine does and the test engine does not: text
  /// with no family draws in Segoe UI (not as boxes, and logged, because
  /// every text should name a bundled font), and symbols such as
  /// ✓ and ⌘ fall back to Segoe UI Symbol. Also moves the demo repository to
  /// D:\work, so that no picture shows a real folder. Call right before a
  /// capture.
  Future<void> applySystemFonts() async {
    for (final paragraph
        in tester.allRenderObjects.whereType<RenderParagraph>()) {
      paragraph.text = _systemFonts(paragraph.text, root: true);
    }
    await tester.pump();
  }

  static final RegExp _demoFolder = RegExp(
    r'[A-Za-z]:[^\n]*?gitopen_demo\w*[\\/]',
  );

  static InlineSpan _systemFonts(InlineSpan span, {bool root = false}) {
    if (span is! TextSpan) return span;
    var style = span.style;
    if (root && style?.fontFamily == null) {
      debugPrint('FONTLESS ${span.toPlainText()}');
      style = (style ?? const TextStyle()).copyWith(fontFamily: 'Segoe UI');
    }
    if (style?.fontFamily != null) {
      style = style!.copyWith(fontFamilyFallback: ['Segoe UI Symbol']);
    }
    return TextSpan(
      text: span.text?.replaceAll(_demoFolder, r'D:\work\'),
      style: style,
      recognizer: span.recognizer,
      semanticsLabel: span.semanticsLabel,
      children: span.children?.map(_systemFonts).toList(),
    );
  }

  Future<void> close() async {
    await tester.pumpWidget(const SizedBox.shrink());
    container.dispose();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
    await tester.pump(const Duration(seconds: 30));
  }
}

/// Deletes [folder] once the watcher and the git processes of a window that
/// was closed let go of it.
Future<void> deleteWhenFree(Directory folder) async {
  for (var left = 50; ; left--) {
    try {
      return folder.deleteSync(recursive: true);
    } on FileSystemException {
      if (left == 0) rethrow;
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }
}

/// Real Windows fonts under the family names the app asks for.
const _windowsFonts = {
  'Segoe UI': ['segoeui.ttf', 'segoeuib.ttf', 'seguisb.ttf', 'segoeuii.ttf'],
  'Consolas': ['consola.ttf', 'consolab.ttf'],
  'Segoe UI Symbol': ['seguisym.ttf'],
};

bool get windowFontsAvailable => _windowsFonts.values
    .expand((files) => files)
    .every((file) => File('C:/Windows/Fonts/$file').existsSync());

Future<void> loadWindowFonts() async {
  await loadAppFonts();
  if (!windowFontsAvailable) return;
  for (final MapEntry(key: family, value: files) in _windowsFonts.entries) {
    final loader = FontLoader(family);
    for (final file in files) {
      final bytes = File('C:/Windows/Fonts/$file').readAsBytesSync();
      loader.addFont(Future.value(ByteData.view(bytes.buffer)));
    }
    await loader.load();
  }
}

class _NoProfiles implements AuthProfileStore {
  @override
  Future<List<AuthProfile>> list() async => const [];

  @override
  Future<AuthProfile?> get(String id) async => null;

  @override
  Future<List<AuthProfile>> forHost(String host) async => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('Screenshots never write credentials');
}

class _NoGitHub implements GitHubApi {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('Screenshots never call GitHub');
}

class _NoUpdater implements GitHubReleaseUpdater {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('Screenshots never check for updates');
}

class _FakeWindowPlatform extends BitsdojoWindowPlatform {
  @override
  DesktopWindow get appWindow => _FakeWindow();
}

class _FakeWindow implements DesktopWindow {
  static final List<String> calls = [];

  @override
  double get scaleFactor => 1;

  @override
  double get titleBarHeight => 38;

  @override
  Size get titleBarButtonSize => const Size(46, 32);

  @override
  double get borderSize => 0;

  @override
  bool get isMaximized => false;

  @override
  void startDragging() => calls.add('startDragging');

  @override
  void minimize() => calls.add('minimize');

  @override
  void maximizeOrRestore() => calls.add('maximizeOrRestore');

  @override
  void close() => calls.add('close');

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}
