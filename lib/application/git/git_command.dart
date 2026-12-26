import 'package:gitopen/application/auth/git_url.dart';

/// The shell a copied command is pasted in.
enum UserShell { powerShell, sh }

/// A git command an action ran, without secrets.
final class GitCommand {
  GitCommand(
    List<String> arguments, {
    required this.folder,
    this.hasInput = false,
    this.exitCode,
    this.time,
  }) : arguments = safeArguments(arguments);

  GitCommand.fromJson(Map<String, dynamic> json)
    : this(
        (json['args'] as List).cast(),
        folder: json['folder'] as String,
        hasInput: json['input'] as bool,
        exitCode: json['exit'] as int?,
        time: switch (json['ms']) {
          final int ms => Duration(milliseconds: ms),
          _ => null,
        },
      );

  final List<String> arguments;

  /// Where it ran.
  final String folder;

  /// The app wrote to its standard input, which a copy does not have.
  final bool hasInput;

  /// Null while it runs, or when it was never seen to end.
  final int? exitCode;
  final Duration? time;

  GitCommand ended(int exitCode, Duration time) => GitCommand(
    arguments,
    folder: folder,
    hasInput: hasInput,
    exitCode: exitCode,
    time: time,
  );

  GitCommand withInput() => GitCommand(
    arguments,
    folder: folder,
    hasInput: true,
    exitCode: exitCode,
    time: time,
  );

  /// As it can be pasted in [shell]. The folder is named only when it is not
  /// [from], the repository the user looks at.
  String line(UserShell shell, {String? from}) => [
    'git',
    if (folder != from) ...['-C', folder],
    ...arguments,
  ].map((argument) => quoteForShell(argument, shell)).join(' ');

  Map<String, dynamic> toJson() => {
    'args': arguments,
    'folder': folder,
    'input': hasInput,
    'exit': exitCode,
    'ms': time?.inMilliseconds,
  };
}

const _hidden = '<redacted>';

/// Settings whose value is a secret or the way to one.
final _secretSetting = RegExp(
  r'^(credential\..*|http\.(.*\.)?extraheader|core\.askpass)$',
  caseSensitive: false,
);
final _secretVariable = RegExp(
  r'\b(GITOPEN_CRED_\w+|GIT_ASKPASS|SSH_ASKPASS)=.*',
  caseSensitive: false,
  dotAll: true,
);

/// The [arguments] of a git command without tokens, passwords, credential
/// helpers, extra headers and askpass programs. The only place that removes
/// them, where the command is recorded.
List<String> safeArguments(List<String> arguments) {
  final result = <String>[];
  var hideNext = false;
  for (var i = 0; i < arguments.length; i++) {
    final argument = arguments[i];
    if (hideNext) {
      hideNext = false;
      // What `git config` is told to do with the setting comes before it.
      result.add(_hidden);
      continue;
    }
    const separate = {'-c', '--config', '--config-env'};
    if (separate.contains(argument) && i + 1 < arguments.length) {
      if (_isSecretAssignment(arguments[i + 1])) {
        i++;
        continue;
      }
    } else if (argument.startsWith('--config=') ||
        argument.startsWith('--config-env=')) {
      if (_isSecretAssignment(argument.substring(argument.indexOf('=') + 1))) {
        continue;
      }
    }
    hideNext = _secretSetting.hasMatch(argument);
    result.add(
      redactSecrets(argument).replaceAllMapped(
        _secretVariable,
        (match) => '${match[1]}=$_hidden',
      ),
    );
  }
  return result;
}

bool _isSecretAssignment(String setting) =>
    _secretSetting.hasMatch(setting.split('=').first);

final _plain = RegExp(r'^[\w./:+-][\w./:=+-]*$');

/// [argument] written so that [shell] passes it to git as one argument, as it
/// is.
String quoteForShell(String argument, UserShell shell) {
  switch (shell) {
    case UserShell.sh:
      return _plain.hasMatch(argument)
          ? argument
          : "'${argument.replaceAll("'", r"'\''")}'";
    case UserShell.powerShell:
      // PowerShell splits `-a.b` and `-a:b` in two.
      if (_plain.hasMatch(argument) &&
          !(argument.startsWith('-') && argument.contains(RegExp('[.:]')))) {
        return argument;
      }
      final quoted = _powerShellString(argument);
      final spaced = argument.contains(RegExp(r'\s'));
      if (argument.isNotEmpty &&
          !argument.contains('"') &&
          !(spaced && argument.endsWith(r'\'))) {
        return quoted;
      }
      // Windows PowerShell, before 7.3, does not escape these for a program.
      var escaped = argument.replaceAllMapped(
        RegExp(r'(\\*)"'),
        (match) => '${match[1]}${match[1]}\\"',
      );
      if (spaced) {
        escaped = escaped.replaceAllMapped(
          RegExp(r'(\\+)$'),
          (match) => '${match[1]}${match[1]}',
        );
      }
      if (argument.isEmpty) escaped = '""';
      return r'$(if ($PSNativeCommandArgumentPassing) '
          '{$quoted} else {${_powerShellString(escaped)}})';
  }
}

/// Nothing is special in a single-quoted string but the quotes, and PowerShell
/// takes the curly ones for the straight one.
String _powerShellString(String text) {
  final inside = text.replaceAllMapped(
    RegExp("['\u2018-\u201B]"),
    (match) => '${match[0]}${match[0]}',
  );
  return "'$inside'";
}
