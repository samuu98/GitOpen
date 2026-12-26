import 'dart:async';
import 'dart:io';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/watch/repo_change.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/watch/io_repo_watcher.dart';
import 'package:path/path.dart' as p;

/// The folder at [path], whose watches a test ends as the system does.
class _Folder implements Directory {
  _Folder(this.path, this.watches);

  @override
  final String path;
  final List<StreamController<FileSystemEvent>> watches;

  @override
  bool existsSync() => true;

  @override
  Stream<FileSystemEntity> list({
    bool recursive = false,
    bool followLinks = true,
  }) => const Stream.empty();

  @override
  Stream<FileSystemEvent> watch({
    int events = FileSystemEvent.all,
    bool recursive = false,
  }) {
    final watch = StreamController<FileSystemEvent>();
    if (p.basename(path) == 'refs') watches.add(watch);
    return watch.stream;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _Folders extends IOOverrides {
  final List<StreamController<FileSystemEvent>> watches = [];

  @override
  Directory createDirectory(String path) => _Folder(path, watches);
}

void main() {
  /// Runs [body] over a watched repository. `watches` holds those of its refs,
  /// the live one last, and `changes` what was reported.
  void watching(
    void Function(
      FakeAsync async,
      List<StreamController<FileSystemEvent>> watches,
      List<RepoChange> changes,
      void Function() overflow,
    )
    body,
  ) {
    final folders = _Folders();
    IOOverrides.runWithIOOverrides(
      () => fakeAsync((async) {
        final changes = <RepoChange>[];
        const repo = RepoLocation(RepoId('r'), 'unused', 'r');
        final sub = IoRepoWatcher(
          recursive: true,
        ).changes(repo).listen(changes.add);
        async.flushMicrotasks();
        body(async, folders.watches, changes, () {
          folders.watches.last.addError(const FileSystemException('overflow'));
          unawaited(folders.watches.last.close());
          async.flushMicrotasks();
        });
        unawaited(sub.cancel());
        async.elapse(const Duration(minutes: 2));
      }),
      folders,
    );
  }

  test('refreshes once when the watch is back after an overflow', () {
    watching((async, watches, changes, overflow) {
      overflow();
      expect(changes, [RepoChange.head]);
      changes.clear();
      async.elapse(const Duration(seconds: 2));
      expect(watches, hasLength(2));
      expect(changes, [RepoChange.head]);
      async.elapse(const Duration(minutes: 5));
      expect(changes, hasLength(1));
    });
  });

  test('waits longer each time, and starts over once a watch lasted', () {
    watching((async, watches, changes, overflow) {
      overflow();
      async.elapse(const Duration(seconds: 2));
      overflow();
      async.elapse(const Duration(seconds: 3));
      expect(watches, hasLength(2));
      async.elapse(const Duration(seconds: 1));
      expect(watches, hasLength(3));

      async.elapse(const Duration(minutes: 2));
      overflow();
      async.elapse(const Duration(seconds: 2));
      expect(watches, hasLength(4));
    });
  });
}
