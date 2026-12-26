/// What git refuses in the name of a branch or a tag: `git check-ref-format`
/// in words. Null for a name it takes that is not one of the [taken] ones.
/// Empty is not a mistake yet.
String? refNameProblem(String name, {Set<String> taken = const {}}) {
  if (name.isEmpty) return null;
  if (taken.contains(name)) return '"$name" is already there.';
  if (name.contains(' ')) return 'A name cannot have spaces.';
  if (_refused.firstMatch(name)?[0] case final found?) {
    return found.codeUnitAt(0) < 0x20 || found == '\x7f'
        ? 'A name cannot have a character that does not show.'
        : 'A name cannot have "$found".';
  }
  if (name == 'HEAD' || name == '@') return 'Git keeps "$name" for itself.';
  if (name.startsWith('-')) return 'A name cannot start with "-".';
  if (name.endsWith('.')) return 'A name cannot end with "."';
  for (final part in name.split('/')) {
    if (part.isEmpty) return 'A "/" goes between two words.';
    if (part.startsWith('.')) return 'A word cannot start with "."';
    if (part.endsWith('.lock')) return 'A word cannot end with ".lock".';
  }
  return null;
}

/// [name] with dashes where git refuses it, or null when that gives no name to
/// offer.
String? dashedRefName(String name, {Set<String> taken = const {}}) {
  final offered = name
      .replaceAll(_refused, '-')
      .replaceAll(' ', '-')
      .split('/')
      .map(
        (part) => part
            .replaceAll(RegExp(r'\.lock$'), '-lock')
            .replaceAll(RegExp('-{2,}'), '-')
            .replaceAll(RegExp(r'^[-.]+|[-.]+$'), ''),
      )
      .where((part) => part.isNotEmpty)
      .join('/');
  return offered.isEmpty ||
          offered == name ||
          refNameProblem(offered, taken: taken) != null
      ? null
      : offered;
}

final _refused = RegExp(r'\.\.|@\{|[\x00-\x1f\x7f~^:?*\[\\]');
