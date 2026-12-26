import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/ref_name.dart';

void main() {
  const refused = {
    'events page': 'events-page',
    'why?': 'why',
    'a..b': 'a-b',
    'a:b*c': 'a-b-c',
    r'win\path': 'win-path',
    'fix~1^2': 'fix-1-2',
    'at@{1}': 'at-1}',
    'tab\there': 'tab-here',
    '-dash': 'dash',
    '.hidden/x': 'hidden/x',
    'a/.b': 'a/b',
    'x.lock': 'x-lock',
    'x.lock/y': 'x-lock/y',
    'end.': 'end',
    '/a//b/': 'a/b',
    '[draft] new  page': 'draft]-new-page',
    '@': null,
    'HEAD': null,
    '???': null,
  };
  const accepted = [
    'main',
    'feature/wind-rose',
    'v1.0.0',
    'città',
    'a-',
    'fix#12',
    'a@b',
  ];

  test('says what git refuses, and offers a name it takes', () {
    for (final MapEntry(key: name, value: offered) in refused.entries) {
      expect(refNameProblem(name), isNotNull, reason: name);
      expect(dashedRefName(name), offered, reason: name);
    }
  });

  test('agrees with git', () {
    final names = [
      ...refused.keys,
      ...refused.values.nonNulls,
      ...accepted,
    ];
    for (final name in names) {
      final git = Process.runSync('git', [
        'check-ref-format',
        '--branch',
        name,
      ], workingDirectory: Directory.systemTemp.path);
      // "@" is the current commit to git, which is no name for a branch.
      if (name == '@') continue;
      expect(refNameProblem(name) == null, git.exitCode == 0, reason: name);
    }
  });

  test('a name in use is refused, and never offered', () {
    const taken = {'main', 'events-page'};
    expect(refNameProblem('main', taken: taken), contains('already'));
    expect(dashedRefName('main', taken: taken), isNull);
    expect(dashedRefName('events page', taken: taken), isNull);
    expect(refNameProblem('', taken: taken), isNull);
  });
}
