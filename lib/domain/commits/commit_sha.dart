import 'package:equatable/equatable.dart';

final class CommitSha extends Equatable {

  CommitSha(String input) : value = _normalize(input);
  final String value;

  static String _normalize(String input) {
    if (input.trim().isEmpty) {
      throw ArgumentError('CommitSha cannot be empty');
    }
    if (!_hex.hasMatch(input)) {
      throw ArgumentError('CommitSha must be 4..64 hex chars');
    }
    return input.toLowerCase();
  }

  static final _hex = RegExp(r'^[0-9a-fA-F]{4,64}$');

  String short([int length = 7]) =>
      value.length <= length ? value : value.substring(0, length);

  @override
  String toString() => value;

  @override
  List<Object?> get props => [value];
}
