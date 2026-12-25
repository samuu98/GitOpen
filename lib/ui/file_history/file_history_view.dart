import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show clampDouble;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/diff/image_preview.dart';
import 'package:gitopen/application/error_sentence.dart';
import 'package:gitopen/application/file_history/file_history_reader.dart';
import 'package:gitopen/application/file_history/version_contents.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/files/file_content.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/bottom_panel/changed_files.dart';
import 'package:gitopen/ui/common/app_empty_state.dart';
import 'package:gitopen/ui/common/app_icon_button.dart';
import 'package:gitopen/ui/common/app_panel_state.dart';
import 'package:gitopen/ui/common/skeleton_handoff.dart';
import 'package:gitopen/ui/dialogs/confirm_dialog.dart';
import 'package:gitopen/ui/file_history/blame_pane.dart';
import 'package:gitopen/ui/file_history/code_stage.dart';
import 'package:gitopen/ui/file_history/compare_pane.dart';
import 'package:gitopen/ui/file_history/file_history_navigation.dart';
import 'package:gitopen/ui/file_history/file_history_providers.dart';
import 'package:gitopen/ui/file_history/moment_panel.dart';
import 'package:gitopen/ui/file_history/version_ruler.dart';
import 'package:gitopen/ui/git/git_actions_controller.dart';
import 'package:gitopen/ui/git/restore_point_prompt.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

/// The history of a file as time: its code, turning from one version into the
/// next under a cursor.
class FileHistoryView extends ConsumerStatefulWidget {
  const FileHistoryView({required this.request, super.key});
  final FileHistoryRequest request;

  @override
  ConsumerState<FileHistoryView> createState() => _FileHistoryViewState();
}

class _FileHistoryViewState extends ConsumerState<FileHistoryView> {
  /// Of the ruler.
  final FocusNode _focus = FocusNode(debugLabel: 'versions');

  /// The commit whose files are listed, once a version was looked at.
  late CommitSha? _commit = widget.request.at;
  late final ValueNotifier<String?> _path = ValueNotifier(widget.request.path);

  /// The files list needs this much, or the code gets too narrow.
  static const _widthWithFiles = 1080.0;
  static const _filesWidth = 262.0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  @override
  void didUpdateWidget(FileHistoryView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.request == widget.request) return;
    _commit = widget.request.at;
    _path.value = widget.request.path;
  }

  @override
  void dispose() {
    _focus.dispose();
    _path.dispose();
    super.dispose();
  }

  void _back() => closeFileHistory(ref);

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final request = widget.request;
    final key = (
      repo: request.repo,
      path: request.path,
      at: request.at,
      committedPath: request.committedPath,
    );
    final provider = fileHistoryProvider(key);
    final history = ref.watch(provider);
    Widget? bodyFor(double inset) => history.when(
      skipLoadingOnReload: true,
      loading: () => null,
      error: (e, _) => _Unframed(
        path: request.path,
        onBack: _back,
        focusNode: _focus,
        inset: inset,
        child: AppErrorState(
          message: 'Could not load the history of this file',
          detail: '$e',
          onRetry: () => ref.invalidate(provider),
        ),
      ),
      data: (history) => history.versions.isEmpty
          ? _Unframed(
              path: request.path,
              onBack: _back,
              focusNode: _focus,
              inset: inset,
              child: const AppEmptyState(
                icon: Icons.history,
                title: 'No versions yet',
                message:
                    'No commit holds this file. '
                    'Its first commit is its first version.',
              ),
            )
          : _Moments(
              key: ValueKey(key),
              repo: request.repo,
              history: history,
              at: request.at,
              focusNode: _focus,
              inset: inset,
              onBack: _back,
              onRest: (version) {
                if (!mounted) return;
                setState(() => _commit = version.sha);
                _path.value = version.path;
              },
            ),
    );
    return ColoredBox(
      color: palette.bg1,
      child: LayoutBuilder(
        builder: (context, room) {
          final inset = room.maxWidth >= _widthWithFiles ? _filesWidth : 0.0;
          return Stack(
            fit: StackFit.expand,
            children: [
              SkeletonHandoff(
                skeleton: _Unframed(
                  path: request.path,
                  onBack: _back,
                  inset: inset,
                  child: const AppLoadingState.detail(),
                ),
                child: bodyFor(inset),
              ),
              // Not inside the body: it stays, with its focus, while the
              // history of another of its files is loaded.
              if (inset > 0)
                Positioned(
                  left: 0,
                  top: 0,
                  width: inset,
                  bottom: VersionRuler.heightOf(context) + 1,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: palette.bg2,
                      border: Border(right: BorderSide(color: palette.border)),
                    ),
                    child: _files(),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  Widget _files() {
    final repo = widget.request.repo;
    final commit = _commit;
    final provider = commit == null
        ? null
        : commitFilesProvider((repo: repo, sha: commit));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _PaneTitle('Files in this commit'),
        Expanded(
          child: provider == null
              ? const SizedBox.shrink()
              : ref
                    .watch(provider)
                    .when(
                      loading: () => const SizedBox.shrink(),
                      error: (e, _) => AppErrorState(
                        message: 'Could not load the files',
                        detail: '$e',
                        onRetry: () => ref.invalidate(provider),
                      ),
                      data: (files) => files.isEmpty
                          ? const SizedBox.shrink()
                          : ChangedFiles(
                              files: files,
                              current: _path,
                              onChoose: (path) {
                                if (path == _path.value) return;
                                openFileHistory(ref, repo, path, at: commit);
                              },
                            ),
                    ),
        ),
      ],
    );
  }
}

class _Line extends StatelessWidget {
  const _Line({required this.color});
  final Color color;

  @override
  Widget build(BuildContext context) =>
      SizedBox(width: 1, child: ColoredBox(color: color));
}

/// The bar at the top of a pane.
class _PaneBar extends StatelessWidget {
  const _PaneBar({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return Container(
      constraints: const BoxConstraints(minHeight: 36),
      alignment: Alignment.centerLeft,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
      decoration: BoxDecoration(
        color: palette.bg2,
        border: Border(bottom: BorderSide(color: palette.border)),
      ),
      child: child,
    );
  }
}

class _PaneTitle extends StatelessWidget {
  const _PaneTitle(this.title);
  final String title;

  @override
  Widget build(BuildContext context) => _PaneBar(
    child: Text(
      title,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: AppTypography.of(context).meta.copyWith(
        color: AppPalette.of(context).fg2,
        fontWeight: FontWeight.w600,
        fontVariations: const [FontVariation('wght', 600)],
      ),
    ),
  );
}

/// The bar over the code: the way back, the name of the file and [trailing].
class _FileBar extends StatelessWidget {
  const _FileBar({
    required this.path,
    required this.onBack,
    this.trailing,
  });
  final String path;
  final VoidCallback onBack;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => _PaneBar(
    child: Row(
      children: [
        AppIconButton(
          icon: Icons.arrow_back,
          tooltip: 'Back (Esc)',
          onPressed: onBack,
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Tooltip(
            message: path,
            child: Text(
              path,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTypography.of(
                context,
              ).bodyStrong.copyWith(color: AppPalette.of(context).fg0),
            ),
          ),
        ),
        ?trailing,
      ],
    ),
  );
}

/// A file without versions to show: [child] says why. Esc still goes back.
class _Unframed extends StatelessWidget {
  const _Unframed({
    required this.path,
    required this.onBack,
    required this.child,
    required this.inset,
    this.focusNode,
  });
  final String path;
  final VoidCallback onBack;
  final Widget child;

  /// Room for the list of files.
  final double inset;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) => Focus(
    focusNode: focusNode,
    autofocus: true,
    includeSemantics: false,
    onKeyEvent: (_, event) {
      if (event is! KeyDownEvent ||
          event.logicalKey != LogicalKeyboardKey.escape) {
        return KeyEventResult.ignored;
      }
      onBack();
      return KeyEventResult.handled;
    },
    child: Padding(
      padding: EdgeInsets.only(left: inset),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _FileBar(path: path, onBack: onBack),
          Expanded(child: child),
        ],
      ),
    ),
  );
}

/// The code, the moment and the ruler of a file with at least one version.
class _Moments extends ConsumerStatefulWidget {
  const _Moments({
    required this.repo,
    required this.history,
    required this.at,
    required this.focusNode,
    required this.inset,
    required this.onBack,
    required this.onRest,
    super.key,
  });
  final RepoLocation repo;
  final FileHistory history;

  /// The commit it was opened at.
  final CommitSha? at;
  final FocusNode focusNode;

  /// Room for the list of files, above the ruler.
  final double inset;
  final VoidCallback onBack;

  /// Told the version the cursor stopped on.
  final ValueChanged<FileVersion> onRest;

  @override
  ConsumerState<_Moments> createState() => _MomentsState();
}

class _MomentsState extends ConsumerState<_Moments> {
  /// The cursor stays this long on a version before what git must be asked
  /// for is read, and before it is announced.
  static const _pause = Duration(milliseconds: 200);

  late int _index = widget.history.start;

  /// The version the cursor stopped on last.
  late int _rest = _index;

  /// The version whose content is on show: the one before while the next is
  /// being read.
  int? _shown;
  FileContent? _content;

  /// Parsed texts of the versions around the cursor.
  final Map<String, VersionText?> _texts = {};
  static const _textsKept = 12;

  late VersionContents _contents = _open();
  Timer? _resting;
  Timer? _play;
  bool _blame = false;
  bool _compare = false;
  bool _bringing = false;

  /// The last thing done here was with the keyboard.
  bool _byKeyboard = true;

  final ScrollController _codeScroll = ScrollController();
  final ScrollController _blameScroll = ScrollController();
  final ScrollController _compareScroll = ScrollController();

  List<FileVersion> get _versions => widget.history.versions;
  String get _now => widget.history.path;

  /// Why the history does not begin at a version of the commit asked for.
  String? get _startNote {
    final commit = widget.at?.short();
    return switch (widget.history.startsAt) {
      FileHistoryStart.asked => null,
      FileHistoryStart.unchanged =>
        'Commit $commit did not change this file. This is the version it has.',
      FileHistoryStart.missing =>
        'The version of commit $commit was not found. This is the newest one.',
    };
  }

  @override
  void initState() {
    super.initState();
    _contents.lookAt(_index, forward: false);
    _look();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.onRest(_versions[_rest]);
    });
  }

  @override
  void didUpdateWidget(_Moments oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.history, widget.history)) return;
    // Read again: the cursor stays on its version, or on the newest one.
    int find(int index) {
      final sha = oldWidget.history.versions[index].sha;
      final now = _versions.indexWhere((version) => version.sha == sha);
      return now < 0 ? _versions.length - 1 : now;
    }

    _contents.close();
    _index = find(_index);
    _rest = find(_rest);
    _shown = null;
    _contents = _open()..lookAt(_index, forward: false);
    _look();
  }

  @override
  void dispose() {
    _resting?.cancel();
    _play?.cancel();
    _contents.close();
    _codeScroll.dispose();
    _blameScroll.dispose();
    _compareScroll.dispose();
    super.dispose();
  }

  VersionContents _open() => VersionContents(
    ref.read(fileHistoryReaderProvider).openBlobs(widget.repo),
    _versions,
    onRead: (index) {
      if (!mounted || (index - _index).abs() > 1) return;
      setState(_look);
    },
  );

  /// Shows the version under the cursor, if it is there.
  void _look() {
    final content = _contents[_index];
    if (content == null && _contents.errorAt(_index) == null) return;
    _shown = _index;
    _content = content;
  }

  VersionText? _textOf(int index) {
    final blob = _versions[index].blob;
    final bytes = _contents[index]?.bytes;
    if (blob == null || bytes == null) return null;
    if (isImagePath(_versions[index].path)) return null;
    final text = _texts.containsKey(blob)
        ? _texts.remove(blob)
        : VersionText.decode(bytes);
    if (_texts.length >= _textsKept) _texts.remove(_texts.keys.first);
    return _texts[blob] = text;
  }

  void _go(int index, {bool playing = false}) {
    if (!playing) _stop();
    final to = index.clamp(0, _versions.length - 1);
    if (to == _index) return;
    setState(() {
      _contents.lookAt(to, forward: to > _index);
      _index = to;
      _look();
    });
    _resting?.cancel();
    _resting = Timer(_pause, () {
      setState(() => _rest = _index);
      widget.onRest(_versions[_index]);
    });
  }

  void _stop() {
    if (_play == null) return;
    _play!.cancel();
    setState(() => _play = null);
  }

  void _playOrPause() {
    if (_play != null) return _stop();
    final count = _versions.length;
    if (count < 2) return;
    if (_index == count - 1) _go(0);
    final each = (40000 / count).clamp(120, 900).round();
    setState(() {
      _play = Timer.periodic(Duration(milliseconds: each), (_) {
        // Waits for the version it is on.
        if (_shown != _index) return;
        if (_index < count - 1) _go(_index + 1, playing: true);
        if (_index == count - 1) _stop();
      });
    });
  }

  ScrollController get _scroll => _compare
      ? _compareScroll
      : _blame
      ? _blameScroll
      : _codeScroll;

  void _scrollBy(double Function(ScrollPosition position) distance) {
    final position = _scroll.positions.singleOrNull;
    if (position == null) return;
    final to = clampDouble(
      position.pixels + distance(position),
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    final motion = AppMotion.of(context);
    if (motion.fast == Duration.zero) return position.jumpTo(to);
    unawaited(
      position.animateTo(to, duration: motion.fast, curve: motion.curve),
    );
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    final keys = HardwareKeyboard.instance;
    if (event is KeyUpEvent ||
        keys.isControlPressed ||
        keys.isMetaPressed ||
        keys.isAltPressed ||
        keys.isShiftPressed) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    // Space and Enter belong to the control that has the focus.
    if (key == LogicalKeyboardKey.space) {
      if (!widget.focusNode.hasPrimaryFocus) return KeyEventResult.ignored;
      if (event is KeyDownEvent) _playOrPause();
    } else if (key == LogicalKeyboardKey.escape) {
      if (event is! KeyDownEvent) return KeyEventResult.handled;
      if (_compare) {
        setState(() => _compare = false);
        widget.focusNode.requestFocus();
      } else {
        widget.onBack();
      }
    } else if (key == LogicalKeyboardKey.arrowLeft) {
      _go(_index - 1);
    } else if (key == LogicalKeyboardKey.arrowRight) {
      _go(_index + 1);
    } else if (key == LogicalKeyboardKey.home) {
      _go(0);
    } else if (key == LogicalKeyboardKey.end) {
      _go(_versions.length - 1);
    } else if (key == LogicalKeyboardKey.arrowUp) {
      _scrollBy((_) => -60);
    } else if (key == LogicalKeyboardKey.arrowDown) {
      _scrollBy((_) => 60);
    } else if (key == LogicalKeyboardKey.pageUp) {
      _scrollBy((position) => -position.viewportDimension * 0.9);
    } else if (key == LogicalKeyboardKey.pageDown) {
      _scrollBy((position) => position.viewportDimension * 0.9);
    } else {
      return KeyEventResult.ignored;
    }
    if (!_byKeyboard && mounted) setState(() => _byKeyboard = true);
    return KeyEventResult.handled;
  }

  /// Why the version under the cursor cannot be written back.
  String? get _cannotBringBack {
    final version = _versions[_index];
    if (version.blob == null) return 'This commit deleted the file.';
    return switch (version.kind) {
      FileVersionKind.symlink =>
        'This version is a symbolic link, which is not written back.',
      FileVersionKind.submodule =>
        'This version is a submodule, which is not written back.',
      _ => null,
    };
  }

  Future<void> _bringBack() async {
    if (_bringing) return;
    _stop();
    final index = _index;
    final version = _versions[index];
    final name = 'version ${index + 1}, ${versionDay(version.when)}';
    setState(() => _bringing = true);
    try {
      var warning = '';
      var covered = true;
      try {
        final now = await ref
            .read(fileHistoryReaderProvider)
            .onDisk(widget.repo, _now);
        covered = !now.unprotected;
        if (now.exists && now.unprotected) {
          warning =
              'Git was told to ignore "$_now" or its changes. '
              'What the file holds now is lost: no restore point keeps it.';
        } else if (now.exists && now.changed) {
          warning = now.untracked
              ? '"$_now" is on disk but in no commit. '
                    'Its content is replaced. $restorePointNote'
              : '"$_now" has changes that are in no commit. '
                    'They are replaced. $restorePointNote';
        }
      } on Exception catch (e) {
        warning =
            'Git could not say whether "$_now" has changes that are in no '
            'commit (${errorSentence(e)}). They would be replaced. '
            '$restorePointNote';
      }
      if (!mounted) return;
      if (warning.isNotEmpty) {
        final go = await ConfirmDialog.show(
          context,
          title: 'Replace what the file holds now?',
          body: warning,
          confirmLabel: 'Bring back version ${index + 1}',
          dangerous: !covered,
        );
        if (!go || !mounted) return;
      }
      await ref
          .read(gitActionsControllerProvider)
          .bringFileBack(
            context,
            widget.repo,
            _now,
            version: name,
            blob: version.blob!,
            executable: version.kind == FileVersionKind.executable,
          );
      ref.invalidate(fileComparisonProvider);
    } finally {
      if (mounted) setState(() => _bringing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final version = _versions[_index];
    final text = _textOf(_index);
    final before = _index == 0 ? null : _textOf(_index - 1);
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      includeSemantics: false,
      onKeyEvent: _onKey,
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: (_) {
          if (_byKeyboard) setState(() => _byKeyboard = false);
        },
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(width: widget.inset),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _FileBar(
                          path: version.path,
                          onBack: widget.onBack,
                          trailing: _BlameSwitch(
                            on: _blame && !_compare,
                            onChanged: _compare
                                ? null
                                : (on) => setState(() => _blame = on),
                          ),
                        ),
                        Expanded(
                          child: _compare
                              ? ComparePane(
                                  key: ValueKey(_versions[_rest].sha),
                                  repo: widget.repo,
                                  version: _versions[_rest],
                                  path: _now,
                                  scroll: _compareScroll,
                                )
                              : _code(),
                        ),
                      ],
                    ),
                  ),
                  _Line(color: palette.border),
                  SizedBox(
                    width: 268,
                    child: ColoredBox(
                      color: palette.bg2,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          const _PaneTitle('At this moment'),
                          Expanded(
                            child: MomentPanel(
                              versions: _versions,
                              index: _index,
                              announced: _rest,
                              text: text,
                              before: before,
                              comparing: _compare,
                              onCompare: version.blob == null
                                  ? null
                                  : () => setState(() {
                                      _stop();
                                      _compare = !_compare;
                                    }),
                              onBringBack: _bringing || _cannotBringBack != null
                                  ? null
                                  : _bringBack,
                              cannotBringBack: _cannotBringBack,
                              note: _index == widget.history.start
                                  ? _startNote
                                  : null,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
            SizedBox(height: 1, child: ColoredBox(color: palette.border)),
            VersionRuler(
              versions: _versions,
              index: _index,
              path: _now,
              onChanged: _go,
              playing: _play != null,
              onPlay: _versions.length > 1 ? _playOrPause : null,
              focusNode: widget.focusNode,
              showFocus: _byKeyboard,
            ),
          ],
        ),
      ),
    );
  }

  /// The version on show, or what it is when it is not a text.
  Widget _code() {
    final shown = _shown;
    if (shown == null) {
      return const SkeletonHandoff(
        skeleton: AppLoadingState.detail(),
        child: null,
      );
    }
    final pane = _version(shown);
    if (shown == _index) return pane;
    return Stack(
      fit: StackFit.expand,
      children: [
        pane,
        Align(
          alignment: Alignment.topRight,
          child: _Reading(key: const ValueKey('reading'), index: _index),
        ),
      ],
    );
  }

  Widget _version(int index) {
    final version = _versions[index];
    if (_contents.errorAt(index) case final error?) {
      return AppErrorState(
        message: 'Could not read version ${index + 1}',
        detail: '$error',
        onRetry: () => setState(() {
          _contents.retry(index);
          _shown = null;
        }),
      );
    }
    if (version.blob == null) {
      return AppEmptyState(
        icon: Icons.delete_outline,
        title: 'The file was deleted here',
        message: 'The versions before this one still have it.',
        key: ValueKey(index),
      );
    }
    if (version.kind == FileVersionKind.submodule) {
      return const AppEmptyState(
        icon: Icons.folder_outlined,
        title: 'A submodule in this version',
        message: 'It has a history of its own, in its own repository.',
      );
    }
    final content = _content!;
    final bytes = content.bytes;
    if (bytes == null) {
      return AppEmptyState(
        icon: Icons.insert_drive_file_outlined,
        title: 'Too large to show',
        message:
            'This version is ${formatBytes(content.sizeBytes)}. '
            'It can still be compared and brought back.',
      );
    }
    if (version.kind == FileVersionKind.symlink) {
      return AppEmptyState(
        icon: Icons.link,
        title: 'A symbolic link in this version',
        message: 'It points to ${String.fromCharCodes(bytes)}',
      );
    }
    if (isImagePath(version.path)) {
      return Padding(
        padding: const EdgeInsets.all(24),
        child: Center(
          child: Image.memory(
            bytes,
            gaplessPlayback: true,
            fit: BoxFit.scaleDown,
            semanticLabel: 'Version ${index + 1} of ${version.path}',
            errorBuilder: (_, _, _) => AppEmptyState(
              icon: Icons.broken_image_outlined,
              title: 'This image cannot be shown',
              message: 'It is ${formatBytes(bytes.length)}.',
            ),
          ),
        ),
      );
    }
    final text = _textOf(index);
    if (text == null) {
      return AppEmptyState(
        icon: Icons.insert_drive_file_outlined,
        title: 'A binary file',
        message:
            'This version is ${formatBytes(bytes.length)} '
            'and has no text to show.',
      );
    }
    if (text.lines.isEmpty) {
      return const AppEmptyState(
        icon: Icons.insert_drive_file_outlined,
        title: 'The file is empty in this version',
      );
    }
    if (_blame) {
      return BlamePane(
        repo: widget.repo,
        version: _versions[_rest],
        scroll: _blameScroll,
      );
    }
    return CodeStage(
      lines: text.lines,
      before: index == 0 ? null : _textOf(index - 1)?.lines,
      path: version.path,
      scroll: _codeScroll,
    );
  }
}

class _BlameSwitch extends StatelessWidget {
  const _BlameSwitch({required this.on, required this.onChanged});
  final bool on;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final row = MergeSemantics(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            'Blame',
            style: AppTypography.of(context).body.copyWith(
              color: onChanged == null ? palette.fg3 : palette.fg0,
            ),
          ),
          const SizedBox(width: 6),
          SizedBox(
            height: math.max(26, MediaQuery.textScalerOf(context).scale(20)),
            child: FittedBox(
              child: Switch(value: on, onChanged: onChanged),
            ),
          ),
        ],
      ),
    );
    if (onChanged != null) return row;
    return Tooltip(
      message:
          'Blame is about one version, not a comparison: go back to the code '
          'first',
      child: row,
    );
  }
}

/// Says that the code on show is still the one before, when it takes a while.
class _Reading extends StatefulWidget {
  const _Reading({required this.index, super.key});
  final int index;

  @override
  State<_Reading> createState() => _ReadingState();
}

class _ReadingState extends State<_Reading> {
  bool _late = false;
  Timer? _wait;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _wait ??= Timer(
      AppMotion.of(context).indicatorDelay,
      () => setState(() => _late = true),
    );
  }

  @override
  void dispose() {
    _wait?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_late) return const SizedBox.shrink();
    final palette = AppPalette.of(context);
    return Container(
      margin: const EdgeInsets.all(12),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: palette.bg3,
        borderRadius: AppRadii.of(context).controlRadius,
      ),
      child: Text(
        'Reading version ${widget.index + 1}…',
        style: AppTypography.of(context).meta.copyWith(color: palette.fg0),
      ),
    );
  }
}
