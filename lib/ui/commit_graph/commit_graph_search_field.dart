import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gitopen/application/commit_search_provider.dart';
import 'package:gitopen/application/main_view_provider.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/common/search_box.dart';
import 'package:gitopen/ui/common/shortcut_label.dart';
import 'package:intl/intl.dart';

final _focusProvider = Provider<FocusNode>((ref) {
  final node = FocusNode(debugLabel: 'commit search');
  ref.onDispose(node.dispose);
  return node;
});

/// Goes to the commit search, from the shortcut or the palette.
void focusCommitSearch(WidgetRef ref) =>
    ref.read(_focusProvider).requestFocus();

/// Searches the commits of [repo] from any view, and shows History as soon as
/// there is something to look for. The text belongs to its repository and
/// stays in the field across the views.
class CommitGraphSearchField extends ConsumerStatefulWidget {
  const CommitGraphSearchField({required this.repo, super.key});

  /// Null while no repository is open: the field is off then.
  final RepoLocation? repo;

  @override
  ConsumerState<CommitGraphSearchField> createState() =>
      _CommitGraphSearchFieldState();
}

class _CommitGraphSearchFieldState
    extends ConsumerState<CommitGraphSearchField> {
  final TextEditingController _text = TextEditingController();

  /// Runs while the last keystrokes are not in the provider yet, so that
  /// typing doesn't fire a `git log` per character.
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(CommitGraphSearchField oldWidget) {
    super.didUpdateWidget(oldWidget);
    final old = oldWidget.repo;
    if (old?.id == widget.repo?.id) return;
    if (old != null && (_debounce?.isActive ?? false)) {
      _debounce!.cancel();
      final notifier = ref.read(commitSearchTextProvider(old.id).notifier);
      final typed = _text.text;
      // A provider cannot change while the widgets build.
      scheduleMicrotask(() => notifier.state = typed);
    }
    _load();
  }

  void _load() {
    final repo = widget.repo;
    _text.text = repo == null
        ? ''
        : ref.read(commitSearchTextProvider(repo.id));
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _text.dispose();
    super.dispose();
  }

  void _onChanged(String text) {
    _debounce?.cancel();
    if (text.isEmpty) return _apply();
    _debounce = Timer(const Duration(milliseconds: 300), _apply);
  }

  void _apply() {
    _debounce?.cancel();
    ref.read(commitSearchTextProvider(widget.repo!.id).notifier).state =
        _text.text;
    if (_text.text.trim().isNotEmpty) showView(ref, MainView.graph);
  }

  void _onEscape() {
    if (_text.text.isEmpty) {
      ref.read(_focusProvider).unfocus();
      return;
    }
    _text.clear();
    _apply();
  }

  @override
  Widget build(BuildContext context) {
    final repo = widget.repo;
    if (repo != null) {
      // Revealing a commit the search leaves out clears the search.
      ref.listen(commitSearchTextProvider(repo.id), (_, text) {
        if (text == _text.text || (_debounce?.isActive ?? false)) return;
        _text.text = text;
      });
    }
    final count = repo == null
        ? null
        : ref.watch(commitCountProvider(repo)).value;
    final binding = ref.watch(
      appSettingsProvider.select((s) => s.keybindings['searchCommits']),
    );
    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): _onEscape},
      child: Tooltip(
        message:
            '${withShortcut('Search the messages', binding)}\n'
            'author:name and touches:text narrow it down',
        child: SearchBox(
          controller: _text,
          focusNode: ref.watch(_focusProvider),
          enabled: repo != null,
          hint: switch (count) {
            null => 'Search commits',
            1 => 'Search 1 commit',
            _ =>
              'Search ${NumberFormat.decimalPattern('en').format(count)} '
                  'commits',
          },
          onChanged: _onChanged,
          onSubmitted: _apply,
        ),
      ),
    );
  }
}
