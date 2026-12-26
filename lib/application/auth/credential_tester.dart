import 'package:gitopen/application/auth/auth_profile.dart';

/// Outcome of probing whether a credential actually authenticates. `ok` is null
/// when the host is not one that can tell.
typedef CredentialTestResult = ({bool? ok, String message});

/// Validates a saved [AuthProfile]'s credential against its host, so the UI
/// never has to shell out or make HTTP calls itself.
// ignore: one_member_abstracts
abstract interface class CredentialTester {
  /// Authenticates [profile] against its host and reports success + a message
  /// safe to show the user.
  Future<CredentialTestResult> test(AuthProfile profile);
}
