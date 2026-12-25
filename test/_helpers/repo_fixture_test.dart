import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'repo_fixture.dart';

void main() {
  group('RepoFixture', () {
    test('withLinearHistory creates n commits', () async {
      final f = await RepoFixture.withLinearHistory(5);
      try {
        final r = await Process.run('git', [
          'rev-list',
          '--count',
          'HEAD',
        ], workingDirectory: f.path);
        expect(r.exitCode, 0);
        expect(r.stdout.toString().trim(), '5');
        expect(f.headSha, isNotEmpty);
      } finally {
        await f.dispose();
      }
    });

    test('ignores the git configuration of the person', () async {
      final f = await RepoFixture.empty();
      try {
        final hook = p.join(f.path, '.git', 'hostile', 'pre-commit');
        File(hook)
          ..parent.createSync()
          ..writeAsStringSync('#!/bin/sh\nexit 1\n');
        if (!Platform.isWindows) Process.runSync('chmod', ['+x', hook]);
        final hooks = p.dirname(hook).replaceAll(r'\', '/');
        final ignored = File(p.join(f.path, '.git', 'ignored'))
          ..writeAsStringSync('*.txt\n');
        final config = File(p.join(f.path, '.git', 'person'))
          ..writeAsStringSync('''
[core]
	hooksPath = $hooks
	excludesFile = ${ignored.path.replaceAll(r'\', '/')}
	autocrlf = true
[commit]
	gpgsign = true
[tag]
	gpgsign = true
[gpg]
	program = no-such-program
''');
        Future<String> git(List<String> args) async {
          final r = await Process.run(
            'git',
            args,
            workingDirectory: f.path,
            environment: {'GIT_CONFIG_GLOBAL': config.path},
          );
          expect(r.exitCode, 0, reason: '$args ${r.stderr}');
          return r.stdout.toString().trim();
        }

        File(p.join(f.path, 'a.txt')).writeAsStringSync('a\n');
        await git(['add', '.']);
        await git(['commit', '-q', '-m', 'a']);
        await git(['tag', '-a', 'v1', '-m', 'v1']);
        expect(await git(['ls-files']), 'a.txt');
        expect(await git(['rev-parse', 'HEAD']), hasLength(40));
        File(p.join(f.path, 'a.txt')).deleteSync();
        await git(['checkout', '--', 'a.txt']);
        expect(File(p.join(f.path, 'a.txt')).readAsStringSync(), 'a\n');
      } finally {
        await f.dispose();
      }
    });

    test('empty creates an initialised repo with no commits', () async {
      final f = await RepoFixture.empty();
      try {
        expect(Directory(p.join(f.path, '.git')).existsSync(), isTrue);
        final r = await Process.run('git', [
          'rev-list',
          '--count',
          '--all',
        ], workingDirectory: f.path);
        expect(r.stdout.toString().trim(), '0');
      } finally {
        await f.dispose();
      }
    });

    test('withBranches creates master and feature', () async {
      final f = await RepoFixture.withBranches();
      try {
        final r = await Process.run('git', [
          'branch',
          '--list',
        ], workingDirectory: f.path);
        expect(r.stdout.toString(), contains('feature'));
        expect(r.stdout.toString(), contains('master'));
      } finally {
        await f.dispose();
      }
    });

    test('copy preserves history and isolates working-tree changes', () async {
      final original = await RepoFixture.withRebaseHistory();
      try {
        final copied = await original.copy();
        try {
          expect(copied.rebaseShas, original.rebaseShas);
          expect(copied.headSha, original.headSha);
          await File(p.join(copied.path, 'c3.txt')).writeAsString('changed\n');
          expect(
            await File(p.join(original.path, 'c3.txt')).readAsString(),
            'c3\n',
          );
          final status = await Process.run('git', [
            'status',
            '--short',
          ], workingDirectory: copied.path);
          expect(status.exitCode, 0);
          expect(status.stdout.toString(), contains('c3.txt'));
        } finally {
          await copied.dispose();
        }
      } finally {
        await original.dispose();
      }
    });

    test('submodule source is removed with its owning fixture', () async {
      final fixture = await RepoFixture.withSubmodule();
      final sourcePath = fixture.submoduleSourcePath;
      expect(Directory(sourcePath).existsSync(), isTrue);
      await fixture.dispose();
      expect(Directory(sourcePath).existsSync(), isFalse);
    });
  });
}
