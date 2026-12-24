import 'package:gitopen/application/auth/auth_profile.dart';
import 'package:gitopen/application/auth/auth_profile_store.dart';

/// The saved accounts, in memory.
class FakeProfiles implements AuthProfileStore {
  FakeProfiles(this._all);
  final List<AuthProfile> _all;
  Error? failure;

  void add(AuthProfile profile) => _all.add(profile);
  void clear() => _all.clear();

  @override
  Future<AuthProfile?> get(String id) async =>
      (await list()).where((p) => p.id == id).firstOrNull;

  @override
  Future<List<AuthProfile>> list() async =>
      failure == null ? _all : throw failure!;

  @override
  Future<List<AuthProfile>> forHost(String host) async =>
      (await list()).where((p) => p.host == host).toList();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
