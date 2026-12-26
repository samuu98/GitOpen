import 'dart:async';
import 'dart:ui';

import 'package:bitsdojo_window/bitsdojo_window.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/settings/app_settings.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/infrastructure/logging/app_logger.dart';
import 'package:gitopen/ui/auto_refresh/repo_auto_refresh_scope.dart';
import 'package:gitopen/ui/common/app_scroll_configuration.dart';
import 'package:gitopen/ui/common/author_avatar.dart';
import 'package:gitopen/ui/conflicts/conflict_draft.dart';
import 'package:gitopen/ui/operations/action_feedback.dart';
import 'package:gitopen/ui/shell/closing.dart';
import 'package:gitopen/ui/shell/shell.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';
import 'package:logger/logger.dart';

final Logger _log = appLog;

/// The Open Font License of the two bundled families, for the licence page.
Stream<LicenseEntry> bundledFontLicenses() async* {
  for (final (family, file) in [
    (AppTypography.family, 'Overpass-OFL.txt'),
    (AppTypography.monoFamily, 'OverpassMono-OFL.txt'),
  ]) {
    yield LicenseEntryWithLineBreaks(
      [family],
      await rootBundle.loadString('assets/fonts/$file'),
    );
  }
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  LicenseRegistry.addLicense(bundledFontLicenses);

  // Block until the file sink is open, otherwise the very first lines we
  // log (about repo rehydration) would race the file init.
  await appLogFileOutput.init();
  _log.i(
    'GitOpen starting — log file at '
    '${await appLogFileOutput.resolvePath()}',
  );

  // Global error capture — without this, a thrown exception during repo
  // load can take the app down with no visible stack trace.
  FlutterError.onError = (details) {
    _log.e('FlutterError', error: details.exception, stackTrace: details.stack);
    FlutterError.presentError(details);
  };
  PlatformDispatcher.instance.onError = (error, stack) {
    _log.e('PlatformDispatcher error', error: error, stackTrace: stack);
    return true;
  };

  final container = appContainer();

  // Records every app lifecycle transition to the log file. Diagnostic for the
  // "black, unclickable window after the app has been in the background"
  // freeze: if the log ends on a `resumed` line with no following `first frame
  // after resume` line, the engine stopped producing frames on restore (native
  // render/surface path) rather than Dart logic hanging. The listener registers
  // itself with WidgetsBinding, which retains it for the process lifetime, so
  // we don't need to hold the reference.
  AppLifecycleListener(
    onStateChange: (state) {
      _log.i('Lifecycle → $state');
      if (state == AppLifecycleState.resumed) {
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => _log.i('First frame after resume rendered'),
        );
      }
    },
    // The close button, the keyboard, the taskbar and an update all come here.
    onExitRequested: () async {
      if (!container.read(closingProvider.notifier).mayClose()) {
        return AppExitResponse.cancel;
      }
      await (keepConflictWork(container), keepSavedState(container)).wait;
      await appLogFileOutput.destroy();
      return AppExitResponse.exit;
    },
  );

  await _rehydrate(container);
  _subscribePersistence(container);
  subscribeRepoSwitch(container);

  await _loadSettings(container);
  unawaited(checkForUpdatesAtStartup(container));

  runApp(
    UncontrolledProviderScope(
      container: container,
      child: const GitOpenApp(),
    ),
  );

  unawaited(_reportFailedUpdate(container));

  doWhenWindowReady(() {
    const initialSize = Size(1400, 900);
    appWindow.minSize = const Size(800, 500);
    appWindow.size = initialSize;
    appWindow.alignment = Alignment.center;
    appWindow.title = 'GitOpen';
    appWindow.show();
  });
}

/// A read that fails says so at once: git answers the same a second time. What
/// goes over the network can still ask for another try, provider by provider.
@visibleForTesting
ProviderContainer appContainer({List<Override> overrides = const []}) =>
    ProviderContainer(overrides: overrides, retry: (_, _) => null);

Future<void> _rehydrate(ProviderContainer container) async {
  try {
    final manager = container.read(workspaceManagerProvider.notifier);
    await manager.loadAll();
    await container.read(repoOrganizerProvider.notifier).refresh();

    final persistence = container.read(workspacePersistenceProvider);
    final lastId = await persistence.getLastActiveRepoId();
    final workspaces = container.read(workspaceManagerProvider);
    final restored = workspaces
        .where((w) => w.location.id.value == lastId)
        .map((w) => w.location.id)
        .firstOrNull;
    container.read(activeWorkspaceIdProvider.notifier).state =
        restored ?? (workspaces.isEmpty ? null : workspaces.first.location.id);
  } on Object catch (e) {
    _log.w('Rehydration failed: $e');
  }
}

/// Writes what was typed in a conflict just before the window closes. The
/// window does not wait for a slow disk.
@visibleForTesting
Future<void> keepConflictWork(ProviderContainer container) async {
  try {
    await container
        .read(conflictDraftsProvider)
        .flush()
        .timeout(const Duration(seconds: 1));
  } on Object catch (e) {
    _log.w('Work on a conflict may not be kept: $e');
  }
}

/// Waits until the commit messages just typed, and everything written before
/// them, are in the database. Like [keepConflictWork], for a second at most.
@visibleForTesting
Future<void> keepSavedState(ProviderContainer container) async {
  try {
    await () async {
      await container.read(commitDraftsProvider.notifier).flush();
      // Answered after every write asked for before it.
      await container.read(activityLogRepositoryProvider).recent(limit: 1);
    }().timeout(const Duration(seconds: 1));
  } on Object catch (e) {
    _log.w('The last changes may not be kept: $e');
  }
}

/// Swaps the selected commit whenever the active workspace changes. Without
/// this the commit-details pane keeps showing the previous repo's selection
/// after switching. A repository that comes back is read again; the first time,
/// what opens it has just read it. Saves the commit message typed in the last
/// one.
@visibleForTesting
void subscribeRepoSwitch(ProviderContainer container) {
  final left = <RepoId?, CommitSha?>{};
  final shown = {container.read(activeWorkspaceIdProvider)};
  container.listen(activeWorkspaceIdProvider, (previous, next) {
    if (previous == next) return;
    final selected = container.read(selectedCommitShaProvider.notifier);
    left[previous] = selected.state;
    selected.state = left[next];
    unawaited(container.read(commitDraftsProvider.notifier).flush());
    if (shown.add(next)) return;
    for (final workspace in container.read(workspaceManagerProvider)) {
      if (workspace.location.id == next) {
        refreshReturned(container, workspace.location);
      }
    }
  });
}

void _subscribePersistence(ProviderContainer container) {
  container.listen<RepoId?>(activeWorkspaceIdProvider, (previous, next) async {
    final persistence = container.read(workspacePersistenceProvider);
    try {
      await persistence.saveLastActiveRepoId(next?.value);
    } on Object catch (e) {
      _log.w('Persist active repo failed: $e');
    }
  });
}

/// Waits for the saved settings, so the first frame and the startup update
/// check use the user's choices and not the defaults.
Future<void> _loadSettings(ProviderContainer container) async {
  try {
    await container.read(appSettingsProvider.notifier).loaded;
  } on Object catch (e) {
    _log.w('Settings not loaded: $e');
  }
}

/// Tells the user why the update started by the previous run did not finish.
Future<void> _reportFailedUpdate(ProviderContainer container) async {
  try {
    final reason = await container.read(updaterProvider).takeInstallFailure();
    if (reason == null) return;
    _log.w('Update failed: $reason');
    container
        .read(updateControllerProvider.notifier)
        .reportFailedInstall(reason);
    container
        .read(actionFeedbackProvider)
        .showActionFailure(reason, label: 'Update failed');
  } on Object catch (e) {
    _log.w('Update outcome not readable: $e');
  }
}

/// Looks for a newer release unless the user turned the check off. Settings
/// that cannot be read count as off. The Settings button and page show it.
@visibleForTesting
Future<void> checkForUpdatesAtStartup(ProviderContainer container) async {
  try {
    await container.read(appSettingsProvider.notifier).loaded;
    if (!container.read(appSettingsProvider).autoUpdateCheck) return;
    await container.read(updateControllerProvider.notifier).check(quiet: true);
    final newer = container.read(updateControllerProvider).update;
    if (newer != null) _log.i('Update available: ${newer.version}');
  } on Object catch (e) {
    _log.d('Startup update check failed (non-critical): $e');
  }
}

class GitOpenApp extends ConsumerWidget {
  const GitOpenApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = ref.watch(appSettingsProvider.select((s) => s.theme));
    final density = ref.watch(
      appSettingsProvider.select((s) => s.graphDensity),
    );
    final reduceMotion = ref.watch(
      appSettingsProvider.select((s) => s.reduceMotion),
    );
    final pictures = ref.watch(
      appSettingsProvider.select((s) => s.gravatarPictures),
    );
    final palette = theme == AppTheme.dark
        ? AppPalette.dark()
        : AppPalette.light();
    final brightness = theme == AppTheme.dark
        ? Brightness.dark
        : Brightness.light;
    final colorScheme =
        ColorScheme.fromSeed(
          seedColor: palette.accentCurrent,
          brightness: brightness,
        ).copyWith(
          primary: palette.accentCurrent,
          onPrimary: palette.onAccentCurrent,
          secondary: palette.accentRemote,
          onSecondary: palette.onAccentRemote,
          error: palette.accentErr,
          onError: palette.onAccentErr,
          surface: palette.bg2,
          onSurface: palette.fg0,
          outline: palette.borderStrong,
        );
    final spacing = const AppSpacing.desktop().copyWith(
      graph: switch (density) {
        GraphDensity.comfortable => GraphMetrics.comfortable,
        GraphDensity.compact => GraphMetrics.compact,
      },
    );
    const radii = AppRadii.desktop();
    const typography = AppTypography.desktop();
    const motion = AppMotion.standard();
    return MaterialApp(
      themeAnimationDuration:
          reduceMotion ||
              (MediaQuery.maybeDisableAnimationsOf(context) ?? false)
          ? Duration.zero
          : motion.normal,
      themeAnimationCurve: motion.curve,
      navigatorKey: ref.watch(windowNavigatorProvider),
      title: 'GitOpen',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        brightness: brightness,
        fontFamily: AppTypography.family,
        textTheme: AppTypography.spacing,
        colorScheme: colorScheme,
        scaffoldBackgroundColor: palette.bg1,
        splashFactory: InkSparkle.splashFactory,
        hoverColor: palette.bg3,
        focusColor: palette.accentRemote.withValues(alpha: 0.22),
        tooltipTheme: TooltipThemeData(
          waitDuration: motion.normal,
          showDuration: const Duration(seconds: 4),
          decoration: BoxDecoration(
            color: palette.bg5,
            borderRadius: radii.controlRadius,
            border: Border.all(color: palette.borderStrong),
          ),
          textStyle: typography.caption.copyWith(color: palette.fg0),
        ),
        scrollbarTheme: ScrollbarThemeData(
          thumbColor: WidgetStateProperty.resolveWith((states) {
            return states.contains(WidgetState.hovered)
                ? palette.fg2
                : palette.fg3.withValues(alpha: 0.65);
          }),
          trackColor: WidgetStateProperty.all(palette.bg2),
          radius: Radius.circular(radii.control),
          thickness: WidgetStateProperty.resolveWith((states) {
            return states.contains(WidgetState.hovered) ? 8 : 6;
          }),
        ),
        extensions: [palette, spacing, radii, typography, motion],
      ),
      builder: (context, child) {
        final media = MediaQuery.of(context);
        return MediaQuery(
          data: media.copyWith(
            disableAnimations: media.disableAnimations || reduceMotion,
          ),
          child: AuthorPictures(
            fromGravatar: pictures,
            child: AppScrollConfiguration(
              child: Stack(
                children: [
                  child ?? const SizedBox.shrink(),
                  const ClosingQuestion(),
                ],
              ),
            ),
          ),
        );
      },
      home: const Shell(),
    );
  }
}
