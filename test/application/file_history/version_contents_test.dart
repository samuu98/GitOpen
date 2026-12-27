import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/file_history/file_history_reader.dart';
import 'package:gitopen/application/file_history/version_contents.dart';
import 'package:gitopen/application/git/git_read_operations.dart';
import 'package:gitopen/application/git/git_result.dart';
import 'package:gitopen/domain/commits/commit_sha.dart';
import 'package:gitopen/domain/diff/file_diff.dart';
import 'package:gitopen/domain/files/file_content.dart';

/// Answers each read when told to.
class _Blobs implements BlobReader {
  final List<String> asked = [];
  Completer<FileContent>? pending;
  bool closed = false;

  @override
  Future<FileContent> read(String blob, {required int maxBytes}) {
    expect(pending, isNull, reason: 'one read at a time');
    asked.add(blob);
    return (pending = Completer<FileContent>()).future;
  }

  Future<void> answer([int size = 1]) async {
    final reading = pending!;
    pending = null;
    reading.complete(
      FileContent(exists: true, sizeBytes: size, bytes: Uint8List(size)),
    );
    await pumpEventQueue();
  }

  @override
  void stop() {
    final reading = pending!;
    pending = null;
    reading.completeError(const GitReadException(GitErrorKind.other, 'broken'));
  }

  @override
  void close() => closed = true;
}

FileVersion _version(int i, {bool deleted = false}) => FileVersion(
  sha: CommitSha('abcdef$i'),
  path: 'a.txt',
  change: deleted ? FileChangeKind.deleted : FileChangeKind.modified,
  summary: 'v$i',
  authorName: 'N',
  authorEmail: 'n@x.y',
  when: DateTime.utc(2026),
  blob: deleted ? null : 'b$i',
  parentBlob: i == 0 ? null : 'b${i - 1}',
);

void main() {
  late _Blobs blobs;
  late List<int> read;
  VersionContents contents(int count, {int keptBytes = 1 << 20}) =>
      VersionContents(
        blobs,
        [for (var i = 0; i < count; i++) _version(i)],
        onRead: read.add,
        keptBytes: keptBytes,
      );

  setUp(() {
    blobs = _Blobs();
    read = [];
  });

  test('reads the version, the one before it, then those ahead', () async {
    final sut = contents(100)..lookAt(50, forward: true);
    for (var i = 0; i < 5; i++) {
      await blobs.answer();
    }
    expect(blobs.asked.take(5), ['b50', 'b49', 'b51', 'b52', 'b48']);
    expect(read.first, 50);
    expect(sut[50]!.exists, isTrue);
    expect(sut[90], isNull);
  });

  test('a distant parent comes before the next version on the ruler', () async {
    final sut = VersionContents(blobs, [
      _version(0),
      for (var i = 2; i < 80; i++) _version(i),
      _version(1),
    ], onRead: read.add)..lookAt(79, forward: true);
    await blobs.answer();
    await blobs.answer();
    expect(blobs.asked.take(2), ['b1', 'b0']);
    expect(sut.parentOf(79), 0);
    expect(read, [79, 0]);
  });

  test('after a jump the new place is read next', () async {
    contents(200)
      ..lookAt(10, forward: true)
      ..lookAt(150, forward: false);
    await pumpEventQueue();
    expect(blobs.asked, ['b10', 'b150']);
    await blobs.answer();
    await blobs.answer();
    expect(blobs.asked.take(4), ['b10', 'b150', 'b149', 'b151']);
  });

  test('turning back does not turn a cancelled read into an error', () async {
    final sut = contents(200)
      ..lookAt(10, forward: true)
      ..lookAt(11, forward: true)
      ..lookAt(10, forward: false);
    await pumpEventQueue();
    expect(blobs.asked, ['b10', 'b10']);
    expect(sut.errorAt(10), isNull);
    await blobs.answer();
    expect(sut[10], isNotNull);
  });

  test('returning to cached text puts its comparison first', () async {
    final sut = contents(100)..lookAt(10, forward: true);
    await blobs.answer();
    sut.lookAt(12, forward: true);
    await pumpEventQueue();
    expect(blobs.asked.last, 'b12');
    sut.lookAt(10, forward: false);
    await pumpEventQueue();
    expect(blobs.asked.last, 'b9');
  });

  test('one blob shared by two versions wakes the current version', () async {
    final sut =
        VersionContents(blobs, [
            _version(0),
            _version(1),
            _version(0),
          ], onRead: read.add)
          ..lookAt(0, forward: true)
          ..lookAt(2, forward: true);
    await blobs.answer();
    expect(read, [2]);
    expect(sut[2], isNotNull);
  });

  test('forgets what is far when it holds too much', () async {
    final sut = contents(400, keptBytes: 100)..lookAt(0, forward: true);
    while (blobs.pending != null) {
      await blobs.answer(10);
    }
    expect(blobs.asked, hasLength(10), reason: 'no more than fits ahead');
    sut.lookAt(300, forward: true);
    await blobs.answer(10);
    await blobs.answer(10);
    expect(sut[300], isNotNull);
    expect(sut[299], isNotNull);
    expect(
      [for (var i = 0; i < 400; i++) ?sut[i]].length,
      lessThanOrEqualTo(10),
    );
  });

  test('keeps an error until it is asked again', () async {
    final sut = contents(1)..lookAt(0, forward: true);
    blobs.stop();
    await pumpEventQueue();
    expect('${sut.errorAt(0)}', 'broken');
    expect(read, [0]);
    sut.retry(0);
    expect(sut.errorAt(0), isNull);
    await blobs.answer();
    expect(sut[0], isNotNull);
  });

  test('a version without the file needs no read', () {
    final sut = VersionContents(blobs, [
      _version(0, deleted: true),
    ], onRead: read.add)..lookAt(0, forward: true);
    expect(sut[0]!.exists, isFalse);
    expect(blobs.asked, isEmpty);
    sut.close();
    expect(blobs.closed, isTrue);
  });

  test('decodes text by the rules of git', () {
    void expectText(
      List<int> bytes,
      List<String> lines,
      LineEnding ending, {
      required bool closed,
    }) {
      final text = VersionText.decode(Uint8List.fromList(bytes))!;
      expect(text.lines, lines);
      expect((text.ending, text.closed), (ending, closed));
    }

    expectText(const [], [], LineEnding.none, closed: true);
    expectText(utf8.encode('è'), ['è'], LineEnding.none, closed: false);
    expectText(utf8.encode('a\n\n'), ['a', ''], LineEnding.lf, closed: true);
    expectText(
      utf8.encode('a\r\nb'),
      ['a', 'b'],
      LineEnding.crlf,
      closed: false,
    );
    expectText(
      utf8.encode('a\r\nb\n'),
      ['a', 'b'],
      LineEnding.mixed,
      closed: true,
    );
    expectText(const [0xe8, 0x0a], ['è'], LineEnding.lf, closed: true);
    expect(
      VersionText.decode(Uint8List.fromList(const [0x61, 0, 0x62])),
      isNull,
    );
  });
}
