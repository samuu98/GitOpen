import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:gitopen/application/providers.dart';
import 'package:gitopen/domain/repositories/repo_id.dart';
import 'package:gitopen/domain/repositories/repo_location.dart';
import 'package:gitopen/ui/working_copy/commit_compose.dart';

/// The message of a commit an undo took back, or with `back` false of one a
/// redo made again, until the box for it is on screen.
typedef ReturnedMessage = ({String text, bool back});

final StateProviderFamily<ReturnedMessage?, RepoId> returnedMessageProvider =
    StateProvider.family<ReturnedMessage?, RepoId>((_, _) => null);

/// Puts the message of an undone commit in the commit box of [child], before
/// what the user has typed there since.
class ReturnedMessageScope extends ConsumerStatefulWidget {
  const ReturnedMessageScope({
    required this.repo,
    required this.child,
    super.key,
  });
  final RepoLocation repo;
  final Widget child;

  @override
  ConsumerState<ReturnedMessageScope> createState() =>
      _ReturnedMessageScopeState();
}

class _ReturnedMessageScopeState extends ConsumerState<ReturnedMessageScope> {
  /// The box is not there while nothing has changed, and the changes of the
  /// commit take a moment to be read.
  Timer? _wait;

  @override
  void dispose() {
    _wait?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _wait?.cancel();
    if (ref.watch(returnedMessageProvider(widget.repo.id)) != null) {
      _wait = Timer.periodic(
        const Duration(milliseconds: 50),
        (_) => unawaited(_place()),
      );
    }
    return widget.child;
  }

  Future<void> _place() async {
    if (!mounted) return;
    final repo = widget.repo;
    final box = _box(context as Element);
    final message = ref.read(returnedMessageProvider(repo.id));
    if (box == null || message == null) return;
    ref.read(returnedMessageProvider(repo.id).notifier).state = null;
    final template = await ref.read(gitCommitTemplateReaderProvider).read(repo);
    if (!mounted) return;
    final typed = box.text.trim();
    if (!message.back) {
      if (typed == message.text) box.clear();
    } else if (typed.isEmpty || typed == template?.trim()) {
      box.text = message.text;
    } else if (!typed.startsWith(message.text)) {
      box.text = '${message.text}\n\n${box.text}';
    }
  }

  TextEditingController? _box(Element element, {bool inside = false}) {
    if (element.widget case EditableText(:final controller) when inside) {
      return controller;
    }
    TextEditingController? found;
    element.visitChildren((child) {
      found ??= _box(child, inside: inside || child.widget is CommitCompose);
    });
    return found;
  }
}
