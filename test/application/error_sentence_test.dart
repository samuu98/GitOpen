import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/error_sentence.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/application/operations/action_record.dart';
import 'package:gitopen/application/operations/operations_notifier.dart';
import 'package:gitopen/application/operations/running_operation.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';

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
      (
        '${TimeoutException(null, const Duration(seconds: 30))}',
        'It took too long.',
      ),
      ('', 'Something went wrong.'),
    ]) {
      expect(errorSentence(error), startsWith(sentence), reason: '$error');
    }
  });

  const hidden =
      'There is no repository at this address, or your account cannot see it.';
  const unread =
      'fatal: Could not read from remote repository.\n\n'
      'Please make sure you have the correct access rights\n'
      'and the repository exists.\n';
  const unable = "fatal: unable to access 'https://a.dev/x/': ";
  const ownership =
      "fatal: detected dubious ownership in repository at 'D:/Team's work'";
  for (final MapEntry(key: sentence, value: all) in {
    "D:/Team's work belongs to another user of this computer, so git leaves "
        'it alone. If you trust it, run the command shown in Activity.': [
      "$ownership\r\n'D:/Team's work' is owned by:\r\nother",
      'remote: $ownership\n$unread',
    ],
    'There is no repository at this address.': [
      "fatal: 'D:/none.git' does not appear to be a git repository\n$unread",
      "Cloning into 'x'...\nfatal: repository 'D:/none' does not exist\n",
      'fatal: https://a.dev/x/info/refs not valid: is this a git repository?',
    ],
    hidden: [
      "remote: Repository not found.\nfatal: repository 'x' not found\n",
      'ERROR: Repository not found.\n$unread',
      '${unable}The requested URL returned error: 404\n',
    ],
    'The server at this address was not found.': [
      '${unable}Could not resolve host: a.dev\n',
      'ssh: Could not resolve hostname a.dev: Name not known\n$unread',
    ],
    'There is no connection to the server.': [
      "${unable}Failed to connect to a.dev: Couldn't connect to server\n",
      '${unable}Recv failure: Connection was reset\n',
      'ssh: connect to host a.dev port 22: Connection timed out\n$unread',
    ],
    'The server refused access.': [
      'git@a.dev: Permission denied (publickey).\n$unread',
      'remote: Permission to a/x.git denied to ada.\n$unable error: 403\n',
      '${unable}The requested URL returned error: 403\n',
      "fatal: Authentication failed for 'https://a.dev/x/'\n",
      "fatal: could not read Username for 'https://a.dev': no prompts\n",
    ],
  }.entries) {
    test('says of a remote: $sentence', () {
      for (final said in all) {
        expect(errorSentence(said), sentence, reason: said);
        // As the exception of the process writes it.
        final whole = 'git fetch --progress origin failed (128): $said';
        expect(errorSentence(whole), sentence, reason: whole);
        // What tells a refused account reads the words themselves.
        expect(errorWords(said), said.trim());
      }
    });
  }

  test('what only sounds like a remote keeps its words', () {
    for (final said in [
      "fatal: could not create work tree dir 'x': Permission denied",
      'hook: Could not resolve host: npm.dev\nerror: failed to push some refs',
      'warning: Connection timed out in notes.txt',
      "hook: detected dubious ownership in repository at 'x'",
      "fatal: detected dubious ownership in repository at ''",
    ]) {
      expect(errorSentence(said), said);
    }
  });

  test('an operation keeps what git said under the sentence', () async {
    final log = InMemoryActivityLog();
    final operations = OperationsNotifier(log);
    addTearDown(operations.dispose);
    const said =
        "fatal: unable to access 'https://ada:secret@a.dev/x/': "
        'Could not resolve host: a.dev';
    const sentence = 'The server at this address was not found.';
    final id = operations.start(OpKind.fetch, 'Fetching origin');
    operations.finishFailure(id, 'git fetch failed (128): $said\n');
    final op = operations.state.single;
    expect(op.errorMessage, sentence);
    expect(op.stderrTail.single, contains('Could not resolve host: a.dev'));
    expect(op.stderrTail.single, isNot(contains('secret')));

    // Listed first and told later, it is one entry with one copy of the words.
    final listed = operations.add(
      'Delete origin/lamp',
      ActionRecord(),
      repo: const RepoLocation(RepoId('r'), '/r', 'r'),
      startedAt: DateTime(2026),
      quiet: true,
      error: said,
    );
    expect(operations.untold(said), listed);
    operations.tell(listed, error: said);
    expect(operations.state.first.errorMessage, sentence);
    expect(operations.state.first.stderrTail, hasLength(1));
  });

  test('the original advice can be read in Activity', () {
    final ops = OperationsNotifier(InMemoryActivityLog());
    addTearDown(ops.dispose);
    const said = "fatal: detected dubious ownership in repository at '/team'\n"
        "'/team' is owned by:\nother\n"
        'git config --global --add safe.directory /team';
    ops.finishFailure(ops.start(OpKind.push, 'Pushing'), said);
    final op = ops.state.single;
    expect(op.errorMessage, contains('/team belongs to another user'));
    expect(op.stderrTail.join('\n'), said);
  });

  test('an operation keeps the sentence', () async {
    final operations = OperationsNotifier(InMemoryActivityLog());
    addTearDown(operations.dispose);
    final id = operations.start(OpKind.other, 'Open repository');
    operations.finishFailure(id, 'Bad state: No repository here');
    expect(operations.state.single.errorMessage, 'No repository here');
  });
}
