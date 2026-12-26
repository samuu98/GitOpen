@Timeout(Duration(minutes: 4))
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/git/restore_points.dart';
import 'package:gitopen/application/operations/action_record.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/git_cli_file_history_reader.dart';
import 'package:gitopen/infrastructure/git/git_cli_log_reader.dart';
import 'package:gitopen/infrastructure/git/git_cli_lost_work.dart';
import 'package:gitopen/infrastructure/git/git_cli_read_operations.dart';
import 'package:gitopen/infrastructure/git/git_cli_restore_points.dart';
import 'package:gitopen/infrastructure/git/git_cli_write_operations.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';
import 'package:path/path.dart' as p;

import '../../_helpers/git_sandbox.dart';
import '../../_helpers/repo_fixture.dart';

void main() {
  late RepoFixture fixture;
  late String dir;
  late RepoLocation repo;
  final runner = GitProcessRunner();
  final reader = GitCliReadOperations(runner: runner);
  final writer = GitCliWriteOperations(runner: runner);
  final points = GitCliRestorePoints();

  /// Commits [content] with a signature git cannot verify, and says so.
  Future<String> signed(String content, String message) async {
    await commit(dir, {'a.txt': content}, message);
    final plain = await git(dir, ['cat-file', 'commit', 'HEAD']);
    write(
      dir,
      '.git/signed',
      plain.replaceFirst(
        '\n\n',
        '\ngpgsig -----BEGIN PGP SIGNATURE-----\n \n aGVsbG8=\n'
            ' -----END PGP SIGNATURE-----\n\n',
      ),
    );
    final made = (await git(dir, [
      ...['hash-object', '-t', 'commit', '-w', '--', '.git/signed'],
    ])).trim();
    await git(dir, ['update-ref', 'HEAD', made]);
    return made;
  }

  setUp(() async {
    fixture = await RepoFixture.withLinearHistory(1);
    dir = p.normalize(fixture.path);
    repo = RepoLocation(RepoId.newId(), dir, 'signed');
    await git(dir, ['config', 'core.autocrlf', 'false']);
    await git(dir, ['config', 'log.showSignature', 'true']);
  });
  tearDown(() => fixture.dispose());

  test('log.showSignature changes nothing the app reads', () async {
    final good = await sha(dir, 'HEAD');
    final shas = [
      for (final n in ['one', 'two', 'three']) await signed('$n\n', n),
    ];
    // The case is real: git complains before the commit.
    expect(
      await git(dir, ['log', '-1', '--format=%H']),
      isNot('${shas.last}\n'),
    );

    final history = await reader.getCommits(repo, const CommitQuery()).toList();
    expect(
      [for (final commit in history) commit.sha.value],
      [...shas.reversed, good],
    );
    expect(
      await reader.getCommitFullMessage(repo, CommitSha(shas.last)),
      'three',
    );
    expect(
      await readEditableCommitMessage(runner, repo, CommitSha(shas.last)),
      'three',
    );
    final versions = await GitCliFileHistoryReader(
      runner,
    ).versions(repo, 'a.txt');
    expect(
      [for (final version in versions.versions) version.sha.value],
      containsAll(shas),
    );

    await git(dir, ['switch', '-q', '-c', 'gone']);
    final gone = await signed('gone\n', 'lost');
    await git(dir, ['switch', '-q', 'master']);
    await git(dir, ['branch', '-q', '-D', 'gone']);
    final lost = await GitCliLostWork(runner: runner).find(repo).last;
    // The commits before their signature are lost too.
    final work = lost.work.singleWhere((work) => work.sha?.value == gone);
    expect(work.message, 'lost');

    expect(
      await writer.bisectStart(repo, shas.last, good),
      isA<GitSuccess<void>>(),
    );
    final state = await reader.getBisectState(repo);
    expect(state!.subject, anyOf('one', 'two'));
    await writer.bisectReset(repo);

    await points.offerUndo(
      repo,
      'Commit "four"',
      const RestoreWriteSet(head: true),
      () => signed('four\n', 'four'),
    );
    final saved = await points.list(repo) as GitSuccess<List<RestorePoint>>;
    final plan = await points.plan(repo, saved.value.first.id);
    expect((plan as GitSuccess<UndoPlan>).value.message, 'four');
  });

  test('the setting stays out of the commands on record', () async {
    final record = ActionRecord();
    const args = ['rev-parse', 'HEAD'];
    await record.record(() => runner.run(dir, args));
    expect(record.commands.single.arguments, args);
    List<String>? started;
    await (await runner.start(
      dir,
      args,
      startProcess: (executable, args, folder, environment) {
        started = args;
        return Process.start(executable, args, workingDirectory: folder);
      },
    )).exitCode;
    expect(started, ['-c', 'log.showSignature=false', ...args]);
  });
}
