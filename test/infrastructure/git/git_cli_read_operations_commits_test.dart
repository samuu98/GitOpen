import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/domain/commits/gpg_signature_status.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/git_cli_read_operations.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';
import '../../_helpers/flake_capture.dart';
import '../../_helpers/repo_fixture.dart';

class _OldGit extends GitProcessRunner {
  bool triedFilter = false;

  @override
  Future<Process> start(
    String workingDir,
    List<String> args, {
    Map<String, String> environment = const {},
    GitProcessStarter? startProcess,
  }) async {
    if (args.any((arg) => arg.startsWith('--since-as-filter='))) {
      triedFilter = true;
      throw GitProcessException(args, 128, 'unknown option --since-as-filter');
    }
    return super.start(workingDir, args, environment: environment);
  }
}

void main() {
  RepoLocation loc(RepoFixture f) =>
      RepoLocation(RepoId.newId(), f.path, 'test');

  group('GitCliReadOperations.getCommits', () {
    test('returns all commits in topological order', () async {
      final f = await RepoFixture.withLinearHistory(5);
      try {
        final sut = GitCliReadOperations();
        final commits = await sut
            .getCommits(loc(f), const CommitQuery())
            .toList();
        expect(commits, hasLength(5));
        expect(commits.first.sha.value, f.headSha);
      } finally {
        await f.dispose();
      }
    });

    test('respects skip and take', () async {
      final f = await RepoFixture.withLinearHistory(10);
      try {
        await withFlakeCapture(
          f.path,
          extraCommands: const [
            ['log', '--skip=2', '--max-count=3', '--pretty=%H'],
          ],
          () async {
            final sut = GitCliReadOperations();
            final commits = await sut
                .getCommits(loc(f), const CommitQuery(skip: 2, take: 3))
                .toList();
            // Newest first: the page starts after "commit 9" and "commit 8".
            expect(commits.map((c) => c.summary), [
              'commit 7',
              'commit 6',
              'commit 5',
            ]);
          },
        );
      } finally {
        await f.dispose();
      }
    });

    test('returns empty for empty repo', () async {
      final f = await RepoFixture.empty();
      try {
        final sut = GitCliReadOperations();
        final commits = await sut
            .getCommits(loc(f), const CommitQuery())
            .toList();
        expect(commits, isEmpty);
      } finally {
        await f.dispose();
      }
    });

    test('parses author and committer signatures', () async {
      final f = await RepoFixture.withLinearHistory(1);
      try {
        final sut = GitCliReadOperations();
        final commits = await sut
            .getCommits(loc(f), const CommitQuery())
            .toList();
        expect(commits, hasLength(1));
        final c = commits.first;
        expect(c.author.name, 'Test');
        expect(c.author.email, 'test@example.com');
        expect(c.committer.name, 'Test');
        expect(c.signatureStatus, GpgSignatureStatus.unsigned);
      } finally {
        await f.dispose();
      }
    });

    test(
      'keeps fields aligned when signature verification is requested',
      () async {
        // verifySignature appends %G? as an extra log field; the other fields
        // must stay aligned (no off-by-one shifting author into committer).
        final f = await RepoFixture.withLinearHistory(3);
        try {
          final sut = GitCliReadOperations();
          final commits = await sut
              .getCommits(loc(f), const CommitQuery(verifySignature: true))
              .toList();
          expect(commits, hasLength(3));
          final c = commits.first;
          expect(c.author.name, 'Test');
          expect(c.author.email, 'test@example.com');
          expect(c.committer.name, 'Test');
          expect(c.summary, 'commit 2');
          expect(c.signatureStatus, GpgSignatureStatus.unsigned);
        } finally {
          await f.dispose();
        }
      },
    );
  });

  group('GitCliReadOperations.getCommits search', () {
    test('dates include the first midnight, even past older commits', () async {
      final f = await RepoFixture.empty();
      addTearDown(f.dispose);
      final start = DateTime(2026, 12, 26);
      final end = DateTime(2026, 12, 27);
      const second = Duration(seconds: 1);
      for (final (subject, date) in [
        ('fix first', start),
        ('fix early', start.subtract(second)),
        ('other', start),
        ('fix last', end.subtract(second)),
        ('fix late', end),
      ]) {
        final result = await Process.run(
          'git',
          ['commit', '--allow-empty', '-m', subject],
          workingDirectory: f.path,
          environment: {'GIT_COMMITTER_DATE': date.toUtc().toIso8601String()},
        );
        expect(result.exitCode, 0, reason: '${result.stderr}');
      }
      final old = _OldGit();
      for (final runner in [GitProcessRunner(), old]) {
        final git = GitCliReadOperations(runner: runner);
        Future<List<String>> page([int? skip]) => git
            .getCommits(
              loc(f),
              CommitQuery(
                after: start,
                before: end,
                grep: 'fix',
                skip: skip,
                take: skip == null ? null : 1,
              ),
            )
            .map((commit) => commit.summary)
            .toList();
        expect(await page(), ['fix last', 'fix first']);
        expect(await page(1), ['fix first']);
      }
      expect(old.triedFilter, isTrue);
    });

    test('empty query returns all commits (search is additive)', () async {
      final f = await RepoFixture.withSearchableHistory();
      try {
        final sut = GitCliReadOperations();
        final commits = await sut
            .getCommits(loc(f), const CommitQuery())
            .toList();
        expect(commits, hasLength(3));
      } finally {
        await f.dispose();
      }
    });

    test('grep filters by commit message (case-insensitive)', () async {
      final f = await RepoFixture.withSearchableHistory();
      try {
        final sut = GitCliReadOperations();
        final commits = await sut
            .getCommits(loc(f), const CommitQuery(grep: 'logout'))
            .toList();
        expect(commits, hasLength(1));
        expect(commits.single.summary, 'Fix logout bug');

        // Case-insensitivity: uppercase query still matches.
        final upper = await sut
            .getCommits(loc(f), const CommitQuery(grep: 'LOGIN'))
            .toList();
        expect(upper, hasLength(1));
        expect(upper.single.summary, 'Add login feature');
      } finally {
        await f.dispose();
      }
    });

    test('author filters by commit author', () async {
      final f = await RepoFixture.withSearchableHistory();
      try {
        final sut = GitCliReadOperations();
        final alice = await sut
            .getCommits(loc(f), const CommitQuery(author: 'Alice'))
            .toList();
        expect(alice, hasLength(2));
        expect(
          alice.map((c) => c.author.name).toSet(),
          {'Alice'},
        );

        final bob = await sut
            .getCommits(loc(f), const CommitQuery(author: 'Bob'))
            .toList();
        expect(bob, hasLength(1));
        expect(bob.single.summary, 'Fix logout bug');
      } finally {
        await f.dispose();
      }
    });

    test('touchingContent filters by changed content (pickaxe)', () async {
      final f = await RepoFixture.withSearchableHistory();
      try {
        final sut = GitCliReadOperations();
        final commits = await sut
            .getCommits(loc(f), const CommitQuery(touchingContent: 'token'))
            .toList();
        expect(commits, hasLength(1));
        expect(commits.single.summary, 'Add login feature');
      } finally {
        await f.dispose();
      }
    });

    test('grep AND author together use --all-match', () async {
      final f = await RepoFixture.withSearchableHistory();
      try {
        final sut = GitCliReadOperations();
        // "session" matches only Alice's refactor commit. Bob authored no
        // commit mentioning session, so author:Bob + grep:session is empty.
        final aliceSession = await sut
            .getCommits(
              loc(f),
              const CommitQuery(grep: 'session', author: 'Alice'),
            )
            .toList();
        expect(aliceSession, hasLength(1));
        expect(aliceSession.single.summary, 'Refactor session store');

        final bobSession = await sut
            .getCommits(
              loc(f),
              const CommitQuery(grep: 'session', author: 'Bob'),
            )
            .toList();
        expect(bobSession, isEmpty);
      } finally {
        await f.dispose();
      }
    });
  });
}
