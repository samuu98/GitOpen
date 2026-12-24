import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;
import 'package:win32/win32.dart';

/// `IO_REPARSE_TAG_MOUNT_POINT`: what Windows marks a junction with.
const _junctionTag = 0xA0000003;

/// What is at [path] for git. A Windows junction, which Dart shows as a link,
/// is a folder to it: it reads, writes and deletes what is behind it.
FileSystemEntityType gitType(String path) {
  final type = FileSystemEntity.typeSync(path, followLinks: false);
  return type == FileSystemEntityType.link && isJunction(path)
      ? FileSystemEntityType.directory
      : type;
}

bool isJunction(String path) {
  if (!Platform.isWindows || !FileSystemEntity.isLinkSync(path)) return false;
  final full = p.normalize(p.absolute(path));
  return using((arena) {
    final found = arena<WIN32_FIND_DATA>();
    final handle = FindFirstFile(
      // Without the prefix, long paths are not found.
      (full.startsWith(r'\\') ? full : '\\\\?\\$full').toNativeUtf16(
        allocator: arena,
      ),
      found,
    );
    if (handle == INVALID_HANDLE_VALUE) {
      throw FileSystemException('Cannot read the link', path);
    }
    FindClose(handle);
    return found.ref.dwReserved0 == _junctionTag;
  });
}

/// Creates a junction at [path], which must not exist.
Future<void> createJunction(String path, String target) async {
  // The shell takes the names from variables, so it reads nothing in them.
  final result = await Process.run(
    'cmd',
    ['/d', '/c', 'mklink', '/J', '%GITOPEN_LINK%', '%GITOPEN_TARGET%'],
    environment: {
      'GITOPEN_LINK': '"${p.normalize(path)}"',
      'GITOPEN_TARGET': '"$target"',
    },
  );
  if (result.exitCode != 0) {
    throw FileSystemException('Cannot create the junction again', path);
  }
}
