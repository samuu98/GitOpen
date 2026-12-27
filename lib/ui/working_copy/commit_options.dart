import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/application/working_copy/commit_draft.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/common/app_interactive_surface.dart';
import 'package:gitopen/ui/common/author_avatar.dart';
import 'package:gitopen/ui/common/shortcut_label.dart';
import 'package:gitopen/ui/theme/app_design_tokens.dart';
import 'package:gitopen/ui/theme/app_palette.dart';

final _identityProvider = FutureProvider.autoDispose
    .family<({String? name, String? email}), RepoLocation>(
      (ref, repo) => ref.read(gitIdentityServiceProvider).readEffective(repo),
    );

/// Under the message: how the commit is made, by whom, and whether its first
/// line is too long.
class CommitOptions extends ConsumerWidget {
  const CommitOptions({
    required this.repo,
    required this.draft,
    required this.onChange,
    required this.subject,
    super.key,
  });
  final RepoLocation repo;
  final CommitDraft draft;
  final void Function(CommitDraft Function(CommitDraft draft) change) onChange;
  final String subject;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(appSettingsProvider);
    final signOff = draft.signOff ?? settings.commitSignoffDefault;
    final sign = draft.sign ?? settings.gpgSignByDefault;
    final palette = AppPalette.of(context);
    final meta = AppTypography.of(context).meta.copyWith(color: palette.fg2);
    final identity = ref.watch(_identityProvider(repo)).value;
    final length = subject.length;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 14, 8),
      child: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 2,
        runSpacing: 2,
        children: [
          _Option(
            label: 'Amend',
            tooltip: withShortcut(
              'Put the changes into the last commit',
              settings.keybindings['amend'],
            ),
            on: draft.amend,
            onTap: () =>
                onChange((draft) => draft.copyWith(amend: !draft.amend)),
          ),
          _Option(
            label: 'Sign-off',
            tooltip: 'Add a line that says who signs it off',
            on: signOff,
            onTap: () => onChange((draft) => draft.copyWith(signOff: !signOff)),
          ),
          _Option(
            label: 'Sign',
            tooltip: 'Sign with the GPG key',
            on: sign,
            onTap: () => onChange((draft) => draft.copyWith(sign: !sign)),
          ),
          if (identity?.name case final name?)
            Tooltip(
              message: 'Committing as $name <${identity?.email ?? ''}>',
              child: Padding(
                padding: const EdgeInsets.only(left: 6),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    AuthorAvatar(name: name, email: identity?.email ?? ''),
                    const SizedBox(width: 6),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 96),
                      child: Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: meta,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          if (length > 50)
            Padding(
              padding: const EdgeInsets.only(left: 6),
              child: Text(
                'First line: $length characters, 50 read better',
                style: length > 72
                    ? meta.copyWith(color: palette.accentErr)
                    : meta,
              ),
            ),
        ],
      ),
    );
  }
}

class _Option extends StatelessWidget {
  const _Option({
    required this.label,
    required this.tooltip,
    required this.on,
    required this.onTap,
  });
  final String label;
  final String tooltip;
  final bool on;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return AppInteractiveSurface(
      onTap: onTap,
      tooltip: tooltip,
      semanticLabel: label,
      selected: on,
      selectedColor: Colors.transparent,
      alignment: null,
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      child: (context, visual) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            on ? Icons.check_box : Icons.check_box_outline_blank,
            size: 14,
            color: on ? palette.accentCurrent : palette.fg2,
          ),
          const SizedBox(width: 5),
          Text(
            label,
            style: AppTypography.of(
              context,
            ).body.copyWith(color: on ? palette.fg0 : palette.fg2),
          ),
        ],
      ),
    );
  }
}
