@Timeout(Duration(minutes: 4))
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/branch_deletion_flow.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/git_cli_branch_deletion_inspector.dart';
import 'package:gitopen/infrastructure/git/git_cli_restore_points.dart';
import 'package:gitopen/infrastructure/git/git_cli_write_operations.dart';
import 'package:path/path.dart' as p;

import '../../_helpers/branch_deletion.dart';
import '../../_helpers/git_sandbox.dart';
import '../../_helpers/repo_fixture.dart';

void main() {
  test('clean linked worktree and branch are removed together', () async {
    final fixture = await RepoFixture.withLinearHistory(1);
    final parent = await Directory.systemTemp.createTemp('delete-branch-');
    final path = p.join(parent.path, 'linked');
    final repo = RepoLocation(const RepoId('test'), fixture.path, 'test');
    final write = GitCliWriteOperations();
    final flow = BranchDeletionFlow(
      inspector: GitCliBranchDeletionInspector(),
      write: write,
      restorePoints: GitCliRestorePoints(),
    );
    try {
      await write.addWorktree(repo, path, newBranch: 'linked');
      final status = await flow.inspector.inspect(repo, 'linked');
      expect(
        FileSystemEntity.identicalSync(status.worktree!.path, path),
        isTrue,
      );
      expect(status.worktree!.isMain, isFalse);
      final results = await flow.deleteMany(repo, [
        await requestFor(flow, repo, 'linked', removeWorktree: true),
      ]);
      expect(results.single.error, isNull);
      expect(Directory(path).existsSync(), isFalse);
      expect((await flow.inspector.inspect(repo, 'linked')).exists, isFalse);
    } finally {
      await fixture.dispose();
      await parent.delete(recursive: true);
    }
  });

  test(
    'dirty linked worktree needs force and main branch is refused',
    () async {
      final fixture = await RepoFixture.withLinearHistory(1);
      final parent = await Directory.systemTemp.createTemp('delete-branch-');
      final path = p.join(parent.path, 'linked');
      final repo = RepoLocation(const RepoId('test'), fixture.path, 'test');
      final write = GitCliWriteOperations();
      final flow = BranchDeletionFlow(
        inspector: GitCliBranchDeletionInspector(),
        write: write,
        restorePoints: GitCliRestorePoints(),
      );
      try {
        await write.addWorktree(repo, path, newBranch: 'linked');
        await File(p.join(path, 'untracked.txt')).writeAsString('lost');
        expect(
          (await flow.inspector.inspect(repo, 'linked')).worktree!.dirty,
          isTrue,
        );
        final refused = await flow.deleteMany(repo, [
          await requestFor(flow, repo, 'linked', removeWorktree: true),
          await requestFor(flow, repo, 'master'),
        ]);
        expect(refused[0].error, contains('uncommitted or untracked'));
        expect(refused[1].error, contains('main worktree'));
        expect(Directory(path).existsSync(), isTrue);
        final forced = await flow.deleteMany(repo, [
          await requestFor(
            flow,
            repo,
            'linked',
            removeWorktree: true,
            forceWorktree: true,
          ),
        ]);
        expect(forced.single.error, isNull);
      } finally {
        await fixture.dispose();
        await parent.delete(recursive: true);
      }
    },
  );

  test('mixed batch continues after unmerged and current failures', () async {
    final fixture = await RepoFixture.withLinearHistory(1);
    final parent = await Directory.systemTemp.createTemp('delete-branch-');
    final path = p.join(parent.path, 'linked');
    final repo = RepoLocation(const RepoId('test'), fixture.path, 'test');
    final write = GitCliWriteOperations();
    final flow = BranchDeletionFlow(
      inspector: GitCliBranchDeletionInspector(),
      write: write,
      restorePoints: GitCliRestorePoints(),
    );
    try {
      await write.createBranch(repo, 'merged');
      await write.addWorktree(repo, path, newBranch: 'linked');
      await Process.run('git', [
        'checkout',
        '-q',
        '-b',
        'unmerged',
      ], workingDirectory: path);
      await File(p.join(path, 'new.txt')).writeAsString('new');
      await Process.run('git', ['add', 'new.txt'], workingDirectory: path);
      await Process.run('git', [
        '-c',
        'user.name=Test',
        '-c',
        'user.email=test@example.com',
        'commit',
        '-q',
        '-m',
        'new',
      ], workingDirectory: path);
      final results = await flow.deleteMany(repo, [
        await requestFor(flow, repo, 'merged'),
        await requestFor(flow, repo, 'unmerged'),
        await requestFor(flow, repo, 'linked', removeWorktree: true),
        await requestFor(flow, repo, 'master'),
      ]);
      expect(results.map((r) => r.error == null), [true, false, true, false]);
      expect(results[1].error, contains('Enable worktree removal'));
      expect(results[3].error, contains('main worktree'));
    } finally {
      await fixture.dispose();
      await parent.delete(recursive: true);
    }
  });

  test('removing a worktree keeps its branch', () async {
    final fixture = await RepoFixture.withLinearHistory(1);
    final parent = await Directory.systemTemp.createTemp('delete-branch-');
    final path = p.join(parent.path, 'linked');
    final repo = RepoLocation(const RepoId('test'), fixture.path, 'test');
    final write = GitCliWriteOperations();
    final flow = BranchDeletionFlow(
      inspector: GitCliBranchDeletionInspector(),
      write: write,
      restorePoints: GitCliRestorePoints(),
    );
    try {
      await write.addWorktree(repo, path, newBranch: 'linked');
      final worktree = await flow.inspector.inspectWorktree(repo, path);
      final results = await flow.deleteMany(repo, [
        BranchDeleteRequest.worktree(worktree!),
      ]);
      expect(results.single.error, isNull);
      expect((await flow.inspector.inspect(repo, 'linked')).exists, isTrue);
      expect(Directory(path).existsSync(), isFalse);
      await flow.deleteMany(repo, [await requestFor(flow, repo, 'linked')]);
      expect((await flow.inspector.inspect(repo, 'linked')).exists, isFalse);
    } finally {
      await fixture.dispose();
      await parent.delete(recursive: true);
    }
  });

  test(
    'open worktree is protected and server deletes use the callback',
    () async {
      final fixture = await RepoFixture.withLinearHistory(1);
      final parent = await Directory.systemTemp.createTemp('delete-branch-');
      final path = p.join(parent.path, 'linked');
      final main = RepoLocation(const RepoId('test'), fixture.path, 'test');
      final write = GitCliWriteOperations();
      final flow = BranchDeletionFlow(
        inspector: GitCliBranchDeletionInspector(),
        write: write,
        restorePoints: GitCliRestorePoints(),
      );
      try {
        await write.addWorktree(main, path, newBranch: 'linked');
        final server = p.join(parent.path, 'server.git');
        await git(main.path, ['init', '-q', '--bare', server]);
        await git(main.path, ['remote', 'add', 'origin', server]);
        await git(main.path, ['push', '-q', 'origin', 'master:feature']);
        final open = RepoLocation(const RepoId('linked'), path, 'linked');
        expect(
          (await flow.inspector.inspect(open, 'linked')).worktree!.isMain,
          isTrue,
        );
        expect(
          (await flow.inspector.inspectWorktree(open, path))?.isMain,
          isTrue,
        );
        final remotes = <String>[];
        final results = await flow.deleteMany(
          open,
          [
            await requestFor(flow, open, 'linked', removeWorktree: true),
            await requestFor(flow, open, 'origin/feature', remote: true),
          ],
          deleteRemote: (ref, sha) async {
            remotes.add(ref);
            return 'denied';
          },
        );
        expect(remotes, ['origin/feature']);
        expect(results.map((r) => r.error), [
          contains('main worktree'),
          'denied',
        ]);
        expect(Directory(path).existsSync(), isTrue);
      } finally {
        await fixture.dispose();
        await parent.delete(recursive: true);
      }
    },
  );
}
