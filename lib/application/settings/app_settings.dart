import 'package:equatable/equatable.dart';
import 'package:flutter/widgets.dart';
import 'package:gitopen/application/auth/auth_resolver.dart' show AuthResolver;
import 'package:gitopen/application/git_identity/git_identity.dart';

enum AppTheme { dark, light }

/// Row height and line spacing of History.
enum GraphDensity { comfortable, compact }

enum DefaultPullStrategy { ffOnly, merge, rebase }

final class AppSettingsState extends Equatable {
  const AppSettingsState({
    this.theme = AppTheme.dark,
    this.externalEditorPath,
    this.defaultPullStrategy = DefaultPullStrategy.merge,
    this.commitSignoffDefault = false,
    this.gpgSignByDefault = false,
    this.fontSize = 12,
    this.fontFamily,
    this.githubClientId,
    this.autoUpdateCheck = true,
    this.autoRefresh = true,
    this.confirmPushPull = true,
    this.fileListsAsTree = false,
    this.graphDensity = GraphDensity.comfortable,
    this.reduceMotion = false,
    this.keybindings = const {},
    this.gitIdentities = const [],
    this.authRepoBindings = const {},
    this.pinnedBranches = const {},
    this.branchDrawerPinned = false,
    this.openedCommitHeight = defaultOpenedCommitHeight,
  });
  final AppTheme theme;
  final String? externalEditorPath;
  final DefaultPullStrategy defaultPullStrategy;
  final bool commitSignoffDefault;

  /// When true, the commit compose panel defaults its "Sign (GPG)" toggle on,
  /// so new commits are GPG-signed unless the user turns it off per-commit.
  final bool gpgSignByDefault;
  final int fontSize;
  final String? fontFamily;
  final String? githubClientId;
  final bool autoUpdateCheck;

  /// When true, the open repo is watched for outside changes (`.git`
  /// bookkeeping) and refreshed automatically — plus a refresh whenever the
  /// window regains focus.
  final bool autoRefresh;

  /// When true, Pull and Push from the toolbar first ask for confirmation.
  /// Defaults on; power users can turn it off in Settings → General.
  final bool confirmPushPull;

  /// When true, the working-copy file list and the commit file list render
  /// as a folder tree instead of flat paths. Shared by both lists.
  final bool fileListsAsTree;
  final GraphDensity graphDensity;

  /// Turns every movement into an immediate change, as the system setting does.
  final bool reduceMotion;
  final Map<String, LogicalKeySet> keybindings;
  final List<GitIdentity> gitIdentities;

  /// Per-repository binding from `RepoLocation.id` → `AuthProfile.id`.
  /// Used so that a workspace with two GitHub accounts on the same host
  /// always uses the right one — overrides the implicit "single profile
  /// per host" fallback in [AuthResolver].
  final Map<String, String> authRepoBindings;

  /// Per-repository pinned (favourite) local branches: `RepoLocation.id` →
  /// list of branch `fullName`s, surfaced in the "Pinned" drawer section.
  final Map<String, List<String>> pinnedBranches;

  /// Keeps the branch drawer open as a column beside the content.
  final bool branchDrawerPinned;

  /// Height of the commit opened in History, as the user left its lower edge.
  final double openedCommitHeight;
  static const double defaultOpenedCommitHeight = 320;

  AppSettingsState copyWith({
    AppTheme? theme,
    String? externalEditorPath,
    DefaultPullStrategy? defaultPullStrategy,
    bool? commitSignoffDefault,
    bool? gpgSignByDefault,
    int? fontSize,
    String? fontFamily,
    String? githubClientId,
    bool? autoUpdateCheck,
    bool? autoRefresh,
    bool? confirmPushPull,
    bool? fileListsAsTree,
    GraphDensity? graphDensity,
    bool? reduceMotion,
    Map<String, LogicalKeySet>? keybindings,
    List<GitIdentity>? gitIdentities,
    Map<String, String>? authRepoBindings,
    Map<String, List<String>>? pinnedBranches,
    bool? branchDrawerPinned,
    double? openedCommitHeight,
  }) {
    return AppSettingsState(
      theme: theme ?? this.theme,
      externalEditorPath: externalEditorPath ?? this.externalEditorPath,
      defaultPullStrategy: defaultPullStrategy ?? this.defaultPullStrategy,
      commitSignoffDefault: commitSignoffDefault ?? this.commitSignoffDefault,
      gpgSignByDefault: gpgSignByDefault ?? this.gpgSignByDefault,
      fontSize: fontSize ?? this.fontSize,
      fontFamily: fontFamily ?? this.fontFamily,
      githubClientId: githubClientId ?? this.githubClientId,
      autoUpdateCheck: autoUpdateCheck ?? this.autoUpdateCheck,
      autoRefresh: autoRefresh ?? this.autoRefresh,
      confirmPushPull: confirmPushPull ?? this.confirmPushPull,
      fileListsAsTree: fileListsAsTree ?? this.fileListsAsTree,
      graphDensity: graphDensity ?? this.graphDensity,
      reduceMotion: reduceMotion ?? this.reduceMotion,
      keybindings: keybindings ?? this.keybindings,
      gitIdentities: gitIdentities ?? this.gitIdentities,
      authRepoBindings: authRepoBindings ?? this.authRepoBindings,
      pinnedBranches: pinnedBranches ?? this.pinnedBranches,
      branchDrawerPinned: branchDrawerPinned ?? this.branchDrawerPinned,
      openedCommitHeight: openedCommitHeight ?? this.openedCommitHeight,
    );
  }

  @override
  List<Object?> get props => [
    theme,
    externalEditorPath,
    defaultPullStrategy,
    commitSignoffDefault,
    gpgSignByDefault,
    fontSize,
    fontFamily,
    githubClientId,
    autoUpdateCheck,
    autoRefresh,
    confirmPushPull,
    fileListsAsTree,
    graphDensity,
    reduceMotion,
    keybindings,
    gitIdentities,
    authRepoBindings,
    pinnedBranches,
    branchDrawerPinned,
    openedCommitHeight,
  ];
}
