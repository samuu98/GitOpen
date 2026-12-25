import 'dart:ui' show Tristate;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/commit_graph/commit_node.dart';
import 'package:gitopen/domain/commits/commit_info.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/commits/commit_signature.dart';
import 'package:gitopen/ui/commit_graph/commit_row.dart';
import 'package:gitopen/ui/commit_graph/graph_layout.dart';
import 'package:gitopen/ui/commit_graph/ref_decoration.dart';
import 'package:gitopen/ui/common/author_avatar.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

CommitNode _node({String summary = 'Fix crash', String? message}) {
  final sig = CommitSignature('Alice', 'a@x.io', DateTime(2026, 6, 10, 12));
  return CommitNode(
    commit: CommitInfo(
      sha: CommitSha('a' * 40),
      parentShas: const [],
      author: sig,
      committer: sig,
      summary: summary,
      message: message ?? '$summary\n\nbody',
    ),
    lane: 0,
    color: 0,
    topSegments: const [],
    bottomSegments: const [],
  );
}

Widget _host(Widget child) => MaterialApp(
  theme: ThemeData(extensions: [AppPalette.dark()]),
  home: Scaffold(body: child),
);

void main() {
  testWidgets('renders sha, summary and author', (tester) async {
    await tester.pumpWidget(
      _host(
        CommitRow(
          node: _node(),
          layout: const GraphLayout(graphWidth: 64),
          now: ValueNotifier(DateTime(2026, 6, 13, 12)),
          refs: const [],
          isSelected: false,
          onTap: () {},
        ),
      ),
    );
    expect(find.text('aaaaaaa'), findsOneWidget);
    expect(find.textContaining('Fix crash'), findsOneWidget);
    expect(find.textContaining('Alice'), findsOneWidget);
  });

  testWidgets('tap fires onTap; semantics reflects selection', (tester) async {
    var taps = 0;
    await tester.pumpWidget(
      _host(
        CommitRow(
          node: _node(),
          layout: const GraphLayout(graphWidth: 64),
          now: ValueNotifier(DateTime(2026, 6, 13, 12)),
          refs: const [],
          isSelected: true,
          onTap: () => taps++,
        ),
      ),
    );
    await tester.tap(find.byType(InkWell).first);
    expect(taps, 1);

    final semantics = tester.getSemantics(
      find.bySemanticsLabel(RegExp('Commit aaaaaaa.*Fix crash.*Alice')),
    );
    expect(semantics.flagsCollection.isSelected, Tristate.isTrue);
  });

  testWidgets('a sign that would come says so, and cannot be checked out', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    var checkedOut = 0;
    await tester.pumpWidget(
      _host(
        CommitRow(
          node: _node(),
          layout: const GraphLayout(graphWidth: 64),
          now: ValueNotifier(DateTime(2026, 6, 13, 12)),
          refs: const [
            RefDecoration(
              name: 'main',
              isRemote: false,
              isTag: false,
              isCurrent: false,
              isForecast: true,
            ),
            RefDecoration(
              name: 'side',
              isRemote: false,
              isTag: false,
              isCurrent: true,
            ),
          ],
          isSelected: false,
          onTap: () {},
          onRefDoubleTap: (_) => checkedOut++,
        ),
      ),
    );

    expect(
      find.bySemanticsLabel(
        RegExp(', refs side, main would move here'),
      ),
      findsOneWidget,
    );
    expect(
      find.byTooltip('main would move here. Nothing has moved yet.'),
      findsOneWidget,
    );
    // The current branch is alone on the commit: no tick to tell them apart.
    expect(find.byIcon(Icons.check), findsNothing);
    await tester.tap(find.text('main'));
    await tester.pump(kDoubleTapMinTime);
    await tester.tap(find.text('main'));
    await tester.pumpAndSettle();
    expect(checkedOut, 0);
    semantics.dispose();
  });

  testWidgets('ref pill renders and double-tap reports the ref', (
    tester,
  ) async {
    const ref = RefDecoration(
      name: 'origin/main',
      isRemote: true,
      isTag: false,
      isCurrent: false,
    );
    RefDecoration? doubleTapped;
    await tester.pumpWidget(
      _host(
        CommitRow(
          node: _node(),
          layout: const GraphLayout(graphWidth: 64),
          now: ValueNotifier(DateTime(2026, 6, 13, 12)),
          refs: const [ref],
          isSelected: false,
          onTap: () {},
          onRefDoubleTap: (r) => doubleTapped = r,
        ),
      ),
    );
    final pill = find.textContaining('origin/main');
    expect(pill, findsOneWidget);
    await tester.tap(pill);
    await tester.pump(kDoubleTapMinTime);
    await tester.tap(pill);
    await tester.pumpAndSettle();
    expect(doubleTapped?.name, 'origin/main');
  });

  testWidgets('secondary tap reports a global position', (tester) async {
    Offset? pos;
    await tester.pumpWidget(
      _host(
        CommitRow(
          node: _node(),
          layout: const GraphLayout(graphWidth: 64),
          now: ValueNotifier(DateTime(2026, 6, 13, 12)),
          refs: const [],
          isSelected: false,
          onTap: () {},
          onSecondaryTap: (p) => pos = p,
        ),
      ),
    );
    await tester.tap(
      find.byType(InkWell).first,
      buttons: kSecondaryButton,
    );
    await tester.pump();
    expect(pos, isNotNull);
  });

  testWidgets('row keeps hoverable button semantics after polish', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        CommitRow(
          node: _node(),
          layout: const GraphLayout(graphWidth: 64),
          now: ValueNotifier(DateTime(2026, 6, 13, 12)),
          refs: const [],
          isSelected: false,
          onTap: () {},
        ),
      ),
    );

    final semantics = tester.getSemantics(
      find.bySemanticsLabel(RegExp('Commit aaaaaaa.*Fix crash.*Alice')),
    );
    expect(semantics.flagsCollection.isButton, isTrue);

    final row = find.byType(CommitRow);
    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: tester.getCenter(row));
    addTearDown(gesture.removePointer);
    await tester.pumpAndSettle();
    expect(find.textContaining('Fix crash'), findsOneWidget);
  });

  testWidgets('co-authored commit shows an avatar cluster with a tooltip', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        CommitRow(
          node: _node(message: 'Fix crash\n\nCo-authored-by: Bob <bob@x.io>'),
          layout: const GraphLayout(graphWidth: 64),
          now: ValueNotifier(DateTime(2026, 6, 13, 12)),
          refs: const [],
          isSelected: false,
          onTap: () {},
        ),
      ),
    );

    // Author + one co-author = two avatars stacked.
    expect(find.byType(AuthorAvatar), findsNWidgets(2));
    expect(find.byTooltip('Co-authored — Alice, Bob'), findsOneWidget);
  });

  testWidgets('a normal commit shows a single author avatar', (tester) async {
    await tester.pumpWidget(
      _host(
        CommitRow(
          node: _node(),
          layout: const GraphLayout(graphWidth: 64),
          now: ValueNotifier(DateTime(2026, 6, 13, 12)),
          refs: const [],
          isSelected: false,
          onTap: () {},
        ),
      ),
    );

    expect(find.byType(AuthorAvatar), findsOneWidget);
  });
}
