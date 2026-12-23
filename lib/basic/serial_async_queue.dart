import 'dart:async';

/// FIFO serial async execution queue with error isolation and idle cleanup.
///
/// Each [run] call waits for any previously enqueued action to settle (whether
/// by value or error) before executing its own [action]. When the last queued
/// action completes, the internal tail reference is cleared to `null`.
class SerialAsyncQueue {
  Future<void>? _tail;

  /// Snapshot of the currently pending tail future, or `null` when idle.
  ///
  /// Callers can `await` this future to wait for in-flight work without
  /// enqueueing a new action.
  Future<void>? get pending => _tail;

  /// Executes [action] after all previously queued actions have completed.
  Future<T> run<T>(Future<T> Function() action) async {
    final previous = _tail;
    final current = Completer<void>();
    final currentFuture = current.future;
    _tail = currentFuture;
    try {
      if (previous != null) {
        await previous;
      }
      return await action();
    } finally {
      if (identical(_tail, currentFuture)) {
        _tail = null;
      }
      if (!current.isCompleted) {
        current.complete();
      }
    }
  }
}

/// Per-key FIFO serial async queue that evicts idle keys automatically.
///
/// Actions sharing the same key execute strictly in FIFO order; actions with
/// different keys execute independently without blocking one another.
class KeyedSerialAsyncQueue<K> {
  final Map<K, Future<void>> _tails = <K, Future<void>>{};

  /// Snapshot of the currently pending tail future for [key], or `null` when
  /// idle.
  Future<void>? pendingFor(K key) => _tails[key];

  /// Number of keys that currently have in-flight or queued work.
  int get activeKeyCount => _tails.length;

  /// Executes [action] after all previously queued actions for [key] have
  /// completed.
  Future<T> run<T>(K key, Future<T> Function() action) async {
    final previous = _tails[key];
    final current = Completer<void>();
    final currentFuture = current.future;
    _tails[key] = currentFuture;
    try {
      if (previous != null) {
        await previous;
      }
      return await action();
    } finally {
      if (identical(_tails[key], currentFuture)) {
        _tails.remove(key);
      }
      if (!current.isCompleted) {
        current.complete();
      }
    }
  }
}
