// Pure, side-effect-free whole-folder scanner for opt-in local reading
// preferences. Never touches network/account APIs or storage directly; callers
// inject read callbacks and enforce session/epoch/throttling policies.

import 'package:wnacg/basic/entities.dart';

import 'recommend_models.dart';

class WholeFolderTagLookupCancelledException implements Exception {
  const WholeFolderTagLookupCancelledException();

  @override
  String toString() => 'large tag lookup cancelled';
}

/// Scans an entire official favorite folder sequentially from page 1 through
/// the server-reported last page without the quick-snapshot 5-page / 500-ID
/// caps.
///
/// Guarantees:
/// - Calls [checkActive] before and after every async read, after every
///   progress callback, and before returning.
/// - Throws immediately on malformed, missing, mismatched, unexpectedly empty,
///   or repeated pages, failed read callbacks, or when total unique valid works
///   or reported pages exceed [maxWholeFolderWorks]. Never silently truncates
///   or returns a partial snapshot.
/// - Does not retain [ComicSimple] objects across pages.
/// - Reuses sanitized [cachedTags] for works not in [localTaggedIds]. When
///   [readTags] is supplied, fetches tags sequentially and at most once per
///   remaining unique unmatched work ID (with no artificial delay; throttling
///   is the caller's responsibility).
/// - When [confirmLargeTagLookup] is supplied and at least 100 unmatched IDs
///   remain after all deduplication, asks once before the first detail read.
///   `true` reads every ID, `false` keeps all pages but uses local/cached data,
///   and `null` throws [WholeFolderTagLookupCancelledException].
/// - With [maxBooks], retains only the first N unique valid works in website
///   order (newest first), stops at the cutoff page, and excludes later items
///   from all tag lookup/confirmation work. `null` preserves the uncapped scan.
/// - Returns a sorted immutable [RecommendFolderSnapshot] with
///   `wholeFolder: true` and exact unique `missingTagCount` for the selected
///   scope.
Future<RecommendFolderSnapshot> scanWholeFolder({
  required int folderId,
  required String folderName,
  required Future<FetchComicResult> Function(int page) readPage,
  required Set<int> localTaggedIds,
  required void Function() checkActive,
  int? maxBooks,
  Map<int, List<String>> cachedTags = const <int, List<String>>{},
  Future<List<String>> Function(int id)? readTags,
  Future<bool?> Function(int missingCount)? confirmLargeTagLookup,
  void Function(int page, int maxPage)? onProgress,
  void Function(int done, int total)? onTagProgress,
  List<String>? Function(ComicSimple comic)? resolveCachedTags,
  Future<void> Function(int id, List<String> tags)? onTagsFetched,
  Future<void> Function()? flushCheckpoint,
}) async {
  checkActive();
  if (folderId < 0) {
    throw ArgumentError.value(folderId, 'folderId', 'must be >= 0');
  }
  if (maxBooks != null && (maxBooks < 1 || maxBooks > maxWholeFolderWorks)) {
    throw ArgumentError.value(
      maxBooks,
      'maxBooks',
      'must be between 1 and $maxWholeFolderWorks',
    );
  }

  try {
    final safeFolderName = sanitizeRecommendFolderName(
      folderName,
      folderId: folderId,
    );
    final localMatchedIds = <int>{};
    final fetchedTags = <int, List<String>>{};
    final unmatchedIds = <int>{};
    final negativeCachedIds = <int>{};
    var fetchedTagBytes = 0;

    void retainFetchedTags(int id, List<String> tags) {
      fetchedTagBytes += estimateRecommendFetchedTagEntryBytes(id, tags);
      if (fetchedTagBytes > maxWholeFolderFetchedTagBytes) {
        throw FormatException(
          '收藏夹补抓标签元数据超过安全字节上限（$maxWholeFolderFetchedTagBytes），已中止完整扫描',
        );
      }
      fetchedTags[id] = tags;
    }

    var totalSeenCount = 0;
    var page = 1;
    var fetchedPages = 0;
    var effectiveMaxPage = 1;
    var scopeReached = false;

    while (true) {
      checkActive();
      final pageResult = await readPage(page);
      checkActive();

      _validatePageHeader(requestedPage: page, pageResult: pageResult);
      if (page > 1 && pageResult.maxPage < effectiveMaxPage) {
        throw const FormatException('收藏夹总页数在扫描过程中意外缩小，已中止完整扫描');
      }
      effectiveMaxPage = pageResult.maxPage;
      fetchedPages = page;

      if (pageResult.comics.isEmpty) {
        if (page == 1 && effectiveMaxPage == 1) {
          onProgress?.call(1, 1);
          checkActive();
          break;
        }
        throw const FormatException('收藏夹返回异常空页，已中止完整扫描');
      }

      var newIdsOnPage = 0;

      for (final comic in pageResult.comics) {
        final id = comic.id;
        if (id <= 0) {
          throw const FormatException('收藏夹页面包含无效作品 ID');
        }
        if (localMatchedIds.contains(id) ||
            fetchedTags.containsKey(id) ||
            unmatchedIds.contains(id)) {
          continue;
        }
        if (maxBooks != null && totalSeenCount >= maxBooks) {
          scopeReached = true;
          break;
        }
        if (totalSeenCount >= maxWholeFolderWorks) {
          throw StateError('收藏夹作品数量超过安全上限（$maxWholeFolderWorks），已中止完整扫描');
        }
        newIdsOnPage++;
        totalSeenCount++;

        if (localTaggedIds.contains(id)) {
          localMatchedIds.add(id);
        } else {
          final fromResolver = resolveCachedTags?.call(comic);
          checkActive();
          if (fromResolver != null && fromResolver.isEmpty) {
            unmatchedIds.add(id);
            negativeCachedIds.add(id);
          } else {
            final rawCached = fromResolver ?? cachedTags[id];
            final normalizedCached = rawCached == null
                ? const <String>[]
                : normalizeRecommendTagList(rawCached);
            if (normalizedCached.isNotEmpty) {
              retainFetchedTags(id, normalizedCached);
            } else {
              unmatchedIds.add(id);
            }
          }
        }
        if (maxBooks != null && totalSeenCount == maxBooks) {
          scopeReached = true;
          break;
        }
      }

      if (page > 1 && newIdsOnPage == 0) {
        throw const FormatException('收藏夹分页出现重复页，已中止完整扫描');
      }

      onProgress?.call(page, effectiveMaxPage);
      checkActive();

      if (scopeReached || page >= effectiveMaxPage) {
        break;
      }
      page++;
    }

    if (readTags != null && unmatchedIds.isNotEmpty) {
      final pendingIds =
          unmatchedIds.where((id) => !negativeCachedIds.contains(id)).toList()
            ..sort();
      final total = pendingIds.length;
      if (total == 0) {
        await flushCheckpoint?.call();
        checkActive();
        return _buildWholeFolderSnapshot(
          folderId: folderId,
          folderName: safeFolderName,
          localMatchedIds: localMatchedIds,
          fetchedTags: fetchedTags,
          untaggedIds: unmatchedIds,
          missingTagCount: unmatchedIds.length,
          fetchedPages: fetchedPages,
          maxPage: effectiveMaxPage,
          maxBooks: maxBooks,
        );
      }
      if (total >= 100 && confirmLargeTagLookup != null) {
        checkActive();
        final shouldRead = await confirmLargeTagLookup(total);
        checkActive();
        if (shouldRead == null) {
          throw const WholeFolderTagLookupCancelledException();
        }
        if (!shouldRead) {
          await flushCheckpoint?.call();
          checkActive();
          return _buildWholeFolderSnapshot(
            folderId: folderId,
            folderName: safeFolderName,
            localMatchedIds: localMatchedIds,
            fetchedTags: fetchedTags,
            untaggedIds: unmatchedIds,
            missingTagCount: unmatchedIds.length,
            fetchedPages: fetchedPages,
            maxPage: effectiveMaxPage,
            maxBooks: maxBooks,
          );
        }
      }
      for (var i = 0; i < total; i++) {
        checkActive();
        final id = pendingIds[i];
        final rawTags = await readTags(id);

        final normalized = normalizeRecommendTagList(rawTags);
        if (normalized.isNotEmpty) {
          retainFetchedTags(id, normalized);
          unmatchedIds.remove(id);
          await onTagsFetched?.call(id, normalized);
          checkActive();
        }

        checkActive();
        onTagProgress?.call(i + 1, total);
        checkActive();
      }
    }

    await flushCheckpoint?.call();
    checkActive();
    return _buildWholeFolderSnapshot(
      folderId: folderId,
      folderName: safeFolderName,
      localMatchedIds: localMatchedIds,
      fetchedTags: fetchedTags,
      untaggedIds: unmatchedIds,
      missingTagCount: unmatchedIds.length,
      fetchedPages: fetchedPages,
      maxPage: effectiveMaxPage,
      maxBooks: maxBooks,
    );
  } catch (_) {
    // Preserve the original failure/cancellation while best-effort persisting
    // tags whose detail requests already completed successfully.
    try {
      await flushCheckpoint?.call();
    } catch (_) {}
    rethrow;
  }
}

void _validatePageHeader({
  required int requestedPage,
  required FetchComicResult pageResult,
}) {
  if (pageResult.currentPage < 1 || pageResult.maxPage < 1) {
    throw const FormatException('收藏夹分页元数据无效');
  }
  if (pageResult.currentPage != requestedPage) {
    throw const FormatException('收藏夹返回页码与请求不一致');
  }
  if (pageResult.maxPage < requestedPage) {
    throw const FormatException('收藏夹最大页数小于当前页码');
  }
  if (pageResult.maxPage > maxWholeFolderWorks) {
    throw const FormatException('收藏夹总页数超过安全上限');
  }
}

RecommendFolderSnapshot _buildWholeFolderSnapshot({
  required int folderId,
  required String folderName,
  required Set<int> localMatchedIds,
  required Map<int, List<String>> fetchedTags,
  required Set<int> untaggedIds,
  required int missingTagCount,
  required int fetchedPages,
  required int maxPage,
  required int? maxBooks,
}) {
  final sortedTaggedIds = <int>[...localMatchedIds, ...fetchedTags.keys]
    ..sort();
  final taggedSet = sortedTaggedIds.toSet();
  final sortedUntaggedIds =
      (untaggedIds.where((id) => id > 0 && !taggedSet.contains(id)).toList()
            ..sort())
          .take(maxRecommendUntaggedFolderExclusionIds)
          .toList(growable: false);
  final sortedFetchedTagKeys = fetchedTags.keys.toList()..sort();
  final sortedFetchedTags = <int, List<String>>{
    for (final id in sortedFetchedTagKeys) id: fetchedTags[id]!,
  };

  return RecommendFolderSnapshot(
    folderId: folderId,
    folderName: folderName,
    taggedWorkIds: List<int>.unmodifiable(sortedTaggedIds),
    untaggedWorkIds: List<int>.unmodifiable(sortedUntaggedIds),
    missingTagCount: missingTagCount,
    fetchedPages: fetchedPages,
    maxPage: maxPage < fetchedPages ? fetchedPages : maxPage,
    capturedAtMs: DateTime.now().millisecondsSinceEpoch,
    wholeFolder: true,
    maxBooks: maxBooks,
    fetchedTags: Map<int, List<String>>.unmodifiable(sortedFetchedTags),
  );
}
