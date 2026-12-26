import 'dart:convert';
import 'dart:io';

import 'package:gitopen/infrastructure/auth/dpapi_storage.dart';
import 'package:gitopen/infrastructure/auth/secret_tool_storage.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// A stored value that is there and cannot be read now. It is not absent: what
/// is written in its place is lost.
final class UnreadableEntry implements Exception {
  const UnreadableEntry(this.path);
  final String path;

  @override
  String toString() =>
      'Windows could not read "$path". Close the programs that may be using it '
      'and try again. If that does not help, move the file away and add the '
      'accounts again.';
}

/// Key-value storage behind the saved accounts.
abstract interface class AuthStorage {
  /// The value of [key], or null when absent. Throws when it is there and
  /// cannot be read.
  Future<String?> read(String key);
  Future<void> write(String key, String value);

  /// Completes only once [key] is gone.
  Future<void> delete(String key);
}

/// Where accounts are kept: DPAPI files on Windows; elsewhere the desktop's
/// secret service, plus a local file that lists only opaque account ids.
({AuthStorage secrets, AuthStorage index}) platformAuthStorage({
  required bool windows,
}) => windows
    ? (secrets: DpapiStorage.instance, index: DpapiStorage.instance)
    : (secrets: SecretToolStorage(), index: AuthIndexFiles());

/// Plain files for the values that are not secret.
final class AuthIndexFiles implements AuthStorage {
  AuthIndexFiles({Future<Directory> Function()? directory})
    : _directory = directory ?? credentialsDirectory;
  final Future<Directory> Function() _directory;

  Future<File> _file(String key) async =>
      credentialFile(await _directory(), key, 'json');

  @override
  Future<String?> read(String key) async {
    final file = await _file(key);
    return file.existsSync() ? file.readAsStringSync() : null;
  }

  @override
  Future<void> write(String key, String value) async =>
      replaceFile(await _file(key), utf8.encode(value));

  @override
  Future<void> delete(String key) async => deleteFile(await _file(key));
}

/// `<appSupport>/credentials`, created on first use.
Future<Directory> credentialsDirectory() async {
  final appData = await getApplicationSupportDirectory();
  return Directory(p.join(appData.path, 'credentials'))
    ..createSync(recursive: true);
}

/// The file of [key], made safe as a file name.
File credentialFile(Directory directory, String key, String extension) {
  final safe = key.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
  return File(p.join(directory.path, '$safe.$extension'));
}

/// Writes [bytes] beside [file] and renames them over it, so an interrupted
/// write leaves the previous content in place.
void replaceFile(File file, List<int> bytes) {
  _written(file)
    ..writeAsBytesSync(bytes, flush: true)
    ..renameSync(file.path);
}

/// Deletes [file], and what an interrupted write of it left behind.
void deleteFile(File file) {
  for (final copy in [_written(file), file]) {
    if (copy.existsSync()) copy.deleteSync();
  }
}

File _written(File file) => File('${file.path}.tmp');
