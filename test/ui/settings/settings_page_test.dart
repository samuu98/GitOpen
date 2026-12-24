import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/settings/app_settings_notifier.dart';
import 'package:gitopen/ui/common/app_interactive_surface.dart';
import 'package:gitopen/ui/settings/settings_page.dart';
import 'package:gitopen/ui/settings/settings_widgets.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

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
    await open(tester, 'GitHub');
    expect(top(), general);
  });

  testWidgets('shortcuts are written as in the rest of the app', (
    tester,
  ) async {
    await pump(tester);
    await open(tester, 'Keybindings');
    expect(find.text('Ctrl+P'), findsOneWidget);
    expect(find.textContaining('Control Left'), findsNothing);
  });

  testWidgets('the font size is a short field', (tester) async {
    await pump(tester);
    expect(tester.getSize(find.byType(TextFormField).first).width, 90);
  });
}
