import 'dart:async';

/// A lock for async code: [run] calls execute one at a time, in the order
/// they were made. Dart runs on one thread, but every `await` lets other
/// code run in between, so a multi-step operation on shared files or tasks
/// needs this to avoid interleaving with another one.
///
/// Not reentrant: awaiting [run] from inside [run] on the same lock waits
/// forever.
class AsyncLock {
  Future<void> _last = Future.value();

  Future<T> run<T>(Future<T> Function() body) {
    final previous = _last;
    final completer = Completer<void>();
    _last = completer.future;
    return previous.then((_) => body()).whenComplete(completer.complete);
  }
}
