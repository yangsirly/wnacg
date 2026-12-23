import 'dart:async';

import 'import_checkpoint.dart';

enum BatchWriteKind { added, alreadyExists, skippedExisting, failed, paused }

class BatchWriteStep {
  const BatchWriteStep({
    required this.comicId,
    required this.kind,
    this.message = '',
  });

  final int comicId;
  final BatchWriteKind kind;
  final String message;
}

class BatchFavoriteProgress {
  const BatchFavoriteProgress({
    required this.step,
    required this.completed,
    required this.total,
    required this.comicId,
  });

  final BatchWriteStep step;
  final int completed;
  final int total;
  final int comicId;
}

class BatchFavoriteResult {
  const BatchFavoriteResult({
    required this.steps,
    required this.nextIndex,
    required this.paused,
    this.pauseReason = '',
  });

  final List<BatchWriteStep> steps;
  final int nextIndex;
  final bool paused;
  final String pauseReason;

  int get added => steps.where((s) => s.kind == BatchWriteKind.added).length;
  int get alreadyExists =>
      steps.where((s) => s.kind == BatchWriteKind.alreadyExists).length;
  int get skippedExisting =>
      steps.where((s) => s.kind == BatchWriteKind.skippedExisting).length;
  int get failed => steps.where((s) => s.kind == BatchWriteKind.failed).length;
}

class FavoriteIdsIncompleteException implements Exception {
  const FavoriteIdsIncompleteException(this.message, {this.cancelled = false});

  final String message;
  final bool cancelled;

  @override
  String toString() => message;
}

/// Walks favorite pages that the caller already resolved. Stops on an empty
/// page or when [page] passes `maxPage`. Throws [FavoriteIdsIncompleteException]
/// if cancelled or if [maxPages] is reached while more pages remain.
Future<Set<int>> collectFavoriteIds(
  Future<({List<int> ids, int maxPage})> Function(int page) readPage, {
  int maxPages = 200,
  bool Function()? cancelled,
}) async {
  final ids = <int>{};
  var page = 1;
  var maxPage = 1;
  while (page <= maxPage) {
    if (cancelled?.call() == true) {
      throw const FavoriteIdsIncompleteException('已暂停', cancelled: true);
    }
    if (page > maxPages) {
      throw const FavoriteIdsIncompleteException('收藏夹页数超过安全上限，未能确认完整已有列表');
    }
    final result = await readPage(page);
    if (cancelled?.call() == true) {
      throw const FavoriteIdsIncompleteException('已暂停', cancelled: true);
    }
    if (result.maxPage > maxPage) {
      maxPage = result.maxPage;
    }
    if (result.ids.isEmpty) {
      break;
    }
    for (final id in result.ids) {
      if (id > 0) {
        ids.add(id);
      }
    }
    page++;
  }
  return ids;
}

/// Serial favorite writes. Existing ids are skipped with no request.
/// "已收藏 / 请勿重复" is [BatchWriteKind.alreadyExists] and does not stop
/// the run. A challenge pauses and leaves [BatchFavoriteResult.nextIndex]
/// on the item that was not written.
Future<BatchFavoriteResult> runBatchFavorite({
  required List<int> comicIds,
  required Set<int> existingIds,
  required Future<void> Function(int comicId) favorite,
  required Future<void> Function(Duration delay) wait,
  int startIndex = 0,
  Duration gap = favoriteImportGap,
  bool Function()? cancelled,
  FutureOr<void> Function(BatchFavoriteProgress progress)? onProgress,
}) async {
  final steps = <BatchWriteStep>[];
  var wroteNetwork = false;
  for (var index = startIndex; index < comicIds.length; index++) {
    if (cancelled?.call() == true) {
      return BatchFavoriteResult(
        steps: steps,
        nextIndex: index,
        paused: true,
        pauseReason: '已暂停',
      );
    }
    final id = comicIds[index];
    if (id <= 0 || existingIds.contains(id)) {
      final step = BatchWriteStep(
        comicId: id,
        kind: BatchWriteKind.skippedExisting,
      );
      steps.add(step);
      if (onProgress != null) {
        await onProgress(
          BatchFavoriteProgress(
            step: step,
            completed: index + 1,
            total: comicIds.length,
            comicId: id,
          ),
        );
      }
      continue;
    }
    if (wroteNetwork) {
      await wait(gap);
      if (cancelled?.call() == true) {
        return BatchFavoriteResult(
          steps: steps,
          nextIndex: index,
          paused: true,
          pauseReason: '已暂停',
        );
      }
    }
    final outcome = await _writeOnce(
      id: id,
      favorite: favorite,
      wait: wait,
      gap: gap,
      cancelled: cancelled,
    );
    if (outcome == null) {
      return BatchFavoriteResult(
        steps: steps,
        nextIndex: index,
        paused: true,
        pauseReason: '已暂停',
      );
    }
    wroteNetwork = true;
    if (outcome.kind == BatchWriteKind.paused) {
      steps.add(outcome);
      return BatchFavoriteResult(
        steps: steps,
        nextIndex: index,
        paused: true,
        pauseReason: outcome.message,
      );
    }
    if (outcome.kind == BatchWriteKind.added ||
        outcome.kind == BatchWriteKind.alreadyExists) {
      existingIds.add(id);
    }
    steps.add(outcome);
    if (onProgress != null) {
      await onProgress(
        BatchFavoriteProgress(
          step: outcome,
          completed: index + 1,
          total: comicIds.length,
          comicId: id,
        ),
      );
    }
  }
  return BatchFavoriteResult(
    steps: steps,
    nextIndex: comicIds.length,
    paused: false,
  );
}

Future<BatchWriteStep?> _writeOnce({
  required int id,
  required Future<void> Function(int comicId) favorite,
  required Future<void> Function(Duration delay) wait,
  required Duration gap,
  bool Function()? cancelled,
}) async {
  for (var attempt = 0; attempt < 2; attempt++) {
    if (cancelled?.call() == true) {
      return null;
    }
    try {
      await favorite(id);
      return BatchWriteStep(comicId: id, kind: BatchWriteKind.added);
    } catch (error) {
      if (isAlreadyFavoritedSignal(error)) {
        return BatchWriteStep(
          comicId: id,
          kind: BatchWriteKind.alreadyExists,
          message: '已在收藏夹',
        );
      }
      if (isImportChallenge(error)) {
        return BatchWriteStep(
          comicId: id,
          kind: BatchWriteKind.paused,
          message: '站点要求验证，已暂停',
        );
      }
      if (attempt == 0) {
        final retryAfter = importRetryAfter(error);
        if (retryAfter != null) {
          await wait(paceDelay(retryAfter: retryAfter, gap: gap));
          if (cancelled?.call() == true) {
            return null;
          }
          continue;
        }
      }
      return BatchWriteStep(
        comicId: id,
        kind: BatchWriteKind.failed,
        message: '写入失败',
      );
    }
  }
  return BatchWriteStep(
    comicId: id,
    kind: BatchWriteKind.failed,
    message: '写入失败',
  );
}
