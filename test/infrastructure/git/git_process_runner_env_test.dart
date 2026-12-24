import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';

void main() {
  group('buildGitEnvironment', () {
    test('forces the C locale', () {
      final env = buildGitEnvironment();
      expect(env['LC_ALL'], 'C');
      expect(env['LANG'], 'C');
    });

    test('lets neither git nor ssh ask on a terminal', () {
      final env = buildGitEnvironment();
      expect(env['GIT_TERMINAL_PROMPT'], '0');
      expect(env['SSH_ASKPASS_REQUIRE'], 'force');
    });

    test('merges extra env without dropping the locale', () {
      final env = buildGitEnvironment({'GIT_TERMINAL_PROMPT': '0'});
      expect(env['GIT_TERMINAL_PROMPT'], '0');
      expect(env['LC_ALL'], 'C');
      expect(env['LANG'], 'C');
    });

    test('explicit command values override defaults', () {
      final env = buildGitEnvironment({'LC_ALL': 'it_IT.UTF-8'});
      expect(env['LC_ALL'], 'it_IT.UTF-8');
      expect(buildGitEnvironment()['GIT_EDITOR'], 'true');
      expect(
        buildGitEnvironment({
          'GIT_INDEX_FILE': 'temporary-index',
        })['GIT_INDEX_FILE'],
        'temporary-index',
      );
    });
  });
}
