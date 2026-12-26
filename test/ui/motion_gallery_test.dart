// Film strips of the movements of the interface, eight frames each in both
// themes, written to build/pipeline/motion/.
//
//   flutter test test/ui/motion_gallery_test.dart --concurrency=1
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/operations/operations_notifier.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/settings/app_settings_notifier.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/domain/status/repo_status.dart';
import 'package:gitopen/ui/commit_graph/ref_decoration.dart';
import 'package:gitopen/ui/common/app_context_menu.dart';
import 'package:gitopen/ui/common/expanding_search.dart';
import 'package:gitopen/ui/common/segmented_choice.dart';
import 'package:gitopen/ui/shell/side_rail.dart';
import 'package:gitopen/ui/sidebar/sidebar_shared.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

import '../_helpers/fake_settings_store.dart';
import '../_helpers/history.dart';
import '../_helpers/operations.dart';
import '../_helpers/screenshot.dart';
import '../_helpers/sync_bar.dart';

const _frames = 8;
const _columns = 4;
const _scale = 2.0;
const _gap = 8.0;

/// Records [area] of the window over [duration], from the frame after
/// [start], and lays the frames out four to a row.
Future<void> _film(
  WidgetTester tester,
  GlobalKey window,
  String name, {
  required Rect area,
  required FutureOr<void> Function() start,
  Duration duration = const Duration(milliseconds: 200),
  FutureOr<void> Function(int frame)? onFrame,
}) async {
  final shots = <ui.Image>[];
  await start();
  await tester.pump();
  for (var i = 0; i < _frames; i++) {
    if (i > 0) {
      await onFrame?.call(i);
      if (onFrame != null) await tester.pump();
      await tester.pump(duration ~/ (_frames - 1));
    }
    final boundary =
        window.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    shots.add(
      (await tester.runAsync(() => boundary.toImage(pixelRatio: _scale)))!,
    );
  }
  await tester.pump(const Duration(milliseconds: 50));
  final cell = area.size * _scale;
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder)
    ..drawColor(const Color(0xFFB00080), BlendMode.src);
  for (final (i, shot) in shots.indexed) {
    canvas.drawImageRect(
      shot,
      (area.topLeft * _scale) & cell,
      Offset(
            (i % _columns) * (cell.width + _gap),
            (i ~/ _columns) * (cell.height + _gap),
          ) &
          cell,
      Paint(),
    );
  }
  final picture = recorder.endRecording();
  await tester.runAsync(() async {
    final sheet = await picture.toImage(
      (_columns * (cell.width + _gap) - _gap).round(),
      ((_frames ~/ _columns) * (cell.height + _gap) - _gap).round(),
    );
    final bytes = await sheet.toByteData(format: ui.ImageByteFormat.png);
    File('build/pipeline/motion/$name.png')
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(bytes!.buffer.asUint8List());
  });
}

void main() {
  setUpAll(loadAppFonts);

  for (final (theme, palette) in [
    ('dark', AppPalette.dark()),
    ('light', AppPalette.light()),
  ]) {
    Future<GlobalKey> pump(WidgetTester tester, Widget body) async {
      final window = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: window,
          child: screenshotApp(
            theme: ThemeData(
              fontFamily: AppTypography.family,
              extensions: [
                palette,
                const AppSpacing.desktop(),
                const AppRadii.desktop(),
                const AppTypography.desktop(),
                const AppMotion.standard(),
              ],
            ),
            home: Scaffold(backgroundColor: palette.bg1, body: body),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return window;
    }

    testWidgets('menu, $theme', (tester) async {
      final window = await pump(
        tester,
        Builder(
          builder: (context) => GestureDetector(
            behavior: HitTestBehavior.opaque,
            onSecondaryTapDown: (details) => unawaited(
              AppContextMenu.show<String>(
                context,
                globalPosition: details.globalPosition,
                entries: const [
                  AppMenuItem(
                    value: 'checkout',
                    label: 'Checkout',
                    icon: Icons.check,
                  ),
                  AppMenuItem(
                    value: 'merge',
                    label: 'Merge into current',
                    icon: Icons.merge_type,
                    selected: true,
                  ),
                  AppMenuItem(
                    value: 'rename',
                    label: 'Rename…',
                    icon: Icons.edit_outlined,
                    enabled: false,
                  ),
                  AppMenuDivider(),
                  AppMenuItem(
                    value: 'delete',
                    label: 'Delete…',
                    icon: Icons.delete_outline,
                    danger: true,
                  ),
                ],
              ),
            ),
            child: const SizedBox.expand(),
          ),
        ),
      );
      await _film(
        tester,
        window,
        'menu_at_pointer_$theme',
        area: const Rect.fromLTWH(80, 80, 260, 190),
        start: () => tester.tapAt(
          const Offset(100, 100),
          buttons: kSecondaryButton,
        ),
      );
      await _film(
        tester,
        window,
        'menu_closes_$theme',
        area: const Rect.fromLTWH(80, 80, 260, 190),
        duration: const Duration(milliseconds: 120),
        start: () => tester.sendKeyEvent(LogicalKeyboardKey.escape),
      );
      // In the corner of the window it opens up and to the left.
      await _film(
        tester,
        window,
        'menu_flipped_$theme',
        area: const Rect.fromLTWH(540, 410, 260, 190),
        start: () => tester.tapAt(
          const Offset(780, 580),
          buttons: kSecondaryButton,
        ),
      );
    });

    testWidgets('opened commit, $theme', (tester) async {
      final window = GlobalKey();
      final commits = [for (var i = 0; i < 40; i++) historyCommit(i)];
      final history = await HistoryPanel.pump(
        tester,
        window: window,
        palette: palette,
        width: 860,
        height: 560,
        openHeight: 280,
        git: HistoryGit(
          message: 'Commit 2\n\nCalm samples no longer count.',
        ),
        data: Future.value(
          historyOf(
            commits,
            refs: {
              shaOf(0).value: const [
                RefDecoration(
                  name: 'main',
                  syncedRemotes: ['origin/main'],
                  isRemote: false,
                  isTag: false,
                  isCurrent: true,
                ),
              ],
            },
          ),
        ),
      );
      const area = Rect.fromLTWH(0, 0, 860, 560);
      await _film(
        tester,
        window,
        'commit_open_$theme',
        area: area,
        start: () => tester.tap(history.row(2)),
      );
      await tester.pumpAndSettle();
      await _film(
        tester,
        window,
        'commit_next_$theme',
        area: area,
        start: () => tester.tap(history.row(4)),
      );
      await tester.pumpAndSettle();
      await _film(
        tester,
        window,
        'commit_close_$theme',
        area: area,
        start: () => tester.tap(history.row(4)),
      );
    });

    testWidgets('choices, $theme', (tester) async {
      var part = 'Merge';
      var tab = 'Pull requests';
      final window = await pump(
        tester,
        StatefulBuilder(
          builder: (context, setState) => Align(
            alignment: Alignment.topLeft,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SegmentedChoice<String>(
                    label: 'Pull strategy',
                    options: const {
                      'Fast-forward': 'Fast-forward',
                      'Merge': 'Merge',
                      'Rebase': 'Rebase',
                    },
                    value: part,
                    onChanged: (value) => setState(() => part = value),
                  ),
                  const SizedBox(height: 16),
                  SegmentedChoice<String>.tabs(
                    label: 'GitHub',
                    options: const {
                      'Pull requests': 'Pull requests',
                      'Issues': 'Issues',
                      'Actions': 'Actions',
                    },
                    value: tab,
                    onChanged: (value) => setState(() => tab = value),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      const area = Rect.fromLTWH(0, 0, 330, 110);
      await _film(
        tester,
        window,
        'choice_$theme',
        area: area,
        start: () => tester.tap(find.text('Rebase')),
      );
      await _film(
        tester,
        window,
        'tabs_$theme',
        area: area,
        start: () => tester.tap(find.text('Actions')),
      );
      await _film(
        tester,
        window,
        'choice_retargeted_$theme',
        area: area,
        start: () => tester.tap(find.text('Fast-forward')),
        onFrame: (frame) async {
          if (frame == 3) await tester.tap(find.text('Merge'));
        },
      );
    });

    testWidgets('rail, $theme', (tester) async {
      const repo = RepoLocation(RepoId('repo'), 'unused', 'repo');
      final window = await pump(
        tester,
        ProviderScope(
          overrides: [
            appSettingsProvider.overrideWith(
              (_) => AppSettingsNotifier(FakeSettingsStore()),
            ),
            operationsProvider.overrideWith(
              (_) => OperationsNotifier(InMemoryActivityLog()),
            ),
            repoStatusProvider(repo).overrideWith(
              (_) async => const RepoStatus(
                isDetached: false,
                isBare: false,
                currentBranch: 'main',
                entries: [],
              ),
            ),
            sidebarDataProvider(repo).overrideWith(
              (_) async => SidebarData([], [], [], [], [], []),
            ),
            githubSlugProvider(repo).overrideWith((_) async => null),
            repoActiveProfileProvider(repo).overrideWith((_) async => null),
            gitLfsStatusProvider(
              repo,
            ).overrideWith((_) => throw StateError('no LFS')),
          ],
          child: const Align(
            alignment: Alignment.topLeft,
            child: SideRail(repo: repo),
          ),
        ),
      );
      await _film(
        tester,
        window,
        'rail_$theme',
        area: const Rect.fromLTWH(0, 0, 110, 260),
        start: () => tester.tap(find.bySemanticsLabel(RegExp('^Changes'))),
      );
    });

    testWidgets('sync buttons, $theme', (tester) async {
      final window = GlobalKey();
      final bar = await SyncBar.pump(
        tester,
        palette: palette,
        ahead: 3,
        boundary: window,
      );
      const area = Rect.fromLTWH(560, 0, 240, 50);
      Future<void> wait() async {
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
      }

      await _film(
        tester,
        window,
        'sync_starts_$theme',
        area: area,
        start: () => tester.tap(find.text('Push 3')),
      );
      const said = [0.0, 0.12, 0.3, 0.45, 0.6, 0.81, 0.97, 1.0];
      await _film(
        tester,
        window,
        'sync_runs_$theme',
        area: area,
        duration: const Duration(milliseconds: 1400),
        start: () => bar.git.say('Writing objects', said.first),
        onFrame: (frame) => bar.git.say('Writing objects', said[frame]),
      );
      await _film(
        tester,
        window,
        'sync_ends_$theme',
        area: area,
        duration: const Duration(milliseconds: 1750),
        start: bar.git.finish,
      );
      await tester.pump(const Duration(seconds: 1));
      await wait();
      await tester.tap(find.text('Pull'));
      await wait();
      await _film(
        tester,
        window,
        'sync_fails_$theme',
        area: const Rect.fromLTWH(300, 0, 500, 180),
        start: () async {
          bar.git.fail(
            'fatal: unable to access the remote: could not resolve host: '
            'github.com',
          );
          await tester.pump();
        },
      );
      await tester.pump(const Duration(seconds: 12));
    });

    testWidgets('search, $theme', (tester) async {
      final controller = TextEditingController();
      final lens = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(lens.dispose);
      final window = await pump(
        tester,
        Align(
          alignment: Alignment.topLeft,
          child: ColoredBox(
            color: palette.bg2,
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: SizedBox(
                width: 230,
                child: ExpandingSearch(
                  title: 'Branches',
                  hint: 'Filter branches and tags',
                  controller: controller,
                  lensFocus: lens,
                  onChanged: (_) {},
                  onSubmitted: () {},
                  builder: (context, search) => search,
                ),
              ),
            ),
          ),
        ),
      );
      const area = Rect.fromLTWH(0, 0, 250, 48);
      await _film(
        tester,
        window,
        'search_opens_$theme',
        area: area,
        start: () => tester.tap(find.byTooltip('Filter branches and tags')),
      );
      await _film(
        tester,
        window,
        'search_closes_$theme',
        area: area,
        duration: const Duration(milliseconds: 120),
        start: () => tester.sendKeyEvent(LogicalKeyboardKey.escape),
      );
    });
  }
}
