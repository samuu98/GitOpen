import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/auth/remote_auth.dart';
import 'package:gitopen/infrastructure/git/git_remote_url_reader.dart';

import '../../_helpers/git_http_host.dart';
import '../../_helpers/git_sandbox.dart';
import '../../_helpers/remote_sandbox.dart';

void main() {
  late RemoteSandbox box;
  late IsolatedGitRunner runner;

  setUp(() async {
    box = await RemoteSandbox.create();
    runner = IsolatedGitRunner(box.root);
  });
  tearDown(() => box.dispose());

  Future<List<String>> destinations(String url) => GitRemoteUrlReader(
    runner: runner,
  ).destinations(RemoteRequest(box.repo, remote: url));

  test('the credential of a URL is on no command line', () async {
    const url = 'https://bob:s3cret@git.example.com/x.git';
    expect(await destinations(url), [url]);
    expect(runner.launched.join(' '), isNot(contains('s3cret')));
  });

  test('insteadOf replaces the beginning of a URL like git', () async {
    for (final (to, from) in [
      ('https://mirror.example.com/', 'https://git.example.com/'),
      ('https://Team.example.com/', 'https://git.example.com/team/'),
      ('git@ssh.example.com:', 'work:'),
      ('https://signed.example.com/', 'https://bob@git.example.com/'),
    ]) {
      await git(box.dir, ['config', '--add', 'url.$to.insteadOf', from]);
    }
    for (final (url, result) in [
      ('https://git.example.com/x', 'https://mirror.example.com/x'),
      ('https://git.example.com/team/x', 'https://Team.example.com/x'),
      ('work:x', 'git@ssh.example.com:x'),
      ('https://bob@git.example.com/x', 'https://signed.example.com/x'),
      ('https://eve@git.example.com/x', 'https://eve@git.example.com/x'),
    ]) {
      expect(await destinations(url), [result]);
      final theirs = await git(box.dir, ['ls-remote', '--get-url', url]);
      expect(theirs.trim(), result);
    }
  });
}
