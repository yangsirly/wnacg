import 'dart:io';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/services.dart';
import '../backend/storage.dart';
import 'package:wnacg/configs/host.dart';
import 'entities.dart';
import '../backend/cache.dart' as cache;
import '../backend/history.dart' as history;
import '../backend/site.dart' as site;
import '../backend/downloads.dart' as queue;
import '../backend/account.dart' as account;
import '../backend/export.dart' as exporter;
import '../backend/offline.dart' as offline;

final methods = Methods._();

class AndroidBatteryStatus {
  final int level;
  final bool isCharging;

  const AndroidBatteryStatus({required this.level, required this.isCharging});
}

class Methods {
  Methods._();

  static const MethodChannel _channel = MethodChannel("methods");

  Future<void> saveProperty({required String k, required String v}) {
    return writeProperty(k, v);
  }

  Future<String> loadProperty({required String k}) {
    return readProperty(k);
  }

  Future<FetchComicResult> fetchComic(
    String filterName,
    String filterValue,
    int pageNumber,
  ) {
    return site.fetchComic(
      host: host,
      filterName: filterName,
      filterValue: filterValue,
      pageNumber: pageNumber,
    );
  }

  Future<FetchComicResult> searchComic(
    String keyword,
    int page, {
    String sort = site.searchSortCreateTimeDesc,
    String? cursor,
  }) {
    return site.searchComic(
      host: host,
      query: keyword,
      pageNumber: page,
      sort: sort,
      cursor: cursor,
    );
  }

  Future<site.SearchComicResult> searchComicPage(
    String keyword,
    int page, {
    String sort = site.searchSortCreateTimeDesc,
    String? cursor,
  }) {
    return site.searchComicPage(
      host: host,
      query: keyword,
      pageNumber: page,
      sort: sort,
      cursor: cursor,
    );
  }

  Future<FetchComicResult> rankComic(
    String type,
    int page, {
    String? category,
  }) {
    return site.rankComic(
      host: host,
      query: type,
      pageNumber: page,
      category: category,
    );
  }

  Future<int> androidGetVersion() async {
    if (Platform.isAndroid) {
      return await _channel.invokeMethod("androidGetVersion");
    }
    return 0;
  }

  Future<List<String>> loadAndroidModes() async {
    final raw = await _channel.invokeMethod<List<dynamic>>("androidGetModes");
    if (raw == null) {
      return const [];
    }
    return raw.map((e) => "$e").toList();
  }

  Future<Map<String, dynamic>> loadAndroidDisplayState() async {
    final raw = await _channel.invokeMethod<Map<dynamic, dynamic>>(
      "androidGetDisplayState",
    );
    if (raw == null) {
      return const {};
    }
    return raw.map((key, value) => MapEntry("$key", value));
  }

  Future<AndroidBatteryStatus?> androidGetBatteryStatus() async {
    if (defaultTargetPlatform != TargetPlatform.android) {
      return null;
    }
    try {
      final raw = await _channel.invokeMethod<dynamic>(
        "androidGetBatteryStatus",
      );
      if (raw is! Map) {
        return null;
      }
      final rawLevel = raw["level"];
      if (rawLevel is! num) {
        return null;
      }
      final level = rawLevel.toInt();
      if (level < 0 || level > 100) {
        return null;
      }
      final isCharging = raw["isCharging"] == true;
      return AndroidBatteryStatus(level: level, isCharging: isCharging);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  Future<Map<String, dynamic>> setAndroidMode(String androidDisplayMode) async {
    final raw = await _channel.invokeMethod<dynamic>("androidSetMode", {
      "mode": androidDisplayMode,
    });
    if (raw is Map) {
      return raw.map((key, value) => MapEntry("$key", value));
    }
    return const {};
  }

  Future<String> androidDataLocal() async {
    return await _channel.invokeMethod("dataLocal");
  }

  int _imageCacheEpoch = 0;
  final List<void Function()> _imageCacheInvalidationListeners =
      <void Function()>[];

  int get imageCacheEpoch => _imageCacheEpoch;

  void addImageCacheInvalidationListener(void Function() listener) {
    if (!_imageCacheInvalidationListeners.contains(listener)) {
      _imageCacheInvalidationListeners.add(listener);
    }
  }

  void removeImageCacheInvalidationListener(void Function() listener) {
    _imageCacheInvalidationListeners.remove(listener);
  }

  void _notifyImageCacheInvalidated() {
    _imageCacheEpoch++;
    for (final listener in List<void Function()>.of(
      _imageCacheInvalidationListeners,
    )) {
      listener();
    }
  }

  Future<void> cleanAllCache() async {
    _notifyImageCacheInvalidated();
    try {
      await cache.cleanAllCache();
    } finally {
      _notifyImageCacheInvalidated();
    }
  }

  Future<int> imageCacheSizeBytes() {
    return cache.imageCacheSizeBytes();
  }

  Future<CacheImageResult> cacheImage(
    String url, {
    bool ignoreFormat = false,
    bool decodeDimensions = true,
    cache.ImageLoadPriority priority = cache.ImageLoadPriority.visible,
    cache.ImageRequestCancelToken? cancelToken,
    int? maxPrefetchConcurrency,
    void Function(cache.ImageDownloadMetric metric)? onMetric,
  }) {
    if (offline.isOfflineDownloadImageUri(url)) {
      return offline.resolveOfflineDownloadImage(
        url,
        ignoreFormat: ignoreFormat,
        decodeDimensions: decodeDimensions,
      );
    }
    return cache.cacheImage(
      host: host,
      url: url,
      ignoreFormat: ignoreFormat,
      priority: priority,
      cancelToken: cancelToken,
      maxPrefetchConcurrency: maxPrefetchConcurrency,
      onMetric: onMetric,
    );
  }

  void deprioritizeOffscreenVisibleImages({
    required Iterable<String> offscreenUrls,
    Iterable<String> onscreenUrls = const <String>[],
  }) {
    cache.deprioritizeOffscreenVisibleImages(
      host: host,
      offscreenUrls: offscreenUrls,
      onscreenUrls: onscreenUrls,
    );
  }

  String offlineDownloadCoverUri(int comicId) {
    return offline.buildOfflineDownloadCoverUri(comicId);
  }

  Future<ComicPagesResult> offlineDownloadPages(int comicId) {
    return offline.loadOfflineDownloadPages(comicId);
  }

  Future<ComicInfoResult> comicInfo(int id) {
    return site.comicInfo(host: host, id: id);
  }

  Future<site.ComicDetailResult> comicDetail(int id) {
    return site.comicDetail(host: host, id: id);
  }

  Future<FetchComicResult> comicChapters(int id) {
    return site.comicChapters(host: host, id: id);
  }

  Future<ComicPagesResult> comicPages(int id) {
    return site.comicPages(host: host, id: id);
  }

  Future<void> setCookies(String cookieString) {
    return account.setCookies(host: host, cookie: cookieString);
  }

  Future<void> saveViewInfo(ComicSimple simple, {int? initialRank}) {
    return history.saveViewInfo(simple, initialRank: initialRank);
  }

  Future<bool> hasDownload(int comicId) {
    return queue.hasDownload(id: comicId);
  }

  Future<Set<int>> completedDownloadIds({Iterable<int>? ids}) {
    return queue.completedDownloadIds(ids: ids);
  }

  Future<Map<int, int>> downloadStatusesByIds(Iterable<int> ids) {
    return queue.downloadStatusesByIds(ids);
  }

  Future<void> updateViewLog(int id, int initRank) {
    return history.updateViewLog(id, initRank);
  }

  Future<void> saveChapterProgress(int id, int initRank) {
    return history.saveChapterProgress(id, initRank);
  }

  Future<void> saveChapterProgressBatch(Iterable<int> ids, int initRank) {
    return history.saveChapterProgressBatch(ids, initRank);
  }

  Future<int> loadViewLog(int id) {
    return history.loadViewLog(id);
  }

  Future<bool> hasViewLog(int id) {
    return history.hasViewLog(id);
  }

  Future<Map<String, bool>> hasViewLogs(List<int> ids) async {
    return history.hasViewLogs(ids);
  }

  Future<void> autoClearViewLog({required int time}) {
    return history.autoClearViewLog(time: time);
  }

  Future<void> pushToDownloads(List<ComicSimple> list) {
    return queue.pushToDownloads(host: host, comics: list);
  }

  Future<ComicDownloadsRes> downloads() => queue.downloads();

  Future<ComicDownloadInfoDto> downloadInfo(int id) {
    return queue.downloadInfo(id: id);
  }

  Future<DownloadComicPages> downloadPages(int id) {
    return queue.downloadPages(id: id);
  }

  Future<void> resetDownload() => queue.resetDownload();

  Future<void> setDownloadThread(int count) {
    return queue.setDownloadThread(count: count);
  }

  Future<int> getDownloadThread() => queue.getDownloadThread();

  Future<void> deleteDownloadById(int comicId) {
    return queue.deleteDownloadById(id: comicId);
  }

  Future<void> pauseDownloadById(int comicId) {
    return queue.pauseDownloadById(id: comicId);
  }

  Future<void> resumeDownloadById(int comicId) {
    return queue.resumeDownloadById(id: comicId);
  }

  Future<queue.DownloadIntegrityReport> checkDownloadIntegrity(int comicId) {
    return queue.checkDownloadIntegrity(id: comicId);
  }

  Future<queue.DownloadIntegrityReport> repairDownloadIntegrity(
    int comicId, {
    String? host,
    queue.DownloadIntegrityReport? report,
  }) {
    return queue.repairDownloadIntegrity(
      id: comicId,
      host: host,
      report: report,
    );
  }

  Future<void> pauseAllDownloads() => queue.pauseAllDownloads();

  Future<void> resumePausedDownloads() => queue.resumePausedDownloads();

  Future<void> pauseDownloadsByIds(List<int> comicIds) {
    return queue.pauseDownloadsByIds(ids: comicIds);
  }

  Future<void> resumeDownloadsByIds(List<int> comicIds) {
    return queue.resumeDownloadsByIds(ids: comicIds);
  }

  Future<void> deleteDownloadsByIds(List<int> comicIds) {
    return queue.deleteDownloadsByIds(ids: comicIds);
  }

  Future<void> reorderDownloadQueue(List<int> orderedIds) {
    return queue.reorderDownloadQueue(orderedIds: orderedIds);
  }

  Future<void> moveDownloadToTop(int comicId) {
    return queue.moveDownloadToTop(id: comicId);
  }

  Future<void> moveDownloadToBottom(int comicId) {
    return queue.moveDownloadToBottom(id: comicId);
  }

  Future<Map<int, int>> downloadSizeBytesByIds(
    Iterable<int> comicIds, {
    bool forceRefresh = false,
  }) {
    return queue.downloadSizeBytesByIds(
      ids: comicIds,
      forceRefresh: forceRefresh,
    );
  }

  Future<int> totalDownloadsSizeBytes({bool forceRefresh = false}) {
    return queue.totalDownloadsSizeBytes(forceRefresh: forceRefresh);
  }

  Future<Set<int>> finishedReadDownloadIds({Iterable<int>? ids}) {
    return queue.finishedReadDownloadIds(ids: ids);
  }

  Future<bool> maybeAutoDeleteFinishedDownload({
    required int comicId,
    required int lastPage,
    bool? enabledOverride,
  }) {
    return queue.maybeAutoDeleteFinishedDownload(
      comicId: comicId,
      lastPage: lastPage,
      enabledOverride: enabledOverride,
    );
  }

  Future<void> androidDownloadNotice(bool on) {
    if (!Platform.isAndroid) {
      return Future<void>.value();
    }
    return _channel.invokeMethod<void>("androidDownloadNotice", {"flag": on});
  }

  Future<void> setKeepScreenOn(bool on) async {
    if (defaultTargetPlatform != TargetPlatform.android &&
        defaultTargetPlatform != TargetPlatform.iOS) {
      return;
    }
    try {
      await _channel.invokeMethod<void>("keepScreenOn", {"flag": on});
    } on MissingPluginException {
      // Ignore when the native platform channel is unavailable (e.g. unit tests).
    } on PlatformException {
      // Best-effort wake flag; never disrupt reading.
    }
  }

  Future<void> setScreenBrightness(double brightness) async {
    if (defaultTargetPlatform != TargetPlatform.android) {
      return;
    }
    final clamped = brightness.isNaN || brightness.isInfinite
        ? 1.0
        : brightness.clamp(0.01, 1.0).toDouble();
    try {
      await _channel.invokeMethod<void>("setScreenBrightness", {
        "brightness": clamped,
      });
    } on MissingPluginException {
      // Ignore when the native platform channel is unavailable (e.g. unit tests).
    } on PlatformException {
      // Best-effort brightness override; never disrupt reading.
    }
  }

  Future<void> resetScreenBrightness() async {
    if (defaultTargetPlatform != TargetPlatform.android) {
      return;
    }
    try {
      await _channel.invokeMethod<void>("resetScreenBrightness");
    } on MissingPluginException {
      // Ignore when the native platform channel is unavailable (e.g. unit tests).
    } on PlatformException {
      // Best-effort brightness reset; never disrupt reading.
    }
  }

  Future<void> androidSetDisplayCutoutMode({required bool showInCutout}) async {
    if (defaultTargetPlatform != TargetPlatform.android) {
      return;
    }
    try {
      await _channel.invokeMethod<void>("androidSetDisplayCutoutMode", {
        "showInCutout": showInCutout,
      });
    } on MissingPluginException {
      // Ignore when the native platform channel is unavailable (e.g. unit tests).
    } on PlatformException {
      // Best-effort cutout override; never disrupt reading.
    }
  }

  Future<void> androidSetWindowPrivacy({
    required bool hideRecents,
    required bool blockScreenshots,
  }) async {
    if (defaultTargetPlatform != TargetPlatform.android) {
      return;
    }
    try {
      await _channel.invokeMethod<void>("androidSetWindowPrivacy", {
        "hideRecents": hideRecents,
        "blockScreenshots": blockScreenshots,
      });
    } on MissingPluginException {
      // Ignore when the native platform channel is unavailable (e.g. unit tests).
    } on PlatformException {
      // Best-effort privacy flag; never disrupt reading.
    }
  }

  Future<LoginUser> loginUser() {
    return account.loginUser(host: host);
  }

  Future<FetchComicResult> favoriteList(int partitionId, int page) {
    return account.favoriteList(
      host: host,
      partitionId: partitionId,
      page: page,
    );
  }

  /// Returns a fresh, read-only per-scan page loader pinned to the current
  /// host, session token, and [folderId]. Performs no I/O until called.
  Future<FetchComicResult> Function(int page) favoritePageReader(
    int folderId, {
    bool Function()? cancelled,
  }) {
    return account.favoritePageReader(
      host: host,
      partitionId: folderId,
      cancelled: cancelled,
    );
  }

  Future<void> deleteFavourite(int favouriteId) {
    return account.deleteFavourite(host: host, favouriteId: favouriteId);
  }

  Future<FavoritesPartitionResult> favoritesPartitions() {
    return account.favoritesPartitions(host: host);
  }

  Future<void> createFavoritesPartition(String name) {
    return account.createFavoritesPartition(host: host, name: name);
  }

  Future<void> renameFavoritesPartition(int id, String name) {
    return account.renameFavoritesPartition(host: host, id: id, name: name);
  }

  Future<void> deleteFavoritesPartition(int id) {
    return account.deleteFavoritesPartition(host: host, id: id);
  }

  Future<void> favoriteComic(int comicId, int partitionId) {
    return account.favoriteComic(
      host: host,
      comicId: comicId,
      partitionId: partitionId,
    );
  }

  Future<void> exportToDir(
    String folder,
    List<int> comicIds,
    int exportType, {
    exporter.ExportCancelToken? cancelToken,
    exporter.ExportProgressCallback? onProgress,
  }) {
    return exporter.exportToDir(
      folder: folder,
      comicIds: comicIds,
      exportType: exportType,
      cancelToken: cancelToken,
      onProgress: onProgress,
    );
  }

  Future<FetchComicResult> fetchHistory(int id) {
    return history.fetchHistory(id);
  }

  Future<void> clearHistory() => history.clearHistory();

  Future<int> clearHistoryInRange({int? newerThanMs, int? olderThanMs}) {
    return history.clearHistoryInRange(
      newerThanMs: newerThanMs,
      olderThanMs: olderThanMs,
    );
  }

  Future<history.HistoryEntrySnapshot?> loadHistoryEntrySnapshot(int id) {
    return history.loadHistoryEntrySnapshot(id);
  }

  Future<bool> restoreHistoryEntrySnapshot(
    history.HistoryEntrySnapshot snapshot,
  ) {
    return history.restoreHistoryEntrySnapshot(snapshot);
  }

  Future<void> clearHistoryById(int id) {
    return history.clearHistoryById(id);
  }

  Future<void> clearHistoryByIds(Iterable<int> ids) {
    return history.clearHistoryByIds(ids);
  }

  Stream<int> get readerBookmarkChanges => history.readerBookmarkChanges;

  Future<List<history.ReaderBookmark>> loadReaderBookmarks(int comicId) {
    return history.loadReaderBookmarks(comicId);
  }

  Future<bool> isPageBookmarked(int comicId, int pageIndex) {
    return history.isPageBookmarked(comicId, pageIndex);
  }

  Future<bool> toggleReaderBookmark(
    int comicId,
    int pageIndex, {
    String note = '',
  }) {
    return history.toggleReaderBookmark(comicId, pageIndex, note: note);
  }

  Future<void> saveReaderBookmarkNote(int comicId, int pageIndex, String note) {
    return history.saveReaderBookmarkNote(comicId, pageIndex, note);
  }

  Future<void> deleteReaderBookmark(int comicId, int pageIndex) {
    return history.deleteReaderBookmark(comicId, pageIndex);
  }

  Future<String> iosGetDocumentDir() async {
    return await _channel.invokeMethod('iosGetDocumentDir', '');
  }
}
