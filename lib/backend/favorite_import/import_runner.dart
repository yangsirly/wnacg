import 'dart:async';

import 'import_checkpoint.dart';
import 'title_match.dart';

typedef ImportSearch =
    Future<List<({int id, String title})>> Function(String query);

class MatchProgress {
  const MatchProgress({
    required this.checkpoint,
    required this.completed,
    required this.total,
    required this.currentTitle,
  });

  final ImportCheckpoint checkpoint;
  final int completed;
  final int total;
  final String currentTitle;
}

class MatchRun {
  const MatchRun({required this.checkpoint, required this.paused});

  final ImportCheckpoint checkpoint;
  final bool paused;
}

/// Matches pending items one at a time. A challenge leaves that item pending
/// and sets [ImportCheckpoint.paused] so a later run can resume.
Future<MatchRun> matchPending({
  required ImportCheckpoint checkpoint,
  required ImportSearch search,
  required Future<void> Function(Duration delay) wait,
  String Function(String text)? fold,
  Duration gap = favoriteImportGap,
  bool Function()? cancelled,
  FutureOr<void> Function(MatchProgress progress)? onProgress,
}) async {
  final items = List<ImportItem>.of(checkpoint.items);
  final total = items
      .where((item) => item.phase == ImportItemPhase.pending)
      .length;
  var completed = 0;
  var searched = false;
  for (var i = 0; i < items.length; i++) {
    final item = items[i];
    if (item.phase != ImportItemPhase.pending) {
      continue;
    }
    if (cancelled?.call() == true) {
      return MatchRun(
        checkpoint: checkpoint.copyWith(
          items: items,
          paused: true,
          pauseReason: '已暂停',
        ),
        paused: true,
      );
    }
    if (searched) {
      await wait(gap);
      if (cancelled?.call() == true) {
        return MatchRun(
          checkpoint: checkpoint.copyWith(
            items: items,
            paused: true,
            pauseReason: '已暂停',
          ),
          paused: true,
        );
      }
    }
    final hasOverride = item.queryOverride.trim().isNotEmpty;
    final candidates = hasOverride
        ? <String>[item.queryOverride.trim()]
        : favoriteSearchQueries(item.title, author: item.author, fold: fold);
    var activeQuery = candidates.isEmpty ? '' : candidates.first;
    var nextCandidateIndex = 1;
    var retried = false;
    var usedFold = false;
    while (true) {
      if (cancelled?.call() == true) {
        return MatchRun(
          checkpoint: checkpoint.copyWith(
            items: items,
            paused: true,
            pauseReason: '已暂停',
          ),
          paused: true,
        );
      }
      try {
        final hits = await search(activeQuery);
        searched = true;
        if (hits.isEmpty && !hasOverride) {
          if (!usedFold && fold != null) {
            final folded = fold(activeQuery).trim();
            if (folded.isNotEmpty && folded != activeQuery) {
              usedFold = true;
              await wait(gap);
              if (cancelled?.call() == true) {
                return MatchRun(
                  checkpoint: checkpoint.copyWith(
                    items: items,
                    paused: true,
                    pauseReason: '已暂停',
                  ),
                  paused: true,
                );
              }
              activeQuery = folded;
              continue;
            }
          }
          if (nextCandidateIndex < candidates.length) {
            await wait(gap);
            if (cancelled?.call() == true) {
              return MatchRun(
                checkpoint: checkpoint.copyWith(
                  items: items,
                  paused: true,
                  pauseReason: '已暂停',
                ),
                paused: true,
              );
            }
            activeQuery = candidates[nextCandidateIndex++];
            usedFold = false;
            retried = false;
            continue;
          }
        }
        final match = rankSearchHits(
          externalTitle: item.title,
          author: item.author,
          hits: hits,
          fold: fold,
          queryOverride: activeQuery,
        );
        items[i] = applyTitleMatch(item, match);
        break;
      } catch (error) {
        searched = true;
        if (isImportChallenge(error)) {
          return MatchRun(
            checkpoint: checkpoint.copyWith(
              items: items,
              paused: true,
              pauseReason: '站点要求验证，已暂停。稍后可继续匹配。',
            ),
            paused: true,
          );
        }
        final retryAfter = importRetryAfter(error);
        if (!retried && retryAfter != null) {
          retried = true;
          await wait(paceDelay(retryAfter: retryAfter, gap: gap));
          if (cancelled?.call() == true) {
            return MatchRun(
              checkpoint: checkpoint.copyWith(
                items: items,
                paused: true,
                pauseReason: '已暂停',
              ),
              paused: true,
            );
          }
          continue;
        }
        items[i] = item.copyWith(
          phase: ImportItemPhase.failed,
          query: activeQuery,
        );
        break;
      }
    }
    completed++;
    if (onProgress != null) {
      await onProgress(
        MatchProgress(
          checkpoint: checkpoint.copyWith(
            items: List<ImportItem>.of(items),
            paused: false,
            pauseReason: '',
          ),
          completed: completed,
          total: total,
          currentTitle: item.title,
        ),
      );
    }
  }
  return MatchRun(
    checkpoint: checkpoint.copyWith(
      items: items,
      paused: false,
      pauseReason: '',
    ),
    paused: false,
  );
}
