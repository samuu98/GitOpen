import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/auth/auth_spec.dart';
import 'package:gitopen/application/github/github_api.dart';
import 'package:gitopen/application/github/github_models.dart';
import 'package:gitopen/application/github/github_slug.dart';

void main() {
  group('githubSlugFromRemoteUrl', () {
    test('parses https URLs with and without .git', () {
      expect(
        githubSlugFromRemoteUrl('https://github.com/zN3utr4l/GitOpen.git'),
        (owner: 'zN3utr4l', repo: 'GitOpen'),
      );
      expect(
        githubSlugFromRemoteUrl('https://github.com/a/b'),
        (owner: 'a', repo: 'b'),
      );
    });

    test('parses ssh URLs', () {
      expect(
        githubSlugFromRemoteUrl('git@github.com:a/b.git'),
        (owner: 'a', repo: 'b'),
      );
    });

    test('parses every form git takes', () {
      for (final url in [
        'https://ada@github.com/a/b.git',
        'https://ada:secret@github.com/a/b.git',
        'https://GitHub.com/a/b',
        'https://github.com:443/a/b.git',
        'https://github.com/a/b/',
        'http://github.com/a/b.git',
        'ssh://git@github.com/a/b.git',
        'ssh://git@github.com:22/a/b.git',
        'ssh://git@ssh.github.com:443/a/b.git',
        'SSH://git@GITHUB.com/a/b',
        'git+ssh://git@github.com/a/b.git',
        'git://github.com/a/b.git',
        'git@GitHub.com:a/b.git',
        'github.com:a/b.git',
        'git@github.com:/a/b.git',
        ' git@github.com:a/b.git\n',
      ]) {
        expect(
          githubSlugFromRemoteUrl(url),
          (owner: 'a', repo: 'b'),
          reason: url,
        );
      }
      expect(
        githubSlugFromRemoteUrl('https://github.com/a-b/c.d_e.git'),
        (owner: 'a-b', repo: 'c.d_e'),
      );
    });

    test('another host never becomes GitHub', () {
      for (final url in [
        'https://www.github.com/a/b.git',
        'https://github.com.example.org/a/b.git',
        'https://github.com@example.org/a/b.git',
        'https://example.org/github.com/a/b.git',
        'https://github.com:8443/a/b.git',
        'https://notgithub.com/a/b.git',
        'git@example.org:github.com/a/b.git',
        'ssh://github.com@example.org/a/b.git',
        'file://github.com/a/b.git',
        '/srv/github.com/a/b.git',
        r'C:\github.com\a\b.git',
        'github.com/a/b',
      ]) {
        expect(githubSlugFromRemoteUrl(url), isNull, reason: url);
      }
    });

    test('null for non-github hosts and malformed URLs', () {
      expect(githubSlugFromRemoteUrl('https://gitlab.com/a/b.git'), isNull);
      expect(githubSlugFromRemoteUrl('git@bitbucket.org:a/b.git'), isNull);
      for (final path in ['', '/', '/onlyowner', '/a/b/pulls', '/a/b?x=1']) {
        expect(githubSlugFromRemoteUrl('https://github.com$path'), isNull);
      }
      expect(githubSlugFromRemoteUrl('git@github.com:'), isNull);
      expect(githubSlugFromRemoteUrl('not a url'), isNull);
    });
  });

  group('githubTokenOf', () {
    test('extracts OAuth and PAT tokens', () {
      expect(githubTokenOf(const AuthGitHubOauth('tok1')), 'tok1');
      expect(
        githubTokenOf(const AuthHttpsPat(username: 'u', token: 'tok2')),
        'tok2',
      );
    });

    test('null for ssh/basic/system/null specs', () {
      expect(githubTokenOf(const AuthSsh(privateKeyPath: 'k')), isNull);
      expect(
        githubTokenOf(const AuthHttpsBasic(username: 'u', password: 'p')),
        isNull,
      );
      expect(githubTokenOf(const AuthSystemDefault()), isNull);
      expect(githubTokenOf(null), isNull);
    });
  });

  group('CheckSummary.state', () {
    test('aggregates to none/pending/failure/success', () {
      const none = CheckSummary(total: 0, succeeded: 0, failed: 0, pending: 0);
      const ok = CheckSummary(total: 2, succeeded: 2, failed: 0, pending: 0);
      const bad = CheckSummary(total: 3, succeeded: 1, failed: 1, pending: 1);
      const wip = CheckSummary(total: 2, succeeded: 1, failed: 0, pending: 1);
      expect(none.state, CheckState.none);
      expect(ok.state, CheckState.success);
      expect(bad.state, CheckState.failure);
      expect(wip.state, CheckState.pending);
    });
  });
}
