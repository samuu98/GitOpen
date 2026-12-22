import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:gitopen/infrastructure/git/git_process_runner.dart';
import 'package:path/path.dart' as p;

/// A loopback git host serving the bare repositories under [root] through
/// `git http-backend`. It accepts one account (none when [user] is null,
/// anyone when [open]) and records the credentials every request carried.
class GitHttpHost {
  GitHttpHost._(this._server, this.root, this.user, this.secret, this.open);

  static Future<GitHttpHost> start(
    Directory root, {
    String? user,
    String? secret,
    bool open = false,
  }) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final host = GitHttpHost._(server, root, user, secret, open);
    server.listen(host._handle);
    return host;
  }

  final HttpServer _server;
  final Directory root;
  final String? user;
  final String? secret;
  final bool open;

  /// `user:secret` of each request, or null when it carried none.
  final requests = <({String path, String? credential})>[];

  /// Answers accepted requests with a redirect to this origin.
  String? redirectTo;

  /// Handles accepted requests that are not for git itself.
  Future<bool> Function(HttpRequest request)? extra;

  String get host => '127.0.0.1:${_server.port}';
  String get origin => 'http://$host';

  Iterable<String> get credentials =>
      requests.map((r) => r.credential).nonNulls;

  Future<void> close() => _server.close(force: true);

  Future<void> _handle(HttpRequest request) async {
    final header = request.headers.value(HttpHeaders.authorizationHeader);
    final credential = header == null
        ? null
        : header.startsWith('Basic ')
        ? utf8.decode(base64.decode(header.substring(6)))
        : header;
    requests.add((path: request.uri.path, credential: credential));
    final response = request.response;
    if (!open && (user == null || credential != '$user:$secret')) {
      await request.drain<void>();
      response
        ..statusCode = HttpStatus.unauthorized
        ..headers.set('WWW-Authenticate', 'Basic realm="git"');
      return response.close();
    }
    if (redirectTo != null) {
      response
        ..statusCode = HttpStatus.found
        ..headers.set('Location', '$redirectTo${request.uri}');
      return response.close();
    }
    if (await extra?.call(request) ?? false) return;
    await _backend(request);
  }

  Future<void> _backend(HttpRequest request) async {
    final headers = request.headers;
    final body = await request.fold(BytesBuilder(), (b, d) => b..add(d));
    final process = await Process.start(
      'git',
      ['http-backend'],
      environment: {
        'GIT_PROJECT_ROOT': root.path,
        'GIT_HTTP_EXPORT_ALL': '1',
        'REQUEST_METHOD': request.method,
        'PATH_INFO': request.uri.path,
        'QUERY_STRING': request.uri.query,
        'CONTENT_TYPE': headers.value('content-type') ?? '',
        'CONTENT_LENGTH': '${body.length}',
        'HTTP_CONTENT_ENCODING': headers.value('content-encoding') ?? '',
        'GIT_PROTOCOL': headers.value('git-protocol') ?? '',
        'REMOTE_USER': user ?? 'anyone',
      },
    );
    process.stdin.add(body.takeBytes());
    await process.stdin.close();
    process.stderr.drain<void>().ignore();
    final out = (await process.stdout.fold(
      BytesBuilder(),
      (b, d) => b..add(d),
    )).takeBytes();
    var end = 0;
    while (!(out[end] == 13 && out[end + 2] == 13)) {
      end++;
    }
    final response = request.response;
    for (final line in latin1.decode(out.sublist(0, end)).split('\r\n')) {
      final colon = line.indexOf(':');
      final name = line.substring(0, colon);
      final value = line.substring(colon + 1).trim();
      if (name == 'Status') {
        response.statusCode = int.parse(value.split(' ').first);
      } else {
        response.headers.set(name, value);
      }
    }
    response.add(out.sublist(end + 4));
    await response.close();
  }
}

/// Runs git without the machine's configuration or credential helpers and
/// records the arguments of every process it launches.
class IsolatedGitRunner extends GitProcessRunner {
  IsolatedGitRunner(Directory home) : config = p.join(home.path, 'gitconfig') {
    File(config).writeAsStringSync(
      '[user]\n\tname = Test\n\temail = test@example.com\n'
      '[init]\n\tdefaultBranch = main\n',
    );
  }

  /// The only global configuration git reads.
  final String config;
  final launched = <List<String>>[];

  @override
  Future<Process> start(
    String workingDir,
    List<String> args, {
    Map<String, String> environment = const {},
    GitProcessStarter? startProcess,
  }) {
    launched.add(args);
    return super.start(
      workingDir,
      args,
      environment: {
        'GIT_CONFIG_GLOBAL': config,
        'GIT_CONFIG_NOSYSTEM': '1',
        'GIT_TERMINAL_PROMPT': '0',
        'GIT_ASKPASS': '',
        'SSH_ASKPASS': '',
        ...environment,
      },
      startProcess: startProcess,
    );
  }
}
