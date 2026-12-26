import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/auth/auth_spec.dart';
import 'package:gitopen/application/auth/git_url.dart';

void main() {
  test('remoteHost reads the host of every remote form', () {
    const hosts = {
      'https://github.com/o/r.git': 'github.com',
      'https://user@GitHub.com/o/r.git': 'github.com',
      'https://user:p@ss@github.com/o/r.git': 'github.com',
      'https://github.com:443/o/r.git': 'github.com',
      'https://git.example.com:8443/o/r': 'git.example.com:8443',
      'http://[::1]:3000/o/r': '[::1]:3000',
      'ssh://git@github.com:2222/o/r.git': 'github.com',
      'git@github.com:o/r.git': 'github.com',
      'github.com:o/r.git': 'github.com',
      r'C:\repos\r': null,
      'C:/repos/r': null,
      '../r.git': null,
      'file:///srv/r.git': null,
      'origin': null,
      '': null,
    };
    for (final MapEntry(key: url, value: host) in hosts.entries) {
      expect(remoteHost(url), host, reason: url);
    }
  });

  test('sameHost ignores case, scheme and the default port only', () {
    expect(sameHost('GitHub.com', 'github.com'), isTrue);
    expect(sameHost('https://github.com/', 'github.com'), isTrue);
    expect(sameHost('github.com:443', 'github.com'), isTrue);
    expect(sameHost('github.com:8443', 'github.com'), isFalse);
    expect(sameHost('github.com.evil.dev', 'github.com'), isFalse);
    expect(sameHost('', ''), isFalse);
  });

  test('credentialOrigin allows plain HTTP on this machine only', () {
    expect(credentialOrigin('https://u@h.dev:8443/r'), 'https://h.dev:8443');
    expect(credentialOrigin('git@h.dev:o/r'), 'https://h.dev');
    expect(credentialOrigin('http://127.0.0.1:80/r'), 'http://127.0.0.1');
    expect(credentialOrigin('http://localhost:81/r'), 'http://localhost:81');
    expect(credentialOrigin('http://h.dev/r'), isNull);
    expect(credentialOrigin('http://localhost.h.dev/r'), isNull);
    expect(isPlainHttp('http://h.dev/r'), isTrue);
    expect(isPlainHttp('http://127.0.0.1:80/r'), isFalse);
    expect(isPlainHttp('https://h.dev/r'), isFalse);
    expect(isPlainHttp('git@h.dev:o/r'), isFalse);
    expect(credentialOrigin('/srv/r'), isNull);
  });

  test('splitUrlCredential takes out secrets and keeps user names', () {
    expect(splitUrlCredential('https://bob:p%40s@h.dev/r.git'), (
      url: 'https://h.dev/r.git',
      auth: const AuthHttpsBasic(username: 'bob', password: 'p@s'),
    ));
    expect(splitUrlCredential('https://bob:100%@h.dev/r.git'), (
      url: 'https://h.dev/r.git',
      auth: const AuthHttpsBasic(username: 'bob', password: '100%'),
    ));
    expect(splitUrlCredential('https://ghp_abc@github.com/o/r'), (
      url: 'https://github.com/o/r',
      auth: const AuthHttpsBasic(username: 'ghp_abc', password: ''),
    ));
    for (final url in [
      'https://bob@h.dev/r.git',
      'https://bob:@h.dev/r.git',
      'https://h.dev/r@v1.git',
      'git@h.dev:o/r.git',
      '',
    ]) {
      expect(splitUrlCredential(url), (url: url, auth: null));
    }
  });

  test('repositoryNameOf names the folder as git does', () {
    const cases = {
      'https://github.com/meridian/tides.git': 'tides',
      ' https://github.com/meridian/tides/ ': 'tides',
      'https://github.com/meridian/tides.js': 'tides.js',
      'git@github.com:meridian/tides.git': 'tides',
      'git@host:tides.git': 'tides',
      'ssh://git@host:2222/team/tides': 'tides',
      r'D:\work\tides\.git': 'tides',
      '/srv/git/tides.git/': 'tides',
      'https://github.com': '',
      'https://github.com/': '',
      'https:': '',
      'tid': '',
      '': '',
    };
    for (final MapEntry(key: url, value: name) in cases.entries) {
      expect(repositoryNameOf(url), name, reason: url);
    }
  });

  test('redactSecrets cleans URLs and tokens inside text', () {
    const cases = {
      'Cloning https://user:token@host/x.git': 'Cloning https://host/x.git',
      "fatal: 'https://token@host/x' and http://a:b@c/d":
          "fatal: 'https://host/x' and http://c/d",
      'ssh://git:pw@host/x': 'ssh://git@host/x',
      'git@host:o/r.git': 'git@host:o/r.git',
      'https://host/x@v1': 'https://host/x@v1',
      'https://host/x?private_token=abc&a=1':
          'https://host/x?private_token=<redacted>&a=1',
      'http.extraheader=Authorization: Basic YWJj':
          'http.extraheader=Authorization: Basic <redacted>',
      'bad token ghp_abcdefghijklmnop': 'bad token <redacted>',
      'Author: a <a@b.c>': 'Author: a <a@b.c>',
    };
    for (final MapEntry(key: text, value: clean) in cases.entries) {
      expect(redactSecrets(text), clean);
    }
  });
}
