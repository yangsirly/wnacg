import 'dart:async';

import 'import_checkpoint.dart';
import 'title_match.dart';

typedef ImportSearch =
    Future<List<({int id, String title})>> Function(String query);

typedef ImportRichSearch =
    Future<List<({int id, String title, String cover})>> Function(String query);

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

class SingleMatchResult {
  const SingleMatchResult({
    required this.item,
    required this.paused,
    this.pauseReason = '',
    this.searched = false,
  });

  final ImportItem item;
  final bool paused;
  final String pauseReason;
  final bool searched;
}

/// Matches a single pending item using [rankSearchHits] and [applyTitleMatch].
/// A challenge leaves [item] unchanged and sets [SingleMatchResult.paused].
Future<SingleMatchResult> matchSingleItem({
  required ImportItem item,
  required ImportSearch search,
  ImportRichSearch? richSearch,
  required Future<void> Function(Duration delay) wait,
  String Function(String text)? fold,
  Duration gap = favoriteImportGap,
  bool Function()? cancelled,
}) async {
  var searched = false;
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
      return SingleMatchResult(
        item: item,
        paused: true,
        pauseReason: '已暂停',
        searched: searched,
      );
    }
    try {
      final List<({int id, String title})> hits;
      Map<int, String>? coversById;
      if (richSearch != null) {
        final richHits = await richSearch(activeQuery);
        hits = <({int id, String title})>[
          for (final hit in richHits) (id: hit.id, title: hit.title),
        ];
        coversById = <int, String>{
          for (final hit in richHits)
            if (hit.cover.trim().isNotEmpty) hit.id: hit.cover.trim(),
        };
      } else {
        hits = await search(activeQuery);
      }
      searched = true;
      if (hits.isEmpty && !hasOverride) {
        if (!usedFold && fold != null) {
          final folded = fold(activeQuery).trim();
          if (folded.isNotEmpty && folded != activeQuery) {
            usedFold = true;
            await wait(gap);
            if (cancelled?.call() == true) {
              return SingleMatchResult(
                item: item,
                paused: true,
                pauseReason: '已暂停',
                searched: searched,
              );
            }
            activeQuery = folded;
            continue;
          }
        }
        if (nextCandidateIndex < candidates.length) {
          await wait(gap);
          if (cancelled?.call() == true) {
            return SingleMatchResult(
              item: item,
              paused: true,
              pauseReason: '已暂停',
              searched: searched,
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
        coversById: coversById,
        fold: fold,
        queryOverride: activeQuery,
      );
      return SingleMatchResult(
        item: applyTitleMatch(item, match),
        paused: false,
        searched: searched,
      );
    } catch (error) {
      searched = true;
      if (isImportChallenge(error)) {
        return SingleMatchResult(
          item: item,
          paused: true,
          pauseReason: '站点要求验证，已暂停。稍后可继续匹配。',
          searched: searched,
        );
      }
      final retryAfter = importRetryAfter(error);
      if (!retried && retryAfter != null) {
        retried = true;
        await wait(paceDelay(retryAfter: retryAfter, gap: gap));
        if (cancelled?.call() == true) {
          return SingleMatchResult(
            item: item,
            paused: true,
            pauseReason: '已暂停',
            searched: searched,
          );
        }
        continue;
      }
      return SingleMatchResult(
        item: item.copyWith(phase: ImportItemPhase.failed, query: activeQuery),
        paused: false,
        searched: searched,
      );
    }
  }
}

/// Matches pending items one at a time. A challenge leaves that item pending
/// and sets [ImportCheckpoint.paused] so a later run can resume.
Future<MatchRun> matchPending({
  required ImportCheckpoint checkpoint,
  required ImportSearch search,
  ImportRichSearch? richSearch,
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
    final single = await matchSingleItem(
      item: item,
      search: search,
      richSearch: richSearch,
      wait: wait,
      fold: fold,
      gap: gap,
      cancelled: cancelled,
    );
    if (single.searched) {
      searched = true;
    }
    if (single.paused) {
      return MatchRun(
        checkpoint: checkpoint.copyWith(
          items: items,
          paused: true,
          pauseReason: single.pauseReason,
        ),
        paused: true,
      );
    }
    items[i] = single.item;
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
