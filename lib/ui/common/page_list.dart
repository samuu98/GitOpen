import 'package:flutter/material.dart';

/// The focus of the list of a page, which a page shortcut gives it to.
final class ListFocusNode extends FocusNode {
  ListFocusNode({super.debugLabel, super.canRequestFocus, super.skipTraversal});

  /// What takes the keys in the list under [page]: the list, or its first row
  /// where each has a focus of its own. Null while there is no list.
  static FocusNode? under(FocusNode page) {
    final list = page.descendants.whereType<ListFocusNode>().firstOrNull;
    return list == null || list.canRequestFocus ? list : _firstIn(list);
  }

  static FocusNode? _firstIn(FocusNode node) {
    for (final child in node.children) {
      if (child.canRequestFocus && !child.skipTraversal) return child;
      if (_firstIn(child) case final inside?) return inside;
    }
    return null;
  }
}

/// The list of a page, where each row of [child] has a focus of its own.
class PageList extends StatefulWidget {
  const PageList({required this.child, super.key});
  final Widget child;

  @override
  State<PageList> createState() => _PageListState();
}

class _PageListState extends State<PageList> {
  final FocusNode _node = ListFocusNode(
    canRequestFocus: false,
    skipTraversal: true,
  );

  @override
  void dispose() {
    _node.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      Focus(focusNode: _node, includeSemantics: false, child: widget.child);
}
