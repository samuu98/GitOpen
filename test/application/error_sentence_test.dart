import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/error_sentence.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/operations/operations_notifier.dart';
import 'package:gitopen/application/operations/running_operation.dart';

import '../_helpers/operations.dart';

void main() {
  test('says what went wrong without the name of the class', () {
    for (final (error, sentence) in <(Object, String)>[
      (StateError('No repository here'), 'No repository here'),
      (Exception('Download failed: HTTP 500'), 'Download failed: HTTP 500'),
      (const FormatException('Key path is required.'), 'Key path is required.'),
      (ArgumentError('Too short'), 'Too short'),
      (UnsupportedError('Not on this system'), 'Not on this system'),
      (TimeoutException('GitHub did not respond.'), 'GitHub did not respond.'),
      (TimeoutException(null, const Duration(seconds: 3)), 'It took too long.'),
      (PlatformException(code: 'x', message: 'No keyring'), 'No keyring'),
      (
        const GitReadException(GitErrorKind.other, 'fatal: bad object'),
        'fatal: bad object',
      ),
      (
        const FileSystemException('Cannot open file', r'D:\work\a.txt'),
        r"Cannot open file, path = 'D:\work\a.txt'",
      ),
      (const ProcessException('git', ['x'], 'Not found'), 'Not found'),
      // Text that went through toString on its way here.
      ('Bad state: Exception: Twice wrapped', 'Twice wrapped'),
      ('Error: from a hook', 'Error: from a hook'),
      ('Merge failed: conflict in a.txt', 'Merge failed: conflict in a.txt'),
      (Exception(), 'Something went wrong.'),
      ('', 'Something went wrong.'),
    ]) {
      expect(errorSentence(error), startsWith(sentence), reason: '$error');
    }
  });

  test('an operation keeps the sentence', () async {
    final operations = OperationsNotifier(InMemoryActivityLog());
    addTearDown(operations.dispose);
    final id = operations.start(OpKind.other, 'Open repository');
    operations.finishFailure(id, 'Bad state: No repository here');
    expect(operations.state.single.errorMessage, 'No repository here');
  });
}
