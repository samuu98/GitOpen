@Timeout(Duration(minutes: 4))
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/conflict_draft_store.dart';
import 'package:gitopen/domain/diff/merge_conflict.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/git_dir_conflict_draft_store.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';
import 'package:path/path.dart' as p;

import '../../_helpers/git_sandbox.dart';

void main() {
  late Directory root;
  late String dir;
  late String linked;
  late RepoLocation repo;

  /// The app as it is after a start.
  GitDirConflictDraftStore store() =>
      GitDirConflictDraftStore(GitProcessRunner());

  final KeptDraft draft = (
    source: utf8.encode('<<<<<<< a\nà\n=======\nb\n>>>>>>> b\n'),
    disk: null,
    markerSize: 7,
    current: 0,
    choices: {0: Choice.both},
    typed: {
      1: ['half a\r\n', 'line'],
    },
  );

  Future<void> conflict(String theirs) async {
    await git(linked, ['switch', '-q', '-C', theirs, 'base']);
    await commit(linked, {'a.txt': '$theirs\n', 'b.txt': '$theirs\n'});
    await git(linked, ['switch', '-q', 'mine']);
    await Process.run('git', ['merge', theirs], workingDirectory: linked);
  }

  setUp(() async {
    root = Directory(
      Directory.systemTemp
          .createTempSync('gitopen-drafts-')
          .resolveSymbolicLinksSync(),
    );
    dir = p.join(root.path, 'work');
    linked = p.join(root.path, 'linked');
    Directory(dir).createSync();
    await git(dir, ['init', '-q', '-b', 'main']);
    await identify(dir);
    await commit(dir, {'a.txt': 'one\n', 'b.txt': 'one\n'});
    await git(dir, ['branch', 'base']);
    await git(dir, ['worktree', 'add', '-q', '-b', 'mine', linked]);
    await commit(linked, {'a.txt': 'mine\n', 'b.txt': 'mine\n'});
    await conflict('topic');
    repo = RepoLocation(const RepoId('linked'), linked, 'linked');
  });
  tearDown(() => root.deleteSync(recursive: true));

  File file() => File(
    p.join(dir, '.git', 'worktrees', 'linked', GitDirConflictDraftStore.file),
  );

  test('a draft is there at the next start, until it is solved', () async {
    final first = await store().read(repo, 'a.txt');
    expect(first.draft, isNull);
    final writer = store();
    await Future.wait([
      writer.write(repo, 'a.txt', first.versions!, draft),
      writer.write(
        repo,
        'b.txt',
        (await store().read(repo, 'b.txt')).versions!,
        draft,
      ),
    ]);
    expect(file().existsSync(), isTrue);
    expect(File('${file().path}.new').existsSync(), isFalse);

    final kept = (await store().read(repo, 'a.txt')).draft!;
    expect(kept.source, draft.source);
    expect(kept.disk, isNull);
    expect((kept.markerSize, kept.current), (7, 0));
    expect(kept.choices, draft.choices);
    expect(kept.typed, draft.typed);
    // The other worktree has its own.
    final other = RepoLocation(const RepoId('work'), dir, 'work');
    expect((await store().read(other, 'a.txt')).draft, isNull);

    await writer.write(repo, 'a.txt', first.versions!, null);
    expect((await store().read(repo, 'a.txt')).draft, isNull);
    expect((await store().read(repo, 'b.txt')).draft, isNotNull);
    await writer.clear(repo);
    expect(file().existsSync(), isFalse);
  });

  test('another conflict on the same file does not get it', () async {
    final (:versions, draft: _) = await store().read(repo, 'a.txt');
    await store().write(repo, 'a.txt', versions!, draft);
    await git(linked, ['reset', '-q', '--merge']);
    await conflict('other');
    final now = await store().read(repo, 'a.txt');
    expect(now.versions, isNot(versions));
    expect(now.draft, isNull);
    expect(file().existsSync(), isFalse);
  });

  test('a file that cannot be read is ignored', () async {
    final (:versions, draft: _) = await store().read(repo, 'a.txt');
    for (final content in [
      '',
      '{"version": 1, "files": {"a.t',
      '[]',
      '{"version": 2, "files": {}}',
      '{"version": 1, "files": {"a.txt": 3}}',
      jsonEncode({
        'version': 1,
        'files': {
          'a.txt': {'versions': versions, 'source': 3},
        },
      }),
      jsonEncode({
        'version': 1,
        'files': {
          'a.txt': {
            'versions': versions,
            'source': 'not base64',
            'disk': null,
            'markerSize': 7,
            'current': 0,
            'choices': <String, String>{},
            'typed': <String, List<String>>{},
          },
        },
      }),
    ]) {
      file().writeAsStringSync(content);
      expect((await store().read(repo, 'a.txt')).draft, isNull);
      await store().write(repo, 'a.txt', versions!, draft);
      expect((await store().read(repo, 'a.txt')).draft, isNotNull);
    }
  });
}
