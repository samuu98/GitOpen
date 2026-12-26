import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/main.dart';
import 'package:gitopen/ui/settings/sections/about_section.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

Future<void> _pump(WidgetTester tester, String version) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        appVersionProvider.overrideWith((ref) async => version),
      ],
      child: MaterialApp(
        theme: ThemeData(extensions: [AppPalette.dark()]),
        home: const Scaffold(body: AboutSection()),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('lists the licences of the bundled fonts', (tester) async {
    final entries = (await tester.runAsync(
      () => bundledFontLicenses().toList(),
    ))!;
    expect(entries.expand((e) => e.packages), ['Overpass', 'Overpass Mono']);
    for (final entry in entries) {
      expect(
        entry.paragraphs.map((p) => p.text).join(' '),
        contains('SIL Open Font License'),
      );
    }
    await _pump(tester, '1.5.1');
    expect(find.textContaining('Overpass Mono'), findsOneWidget);
    await tester.tap(find.text('View licenses'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(LicensePage), findsOneWidget);
  });

  testWidgets('shows the running version from package info', (tester) async {
    await _pump(tester, '1.5.1');
    expect(find.text('1.5.1'), findsOneWidget);
    expect(find.text('0.3.0-dev'), findsNothing);
  });
}
