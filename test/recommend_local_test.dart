import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/downloads.dart' as downloads;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/commons.dart' show routeObserver;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/auto_clean.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/full_screen_page_number.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/configs/login_state.dart' as login_state;
import 'package:wnacg/configs/no_reader_anime.dart';
import 'package:wnacg/configs/pager_column_number.dart';
import 'package:wnacg/configs/pager_controller_mode.dart';
import 'package:wnacg/configs/pager_view_mode.dart';
import 'package:wnacg/configs/show_viewed_mark.dart';
import 'package:wnacg/configs/themes.dart';
import 'package:wnacg/configs/versions.dart';
import 'package:wnacg/configs/view_log_clean.dart';
import 'package:wnacg/lab/discover/discover_access.dart';
import 'package:wnacg/lab/lab_screen.dart';
import 'package:wnacg/lab/recommend/recommend_controller.dart';
import 'package:wnacg/lab/recommend/recommend_detail_feedback.dart';
import 'package:wnacg/lab/recommend/recommend_import_bridge.dart';
import 'package:wnacg/lab/recommend/recommend_models.dart';
import 'package:wnacg/lab/recommend/recommend_repository.dart';
import 'package:wnacg/lab/recommend/recommend_screen.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';
import 'package:wnacg/lab/recommend/tag_engine.dart';
import 'package:wnacg/lab/shelf/later_controller.dart';
import 'package:wnacg/lab/shelf/shelf_models.dart';
import 'package:wnacg/lab/shelf/shelf_repository.dart';
import 'package:wnacg/lab/shelf/shelf_screen.dart';
import 'package:wnacg/lab/shelf/shelf_store.dart';
import 'package:wnacg/screens/comic_info_screen.dart';
import 'package:wnacg/screens/favourite_screen.dart';

import 'support/reveal_recommend_action.dart';
import 'package:wnacg/screens/settings_screen.dart';

class _RejectHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw const SocketException('Direct network calls disabled in test');
  }
}

class _MemoryRecommendKv implements RecommendKvStore {
  final Map<String, String> values = <String, String>{};
  int readCalls = 0;
  int writeCalls = 0;

  @override
  Future<String> read(String key) async {
    readCalls++;
    return values[key] ?? '';
  }

  @override
  Future<void> write(String key, String value) async {
    writeCalls++;
    values[key] = value;
  }
}

class _SpyLocalDataSource implements RecommendLocalDataSource {
  final RecommendLocalDataset dataset;
  int loadCalls = 0;

  _SpyLocalDataSource(this.dataset);

  @override
  Future<RecommendLocalDataset> loadTaggedLocalData({
    int historyLimit = defaultRecommendHistoryLimit,
  }) async {
    loadCalls++;
    return dataset;
  }
}

class _FakeOfficialFolderSource implements OfficialFolderSource {
  @override
  bool isLoggedIn;

  @override
  String sessionScopeKey;

  final List<FavoritesPartitionDto> folders;
  final Map<String, FetchComicResult> pages;
  final VoidCallback? onFetchPageStarted;

  int listCalls = 0;
  final List<(int folderId, int page)> fetchCalls = <(int, int)>[];

  _FakeOfficialFolderSource({
    this.isLoggedIn = true,
    this.sessionScopeKey = 'https://example.invalid|success|synthetic_user',
    this.folders = const <FavoritesPartitionDto>[],
    this.pages = const <String, FetchComicResult>{},
    this.onFetchPageStarted,
  });

  @override
  Future<List<FavoritesPartitionDto>> listFolders() async {
    listCalls++;
    return folders;
  }

  @override
  Future<FetchComicResult> fetchFolderPage(int folderId, int page) async {
    fetchCalls.add((folderId, page));
    onFetchPageStarted?.call();
    final key = '$folderId:$page';
    return pages[key] ??
        FetchComicResult(
          comics: const <ComicSimple>[],
          currentPage: page,
          maxPage: page,
        );
  }
}

class _DelayedOfficialFolderSource implements OfficialFolderSource {
  final _FakeOfficialFolderSource delegate;
  final Future<FetchComicResult> pageFuture;

  _DelayedOfficialFolderSource({
    required this.delegate,
    required this.pageFuture,
  });

  @override
  bool get isLoggedIn => delegate.isLoggedIn;

  @override
  String get sessionScopeKey => delegate.sessionScopeKey;

  @override
  Future<List<FavoritesPartitionDto>> listFolders() => delegate.listFolders();

  @override
  Future<FetchComicResult> fetchFolderPage(int folderId, int page) =>
      pageFuture;
}

class _FakeShelfRepo implements ShelfRepository {
  final ShelfSnapshot snapshot;
  _FakeShelfRepo(this.snapshot);

  @override
  Future<ShelfSnapshot> load({
    int historyLimit = defaultShelfHistoryLimit,
  }) async => snapshot;

  @override
  Future<Map<int, ShelfMarker>> clearAllMarkers() async => const {};

  @override
  Future<Map<int, ShelfMarker>> clearAllReadLater() async => const {};

  @override
  Future<Map<int, ShelfMarker>> removeMarker(int comicId) async => const {};

  @override
  Future<ShelfLaterMutationResult> setReadLater(
    int comicId,
    bool readLater, {
    String? titleSnapshot,
  }) async => const ShelfLaterMutationResult(
    comicId: 0,
    isLater: false,
    previousMarker: ShelfMarker.empty,
    currentMarker: ShelfMarker.empty,
    markers: <int, ShelfMarker>{},
  );

  @override
  Future<Map<int, ShelfMarker>> setTags(
    int comicId,
    Iterable<String> tags,
  ) async => const {};

  @override
  Future<Map<int, ShelfMarker>> undoLaterMutation(
    ShelfLaterMutationResult mutation,
  ) async => const {};

  @override
  Future<ShelfBatchLaterMutationResult> setReadLaterBatch(
    Iterable<int> comicIds,
    bool readLater, {
    Map<int, String> titleSnapshots = const <int, String>{},
  }) async => const ShelfBatchLaterMutationResult(
    readLater: false,
    previousMarkers: <int, ShelfMarker>{},
    markers: <int, ShelfMarker>{},
    affectedCount: 0,
  );

  @override
  Future<Map<int, ShelfMarker>> undoBatchLaterMutation(
    ShelfBatchLaterMutationResult mutation,
  ) async => const {};

  @override
  Future<Map<int, ShelfMarker>> updateTagsBatch(
    Iterable<int> comicIds, {
    Iterable<String> addTags = const <String>[],
    Iterable<String> removeTags = const <String>[],
  }) async => const {};

  @override
  Future<Map<int, ShelfMarker>> removeMarkersBatch(
    Iterable<int> comicIds,
  ) async => const {};
}

ShelfItem _makeShelfItem({
  required int id,
  required String title,
  List<String> customTags = const <String>[],
  List<String> downloadTags = const <String>[],
  int? viewedAt,
  int lastPage = 0,
  int? totalPages,
}) {
  final history = viewedAt != null
      ? ShelfHistoryRecord(
          comicId: id,
          title: title,
          cover: '',
          lastPage: lastPage,
          viewedAt: viewedAt,
        )
      : null;
  final download = downloadTags.isNotEmpty || totalPages != null
      ? ShelfDownloadRecord(
          id: id,
          host: 'https://www.wnacg.buzz',
          cover: '',
          title: title,
          status: downloads.downloadStatusSuccess,
          coverDownload: false,
          fetchedInfo: true,
          fetchPage: totalPages != null,
          pageCount: totalPages ?? 0,
          pageDown: totalPages ?? 0,
          deleting: false,
          coverPath: '',
          tags: downloadTags,
        )
      : null;
  final marker = customTags.isNotEmpty
      ? ShelfMarker(tags: customTags, updatedAt: 1000)
      : ShelfMarker.empty;
  final cls = classifyShelfSignals(history: history, download: download);
  return ShelfItem(
    comicId: id,
    title: title,
    coverUrl: '',
    localCoverPath: '',
    hasLocalCover: false,
    history: history,
    download: download,
    marker: marker,
    readingState: cls.readingState,
    downloadState: cls.downloadState,
    classificationBasis: cls.basis,
  );
}

http.Response _utf8Html(String body) {
  return http.Response.bytes(
    utf8.encode(body),
    200,
    headers: const <String, String>{'content-type': 'text/html; charset=utf-8'},
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final tempDirs = <Directory>[];
  HttpOverrides? previousHttpOverrides;
  late Zone testZone;

  Future<T> runRealAsync<T>(
    WidgetTester tester,
    Future<T> Function() action,
  ) async {
    var done = false;
    T? result;
    Object? error;
    StackTrace? stackTrace;

    testZone.run(() {
      Future<T>.sync(action).then(
        (value) {
          result = value;
          done = true;
        },
        onError: (Object e, StackTrace st) {
          error = e;
          stackTrace = st;
          done = true;
        },
      );
    });

    final sw = Stopwatch()..start();
    while (!done) {
      if (sw.elapsed > const Duration(seconds: 15)) {
        throw TimeoutException('runRealAsync timed out');
      }
      await tester.pump();
      if (done) break;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    if (error != null) {
      Error.throwWithStackTrace(error!, stackTrace ?? StackTrace.current);
    }
    return result as T;
  }

  Future<void> pumpUntil(
    WidgetTester tester,
    bool Function() predicate, {
    Duration timeout = const Duration(seconds: 10),
  }) async {
    final sw = Stopwatch()..start();
    while (sw.elapsed < timeout) {
      await tester.pump();
      if (predicate()) return;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      await tester.pump(const Duration(milliseconds: 30));
      if (predicate()) return;
    }
    fail('Condition not satisfied within ${timeout.inMilliseconds}ms.');
  }

  Future<void> unmountAndDrain(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    for (var i = 0; i < 4; i++) {
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      await tester.pump(const Duration(milliseconds: 30));
    }
  }

  Future<Directory> initIsolatedStorage(
    WidgetTester tester,
    String suffix,
  ) async {
    final dir = await runRealAsync<Directory>(
      tester,
      () => Directory.systemTemp.createTemp('wnacg_reco_$suffix'),
    );
    tempDirs.add(dir);
    await runRealAsync<void>(tester, () async {
      await initStorage(root: dir.path);
      await host_config.initHost();
      await initTheme();
      await initVersion();
      await initPagerControllerMode();
      await initPagerViewMode();
      await initPagerColumnCount();
      await initContentConvert();
      await initNoReaderAnime();
      await initFullScreenPageNumber();
      await initShowViewedMark();
      await initViewLogClean();
      await initAutoCleanConfig();
    });
    return dir;
  }

  setUp(() {
    testZone = Zone.current;
    previousHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = _RejectHttpOverrides();
    cache.resetImageCacheForTest();
    cache.configureImageCacheForTest(
      httpClientFactory: () =>
          throw const SocketException('Offline image cache in test'),
    );
    login_state.resetLoginStateForTest();
    resetContentConvertForTest();
    resetDiscoverAccessForTest();
    labShelfLaterController.resetForTest();
    labTagRecommendController.resetForTest();
    site.setSiteHttpClient(null);
    site.closeSiteHttpClient();
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  });

  tearDown(() async {
    labTagRecommendController.resetForTest();
    labShelfLaterController.resetForTest();
    resetDiscoverAccessForTest();
    site.setSiteHttpClient(null);
    site.closeSiteHttpClient();
    cache.resetImageCacheForTest();
    login_state.resetLoginStateForTest();
    resetContentConvertForTest();
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    await closeStorage();
    HttpOverrides.global = previousHttpOverrides;
    for (final dir in List<Directory>.from(tempDirs)) {
      if (await dir.exists()) {
        try {
          await dir.delete(recursive: true);
        } catch (_) {}
      }
    }
    tempDirs.clear();
  });

  group('Opt-in default OFF & zero data access invariant', () {
    testWidgets(
      'default OFF makes zero local history/download/shelf/folder reads until user enables',
      (tester) async {
        final kv = _MemoryRecommendKv();
        final dataset = buildRecommendLocalDataset(<ShelfItem>[
          _makeShelfItem(
            id: 101,
            title: '纯爱校园本',
            downloadTags: const <String>['纯爱', '校园'],
            viewedAt: 1700000000000,
            lastPage: 10,
            totalPages: 20,
          ),
          _makeShelfItem(
            id: 103,
            title: '缺标签历史本',
            viewedAt: 1700000001000,
            lastPage: 3,
          ),
        ]);
        final localSpy = _SpyLocalDataSource(dataset);
        final folderFake = _FakeOfficialFolderSource(isLoggedIn: true);
        final controller = TagRecommendController(
          store: RecommendStore(kv: kv, nowMs: () => 1700000100000),
          localDataSource: localSpy,
          folderSource: folderFake,
          now: () => DateTime.fromMillisecondsSinceEpoch(1700000100000),
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: lightTheme,
            home: RecommendScreen(controllerForTest: controller),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(recommendOptInCardKey), findsOneWidget);
        expect(find.byKey(recommendRankedListKey), findsNothing);
        expect(localSpy.loadCalls, 0);
        expect(folderFake.listCalls, 0);
        expect(folderFake.fetchCalls, isEmpty);
        expect(kv.writeCalls, 0);
        expect(controller.isEnabled, isFalse);

        // Explicitly opt in -> triggers local tagged load only (still 0 folder calls).
        await tester.tap(find.byKey(recommendOptInEnableButtonKey));
        await tester.pumpAndSettle();

        expect(controller.isEnabled, isTrue);
        expect(localSpy.loadCalls, 1);
        expect(folderFake.listCalls, 0);
        expect(folderFake.fetchCalls, isEmpty);
        expect(find.byKey(recommendRankedListKey), findsOneWidget);
        await revealRecommendAction(
          tester,
          find.textContaining('未标注本地作品：1 条（其中历史 1 条）'),
          delta: -200,
        );
        expect(find.textContaining('未标注本地作品：1 条（其中历史 1 条）'), findsOneWidget);
        final item101 = find.byKey(const Key('RECOMMEND_ITEM_101'));
        await revealRecommendAction(tester, item101, delta: 200);
        expect(item101, findsOneWidget);
        expect(find.byKey(const Key('RECOMMEND_ITEM_103')), findsNothing);
      },
    );
  });

  group('Real isolated SQLite join, like/dislike/undo, navigation, clear & disable', () {
    testWidgets(
      'joins real view_log by ID with downloads/shelf tags, ranks tagged only, supports like/dislike/undo, persistence reload, navigation, and clear & disable',
      (tester) async {
        await initIsolatedStorage(tester, 'sqlite_join_');

        // Seed real SQLite tables: downloads (with tags_json), ShelfMarker (custom tags), view_log (history).
        await runRealAsync<void>(tester, () async {
          await db.insert('downloads', <String, Object?>{
            'id': 201,
            'host': 'https://www.wnacg.buzz',
            'cover': '',
            'title': '下载带标签本A',
            'status': downloads.downloadStatusSuccess,
            'cover_download': 0,
            'fetched_info': 1,
            'fetch_page': 1,
            'page_count': 20,
            'page_down': 20,
            'deleting': 0,
            'cover_path': '',
            'labels_json': '["同人誌"]',
            'tags_json': '["纯爱","校园"]',
            'created_at': 1700000001000,
            'updated_at': 1700000001000,
          });
          await db.insert('downloads', <String, Object?>{
            'id': 204,
            'host': 'https://www.wnacg.buzz',
            'cover': '',
            'title': '下载带标签本C',
            'status': downloads.downloadStatusSuccess,
            'cover_download': 0,
            'fetched_info': 1,
            'fetch_page': 1,
            'page_count': 16,
            'page_down': 16,
            'deleting': 0,
            'cover_path': '',
            'labels_json': '[]',
            'tags_json': '["纯爱","日常"]',
            'created_at': 1700000004000,
            'updated_at': 1700000004000,
          });
          await db.insert('view_log', <String, Object?>{
            'comic_id': 201,
            'title': '下载带标签本A',
            'cover': '',
            'favourite_id': 0,
            'last_page': 15,
            'viewed_at': 1700000010000,
          });
          await db.insert('view_log', <String, Object?>{
            'comic_id': 202,
            'title': '书架标签历史本B',
            'cover': '',
            'favourite_id': 0,
            'last_page': 6,
            'viewed_at': 1700000011000,
          });
          await db.insert('view_log', <String, Object?>{
            'comic_id': 203,
            'title': '完全无标签历史本',
            'cover': '',
            'favourite_id': 0,
            'last_page': 8,
            'viewed_at': 1700000012000,
          });
          await ShelfMarkerStore(
            nowMs: () => 1700000020000,
          ).setTags(202, const <String>['奇幻', '冒险']);
        });

        final openedIds = <int>[];
        final fixedNow = DateTime.fromMillisecondsSinceEpoch(1700000100000);
        final controller = TagRecommendController(
          store: RecommendStore(nowMs: () => fixedNow.millisecondsSinceEpoch),
          localDataSource: ShelfBackedRecommendLocalDataSource(),
          folderSource: _FakeOfficialFolderSource(isLoggedIn: false),
          now: () => fixedNow,
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: lightTheme,
            home: RecommendScreen(
              controllerForTest: controller,
              onOpenItemForTest: (_, item) => openedIds.add(item.comicId),
            ),
          ),
        );
        await pumpUntil(
          tester,
          () => find.byKey(recommendOptInEnableButtonKey).evaluate().isNotEmpty,
        );

        // Enable opt-in.
        await tester.tap(find.byKey(recommendOptInEnableButtonKey));
        await pumpUntil(
          tester,
          () =>
              controller.snapshot.rankedItems.any((item) => item.workId == 201),
        );
        // Summary counts live in the header above lazy ranked items; verify before scrolling down.
        final untaggedSummary = find.textContaining('未标注本地作品：1 条（其中历史 1 条）');
        await revealRecommendAction(tester, untaggedSummary, delta: -200);
        expect(untaggedSummary, findsOneWidget);
        expect(find.textContaining('历史 2'), findsOneWidget);

        Navigator.of(tester.element(untaggedSummary)).pop();
        await tester.pumpAndSettle();
        final item201 = find.byKey(const Key('RECOMMEND_ITEM_201'));
        await revealRecommendAction(tester, item201, delta: 200);

        // Only tagged works (201, 202, 204) appear; untagged history 203 is skipped & counted.
        expect(item201, findsOneWidget);
        expect(find.byKey(const Key('RECOMMEND_ITEM_202')), findsOneWidget);
        expect(find.byKey(const Key('RECOMMEND_ITEM_204')), findsOneWidget);
        expect(find.byKey(const Key('RECOMMEND_ITEM_203')), findsNothing);

        // Concise explanation is visible.
        expect(find.byKey(const Key('RECOMMEND_EXPLAIN_201')), findsOneWidget);

        // Navigation works on tapping a ranked card.
        final item202Title = find.text('书架标签历史本B');
        await revealRecommendAction(
          tester,
          find.byKey(const Key('RECOMMEND_ITEM_202')),
          delta: 200,
        );
        expect(item202Title.hitTestable(), findsOneWidget);
        await tester.tap(item202Title);
        await tester.pumpAndSettle();
        expect(openedIds, equals(<int>[202]));

        // Explicit Like on 202 (奇幻/冒险) -> boosts 202 to rank #1 and shows Undo.
        final like202 = find.byKey(const Key('RECOMMEND_LIKE_202'));
        await revealRecommendAction(tester, like202, delta: 200);
        expect(like202.hitTestable(), findsOneWidget);
        await tester.tap(like202);
        await pumpUntil(
          tester,
          () =>
              controller.activeVoteFor(202) == TagFeedbackVote.like &&
              find.text('撤销').evaluate().isNotEmpty,
        );
        // Allow SnackBar entrance animation to finish before tapping Undo.
        await tester.pump(const Duration(milliseconds: 300));
        expect(controller.snapshot.rankedItems.first.workId, 202);
        expect(find.text('已标记喜欢'), findsOneWidget);
        expect(find.text('撤销'), findsOneWidget);

        // Undo reverts the like cleanly.
        await tester.tap(find.text('撤销'));
        await pumpUntil(
          tester,
          () =>
              controller.activeVoteFor(202) == null &&
              find.text('已撤销').evaluate().isNotEmpty,
        );
        await tester.pump(const Duration(milliseconds: 300));
        expect(controller.activeVoteFor(202), isNull);
        expect(find.text('已撤销'), findsOneWidget);

        // Dislike 201 (纯爱/校园) -> persists locally and demotes 纯爱 works below 202.
        final dislike201 = find.byKey(const Key('RECOMMEND_DISLIKE_201'));
        await revealRecommendAction(tester, dislike201, delta: 200);
        expect(dislike201.hitTestable(), findsOneWidget);
        await tester.tap(dislike201);
        await pumpUntil(
          tester,
          () => controller.activeVoteFor(201) == TagFeedbackVote.dislike,
        );
        expect(controller.activeVoteFor(201), TagFeedbackVote.dislike);
        expect(controller.snapshot.rankedItems.first.workId, 202);

        // Persistence reload: a brand new controller restores enabled + dislike feedback,
        // and shelf markers KV remains untouched.
        final reloaded = TagRecommendController(
          store: RecommendStore(nowMs: () => fixedNow.millisecondsSinceEpoch),
          localDataSource: ShelfBackedRecommendLocalDataSource(),
          folderSource: _FakeOfficialFolderSource(isLoggedIn: false),
          now: () => fixedNow,
        );
        final reloadedSnap = await runRealAsync<RecommendViewSnapshot>(
          tester,
          () => reloaded.loadView(forceReloadStore: true),
        );
        expect(reloadedSnap.isEnabled, isTrue);
        expect(
          reloadedSnap.stored.feedback[201]?.vote,
          TagFeedbackVote.dislike,
        );
        final shelfMarkersAfter = await runRealAsync<Map<int, ShelfMarker>>(
          tester,
          () => ShelfMarkerStore().loadMarkers(),
        );
        expect(
          shelfMarkersAfter[202]?.tags,
          equals(const <String>['奇幻', '冒险']),
        );

        // Clear & Disable wipes lab_tag_recommend_v1, returns to default OFF,
        // and preserves shelf markers & SQLite history/downloads.
        final clearDisable = find.byKey(recommendClearDisableButtonKey);
        await revealRecommendAction(tester, clearDisable, delta: -200);
        expect(clearDisable.hitTestable(), findsOneWidget);
        await tester.tap(clearDisable);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(recommendClearDisableConfirmKey));
        await pumpUntil(
          tester,
          () =>
              !controller.isEnabled &&
              find.byKey(recommendOptInCardKey).evaluate().isNotEmpty,
        );

        expect(controller.isEnabled, isFalse);
        expect(find.byKey(recommendOptInCardKey), findsOneWidget);
        final rawProp = await runRealAsync<String>(
          tester,
          () => readProperty(labTagRecommendPropertyKey),
        );
        expect(rawProp, isEmpty);
        final shelfMarkersFinal = await runRealAsync<Map<int, ShelfMarker>>(
          tester,
          () => ShelfMarkerStore().loadMarkers(),
        );
        expect(
          shelfMarkersFinal[202]?.tags,
          equals(const <String>['奇幻', '冒险']),
        );

        await unmountAndDrain(tester);
      },
    );
  });

  group(
    'Official folder read-only local snapshot (explicit select -> confirm, no silent fetch/pagination)',
    () {
      testWidgets(
        'blocks when logged out with zero calls; when logged in requires choose -> confirm, fetches single page, intersects tagged IDs only, shows missing count, leaks zero account data',
        (tester) async {
          final kv = _MemoryRecommendKv();
          final dataset = buildRecommendLocalDataset(<ShelfItem>[
            _makeShelfItem(
              id: 301,
              title: '本地带标签本1',
              downloadTags: const <String>['纯爱'],
            ),
            _makeShelfItem(
              id: 302,
              title: '本地带标签本2',
              customTags: const <String>['奇幻'],
            ),
          ]);
          final folderFake = _FakeOfficialFolderSource(
            isLoggedIn: false,
            sessionScopeKey: 'https://secret.host|success|REAL_SECRET_USER',
            folders: const <FavoritesPartitionDto>[
              FavoritesPartitionDto(id: 42, name: '1'),
              FavoritesPartitionDto(id: 99, name: '精选收藏'),
            ],
            pages: <String, FetchComicResult>{
              '42:1': FetchComicResult(
                comics: const <ComicSimple>[
                  ComicSimple(
                    id: 302,
                    cover: '',
                    title: '本地带标签本2',
                    favouriteId: 1,
                  ),
                  ComicSimple(
                    id: 9901,
                    cover: '',
                    title: '线上无本地标签私密本A',
                    favouriteId: 2,
                  ),
                  ComicSimple(
                    id: 9902,
                    cover: '',
                    title: '线上无本地标签私密本B',
                    favouriteId: 3,
                  ),
                ],
                currentPage: 1,
                maxPage: 3,
              ),
              '42:2': FetchComicResult(
                comics: const <ComicSimple>[
                  ComicSimple(
                    id: 301,
                    cover: '',
                    title: '本地带标签本1',
                    favouriteId: 4,
                  ),
                  ComicSimple(
                    id: 9903,
                    cover: '',
                    title: '线上无本地标签私密本C',
                    favouriteId: 5,
                  ),
                ],
                currentPage: 2,
                maxPage: 3,
              ),
            },
          );

          final controller = TagRecommendController(
            store: RecommendStore(kv: kv, nowMs: () => 1700000500000),
            localDataSource: _SpyLocalDataSource(dataset),
            folderSource: folderFake,
            now: () => DateTime.fromMillisecondsSinceEpoch(1700000500000),
          );
          await controller.setEnabled(true);

          await tester.pumpWidget(
            MaterialApp(
              theme: lightTheme,
              home: RecommendScreen(controllerForTest: controller),
            ),
          );
          await tester.pumpAndSettle();

          // 1. Logged out -> clear notice, ZERO API calls.
          await revealRecommendAction(
            tester,
            find.byKey(recommendOfficialFolderButtonKey),
          );
          await tester.tap(find.byKey(recommendOfficialFolderButtonKey));
          await tester.pumpAndSettle();
          expect(find.text('尚未登录官网账号'), findsOneWidget);
          expect(folderFake.listCalls, 0);
          expect(folderFake.fetchCalls, isEmpty);
          await tester.tap(find.text('知道了'));
          await tester.pumpAndSettle();

          // 2. Logged in -> open dialog lists folders once, NEVER preselects any folder.
          folderFake.isLoggedIn = true;
          await revealRecommendAction(
            tester,
            find.byKey(recommendOfficialFolderButtonKey),
          );
          await tester.tap(find.byKey(recommendOfficialFolderButtonKey));
          await tester.pumpAndSettle();
          expect(folderFake.listCalls, 1);
          expect(folderFake.fetchCalls, isEmpty);

          final nextBtnBefore = tester.widget<FilledButton>(
            find.byKey(recommendFolderChooseNextKey),
          );
          expect(nextBtnBefore.onPressed, isNull);

          // User explicitly selects folder 42 ("1") -> taps Next -> Confirmation view.
          await tester.tap(find.byKey(const Key('RECOMMEND_FOLDER_OPT_42')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(recommendFolderChooseNextKey));
          await tester.pumpAndSettle();

          expect(find.byKey(recommendFolderConfirmViewKey), findsOneWidget);
          // The +50 default is whole-folder; this legacy test intentionally verifies
          // the original single-page workflow, so select that mode explicitly.
          await tester.tap(find.byKey(recommendFolderModeSingleKey));
          await tester.pumpAndSettle();
          expect(find.text('异步分析第 1 页'), findsOneWidget);
          // Still zero page fetch calls before explicit confirm!
          expect(folderFake.fetchCalls, isEmpty);

          // User explicitly confirms -> fetches ONLY page 1 (no silent page 2/3!).
          await tester.tap(find.byKey(recommendFolderConfirmFetchKey));
          await tester.pumpAndSettle();

          expect(folderFake.fetchCalls, equals(const <(int, int)>[(42, 1)]));
          final snap = controller.snapshot.stored.folderSnapshot!;
          expect(snap.folderId, 42);
          expect(snap.taggedWorkIds, equals(const <int>[302]));
          expect(snap.missingTagCount, 2);
          expect(snap.fetchedPages, 1);
          expect(snap.maxPage, 3);

          // UI explicitly displays matched & missing counts + manual next-page option.
          await revealRecommendAction(
            tester,
            find.byKey(recommendFolderSnapshotCardKey),
            delta: -200,
          );
          expect(find.byKey(recommendFolderSnapshotCardKey), findsOneWidget);
          expect(
            find.descendant(
              of: find.byKey(recommendFolderSnapshotCardKey),
              matching: find.textContaining('已分析 1 本 · 缺标签 2 本'),
            ),
            findsOneWidget,
          );
          expect(find.byKey(recommendFolderNextPageButtonKey), findsOneWidget);

          // Folder snapshot boosts work 302 (奇幻) above 301 (纯爱).
          expect(controller.snapshot.rankedItems.first.workId, 302);

          // Verify zero account/host/title leakage; untagged IDs are persisted as IDs only.
          final rawKv = kv.values[labTagRecommendPropertyKey] ?? '';
          expect(rawKv, isNotEmpty);
          expect(
            controller.snapshot.stored.folderSnapshot?.untaggedWorkIds,
            equals(const <int>[9901, 9902]),
          );
          expect(rawKv, isNot(contains('线上无本地标签私密本')));
          expect(rawKv, isNot(contains('REAL_SECRET_USER')));
          expect(rawKv, isNot(contains('secret.host')));

          // 3. Explicit manual next-page button (user confirms) fetches page 2 only.
          await tester.tap(find.byKey(recommendFolderNextPageButtonKey));
          await tester.pumpAndSettle();
          await tester.tap(find.text('确认读取'));
          await tester.pumpAndSettle();

          expect(
            folderFake.fetchCalls,
            equals(const <(int, int)>[(42, 1), (42, 2)]),
          );
          expect(
            controller.snapshot.stored.folderSnapshot!.taggedWorkIds,
            equals(const <int>[301, 302]),
          );
          expect(controller.snapshot.stored.folderSnapshot!.missingTagCount, 3);
        },
      );

      test(
        'aborts official folder capture if account/host session changes mid-flight',
        () async {
          final kv = _MemoryRecommendKv();
          final dataset = buildRecommendLocalDataset(<ShelfItem>[
            _makeShelfItem(
              id: 301,
              title: '本1',
              downloadTags: const <String>['纯爱'],
            ),
          ]);
          late _FakeOfficialFolderSource folderFake;
          folderFake = _FakeOfficialFolderSource(
            isLoggedIn: true,
            sessionScopeKey: 'https://host-a.invalid|success|userA',
            pages: <String, FetchComicResult>{
              '10:1': const FetchComicResult(
                comics: <ComicSimple>[
                  ComicSimple(id: 301, cover: '', title: '本1', favouriteId: 1),
                ],
                currentPage: 1,
                maxPage: 1,
              ),
            },
            onFetchPageStarted: () {
              // Simulate account switch mid-flight.
              folderFake.sessionScopeKey =
                  'https://host-a.invalid|success|userB';
            },
          );

          final controller = TagRecommendController(
            store: RecommendStore(kv: kv, nowMs: () => 1700000600000),
            localDataSource: _SpyLocalDataSource(dataset),
            folderSource: folderFake,
            now: () => DateTime.fromMillisecondsSinceEpoch(1700000600000),
          );
          await controller.setEnabled(true);

          await expectLater(
            () => controller.captureOfficialFolderBatch(
              folderId: 10,
              folderName: '目录A',
              startPage: 1,
              appendToExisting: false,
              maxPages: 1,
            ),
            throwsA(isA<RecommendFolderSessionChangedException>()),
          );
          expect(controller.snapshot.stored.folderSnapshot, isNull);
        },
      );

      test(
        'aborts official folder capture cleanly without crashing if clearAndDisable runs mid-flight',
        () async {
          final kv = _MemoryRecommendKv();
          final dataset = buildRecommendLocalDataset(<ShelfItem>[
            _makeShelfItem(
              id: 301,
              title: '本1',
              downloadTags: const <String>['纯爱'],
            ),
          ]);
          final fetchCompleter = Completer<FetchComicResult>();
          final folderFake = _FakeOfficialFolderSource(
            isLoggedIn: true,
            sessionScopeKey: 'https://host-a.invalid|success|userA',
          );
          final controller = TagRecommendController(
            store: RecommendStore(kv: kv, nowMs: () => 1700000600000),
            localDataSource: _SpyLocalDataSource(dataset),
            folderSource: _DelayedOfficialFolderSource(
              delegate: folderFake,
              pageFuture: fetchCompleter.future,
            ),
            now: () => DateTime.fromMillisecondsSinceEpoch(1700000600000),
          );
          await controller.setEnabled(true);

          final pending = controller.captureOfficialFolderBatch(
            folderId: 10,
            folderName: '目录A',
            startPage: 1,
            appendToExisting: false,
            maxPages: 1,
          );
          await Future<void>.delayed(Duration.zero);
          await controller.clearAndDisable();
          fetchCompleter.complete(
            const FetchComicResult(
              comics: <ComicSimple>[
                ComicSimple(id: 301, cover: '', title: '本1', favouriteId: 1),
              ],
              currentPage: 1,
              maxPage: 1,
            ),
          );

          await expectLater(
            pending,
            throwsA(isA<RecommendFolderSessionChangedException>()),
          );
          expect(controller.isEnabled, isFalse);
          expect(controller.snapshot.stored.folderSnapshot, isNull);
          expect(kv.values[labTagRecommendPropertyKey], isEmpty);
        },
      );
    },
  );

  group(
    'EXP-05 paste/import via sibling tag_import.dart (preview/confirm, no raw storage)',
    () {
      testWidgets(
        'rejects backup envelopes without echoing secrets; previews & confirms normalized tags and never stores raw pasted text',
        (tester) async {
          final kv = _MemoryRecommendKv();
          final dataset = buildRecommendLocalDataset(<ShelfItem>[
            _makeShelfItem(
              id: 401,
              title: '普通本',
              downloadTags: const <String>['普通'],
            ),
            _makeShelfItem(
              id: 402,
              title: '奇幻本',
              downloadTags: const <String>['奇幻'],
            ),
            _makeShelfItem(
              id: 403,
              title: '含排除标签本',
              downloadTags: const <String>['奇幻', '重口'],
            ),
          ]);
          final controller = TagRecommendController(
            store: RecommendStore(kv: kv, nowMs: () => 1700000700000),
            localDataSource: _SpyLocalDataSource(dataset),
            folderSource: _FakeOfficialFolderSource(isLoggedIn: false),
            now: () => DateTime.fromMillisecondsSinceEpoch(1700000700000),
          );
          await controller.setEnabled(true);

          await tester.pumpWidget(
            MaterialApp(
              theme: lightTheme,
              home: RecommendScreen(controllerForTest: controller),
            ),
          );
          await tester.pumpAndSettle();

          await revealRecommendAction(
            tester,
            find.byKey(recommendPasteImportButtonKey),
          );
          await tester.tap(find.byKey(recommendPasteImportButtonKey));
          await tester.pumpAndSettle();

          // 1. Third-party encrypted backup envelope rejected without echoing any secret.
          await tester.enterText(
            find.byKey(recommendImportTextFieldKey),
            '{"version":6,"salt":"TOP_SECRET_SALT_999","nonce":"abc","ciphertext":"xyz"}',
          );
          await tester.tap(find.byKey(recommendImportPreviewButtonKey));
          await tester.pumpAndSettle();
          expect(find.textContaining('暂不支持导入该备份格式'), findsOneWidget);
          expect(
            find.descendant(
              of: find.byKey(recommendImportPreviewSectionKey),
              matching: find.textContaining('TOP_SECRET_SALT_999'),
            ),
            findsNothing,
          );
          final confirmBtnDisabled = tester.widget<FilledButton>(
            find.byKey(recommendImportConfirmButtonKey),
          );
          expect(confirmBtnDisabled.onPressed, isNull);

          // 2. Valid strict JSON via sibling parseTagImport -> preview -> confirm.
          const rawPaste =
              '  {"orderedTags": ["奇幻", "重口"], "excludedTags": ["重口"]}  ';
          await tester.enterText(
            find.byKey(recommendImportTextFieldKey),
            rawPaste,
          );
          await tester.tap(find.byKey(recommendImportPreviewButtonKey));
          await tester.pumpAndSettle();

          expect(find.byKey(recommendImportPreviewSectionKey), findsOneWidget);
          // Exclusion wins: 重口 removed from orderedTags, kept in excludedTags.
          expect(find.textContaining('优先标签（1）：奇幻'), findsOneWidget);
          expect(find.textContaining('排除标签（1）：重口'), findsOneWidget);

          await tester.tap(find.byKey(recommendImportConfirmButtonKey));
          await tester.pumpAndSettle();

          // Work 403 (with excluded tag 重口) is hard-excluded; work 402 (奇幻) ranks #1.
          expect(find.byKey(const Key('RECOMMEND_ITEM_403')), findsNothing);
          expect(controller.snapshot.rankedItems.first.workId, 402);
          await revealRecommendAction(
            tester,
            find.byKey(recommendImportedTagsCardKey),
            delta: -200,
          );
          expect(find.byKey(recommendImportedTagsCardKey), findsOneWidget);

          // Persisted KV contains ONLY normalized tags, NEVER raw pasted text or secrets.
          final rawKv = kv.values[labTagRecommendPropertyKey] ?? '';
          expect(rawKv, isNot(contains('TOP_SECRET_SALT_999')));
          expect(rawKv, isNot(contains('orderedTags')));
          expect(rawKv, isNot(contains('excludedTags')));
          expect(rawKv, contains('"ord":["奇幻"]'));
          expect(rawKv, contains('"exc":["重口"]'));
        },
      );

      test(
        'parseRecommendTagImport delegates strictly to parseTagImport (rejects duplicate keys, lone surrogates, URLs; accepts newline lists)',
        () {
          // Duplicate JSON keys are rejected by tag_import.dart strict scanner
          // (standard jsonDecode would silently overwrite them).
          expect(
            () => parseRecommendTagImport(
              '{"orderedTags":["奇幻"],"orderedTags":["纯爱"]}',
            ),
            throwsA(
              isA<FormatException>().having(
                (e) => e.message,
                'message',
                contains('重复'),
              ),
            ),
          );
          // Lone surrogate escape rejected without echoing input.
          expect(
            () => parseRecommendTagImport('{"orderedTags":["A\\ud83d"]}'),
            throwsA(isA<FormatException>()),
          );
          // URL rejected without echo.
          expect(
            () => parseRecommendTagImport('https://secret.invalid/private'),
            throwsA(
              isA<FormatException>().having(
                (e) => e.message,
                'message',
                isNot(contains('secret.invalid')),
              ),
            ),
          );
          // Newline-separated plain tag list + case-insensitive dedup.
          final lines = parseRecommendTagImport(
            '  纯爱 \n\n奇幻\n纯爱\r\nAlpha\nalpha',
          );
          expect(
            lines.orderedTags,
            equals(const <String>['纯爱', '奇幻', 'Alpha']),
          );
          expect(lines.excludedTags, isEmpty);
        },
      );

      test(
        'parseRecommendTagImport enforces case- and whitespace-insensitive exclusion priority beyond 100-tag cap and reports exact cap/conflict counts',
        () {
          final excluded = <String>[
            for (var i = 0; i < maxRecommendExcludedTags + 4; i++) 'exc-$i',
            'GURO',
          ];
          final payload = jsonEncode(<String, List<String>>{
            'orderedTags': const <String>['  guro ', '纯爱', '奇幻'],
            'excludedTags': excluded,
          });

          final p1 = parseRecommendTagImport(payload);
          final p2 = parseRecommendTagImport(payload);
          expect(p1.excludedTags, equals(p2.excludedTags));
          expect(p1.orderedTags, equals(p2.orderedTags));
          expect(p1.excludedTags.length, maxRecommendExcludedTags);
          expect(
            p1.excludedTags,
            equals(excluded.sublist(0, maxRecommendExcludedTags)),
          );
          expect(p1.orderedTags, equals(const <String>['纯爱', '奇幻']));
          expect(p1.skippedExcludedCount, 5);
          expect(p1.conflictDroppedOrderedCount, 1);
          expect(p1.effectiveCandidateExcludedTags.length, excluded.length);
        },
      );

      testWidgets(
        'paste import preserves existing exclusions by default (merge), shows over-limit & conflict preview, supports read-only replace toggle, and leaves state untouched on cancel',
        (tester) async {
          final kv = _MemoryRecommendKv();
          final dataset = buildRecommendLocalDataset(<ShelfItem>[
            _makeShelfItem(
              id: 401,
              title: '纯爱本',
              downloadTags: const <String>['纯爱'],
            ),
            _makeShelfItem(
              id: 402,
              title: '奇幻本',
              downloadTags: const <String>['奇幻'],
            ),
          ]);
          final controller = TagRecommendController(
            store: RecommendStore(kv: kv, nowMs: () => 1700000750000),
            localDataSource: _SpyLocalDataSource(dataset),
            folderSource: _FakeOfficialFolderSource(isLoggedIn: false),
            now: () => DateTime.fromMillisecondsSinceEpoch(1700000750000),
          );
          await controller.setEnabled(true);
          await controller.applyImportedTags(
            orderedTags: const <String>['纯爱'],
            excludedTags: const <String>['已有排除'],
          );
          final kvBefore = kv.values[labTagRecommendPropertyKey];

          await tester.pumpWidget(
            MaterialApp(
              theme: lightTheme,
              home: RecommendScreen(controllerForTest: controller),
            ),
          );
          await tester.pumpAndSettle();

          final overLimitPayload = jsonEncode(<String, List<String>>{
            'orderedTags': const <String>['  guro ', '已有排除', '奇幻'],
            'excludedTags': <String>[
              for (var i = 0; i < maxRecommendExcludedTags; i++) '新排除$i',
              'GURO',
            ],
          });

          await revealRecommendAction(
            tester,
            find.byKey(recommendPasteImportButtonKey),
          );
          await tester.tap(find.byKey(recommendPasteImportButtonKey));
          await tester.pumpAndSettle();
          await tester.enterText(
            find.byKey(recommendImportTextFieldKey),
            overLimitPayload,
          );
          await tester.tap(find.byKey(recommendImportPreviewButtonKey));
          await tester.pumpAndSettle();

          // Default merge preserves saved exclusion, reports 2 omitted exclusions
          // (1 saved + 101 new - 100) and 2 conflicts ('guro' & '已有排除').
          expect(find.byKey(recommendImportPreviewSectionKey), findsOneWidget);
          expect(find.text('优先标签（2）：奇幻、纯爱'), findsOneWidget);
          expect(
            find.textContaining('排除标签（$maxRecommendExcludedTags）：'),
            findsOneWidget,
          );
          expect(find.text('本次有 2 个新增排除标签因上限未合并。'), findsOneWidget);
          expect(find.text('已按排除优先忽略 2 个冲突优先标签。'), findsOneWidget);
          expect(kv.values[labTagRecommendPropertyKey], equals(kvBefore));

          // Toggle read-only to replace: reports 1 omitted exclusion (101 - 100)
          // and 1 conflict ('guro' blocked by #101 'GURO').
          await tester.ensureVisible(
            find.byKey(recommendPasteImportReplaceOptionKey),
          );
          await tester.tap(find.byKey(recommendPasteImportReplaceOptionKey));
          await tester.pumpAndSettle();
          expect(find.text('优先标签（2）：已有排除、奇幻'), findsOneWidget);
          expect(find.text('本次有 1 个排除标签因上限未导入。'), findsOneWidget);
          expect(find.text('已按排除优先忽略 1 个冲突优先标签。'), findsOneWidget);
          expect(kv.values[labTagRecommendPropertyKey], equals(kvBefore));

          // Cancel leaves stored state and KV completely untouched.
          await tester.tap(
            find.descendant(
              of: find.byKey(recommendImportDialogKey),
              matching: find.text('取消'),
            ),
          );
          await tester.pumpAndSettle();
          expect(kv.values[labTagRecommendPropertyKey], equals(kvBefore));
          expect(
            controller.storedState.importedTags.excludedTags,
            equals(const <String>['已有排除']),
          );
          expect(
            controller.storedState.importedTags.orderedTags,
            equals(const <String>['纯爱']),
          );

          // Plain-text paste merges by default and preserves previous exclusions.
          await revealRecommendAction(
            tester,
            find.byKey(recommendPasteImportButtonKey),
          );
          await tester.tap(find.byKey(recommendPasteImportButtonKey));
          await tester.pumpAndSettle();
          await tester.enterText(
            find.byKey(recommendImportTextFieldKey),
            '奇幻\n已有排除',
          );
          await tester.tap(find.byKey(recommendImportPreviewButtonKey));
          await tester.pumpAndSettle();
          expect(find.text('优先标签（2）：奇幻、纯爱'), findsOneWidget);
          expect(find.text('排除标签（1）：已有排除'), findsOneWidget);
          expect(find.text('已按排除优先忽略 1 个冲突优先标签。'), findsOneWidget);

          await tester.tap(find.byKey(recommendImportConfirmButtonKey));
          await tester.pumpAndSettle();
          expect(
            controller.storedState.importedTags.orderedTags,
            equals(const <String>['奇幻', '纯爱']),
          );
          expect(
            controller.storedState.importedTags.excludedTags,
            equals(const <String>['已有排除']),
          );
        },
      );
    },
  );

  group('Bookshelf AppBar entry, detail feedback & 320dp narrow-screen layout', () {
    testWidgets(
      'routes directly from 我的书架 AppBar to RecommendScreen with default OFF and no Lab/Settings entry',
      (tester) async {
        await initIsolatedStorage(tester, 'entries_');

        // 1. ShelfScreen exposes no duplicate recommendation entry in either mode.
        final emptySnap = const ShelfSnapshot(
          histories: <ShelfHistoryRecord>[],
          downloads: <ShelfDownloadRecord>[],
          markers: <int, ShelfMarker>{},
          items: <ShelfItem>[],
          hasMoreHistory: false,
          loadedHistoryLimit: defaultShelfHistoryLimit,
        );
        await tester.pumpWidget(
          MaterialApp(
            theme: lightTheme,
            home: ShelfScreen(
              laterOnly: false,
              repositoryForTest: _FakeShelfRepo(emptySnap),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(shelfRecommendEntryKey), findsNothing);
        expect(find.byKey(labRecommendEntryKey), findsNothing);
        expect(find.text('阅读偏好'), findsNothing);

        await tester.pumpWidget(
          MaterialApp(
            key: UniqueKey(),
            theme: lightTheme,
            home: ShelfScreen(
              laterOnly: true,
              repositoryForTest: _FakeShelfRepo(emptySnap),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(shelfRecommendEntryKey), findsNothing);
        expect(find.byKey(labRecommendEntryKey), findsNothing);
        expect(find.text('阅读偏好'), findsNothing);

        // 2. SettingsScreen and LabScreen expose no recommendation entry.
        await tester.pumpWidget(
          MaterialApp(
            key: UniqueKey(),
            theme: darkTheme,
            home: const SettingsScreen(),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(settingsLabEntryKey), findsOneWidget);
        expect(find.byKey(const Key('SETTINGS_RECOMMEND_ENTRY')), findsNothing);
        expect(find.byKey(labRecommendEntryKey), findsNothing);
        expect(find.text('阅读偏好'), findsNothing);

        final settingsScrollable = find
            .descendant(
              of: find.byType(SettingsScreen),
              matching: find.byType(Scrollable),
            )
            .first;
        for (var i = 0; i < 6; i++) {
          await tester.drag(settingsScrollable, const Offset(0, -320));
          await tester.pumpAndSettle();
          expect(
            find.byKey(const Key('SETTINGS_RECOMMEND_ENTRY')),
            findsNothing,
          );
          expect(find.byKey(labRecommendEntryKey), findsNothing);
          expect(find.text('阅读偏好'), findsNothing);
        }
        for (var i = 0; i < 6; i++) {
          await tester.drag(settingsScrollable, const Offset(0, 320));
          await tester.pumpAndSettle();
        }

        await tester.ensureVisible(find.byKey(settingsLabEntryKey));
        await tester.tap(find.byKey(settingsLabEntryKey));
        await pumpUntil(
          tester,
          () => find.byType(LabScreen).evaluate().isNotEmpty,
        );
        await tester.pumpAndSettle();

        expect(find.byType(LabScreen), findsOneWidget);
        expect(find.byKey(labRecommendEntryKey), findsNothing);
        expect(find.text('阅读偏好'), findsNothing);

        // 3. FavouriteScreen (我的书架) AppBar routes directly to RecommendScreen.
        await tester.pumpWidget(
          MaterialApp(
            key: UniqueKey(),
            theme: lightTheme,
            home: const FavouriteScreen(inMainTab: true),
          ),
        );
        await tester.pumpAndSettle();

        final recommendEntry = find.descendant(
          of: find.byType(AppBar),
          matching: find.byKey(favouriteRecommendEntryKey),
        );
        expect(recommendEntry, findsOneWidget);
        expect(find.byTooltip('阅读偏好'), findsOneWidget);

        await tester.tap(recommendEntry);
        await pumpUntil(
          tester,
          () => find.byKey(recommendOptInCardKey).evaluate().isNotEmpty,
        );
        await tester.pumpAndSettle();

        expect(find.byType(RecommendScreen), findsOneWidget);
        expect(find.byKey(recommendOptInCardKey), findsOneWidget);
        expect(find.text('开启本地阅读偏好'), findsOneWidget);
        expect(find.textContaining('（实验）'), findsNothing);
        expect(find.byKey(recommendRankedListKey), findsNothing);
        expect(labTagRecommendController.isEnabled, isFalse);
        expect(tester.takeException(), isNull);
        await unmountAndDrain(tester);
      },
    );

    testWidgets(
      'ComicInfoScreen hides feedback while OFF and enables like/dislike with undo when ON for tagged comics',
      (tester) async {
        await initIsolatedStorage(tester, 'detail_fb_');
        site.setSiteHttpClient(
          MockClient((request) async {
            if (request.url.path.contains('photos-index-aid-')) {
              return _utf8Html('''
                <html><body>
                  <div class="uwconn">
                    <label>分類：同人誌</label>
                    <a class="tagshow" href="/albums-index-tag-a.html">纯爱</a>
                    <a class="tagshow" href="/albums-index-tag-b.html">校园</a>
                  </div>
                  <div class="uwuinfo"><p>测试作者</p></div>
                </body></html>
              ''');
            }
            return _utf8Html('<html><body></body></html>');
          }),
        );

        const comic = ComicSimple(
          id: 50101,
          cover: '',
          title: '详情反馈测试本',
          favouriteId: 0,
        );

        // 1. Default OFF: no feedback buttons shown.
        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [routeObserver],
            theme: darkTheme,
            home: const ComicInfoScreen(comic),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(comicInfoRecommendLikeKey), findsNothing);
        expect(find.byKey(comicInfoRecommendDislikeKey), findsNothing);

        // 2. Enable opt-in -> feedback buttons appear and persist like + undo.
        await runRealAsync<void>(
          tester,
          () => labTagRecommendController.setEnabled(true),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(comicInfoRecommendLikeKey), findsOneWidget);
        expect(find.byKey(comicInfoRecommendDislikeKey), findsOneWidget);

        await tester.tap(find.byKey(comicInfoRecommendLikeKey));
        await pumpUntil(
          tester,
          () =>
              labTagRecommendController.activeVoteFor(50101) ==
                  TagFeedbackVote.like &&
              find.text('撤销').evaluate().isNotEmpty,
        );
        // Allow SnackBar entrance animation to finish before tapping Undo.
        await tester.pump(const Duration(milliseconds: 300));
        expect(
          labTagRecommendController.activeVoteFor(50101),
          TagFeedbackVote.like,
        );
        expect(find.text('已标记喜欢'), findsOneWidget);

        await tester.tap(find.text('撤销'));
        await pumpUntil(
          tester,
          () => labTagRecommendController.activeVoteFor(50101) == null,
        );
        expect(labTagRecommendController.activeVoteFor(50101), isNull);
        await unmountAndDrain(tester);
      },
    );

    testWidgets(
      'RecommendScreen renders cleanly at 320dp width and 2.0x text scale in light and dark themes',
      (tester) async {
        tester.view.physicalSize = const Size(320, 568);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final kv = _MemoryRecommendKv();
        final dataset = buildRecommendLocalDataset(<ShelfItem>[
          _makeShelfItem(
            id: 601,
            title: '窄屏大字号测试作品标题非常长用来检查自动换行与不溢出表现',
            downloadTags: const <String>['纯爱', '校园', '日常', '长标签测试'],
            viewedAt: 1700000000000,
            lastPage: 10,
            totalPages: 20,
          ),
        ]);
        final controller = TagRecommendController(
          store: RecommendStore(kv: kv, nowMs: () => 1700000800000),
          localDataSource: _SpyLocalDataSource(dataset),
          folderSource: _FakeOfficialFolderSource(isLoggedIn: false),
          now: () => DateTime.fromMillisecondsSinceEpoch(1700000800000),
        );
        await controller.setEnabled(true);

        for (final theme in <ThemeData>[lightTheme!, darkTheme!]) {
          await tester.pumpWidget(
            MediaQuery(
              data: const MediaQueryData(
                size: Size(320, 568),
                textScaler: TextScaler.linear(2.0),
              ),
              child: MaterialApp(
                key: UniqueKey(),
                theme: theme,
                home: RecommendScreen(controllerForTest: controller),
              ),
            ),
          );
          await tester.pumpAndSettle();
          final item601 = find.byKey(const Key('RECOMMEND_ITEM_601'));
          await revealRecommendAction(tester, item601, delta: 200);
          expect(item601, findsOneWidget);
          final listRect = tester.getRect(find.byKey(recommendRankedListKey));
          final itemRect = tester.getRect(item601);
          expect(
            itemRect.top >= listRect.top - 0.01 &&
                itemRect.bottom <= listRect.bottom + 0.01,
            isTrue,
            reason:
                'RECOMMEND_ITEM_601 should be fully visible after scrolling',
          );
          expect(tester.takeException(), isNull);
        }
      },
    );
  });
}
