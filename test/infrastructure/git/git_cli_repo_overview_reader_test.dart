import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/git_cli_repo_overview_reader.dart';
import 'package:path/path.dart' as p;

import '../../_helpers/repo_fixture.dart';

void main() {
  late RepoFixture fixture;
  final reader = GitCliRepoOverviewReader();

  RepoLocation at(String path) => RepoLocation(const RepoId('r'), path, 'r');

  Future<void> git(String path, List<String> args) async {
    final result = await Process.run('git', args, workingDirectory: path);
    if (result.exitCode != 0) fail('git $args: ${result.stderr}');
  }

  tearDown(() => fixture.dispose());

  test('counts the commits of the refs asked for, or of all', () async {
    fixture = await RepoFixture.withLinearHistory(3);
    await git(fixture.path, ['switch', '-q', '-c', 'side']);
    await git(fixture.path, ['commit', '-q', '--allow-empty', '-m', 'Side']);
    final repo = at(fixture.path);

    expect(await reader.countCommits(repo, refs: const []), 4);
    expect(await reader.countCommits(repo, refs: ['refs/heads/master']), 3);
    expect(
      await reader.countCommits(
        repo,
        refs: ['refs/heads/master', 'refs/heads/side'],
      ),
      4,
    );
  });

  test('does not count what only the refs of the app reach', () async {
    fixture = await RepoFixture.withLinearHistory(2);
    await git(fixture.path, ['switch', '-q', '--detach']);
    await git(fixture.path, ['commit', '-q', '--allow-empty', '-m', 'Hidden']);
    for (final ref in ['restore/1', 'pull/7/head']) {
      await git(fixture.path, ['update-ref', 'refs/gitopen/$ref', 'HEAD']);
    }
    await git(fixture.path, ['switch', '-q', 'master']);

    expect(await reader.countCommits(at(fixture.path), refs: const []), 2);
  });

  test('the last fetch is the newest of the worktree and of the repository, '
      'and a failed one says nothing', () async {
    fixture = await RepoFixture.withLinearHistory(1);
    final repo = at(fixture.path);
    final linked = '${fixture.path}-linked';
    addTearDown(() => Directory(linked).deleteSync(recursive: true));
    expect(await reader.lastFetch(repo), isNull);

    await git(fixture.path, ['worktree', 'add', '-q', '-b', 'side', linked]);
    final old = DateTime(2026, 1, 1, 10);
    File(p.join(fixture.path, '.git', 'FETCH_HEAD'))
      ..writeAsStringSync('sha\n')
      ..setLastModifiedSync(old);
    expect(await reader.lastFetch(repo), old);
    expect(await reader.lastFetch(at(linked)), old);

    final own = File(
      p.join(
        fixture.path,
        '.git',
        'worktrees',
        p.basename(linked),
        'FETCH_HEAD',
      ),
    )..writeAsStringSync('sha\n');
    final recent = DateTime(2026, 1, 1, 12);
    own.setLastModifiedSync(recent);
    expect(await reader.lastFetch(at(linked)), recent);
    expect(await reader.lastFetch(repo), old);

    own
      ..writeAsStringSync('')
      ..setLastModifiedSync(DateTime(2026, 1, 1, 13));
    expect(await reader.lastFetch(at(linked)), isNull);
  });

  test('tells the step of a rebase that stopped', () async {
    fixture = await RepoFixture.withLinearHistory(2);
    final repo = at(fixture.path);
    expect(await reader.operationStep(repo), isNull);

    await git(fixture.path, ['switch', '-q', '-c', 'side', 'HEAD~1']);
    final file = File(p.join(fixture.path, 'file_1.txt'));
    for (final (name, text) in [('Fine', null), ('Clash', 'other\n')]) {
      if (text != null) file.writeAsStringSync(text);
      await git(fixture.path, ['add', '-A']);
      await git(fixture.path, ['commit', '-q', '--allow-empty', '-m', name]);
    }
    await Process.run('git', [
      'rebase',
      'master',
    ], workingDirectory: fixture.path);
    expect(await reader.operationStep(repo), (current: 2, total: 2));
  });
}
