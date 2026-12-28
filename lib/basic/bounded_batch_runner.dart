/// Default concurrency cap for batched network mutations across pager screens.
const int defaultBatchMutationConcurrency = 4;

/// Runs [task] over [items] using a bounded worker pool while preserving
/// original input order in the returned list.
///
/// Before claiming each item, a worker checks [shouldContinue]. When
/// [shouldContinue] returns `false`, all workers stop claiming further items
/// and unclaimed slots remain `null`.
///
/// The worker count is capped at `(items.length - 1).clamp(1, concurrency)`
/// for multi-item batches so a two-item batch leaves the second item queued
/// until the first worker finishes and rechecks session/host state.
Future<List<R?>> runBoundedBatchMutations<T, R>(
  List<T> items, {
  int concurrency = defaultBatchMutationConcurrency,
  required Future<R> Function(T item) task,
  bool Function()? shouldContinue,
}) async {
  final results = List<R?>.filled(items.length, null);
  if (items.isEmpty) {
    return results;
  }
  final normalizedConcurrency = concurrency < 1 ? 1 : concurrency;
  // Leave one mutation queued until a worker finishes and rechecks the
  // session. A two-item batch must not dispatch both requests up front.
  final workerCount = items.length <= 1
      ? 1
      : (items.length - 1).clamp(1, normalizedConcurrency);
  var stopped = false;
  var nextIndex = 0;

  Future<void> worker() async {
    while (!stopped && nextIndex < items.length) {
      if (shouldContinue != null && !shouldContinue()) {
        stopped = true;
        return;
      }
      final index = nextIndex++;
      results[index] = await task(items[index]);
    }
  }

  await Future.wait<void>(
    List<Future<void>>.generate(workerCount, (_) => worker()),
  );
  return results;
}
