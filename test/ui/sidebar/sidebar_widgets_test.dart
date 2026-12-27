import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/settings/app_settings_notifier.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/refs/branch.dart';
import 'package:gitopen/domain/refs/stash.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/common/app_icon_button.dart';
import 'package:gitopen/ui/sidebar/branch_tree.dart';
import 'package:gitopen/ui/sidebar/branch_tree_view.dart';
import 'package:gitopen/ui/sidebar/stash_row.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

import '../../_helpers/fake_settings_store.dart';

Widget _host(Widget child, {List<Override> overrides = const []}) {
  return ProviderScope(
    overrides: overrides,
    child: MaterialApp(
      theme: ThemeData(extensions: [AppPalette.dark()]),
      home: Scaffold(
        body: SizedBox(width: 360, height: 320, child: child),
      ),
    ),
  );
}

Branch _branch(
  String name, {
  bool isCurrent = false,
  String sha = 'aaaaaaaa',
}) {
  return Branch(
    name: name,
    fullName: 'refs/heads/$name',
    isRemote: false,
    isCurrent: isCurrent,
    tipSha: CommitSha(sha),
    upstreamFullName: 'refs/remotes/origin/$name',
    ahead: 0,
    behind: 0,
  );
}

void main() {
  testWidgets('BranchTreeView collapses folders and toggles visibility', (
    tester,
  ) async {
    final repo = RepoLocation(RepoId.newId(), 'unused', 'repo');
    final branches = [
      _branch('main', isCurrent: true),
      _branch('feature/login', sha: 'bbbbbbbb'),
    ];
    final nodes = BranchTree.build(branches);

    await tester.pumpWidget(
      _host(
        CustomScrollView(
          slivers: [BranchTreeView(nodes: nodes, repo: repo)],
        ),
        overrides: [
          appSettingsProvider.overrideWith(
            (_) => AppSettingsNotifier(FakeSettingsStore()),
          ),
          branchesProvider(repo).overrideWith((_) async => branches),
          branchDivergenceProvider(repo).overrideWith(
            (ref) async => const <String, ({int ahead, int behind})>{},
          ),
        ],
      ),
    );

    expect(find.text('main'), findsOneWidget);
    expect(find.text('feature'), findsOneWidget);
    expect(find.text('login'), findsOneWidget);
    expect(find.byTooltip('Pin main'), findsOneWidget);
    expect(find.byTooltip('Hide main from the graph'), findsOneWidget);
    expect(find.byType(AppIconButton), findsNWidgets(4));

    await tester.tap(find.bySemanticsLabel('Hide main from the graph'));
    await tester.pump();
    expect(find.byIcon(Icons.visibility_off), findsOneWidget);

    await tester.tap(find.text('feature'));
    await tester.pump();
    expect(find.text('login'), findsNothing);
  });

  testWidgets('StashRow is a button named after its stash', (tester) async {
    final repo = RepoLocation(RepoId.newId(), 'unused', 'repo');
    final semantics = tester.ensureSemantics();

    await tester.pumpWidget(
      _host(
        StashRow(
          stash: Stash(
            index: 0,
            sha: CommitSha('abcdef1234567890'),
            message: 'WIP changes',
            createdAt: DateTime.utc(2026),
          ),
          repo: repo,
        ),
      ),
    );

    final node = tester.getSemantics(
      find.bySemanticsLabel('WIP changes — stash@{0}'),
    );
    expect(node.flagsCollection.isButton, isTrue);
    semantics.dispose();
  });
}
