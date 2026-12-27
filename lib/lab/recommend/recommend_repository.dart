import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/configs/login_state.dart';
import 'package:wnacg/lab/shelf/shelf_models.dart';
import 'package:wnacg/lab/shelf/shelf_repository.dart';
import 'package:wnacg/lab/shelf/shelf_store.dart';

import 'comic_tag_cache.dart';
import 'folder_tag_checkpoint.dart';
import 'recommend_models.dart';

/// Default local browsing-history join cap when reading preference is enabled.
const int defaultRecommendHistoryLimit = 500;

/// Hard cap on sequential read-only official folder pages fetched per explicit
/// user batch action.
const int maxRecommendFolderBatchPages = 5;

/// In-RAM deduplication bound for untagged official folder work IDs (never
/// persisted to disk).
const int maxRecommendSeenUntaggedInMemory = 2000;

/// On-demand read-only local data source joining real `view_log` history by ID
/// with existing local `downloads` and `ShelfMarker` tags.
///
/// Must ONLY be called after the user explicitly opts in (`enabled == true`).
abstract class RecommendLocalDataSource {
  Future<RecommendLocalDataset> loadTaggedLocalData({
    int historyLimit = defaultRecommendHistoryLimit,
  });
}

/// Default local data source reusing [ShelfRepository] strictly read-only,
/// joined with persisted [ComicTagCache] metadata and an unbounded ID-only
/// `view_log` exclusion index.
class ShelfBackedRecommendLocalDataSource implements RecommendLocalDataSource {
  final ShelfRepository _shelfRepository;
  final ComicTagCache? _tagCache;
  final String Function()? _siteOriginProvider;
  final Future<Set<int>> Function()? _allViewedIdsLoader;

  ShelfBackedRecommendLocalDataSource({
    ShelfRepository? shelfRepository,
    ComicTagCache? tagCache,
    String Function()? siteOriginProvider,
    Future<Set<int>> Function()? allViewedIdsLoader,
  }) : _shelfRepository = shelfRepository ?? SqliteShelfRepository(),
       _tagCache = tagCache,
       _siteOriginProvider = siteOriginProvider,
       _allViewedIdsLoader = allViewedIdsLoader;

  String _resolveSiteOrigin() {
    try {
      final raw = _siteOriginProvider != null
          ? _siteOriginProvider()
          : host_config.host;
      return normalizeComicTagCacheOrigin(raw);
    } catch (_) {
      return '';
    }
  }

  Future<Set<int>> _loadExtraKnownWorkIdsBestEffort(
    SqliteShelfRepository? sqliteRepo,
  ) async {
    try {
      if (_allViewedIdsLoader != null) {
        return await _allViewedIdsLoader();
      }
      if (sqliteRepo != null) {
        return await sqliteRepo.loadAllViewedComicIds();
      }
    } catch (_) {
      // Best-effort unbounded ID index; fall back to snapshot items on error.
    }
    return const <int>{};
  }

  Future<Map<int, ComicTagCacheEntry>> _lookupCachedMetadataBestEffort(
    String origin,
    Iterable<int> workIds,
  ) async {
    if (origin.isEmpty) {
      return const <int, ComicTagCacheEntry>{};
    }
    try {
      final cache = _tagCache ?? sharedComicTagCache;
      return await cache.lookupEntryBatchAsync(
        origin,
        workIds,
        allowExpiredNonEmpty: true,
      );
    } catch (_) {
      // Corrupt or unavailable tag cache must never break local dataset load.
      return const <int, ComicTagCacheEntry>{};
    }
  }

  /// Hydrates omitted detail fields (`host`, `cover`, `coverPath`, etc.) on a
  /// projected [ShelfItem] via primary-key lookup when backed by
  /// [SqliteShelfRepository].
  Future<ShelfItem> hydrateItemForDetail(ShelfItem item) async {
    final repo = _shelfRepository;
    if (repo is SqliteShelfRepository) {
      return repo.hydrateItemForDetail(item);
    }
    return item;
  }

  @override
  Future<RecommendLocalDataset> loadTaggedLocalData({
    int historyLimit = defaultRecommendHistoryLimit,
    bool forceReload = false,
  }) async {
    final repo = _shelfRepository;
    if (repo is SqliteShelfRepository) {
      // Stage 1: load markers (reusing in-memory cache unless forced),
      // projected active downloads, projected recent histories, and all viewed
      // comic IDs concurrently.
      final stage1 = await Future.wait<Object>(<Future<Object>>[
        repo.loadProjectedCore(
          historyLimit: historyLimit,
          forceReloadMarkers: forceReload,
        ),
        _loadExtraKnownWorkIdsBestEffort(repo),
      ]);

      final core =
          stage1[0]
              as ({
                Map<int, ShelfMarker> markers,
                List<ShelfDownloadRecord> downloads,
                List<ShelfHistoryRecord> recentHistories,
                bool hasMoreHistory,
                ShelfMarkerStorageException? storageIssue,
              });
      final extraKnownWorkIds = stage1[1] as Set<int>;

      final historyById = <int, ShelfHistoryRecord>{
        for (final record in core.recentHistories) record.comicId: record,
      };
      final missingIds = <int>{
        for (final d in core.downloads)
          if (!historyById.containsKey(d.id)) d.id,
        for (final id in core.markers.keys)
          if (!historyById.containsKey(id)) id,
      }.toList(growable: false);

      final candidateIds = <int>{
        for (final d in core.downloads)
          if (!d.deleting) d.id,
        for (final entry in core.markers.entries)
          if (entry.value.isNotEmpty) entry.key,
        for (final record in core.recentHistories)
          if (record.hasBrowsingMetadata) record.comicId,
      };

      final origin = _resolveSiteOrigin();

      // Stage 2: run supplemental projected view_log queries and tag cache
      // batch lookup concurrently once candidate IDs are known.
      final stage2 = await Future.wait<Object>(<Future<Object>>[
        missingIds.isEmpty
            ? Future<List<ShelfHistoryRecord>>.value(
                const <ShelfHistoryRecord>[],
              )
            : repo.loadProjectedViewLogsByIds(missingIds),
        (origin.isEmpty || candidateIds.isEmpty)
            ? Future<Map<int, ComicTagCacheEntry>>.value(
                const <int, ComicTagCacheEntry>{},
              )
            : _lookupCachedMetadataBestEffort(origin, candidateIds),
      ]);

      final supplemental = stage2[0] as List<ShelfHistoryRecord>;
      final cachedMetadataById = stage2[1] as Map<int, ComicTagCacheEntry>;

      for (final record in supplemental) {
        historyById[record.comicId] = record;
      }

      final items = mergeShelfItems(
        histories: historyById.values.toList(growable: false),
        downloads: core.downloads,
        markers: core.markers,
      );

      return buildRecommendLocalDataset(
        items,
        shelfStorageIssue: core.storageIssue,
        cachedMetadataById: cachedMetadataById,
        extraKnownWorkIds: extraKnownWorkIds,
      );
    }

    // Fallback path for non-SQLite ShelfRepository implementations and fakes.
    final snapshot = await repo.load(historyLimit: historyLimit);
    final extraKnownWorkIds = await _loadExtraKnownWorkIdsBestEffort(null);
    final origin = _resolveSiteOrigin();
    final cachedMetadataById = (origin.isNotEmpty && snapshot.items.isNotEmpty)
        ? await _lookupCachedMetadataBestEffort(
            origin,
            snapshot.items.map((item) => item.comicId),
          )
        : const <int, ComicTagCacheEntry>{};

    return buildRecommendLocalDataset(
      snapshot.items,
      shelfStorageIssue: snapshot.storageIssue,
      cachedMetadataById: cachedMetadataById,
      extraKnownWorkIds: extraKnownWorkIds,
    );
  }
}

/// Strictly read-only access to existing official favorite folder APIs.
///
/// - Never writes, creates, renames, or deletes online favorites/folders.
/// - Never fetches comic detail pages or silently paginates.
/// - Exposes an in-memory [sessionScopeKey] solely to abort stale in-flight
///   requests if account/host/login state changes; never persisted or displayed.
abstract class OfficialFolderSource {
  bool get isLoggedIn;

  /// Opaque in-memory scope key used to guard against cross-account or
  /// post-logout race conditions. Never persisted, logged, or rendered.
  String get sessionScopeKey;

  /// Explicitly lists available official favorite folders (single read-only GET).
  Future<List<FavoritesPartitionDto>> listFolders();

  /// Explicitly fetches a single page of one chosen official folder (read-only GET).
  Future<FetchComicResult> fetchFolderPage(int folderId, int page);
}

final Map<String, ({account.AccountSessionToken token, int gen})>
_accountSessionScopes =
    <String, ({account.AccountSessionToken token, int gen})>{};
int _accountSessionGenSeq = 0;

int _currentAccountSessionGen(String currentHost) {
  if (currentHost.isEmpty) {
    return 0;
  }
  try {
    final token = account.currentSessionToken(host: currentHost);
    final existing = _accountSessionScopes[token.origin];
    if (existing != null &&
        existing.token == token &&
        account.isCurrentSession(existing.token)) {
      return existing.gen;
    }
    final nextGen = ++_accountSessionGenSeq;
    _accountSessionScopes[token.origin] = (token: token, gen: nextGen);
    return nextGen;
  } catch (_) {
    return 0;
  }
}

Future<ComicInfoResult> _defaultRecommendComicInfoLoader(int workId) {
  return methods.comicInfo(workId);
}

/// Public detail metadata fetched for one comic during folder scans.
typedef OfficialFolderComicMetadata = ({
  List<String> tags,
  int? pageCount,
  int? favoriteCount,
  bool confirmedEmpty,
});

/// Production read-only official folder source delegating strictly to existing
/// [Methods.favoritesPartitions] and [Methods.favoriteList].
class AccountOfficialFolderSource
    implements OfficialFolderSource, FolderTagCheckpointScopeSource {
  final Future<ComicInfoResult> Function(int workId) _comicInfoLoader;

  const AccountOfficialFolderSource({
    Future<ComicInfoResult> Function(int workId)? comicInfoLoader,
  }) : _comicInfoLoader = comicInfoLoader ?? _defaultRecommendComicInfoLoader;

  @override
  bool get isLoggedIn => loginState == LoginState.success;

  @override
  String get sessionScopeKey {
    String currentHost = '';
    try {
      currentHost = host_config.host;
    } catch (_) {
      currentHost = '';
    }
    final sessionGen = _currentAccountSessionGen(currentHost);
    if (sessionGen == 0) return '';
    return 'account-session|${loginState.name}|$loginSessionVersion|$sessionGen';
  }

  /// Mirror-independent persisted account scope hash. Reading this getter
  /// performs zero storage/network I/O and binds immediately on cold start or
  /// offline launch once startup hydration has run.
  @override
  String? get verifiedFolderTagCheckpointScope {
    final active = account.activeAccountScope();
    if (active != null && active.isNotEmpty) {
      return active;
    }
    if (!isLoggedIn) return null;
    final token = loginSessionToken;
    if (token == null || !account.isCurrentSession(token)) return null;
    try {
      final currentHost = host_config.host;
      if (token.origin != account.normalizeHttpsOrigin(currentHost)) {
        return null;
      }
      return account.verifiedSessionCheckpointScope(host: currentHost);
    } catch (_) {
      return null;
    }
  }

  @override
  Future<List<FavoritesPartitionDto>> listFolders() async {
    final result = await methods.favoritesPartitions();
    return List<FavoritesPartitionDto>.unmodifiable(result.partitionList);
  }

  @override
  Future<FetchComicResult> fetchFolderPage(int folderId, int page) {
    return methods.favoriteList(folderId, page);
  }

  /// Returns a fresh, read-only per-scan sequential page reader pinned to
  /// the current host, session token, and [folderId].
  ///
  /// Kept as an optional concrete method on [AccountOfficialFolderSource] so
  /// existing fakes implementing [OfficialFolderSource] continue to compile
  /// unchanged (falling back to [fetchFolderPage]).
  Future<FetchComicResult> Function(int page) favoritePageReader(
    int folderId, {
    bool Function()? cancelled,
  }) {
    return methods.favoritePageReader(folderId, cancelled: cancelled);
  }

  /// Reads public comic metadata (`tags`, optional `pageCount`, optional
  /// `favoriteCount`, and `confirmedEmpty`) for [workId] via [Methods.comicInfo]
  /// (no images, no reading history, no library writes, no title/URL retained).
  ///
  /// A definite public-detail 404/410 means the work was deleted and is
  /// represented as a confirmed empty result so scans can negative-cache it for
  /// 24 hours. Every other failure remains visible to the caller.
  Future<OfficialFolderComicMetadata> fetchComicMetadata(int workId) async {
    try {
      final result = await _comicInfoLoader(workId);
      final info = result.comicInfo;
      final normalizedTags = normalizeRecommendTagList(info.tags);
      return (
        tags: info.tags,
        pageCount: info.pageCount != null && info.pageCount! > 0
            ? info.pageCount
            : null,
        favoriteCount: info.favoriteCount != null && info.favoriteCount! >= 0
            ? info.favoriteCount
            : null,
        confirmedEmpty: normalizedTags.isEmpty,
      );
    } on site.SiteHttpException catch (error) {
      if (error.statusCode == 404 || error.statusCode == 410) {
        return const (
          tags: <String>[],
          pageCount: null,
          favoriteCount: null,
          confirmedEmpty: true,
        );
      }
      rethrow;
    }
  }
}

/// Result of an explicit single-page folder snapshot intersection.
///
/// [seenUntaggedWorkIdsInMemory] is kept strictly in RAM for optional manual
/// next-page deduplication and is NEVER persisted to disk.
class FolderSnapshotCaptureResult {
  final RecommendFolderSnapshot snapshot;
  final Set<int> seenUntaggedWorkIdsInMemory;

  const FolderSnapshotCaptureResult({
    required this.snapshot,
    required this.seenUntaggedWorkIdsInMemory,
  });
}

/// Outcome category for applying a single fetched page inside an explicit
/// sequential official-folder batch capture.
enum FolderBatchPageStatus {
  /// Page processed normally and further pages may remain.
  continued,

  /// Reached the known end of the official folder.
  reachedEnd,

  /// Reached local tagged snapshot storage capacity ([maxRecommendFolderWorkIds]).
  reachedCapacity,

  /// Stopped early because the page yielded no new valid work IDs (empty or duplicate).
  stoppedDuplicateOrEmpty,
}

/// Result of validating and folding one page into [OfficialFolderBatchAccumulator].
class FolderBatchPageOutcome {
  final FolderBatchPageStatus status;
  final int currentPage;
  final int maxPage;
  final bool shouldReportProgress;

  const FolderBatchPageOutcome({
    required this.status,
    required this.currentPage,
    required this.maxPage,
    required this.shouldReportProgress,
  });

  bool get shouldContinue => status == FolderBatchPageStatus.continued;
}

/// Pure, local-only accumulator for explicit sequential official-folder batch
/// capture (at most [maxRecommendFolderBatchPages] pages per user action).
///
/// Intersects against locally tagged work IDs ONLY, deduplicates across pages,
/// enforces storage & memory bounds, and rejects malformed/mismatched pages
/// before any persistence occurs.
class OfficialFolderBatchAccumulator {
  final int folderId;
  final String folderName;
  final Set<int> _localTaggedWorkIds;
  final bool _hasSameFolderExisting;
  final Set<int> _matchedIds;
  final Set<int> _seenUntagged;
  final Set<int> _seenWorkIds = <int>{};
  late final int _priorUnrecordedMissing;

  int _overflowUntaggedCount = 0;
  int _pagesProcessed = 0;
  int _lastCompletedPage;
  int _resolvedMaxPage;

  OfficialFolderBatchAccumulator({
    required int folderId,
    required String folderName,
    required Set<int> localTaggedWorkIds,
    RecommendFolderSnapshot? existingSnapshot,
    Set<int> previousSeenUntaggedIds = const <int>{},
  }) : folderId = folderId < 0 ? 0 : folderId,
       folderName = sanitizeRecommendFolderName(
         folderName,
         folderId: folderId < 0 ? 0 : folderId,
       ),
       _localTaggedWorkIds = localTaggedWorkIds,
       _hasSameFolderExisting =
           existingSnapshot != null &&
           existingSnapshot.folderId == (folderId < 0 ? 0 : folderId),
       _matchedIds = <int>{
         if (existingSnapshot != null &&
             existingSnapshot.folderId == (folderId < 0 ? 0 : folderId))
           ...existingSnapshot.taggedWorkIds
               .where((id) => id > 0)
               .take(maxRecommendFolderWorkIds),
       },
       _seenUntagged = <int>{
         if (existingSnapshot != null &&
             existingSnapshot.folderId == (folderId < 0 ? 0 : folderId))
           ...existingSnapshot.untaggedWorkIds
               .where((id) => id > 0)
               .take(maxRecommendUntaggedFolderExclusionIds),
         if (existingSnapshot != null &&
             existingSnapshot.folderId == (folderId < 0 ? 0 : folderId))
           ...previousSeenUntaggedIds
               .where((id) => id > 0)
               .take(maxRecommendSeenUntaggedInMemory),
       },
       _lastCompletedPage =
           (existingSnapshot != null &&
               existingSnapshot.folderId == (folderId < 0 ? 0 : folderId))
           ? (existingSnapshot.fetchedPages < 1
                 ? 1
                 : existingSnapshot.fetchedPages)
           : 0,
       _resolvedMaxPage =
           (existingSnapshot != null &&
               existingSnapshot.folderId == (folderId < 0 ? 0 : folderId))
           ? (existingSnapshot.maxPage < existingSnapshot.fetchedPages
                 ? existingSnapshot.fetchedPages
                 : existingSnapshot.maxPage)
           : 0 {
    if (existingSnapshot != null &&
        _hasSameFolderExisting &&
        existingSnapshot.missingTagCount > _seenUntagged.length) {
      _priorUnrecordedMissing =
          existingSnapshot.missingTagCount - _seenUntagged.length;
    } else {
      _priorUnrecordedMissing = 0;
    }
    _seenWorkIds.addAll(_matchedIds);
    _seenWorkIds.addAll(_seenUntagged);
  }

  bool get isAtTaggedCapacity =>
      _matchedIds.length >= maxRecommendFolderWorkIds;

  FolderBatchPageOutcome applyPage({
    required int requestedPage,
    required FetchComicResult pageResult,
  }) {
    if (requestedPage < 1) {
      throw ArgumentError.value(requestedPage, 'requestedPage', 'must be >= 1');
    }
    if (pageResult.currentPage < 1 || pageResult.maxPage < 1) {
      throw const FormatException('收藏夹分页元数据无效');
    }
    if (pageResult.currentPage != requestedPage) {
      throw const FormatException('收藏夹返回页码与请求不一致');
    }
    if (pageResult.maxPage < pageResult.currentPage) {
      if (pageResult.comics.isNotEmpty) {
        throw const FormatException('收藏夹最大页数小于当前页码');
      }
      if (_pagesProcessed == 0 && !_hasSameFolderExisting) {
        throw const FormatException('请求的起始页超出收藏夹总页数');
      }
      _resolvedMaxPage = pageResult.maxPage >= _lastCompletedPage
          ? pageResult.maxPage
          : _lastCompletedPage;
      return FolderBatchPageOutcome(
        status: FolderBatchPageStatus.reachedEnd,
        currentPage: _lastCompletedPage,
        maxPage: _resolvedMaxPage,
        shouldReportProgress: false,
      );
    }

    var validIdsOnPage = 0;
    var madeProgressOnPage = false;
    for (final comic in pageResult.comics) {
      final id = comic.id;
      if (id <= 0) {
        continue;
      }
      validIdsOnPage++;
      final isNewWork = _seenWorkIds.add(id);
      if (isNewWork) {
        madeProgressOnPage = true;
      }
      if (_localTaggedWorkIds.contains(id)) {
        var addedMatched = false;
        if (_matchedIds.length < maxRecommendFolderWorkIds) {
          addedMatched = _matchedIds.add(id);
        }
        _seenUntagged.remove(id);
        if (addedMatched) {
          madeProgressOnPage = true;
        }
      } else if (!_seenUntagged.contains(id)) {
        if (_seenUntagged.length < maxRecommendSeenUntaggedInMemory) {
          _seenUntagged.add(id);
        } else if (isNewWork) {
          _overflowUntaggedCount++;
        }
      }
    }

    _pagesProcessed++;
    if (requestedPage > _lastCompletedPage) {
      _lastCompletedPage = requestedPage;
    }

    if (validIdsOnPage == 0) {
      _resolvedMaxPage = _lastCompletedPage;
      final status = requestedPage >= pageResult.maxPage
          ? FolderBatchPageStatus.reachedEnd
          : FolderBatchPageStatus.stoppedDuplicateOrEmpty;
      return FolderBatchPageOutcome(
        status: status,
        currentPage: requestedPage,
        maxPage: _resolvedMaxPage,
        shouldReportProgress: true,
      );
    }

    _resolvedMaxPage = pageResult.maxPage >= _lastCompletedPage
        ? pageResult.maxPage
        : _lastCompletedPage;

    if (isAtTaggedCapacity) {
      return FolderBatchPageOutcome(
        status: FolderBatchPageStatus.reachedCapacity,
        currentPage: requestedPage,
        maxPage: _resolvedMaxPage,
        shouldReportProgress: true,
      );
    }

    if (!madeProgressOnPage) {
      return FolderBatchPageOutcome(
        status: FolderBatchPageStatus.stoppedDuplicateOrEmpty,
        currentPage: requestedPage,
        maxPage: _resolvedMaxPage,
        shouldReportProgress: true,
      );
    }

    if (requestedPage >= pageResult.maxPage) {
      return FolderBatchPageOutcome(
        status: FolderBatchPageStatus.reachedEnd,
        currentPage: requestedPage,
        maxPage: _resolvedMaxPage,
        shouldReportProgress: true,
      );
    }

    return FolderBatchPageOutcome(
      status: FolderBatchPageStatus.continued,
      currentPage: requestedPage,
      maxPage: _resolvedMaxPage,
      shouldReportProgress: true,
    );
  }

  FolderSnapshotCaptureResult buildResult({required int capturedAtMs}) {
    final sortedMatched = _matchedIds.toList()..sort();
    final sortedUntagged =
        (_seenUntagged
                .where((id) => id > 0 && !_matchedIds.contains(id))
                .toList()
              ..sort())
            .take(maxRecommendUntaggedFolderExclusionIds)
            .toList(growable: false);
    final fetchedPages = _lastCompletedPage < 1 ? 1 : _lastCompletedPage;
    final maxPage = _resolvedMaxPage < fetchedPages
        ? fetchedPages
        : _resolvedMaxPage;
    final missingCount =
        _seenUntagged.length + _priorUnrecordedMissing + _overflowUntaggedCount;
    return FolderSnapshotCaptureResult(
      snapshot: RecommendFolderSnapshot(
        folderId: folderId,
        folderName: folderName,
        taggedWorkIds: List<int>.unmodifiable(sortedMatched),
        untaggedWorkIds: List<int>.unmodifiable(sortedUntagged),
        missingTagCount: missingCount,
        fetchedPages: fetchedPages,
        maxPage: maxPage,
        capturedAtMs: capturedAtMs,
      ),
      seenUntaggedWorkIdsInMemory: Set<int>.unmodifiable(_seenUntagged),
    );
  }
}
