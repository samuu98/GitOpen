// How long a big repository that did not change takes to come back. Run it by
// hand: flutter test test/ui/shell/repo_return_benchmark.dart
@Timeout(Duration(minutes: 8))
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/ui/commit_graph/commit_graph_providers.dart';
import 'package:gitopen/ui/sidebar/sidebar_shared.dart';

import '../../_helpers/screenshot.dart';
import '../../_helpers/two_repos.dart';

void main() {
  setUpAll(loadAppFonts);

  testWidgets('5,000 commits and 500 branches', (tester) async {
    final git = CountingRunner();
    final repos = await TwoRepos.open(
      tester,
      commits: 5000,
      overrides: [gitProcessRunnerProvider.overrideWithValue(git)],
      prepare: (one, _) async {
        final shas = (await one.git([
          'rev-list',
          '--max-count=5000',
          '--all',
        ])).split('\n');
        final update = await Process.start('git', [
          'update-ref',
          '--stdin',
        ], workingDirectory: one.path);
        for (var i = 0; i < 500; i++) {
          update.stdin.writeln('create refs/heads/topic/$i ${shas[i * 9]}');
        }
        await update.stdin.close();
        await update.stderr.transform(utf8.decoder).drain<void>();
        if (await update.exitCode != 0) throw StateError('update-ref');
      },
    );
    final container = repos.app.container;
    final a = repos.a;
    for (var round = 1; round <= 5; round++) {
      await repos.leave();
      git.asked.clear();
      final watch = Stopwatch()..start();
      repos.show(a);
      await tester.pump();
      final first = watch.elapsedMilliseconds;
      final shown = find.text('c5000').evaluate().isNotEmpty;
      bool reads() => [
        container.read(repoStatusProvider(a)),
        container.read(sidebarDataProvider(a)),
        container.read(commitGraphDataProvider(a)),
      ].any((value) => value.isLoading || !value.hasValue);
      while (reads()) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump(const Duration(milliseconds: 5));
      }
      debugPrint(
        'MEASURE round $round: first frame $first ms '
        '(history ${shown ? 'on screen' : 'empty'}), all read again after '
        '${watch.elapsedMilliseconds} ms, ${git.asked.length} git commands, '
        '${git.count('--topo-order')} of them the log',
      );
      await repos.app.waitFor(find.text('c5000'));
    }
    await repos.close();
  });
}
