import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/application/active_workspace_provider.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/settings/app_settings.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/infrastructure/git/git_process_runner.dart';

import 'app_window.dart';
import 'graph_repo.dart';

/// The real git, noting what it is asked for.
final class CountingRunner extends GitProcessRunner {
  final List<String> asked = [];

  /// The command that fails, if any.
  String? failing;

  int count(String command) =>
      asked.where((line) => line.contains(command)).length;

  @override
  Future<Process> start(
    String workingDir,
    List<String> args, {
    Map<String, String> environment = const {},
    GitProcessStarter? startProcess,
  }) {
    asked.add(args.join(' '));
    if (failing case final command? when args.contains(command)) {
      throw GitProcessException(args, 128, 'fatal: the disk is gone');
    }
    return super.start(
      workingDir,
      args,
      environment: environment,
      startProcess: startProcess,
    );
  }
}

/// The real window over two real repositories, with the first one on screen.
class TwoRepos {
  TwoRepos._(this.tester, this.app, this.one, this.two, this.a, this.b);

  final WidgetTester tester;
  final AppWindow app;
  final GraphRepo one;
  final GraphRepo two;
  final RepoLocation a;
  final RepoLocation b;

  static Future<TwoRepos> open(
    WidgetTester tester, {
    int commits = 60,
    AppTheme theme = AppTheme.light,
    Size size = const Size(1200, 800),
    Future<void> Function(GraphRepo one, GraphRepo two)? prepare,
    List<Override> overrides = const [],
  }) async {
    late GraphRepo one;
    late GraphRepo two;
    await tester.runAsync(() async {
      one = await GraphRepo.create(commits);
      two = await GraphRepo.create(3);
      await prepare?.call(one, two);
    });
    final app = await AppWindow.open(
      tester,
      size: size,
      theme: theme,
      repoPath: one.path,
      overrides: overrides,
    );
    await app.waitFor(find.text('c$commits'));
    final repos = app.container.read(workspaceManagerProvider.notifier);
    final b = (await tester.runAsync(() => repos.open(two.path)))!.location;
    final a = app.container
        .read(workspaceManagerProvider)
        .firstWhere((w) => w.location.id != b.id)
        .location;
    return TwoRepos._(tester, app, one, two, a, b);
  }

  void show(RepoLocation repo) =>
      app.container.read(activeWorkspaceIdProvider.notifier).state = repo.id;

  /// Shows the second repository.
  Future<void> leave() async {
    show(b);
    await app.waitFor(find.text('c3'));
  }

  /// Lets the real git finish [action], which was started in the test.
  Future<void> ended(Future<Object?> action) async {
    var done = false;
    unawaited(action.whenComplete(() => done = true));
    while (!done) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  Future<void> close() async {
    await app.close();
    await tester.runAsync(one.dispose);
    await tester.runAsync(two.dispose);
  }
}
