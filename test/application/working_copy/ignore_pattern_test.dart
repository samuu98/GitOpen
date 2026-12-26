import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/working_copy/ignore_pattern.dart';

void main() {
  (String?, String?, String?) patterns(String path) => (
    ignorePattern(path, IgnoreTarget.file),
    ignorePattern(path, IgnoreTarget.ending),
    ignorePattern(path, IgnoreTarget.folder),
  );

  test('a file, those with its ending, and its folder', () {
    expect(patterns('out/logs/run.tar.gz'), (
      '/out/logs/run.tar.gz',
      '*.gz',
      '/out/logs/',
    ));
  });

  test('only what applies', () {
    expect(patterns('Makefile'), ('/Makefile', null, null));
    expect(patterns('.env'), ('/.env', null, null));
    expect(patterns('odd.'), ('/odd.', null, null));
    expect(patterns('a.b/notes'), ('/a.b/notes', null, '/a.b/'));
    // Another repository inside this one.
    expect(patterns('vendor/lib.git/'), (null, null, '/vendor/lib.git/'));
  });

  test('the characters of a pattern are escaped', () {
    expect(patterns(r'[a]*?/b\c.x[1] '), (
      r'/\[a]\*\?/b\\c.x\[1]\ ',
      r'*.x\[1]\ ',
      r'/\[a]\*\?/',
    ));
    expect(patterns('#a/!b'), ('/#a/!b', null, '/#a/'));
  });

  test('a name of more lines has no pattern', () {
    expect(patterns('a/b\n.txt'), (null, null, null));
  });
}
