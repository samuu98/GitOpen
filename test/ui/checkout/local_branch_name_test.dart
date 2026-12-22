import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/git/git_write_operations.dart';

void main() {
  test('remoteNameForBranch matches the longest configured remote', () {
    const remotes = ['origin', 'origin/team', 'upstream'];
    expect(remoteNameForBranch('origin/main', remotes), 'origin');
    expect(remoteNameForBranch('origin/team/feat/x', remotes), 'origin/team');
    expect(remoteNameForBranch('upstream/release/1.2', remotes), 'upstream');
    expect(remoteNameForBranch('unknown/release', remotes), isNull);
  });
}
