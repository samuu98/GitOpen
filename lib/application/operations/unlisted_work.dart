import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';

/// Work that shows itself neither as busy nor in Activity, but that closing the
/// app would still cut in two.
final unlistedWorkProvider = Provider((_) => UnlistedWork());

class UnlistedWork {
  final List<({String name, RepoLocation repo})> running = [];

  Future<T> during<T>(
    String name,
    RepoLocation repo,
    Future<T> Function() work,
  ) async {
    final entry = (name: name, repo: repo);
    running.add(entry);
    try {
      return await work();
    } finally {
      running.remove(entry);
    }
  }
}
