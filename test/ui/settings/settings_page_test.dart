import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/settings/app_settings_notifier.dart';
import 'package:gitopen/ui/common/app_interactive_surface.dart';
import 'package:gitopen/ui/dialogs/app_dialog.dart';
import 'package:gitopen/ui/dialogs/confirm_dialog.dart';
import 'package:gitopen/ui/settings/settings_page.dart';
import 'package:gitopen/ui/settings/settings_widgets.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

import '../../_helpers/auth_profiles.dart';
import '../../_helpers/fake_settings_store.dart';

void main() {
  Future<void> pump(WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appSettingsProvider.overrideWith(
            (_) => AppSettingsNotifier(FakeSettingsStore()),
          ),
          appVersionProvider.overrideWith((ref) async => '1.0.0'),
          authProfileStoreProvider.overrideWithValue(FakeProfiles([])),
        ],
        child: MaterialApp(
          theme: ThemeData(extensions: [AppPalette.light()]),
          home: const Scaffold(body: SettingsPage()),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> open(WidgetTester tester, String section) async {
    await tester.tap(find.widgetWithText(AppInteractiveSurface, section));
    await tester.pumpAndSettle();
  }

  testWidgets('a short section starts at the top like a long one', (
    tester,
  ) async {
    await pump(tester);
    double top() => tester.getTopLeft(find.byType(SettingsPageHeader)).dy;
    final general = top();
    await open(tester, 'About');
    expect(top(), general);
    expect(find.textContaining('1.0.0'), findsOneWidget);
    expect(find.text('Check now'), findsOneWidget);
    expect(find.text('View licences'), findsOneWidget);
    expect(find.text('Updates'), findsOneWidget);
  });

  testWidgets('Authentication has GitHub sign-in and accounts', (tester) async {
    await pump(tester);
    await open(tester, 'Authentication');
    expect(find.text('Add account'), findsOneWidget);
    expect(find.text('Sign in with GitHub'), findsOneWidget);
    expect(find.text('Client ID'), findsOneWidget);
    expect(find.text('GitHub'), findsNothing);
  });

  testWidgets('shortcuts are written as in the rest of the app', (
    tester,
  ) async {
    await pump(tester);
    await open(tester, 'Keybindings');
    expect(find.text('Ctrl+P'), findsOneWidget);
    for (final (label, key) in [
      ('Push', 'Ctrl+Shift+P'),
      ('Pull', 'Ctrl+Shift+L'),
      ('Fetch', 'F5'),
      ('Stash', 'Ctrl+Shift+S'),
      ('New branch', 'Ctrl+Shift+N'),
      ('Amend', 'Ctrl+Shift+A'),
      ('Go to the commit message', 'Ctrl+Shift+M'),
    ]) {
      expect(find.widgetWithText(Row, label), findsWidgets);
      expect(find.text(key), findsOneWidget);
    }
    expect(find.textContaining('Control Left'), findsNothing);
  });

  testWidgets('all shortcuts are reachable without scrolling at full HD', (
    tester,
  ) async {
    await pump(tester);
    await tester.binding.setSurfaceSize(const Size(1920, 1080));
    await tester.pump();
    await open(tester, 'Keybindings');
    for (final label in ['Edit', 'Reset']) {
      final buttons = find.widgetWithText(AppButton, label).hitTestable();
      expect(buttons, findsNWidgets(24));
      expect(tester.getSize(buttons.last).height, greaterThanOrEqualTo(28));
    }
  });

  testWidgets('a shortcut in use is named and asked for before it is taken', (
    tester,
  ) async {
    await pump(tester);
    await open(tester, 'Keybindings');
    final settings = ProviderScope.containerOf(
      tester.element(find.byType(SettingsPage)),
    );
    LogicalKeySet? of(String action) =>
        settings.read(appSettingsProvider).keybindings[action];
    final ctrlF = of('searchCommits')!;
    final f5 = of('fetch')!;
    Finder button(String action, String label) => find.descendant(
      of: find
          .ancestor(of: find.text(action), matching: find.byType(Row))
          .first,
      matching: find.widgetWithText(AppButton, label),
    );
    Future<void> tap(Finder finder) async {
      await tester.ensureVisible(finder);
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    Future<void> giveCtrlFToFetch() async {
      await tap(button('Fetch', 'Edit'));
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.byType(ConfirmDialog), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(ConfirmDialog),
          matching: find.textContaining('Search Commits'),
        ),
        findsWidgets,
      );
    }

    await giveCtrlFToFetch();
    await tap(find.text('Cancel'));
    expect(of('fetch'), f5);
    expect(of('searchCommits'), ctrlF);

    await giveCtrlFToFetch();
    await tap(find.text('Use it here'));
    expect(of('fetch'), ctrlF);
    expect(of('searchCommits'), isNull);

    // Reset takes a combination back only after asking too.
    await tap(button('Search Commits', 'Reset'));
    expect(find.textContaining('Fetch'), findsWidgets);
    await tap(find.text('Cancel'));
    expect(of('searchCommits'), isNull);
    await tap(button('Search Commits', 'Reset'));
    await tap(find.text('Use it here'));
    expect(of('searchCommits'), ctrlF);
    expect(of('fetch'), isNull);

    // Nobody has F5 now: nothing to ask.
    await tap(button('Fetch', 'Reset'));
    expect(find.byType(ConfirmDialog), findsNothing);
    expect(of('fetch'), f5);
  });
}
