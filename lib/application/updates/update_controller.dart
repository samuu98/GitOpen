import 'package:equatable/equatable.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:gitopen/application/error_sentence.dart';
import 'package:gitopen/application/updates/app_release.dart';

/// Finds, downloads, verifies and starts app updates.
abstract interface class AppUpdater {
  /// The latest release when newer than [currentVersion], else null.
  Future<AppRelease?> checkForUpdate(String currentVersion);

  /// The installer for this platform, or null.
  ReleaseAsset? installerAssetFor(AppRelease release);

  /// Downloads, verifies and installs [asset]. Returns once the app may quit;
  /// throws when it must stay open.
  Future<void> downloadAndInstall(
    ReleaseAsset asset, {
    void Function(double progress)? onProgress,
    void Function(UpdatePhase phase)? onPhase,
  });
}

enum UpdatePhase {
  idle,
  checking,
  downloading,
  verifying,
  installing,
  restarting,
  failed,
}

class UpdateState extends Equatable {
  const UpdateState({
    this.phase = UpdatePhase.idle,
    this.message,
    this.update,
    this.installer,
    this.progress = 0,
  });

  final UpdatePhase phase;
  final String? message;

  /// The newer release found by the last check.
  final AppRelease? update;

  /// Its installer, when the app can verify and install it itself.
  final ReleaseAsset? installer;

  /// Download progress, 0 to 1.
  final double progress;

  /// Whether an update is under way, from the download to the restart.
  bool get installing => switch (phase) {
    UpdatePhase.downloading ||
    UpdatePhase.verifying ||
    UpdatePhase.installing ||
    UpdatePhase.restarting => true,
    _ => false,
  };

  @override
  List<Object?> get props => [phase, message, update, installer, progress];
}

/// Owns the update flow for the life of the app, so closing Settings neither
/// stops it nor lets a second one start.
class UpdateController extends StateNotifier<UpdateState> {
  UpdateController({
    required AppUpdater updater,
    required Future<String> Function() currentVersion,
    required Future<void> Function() quit,
  }) : _updater = updater,
       _currentVersion = currentVersion,
       _quit = quit,
       super(const UpdateState());

  final AppUpdater _updater;
  final Future<String> Function() _currentVersion;
  final Future<void> Function() _quit;

  bool get _busy => state.installing || state.phase == UpdatePhase.checking;

  /// Looks for a newer release. A [quiet] check does not tell that it failed,
  /// and leaves what [reportFailedInstall] said on screen.
  Future<void> check({bool quiet = false}) async {
    if (_busy) return;
    bool keeps() => quiet && state.phase == UpdatePhase.failed;
    if (!keeps()) state = const UpdateState(phase: UpdatePhase.checking);
    try {
      final release = await _updater.checkForUpdate(await _currentVersion());
      final asset = release == null
          ? null
          : _updater.installerAssetFor(release);
      final verifiable = asset?.sha256 != null;
      if (!mounted) return;
      state = UpdateState(
        phase: keeps() ? UpdatePhase.failed : UpdatePhase.idle,
        update: release,
        installer: verifiable ? asset : null,
        message: keeps()
            ? state.message
            : release == null
            ? 'You are up to date.'
            : asset == null || verifiable
            ? 'Update available: v${release.version}'
            : 'Update available: v${release.version}. GitHub publishes no '
                  'checksum for it: install it from the release page.',
      );
    } on Object catch (e) {
      if (!mounted || keeps()) return;
      state = quiet
          ? const UpdateState()
          : UpdateState(
              phase: UpdatePhase.failed,
              message: 'Check failed: ${errorSentence(e)}',
            );
    }
  }

  Future<void> install() async {
    final asset = state.installer;
    if (_busy || asset == null) return;
    final update = state.update;
    void show(UpdatePhase phase, String message, {double progress = 0}) =>
        state = UpdateState(
          phase: phase,
          message: message,
          update: update,
          installer: asset,
          progress: progress,
        );

    final downloading = 'Downloading ${asset.name}…';
    show(UpdatePhase.downloading, downloading);
    try {
      await _updater.downloadAndInstall(
        asset,
        onProgress: (value) {
          final percent = (value * 100).floor() / 100;
          if (percent == state.progress) return;
          show(UpdatePhase.downloading, downloading, progress: percent);
        },
        onPhase: (phase) => show(
          phase,
          phase == UpdatePhase.verifying
              ? 'Verifying ${asset.name}…'
              : 'Installing ${asset.name}…',
        ),
      );
      show(
        UpdatePhase.restarting,
        'Restarting GitOpen to finish the update…',
      );
      await _quit();
    } on Object catch (e) {
      show(UpdatePhase.failed, 'Update failed: ${errorSentence(e)}');
    }
  }

  /// The app stays open for now, by the choice of the user or because of
  /// something to see. The update waits for its end, whenever that is.
  void finishLater() {
    if (state.phase != UpdatePhase.restarting) return;
    state = UpdateState(
      phase: UpdatePhase.restarting,
      message: 'The update finishes when you close GitOpen.',
      update: state.update,
      installer: state.installer,
    );
  }

  /// Shows why the installer started by the previous run did not finish.
  void reportFailedInstall(String reason) => state = UpdateState(
    phase: UpdatePhase.failed,
    message: reason,
    update: state.update,
    installer: state.installer,
  );
}
