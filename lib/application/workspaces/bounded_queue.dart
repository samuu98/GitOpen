import 'dart:async';
import 'dart:collection';

/// Runs tasks in the order they come, at most [atOnce] at a time.
final class BoundedQueue {
  BoundedQueue(this.atOnce);

  final int atOnce;
  final Queue<Future<void> Function()> _waiting = Queue();
  int _running = 0;

  void add(Future<void> Function() task) {
    _waiting.add(task);
    _next();
  }

  void _next() {
    while (_running < atOnce && _waiting.isNotEmpty) {
      _running++;
      unawaited(_run(_waiting.removeFirst()));
    }
  }

  Future<void> _run(Future<void> Function() task) async {
    try {
      await task();
    } finally {
      _running--;
      _next();
    }
  }
}
