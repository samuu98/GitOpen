import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/commit_search_provider.dart';
import 'package:gitopen/main.dart';
import 'package:gitopen/ui/commit_graph/commit_graph_providers.dart';
import 'package:gitopen/ui/commit_graph/commit_graph_search_field.dart';
import 'package:gitopen/ui/commit_graph/commit_row.dart';
import 'package:gitopen/ui/commit_graph/graph_map.dart';

import '../../_helpers/app_window.dart';
import '../../_helpers/screenshot.dart';
import '../../_helpers/two_repos.dart';

void main() {
  setUpAll(loadWindowFonts);

  testWidgets('a search starts at the top and gives back the open list', (
    tester,
  ) async {
    final repos = await TwoRepos.open(
      tester,
      commits: 200,
      size: const Size(1024, 700),
    );
    final app = repos.app;
    GraphMap map() => tester.widget<GraphMap>(find.byType(GraphMap));
    final field = find.descendant(
      of: find.byType(CommitGraphSearchField),
      matching: find.byType(TextField),
    );
    Future<void> search(String text, int count) async {
      await tester.enterText(field, text);
      await tester.pump(const Duration(milliseconds: 350));
      await app.waitFor(
        find.byWidgetPredicate(
          (w) =>
              w is GraphMap &&
              w.nodes.length == count &&
              app.container.read(lastGraphProvider(repos.a)).search ==
                  CommitSearch.parse(text),
        ),
      );
    }

    try {
      map().controller.jumpTo(1500);
      await tester.pump();
      await app.tap(find.byType(CommitRow).hitTestable().at(2));
      expect(map().openIndex, isNotNull);
      final before = map().controller.offset;
      expect(before, greaterThan(0));
      await search('c', 200);
      expect(map().controller.offset, 0);
      expect(map().openIndex, isNotNull);
      await search('', 200);
      expect(map().controller.offset, before);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: tester.getCenter(field));
      await tester.pump(const Duration(seconds: 1));
      expect(
        find.textContaining(commitFilterHint, findRichText: true),
        findsOneWidget,
      );
      await mouse.removePointer();
      await search('c199', 1);
      expect(find.byType(CommitRow).hitTestable(), findsOneWidget);
      expect(map().controller.offset, 0);
      final previous = goldenFileComparator;
      try {
        goldenFileComparator = PipelineScreenshotComparator('linea-fix-x');
        await expectLater(
          find.byType(GitOpenApp),
          matchesGoldenFile('search.png'),
        );
      } finally {
        goldenFileComparator = previous;
      }
      await search('c1', 111);
      expect(find.text('111 of 200 commits'), findsOneWidget);
      final title = tester.widget<Text>(find.text('c199'));
      expect(
        (title.textSpan! as TextSpan).children!.whereType<TextSpan>().any(
          (span) => span.text == 'c1' && span.style != null,
        ),
        isTrue,
      );
      map().controller.jumpTo(900);
      await tester.pump();
      await search('c', 200);
      expect(map().controller.offset, 0);
      await tester.enterText(field, 'no hits');
      await app.waitFor(find.text('No commits match the search'));
      await search('', 200);
      expect(map().controller.offset, before);
    } finally {
      await repos.close();
    }
  });
}
