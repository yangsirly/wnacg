import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/downloads.dart' as downloads;
import 'package:wnacg/backend/history.dart' as history;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/feed_network.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/configs/pager_column_number.dart';
import 'package:wnacg/configs/pager_controller_mode.dart';
import 'package:wnacg/configs/pager_view_mode.dart';
import 'package:wnacg/configs/show_viewed_mark.dart';
import 'package:wnacg/screens/components/comic_list.dart';
import 'package:wnacg/screens/components/comic_pager.dart';
import 'package:wnacg/screens/components/content_error.dart';
import 'package:wnacg/screens/components/feed_prefetch_controller.dart';

const _offlineHost = 'https://pager-q3.example.com';
const _oldComic = ComicSimple(
  id: 101,
  cover: '',
  title: 'Old Alpha',
  favouriteId: 1001,
);
const _failedComic = ComicSimple(
  id: 102,
  cover: '',
  title: 'Retained Beta',
  favouriteId: 1002,
);
const _freshComic = ComicSimple(
  id: 103,
  cover: '',
  title: 'Fresh Gamma',
  favouriteId: 1003,
);
const _revivedComic = ComicSimple(
  id: 101,
  cover: '',
  title: 'Revived Alpha',
  favouriteId: 2001,
);

class _RejectNetwork extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      throw const SocketException('Offline pager test rejects network');
}

FetchComicResult _page(
  int number,
  List<ComicSimple> comics, {
  int maxPage = 1,
}) {
  return FetchComicResult(
    comics: comics,
    currentPage: number,
    maxPage: maxPage,
  );
}

List<ComicSimple> _numberedComics(int page, int count) {
  return List<ComicSimple>.generate(
    count,
    (index) => ComicSimple(
      id: page * 1000 + index + 1,
      cover: '',
      title: 'Page $page Item ${index + 1}',
      favouriteId: 0,
    ),
    growable: false,
  );
}

ComicList _renderedList(WidgetTester tester) =>
    tester.widget<ComicList>(find.byType(ComicList));

InkWell _downloadAction(WidgetTester tester) =>
    tester.widget<InkWell>(find.widgetWithText(InkWell, '下载'));

Future<void> _selectAll(WidgetTester tester) async {
  await tester.tap(find.text('选择'));
  await tester.pump();
  await tester.tap(find.text('全选'));
  await tester.pump();
}

Future<void> _confirmDelete(WidgetTester tester) async {
  await tester.tap(find.text('删除'));
  await tester.pumpAndSettle();
  expect(find.text('确认删除'), findsOneWidget);
  await tester.tap(find.text('确定'));
  await tester.pumpAndSettle();
}

Future<void> _drainToast(WidgetTester tester, String text) async {
  expect(find.text(text), findsOneWidget);
  await tester.pump(const Duration(seconds: 5));
  await tester.pumpAndSettle();
  expect(find.text(text), findsNothing);
}

Future<void> _waitUntil(
  WidgetTester tester,
  bool Function() condition, {
  required String reason,
}) async {
  final timer = Stopwatch()..start();
  while (timer.elapsed < const Duration(seconds: 8)) {
    await tester.pump(const Duration(milliseconds: 30));
    if (condition()) {
      return;
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
  }
  fail(reason);
}

Future<T> _awaitInZone<T>(
  WidgetTester tester,
  Future<T> future, {
  required String reason,
}) async {
  var done = false;
  late T result;
  Object? error;
  StackTrace? stackTrace;
  unawaited(
    future.then(
      (value) {
        result = value;
        done = true;
      },
      onError: (Object err, StackTrace st) {
        error = err;
        stackTrace = st;
        done = true;
      },
    ),
  );
  await _waitUntil(tester, () => done, reason: reason);
  if (error != null) {
    Error.throwWithStackTrace(error!, stackTrace!);
  }
  return result;
}

Future<void> _drainDbBarrier(WidgetTester tester, {int rounds = 1}) async {
  for (var i = 0; i < rounds; i++) {
    final Future<List<Map<String, Object?>>> query;
    try {
      query = db.rawQuery('SELECT 1');
    } on StateError {
      return;
    }
    await _awaitInZone(
      tester,
      query,
      reason: 'SQLite read barrier did not drain inside widget test zone',
    );
    await tester.pump();
  }
}

Future<void> _unmountAndDrain(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump();
  await _drainDbBarrier(tester, rounds: 2);
}

void main() {
  Directory? root;
  HttpOverrides? originalOverrides;
  final pendingDownloadFetches = <Completer<ComicInfoResult>>[];

  setUp(() {
    root = null;
    pendingDownloadFetches.clear();
    originalOverrides = HttpOverrides.current;
    HttpOverrides.global = _RejectNetwork();
    cache.configureImageCacheForTest(
      httpClientFactory: () =>
          throw const SocketException('Offline cover fixture'),
    );
  });

  tearDown(() async {
    final stopFuture = downloads.stopDownloads();
    for (final completer in pendingDownloadFetches) {
      if (!completer.isCompleted) {
        completer.completeError(StateError('Offline test teardown'));
      }
    }
    pendingDownloadFetches.clear();
    await stopFuture;
    downloads.resetDownloadManagerConfig();
    cache.resetImageCacheForTest();
    HttpOverrides.global = originalOverrides;
    await closeStorage();
    final dir = root;
    if (dir != null && await dir.exists()) {
      await dir.delete(recursive: true);
    }
  });

  void configureOfflineDownloads() {
    downloads.configureDownloadManager(
      maxRetryAttempts: 1,
      retryBaseDelay: Duration.zero,
      dataSource: downloads.DownloadDataSource(
        fetchComicInfo: ({required host, required id}) {
          final completer = Completer<ComicInfoResult>();
          pendingDownloadFetches.add(completer);
          return completer.future;
        },
        fetchComicPages: ({required host, required id}) async =>
            const ComicPagesResult(pages: <ComicPage>[]),
        cacheImage: ({required host, required url}) async =>
            throw StateError('No image download expected'),
      ),
    );
  }

  Future<void> _rebindDownloadWriteLockToRealZone(WidgetTester tester) async {
    // _DownloadManager._dbWriteLock never resets to null after completing. When
    // a widget tap triggers pushToDownloads inside FakeAsync, _dbWriteLock keeps
    // a Future bound to that FakeAsync Zone; outer tearDown awaiting it then
    // schedules on the dead FakeAsync Zone and hangs. Re-chaining a no-op write
    // from runAsync while FakeAsync can still pump replaces _dbWriteLock with a
    // real-Zone Future before exiting the widget test zone.
    var done = false;
    Object? error;
    StackTrace? stackTrace;
    await tester.runAsync(() async {
      try {
        db;
      } on StateError {
        done = true;
        return;
      }
      unawaited(
        downloads
            .deleteDownloadById(id: -1)
            .then(
              (_) {
                done = true;
              },
              onError: (Object err, StackTrace st) {
                error = err;
                stackTrace = st;
                done = true;
              },
            ),
      );
    });
    await _waitUntil(
      tester,
      () => done,
      reason: 'Download write lock did not rebind to real zone',
    );
    if (error != null) {
      Error.throwWithStackTrace(error!, stackTrace!);
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
  }

  Future<void> stopDownloadsInZone(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();

    // Download workers launched by widget taps run inside FakeAsync's zone, so
    // stopping only in outer tearDown leaves _inFlightGlobal stuck waiting on
    // unpumped FakeAsync microtasks. Cancel and drain while still in-zone.
    final timer = Stopwatch()..start();
    while (timer.elapsed < const Duration(seconds: 8)) {
      var stopped = false;
      final stopFuture = downloads.stopDownloads().whenComplete(() {
        stopped = true;
      });
      for (final completer in List<Completer<ComicInfoResult>>.of(
        pendingDownloadFetches,
      )) {
        if (!completer.isCompleted) {
          completer.completeError(StateError('Offline test teardown'));
        }
      }
      pendingDownloadFetches.clear();
      unawaited(stopFuture);

      while (!stopped && timer.elapsed < const Duration(seconds: 8)) {
        await tester.pump(const Duration(milliseconds: 20));
        if (stopped) {
          break;
        }
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
      }
      if (!stopped) {
        fail('Downloads did not stop cleanly inside widget test zone');
      }
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
      if (!downloads.downloadBusy.value && pendingDownloadFetches.isEmpty) {
        await _drainDbBarrier(tester, rounds: 2);
        await _rebindDownloadWriteLockToRealZone(tester);
        return;
      }
    }
    fail('Downloads remained busy after stop inside widget test zone');
  }

  Future<void> initPagerEnv(
    WidgetTester tester, {
    required String prefix,
    required PagerControllerMode mode,
    bool showViewed = false,
  }) async {
    tester.view.physicalSize = const Size(410, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp(prefix);
      root = dir;
      await initStorage(root: dir.path);
      host_config.host = _offlineHost;
      await writeProperty('pager_controller_mode', mode.toString());
      await writeProperty('pager_view_mode', PagerViewMode.info.toString());
      await writeProperty('showViewedMark', showViewed ? 'true' : 'false');
      await initPagerControllerMode();
      await initPagerViewMode();
      await initPagerColumnCount();
      await initShowViewedMark();
      await initContentConvert();
    });
  }

  Future<void> mountPager(
    WidgetTester tester, {
    required Future<FetchComicResult> Function(int page) onPage,
    Future<ComicDeleteResult> Function(List<ComicSimple> items)? onDeleteItems,
    ComicPagerController? controller,
    bool showViewedMark = false,
    FeedPrefetchConfig prefetchConfig = const FeedPrefetchConfig(
      enabled: false,
    ),
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ComicPager(
            onPage: onPage,
            onDeleteItems: onDeleteItems,
            controller: controller,
            showViewedMark: showViewedMark,
            prefetchConfig: prefetchConfig,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'F01 stream: refresh finishing before delete clears deleting lock and allows retry',
    (tester) async {
      await initPagerEnv(
        tester,
        prefix: 'q3_f01_refresh_',
        mode: PagerControllerMode.stream,
      );
      final refresh = Completer<FetchComicResult>();
      final firstDelete = Completer<ComicDeleteResult>();
      final secondDelete = Completer<ComicDeleteResult>();
      final pages = <int>[];
      final deletes = <List<ComicSimple>>[];

      await mountPager(
        tester,
        onPage: (page) {
          pages.add(page);
          return pages.length == 1
              ? Future<FetchComicResult>.value(
                  _page(1, const [_oldComic, _failedComic]),
                )
              : refresh.future;
        },
        onDeleteItems: (items) {
          deletes.add(List<ComicSimple>.of(items));
          return deletes.length == 1 ? firstDelete.future : secondDelete.future;
        },
      );

      await _selectAll(tester);
      await _confirmDelete(tester);
      expect(deletes, [
        const [_oldComic, _failedComic],
      ]);
      expect(find.text('删除中'), findsOneWidget);

      final refreshing = tester
          .widget<RefreshIndicator>(find.byType(RefreshIndicator))
          .onRefresh();
      await tester.pump();
      expect(pages, [1, 1]);
      refresh.complete(_page(1, const [_oldComic, _failedComic, _freshComic]));
      await tester.pumpAndSettle();
      await refreshing;
      expect(_renderedList(tester).data, const [
        _oldComic,
        _failedComic,
        _freshComic,
      ]);

      await _selectAll(tester);
      expect(find.text('删除中'), findsOneWidget);
      firstDelete.complete(
        const ComicDeleteResult(removed: [_oldComic], failed: [_failedComic]),
      );
      await tester.pumpAndSettle();

      expect(_renderedList(tester).data, const [_failedComic, _freshComic]);
      expect(_renderedList(tester).selected, const [_failedComic, _freshComic]);
      expect(find.text('删除中'), findsNothing);
      expect(find.text('删除'), findsOneWidget);
      expect(find.textContaining('已删除'), findsNothing);

      await _confirmDelete(tester);
      expect(deletes, [
        const [_oldComic, _failedComic],
        const [_failedComic, _freshComic],
      ]);
      secondDelete.complete(
        const ComicDeleteResult(removed: [_failedComic], failed: [_freshComic]),
      );
      await tester.pumpAndSettle();

      expect(_renderedList(tester).data, const [_freshComic]);
      expect(_renderedList(tester).selected, const [_freshComic]);
      expect(find.text('删除中'), findsNothing);
      await _drainToast(tester, '已删除 1 项，1 项失败已保留');
      expect(tester.takeException(), isNull);
    },
  );

  for (final mode in PagerControllerMode.values) {
    testWidgets(
      'F01 ${mode.name}: delete completing during in-flight refresh filters deleted keys and keeps revived item',
      (tester) async {
        await initPagerEnv(
          tester,
          prefix: 'q3_f01_inflight_${mode.name}_',
          mode: mode,
        );
        final incoming = Completer<FetchComicResult>();
        final deletion = Completer<ComicDeleteResult>();
        final pages = <int>[];

        await mountPager(
          tester,
          onPage: (page) {
            pages.add(page);
            return pages.length == 1
                ? Future<FetchComicResult>.value(
                    _page(1, const [_oldComic, _failedComic], maxPage: 2),
                  )
                : incoming.future;
          },
          onDeleteItems: (_) => deletion.future,
        );

        await _selectAll(tester);
        await _confirmDelete(tester);
        expect(find.text('删除中'), findsOneWidget);

        final refreshing = tester
            .widget<RefreshIndicator>(find.byType(RefreshIndicator))
            .onRefresh();
        await tester.pump();
        expect(pages, [1, 1]);

        deletion.complete(
          const ComicDeleteResult(removed: [_oldComic, _failedComic]),
        );
        await tester.pump();

        incoming.complete(
          _page(1, const [
            _failedComic,
            _revivedComic,
            _freshComic,
          ], maxPage: 2),
        );
        await tester.pumpAndSettle();
        await refreshing;

        expect(_renderedList(tester).data, const [_revivedComic, _freshComic]);
        expect(_renderedList(tester).selected, isNull);
        await _selectAll(tester);
        expect(find.text('删除中'), findsNothing);
        expect(find.text('删除'), findsOneWidget);
        expect(find.textContaining('已删除'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'D02 stream: snapshots selection, ignores duplicate taps, and tolerates selection mutation while enqueuing',
    (tester) async {
      await initPagerEnv(
        tester,
        prefix: 'q3_d02_stream_',
        mode: PagerControllerMode.stream,
      );
      configureOfflineDownloads();

      try {
        await mountPager(
          tester,
          onPage: (page) async =>
              _page(page, const [_oldComic, _failedComic, _freshComic]),
        );

        await tester.tap(find.text('选择'));
        await tester.pump();
        await tester.tap(find.text(_failedComic.title));
        await tester.pump();
        await tester.tap(find.text(_oldComic.title));
        await tester.pump();
        expect(_renderedList(tester).selected, const [_failedComic, _oldComic]);
        expect(_downloadAction(tester).onTap, isNotNull);

        // Two taps before the next build must only submit once.
        await tester.tap(find.text('下载'));
        await tester.tap(find.text('下载'));
        await tester.pump();
        expect(_downloadAction(tester).onTap, isNull);

        // Mutate selection in place while pushToDownloads awaits SQLite.
        await tester.tap(find.text(_failedComic.title));
        await tester.pump();
        await tester.tap(find.text(_freshComic.title));
        await tester.pump();
        expect(_renderedList(tester).selected, const [_oldComic, _freshComic]);

        await _waitUntil(
          tester,
          () => find.text('已经加入下载队列').evaluate().isNotEmpty,
          reason: 'Batch download did not complete',
        );
        expect(tester.takeException(), isNull);
        expect(_renderedList(tester).selected, const [_oldComic, _freshComic]);
        expect(_downloadAction(tester).onTap, isNotNull);

        await _drainDbBarrier(tester);
        final queued = await tester.runAsync(() => downloads.downloads());
        expect(queued!.downloads.map((item) => item.id).toSet(), {
          _oldComic.id,
          _failedComic.id,
        });

        await _drainToast(tester, '已经加入下载队列');
        expect(tester.takeException(), isNull);
      } finally {
        await stopDownloadsInZone(tester);
      }
    },
  );

  testWidgets(
    'D02 pager: enqueue failure retains selection and allows explicit retry',
    (tester) async {
      await initPagerEnv(
        tester,
        prefix: 'q3_d02_pager_',
        mode: PagerControllerMode.pager,
      );
      configureOfflineDownloads();

      try {
        await mountPager(
          tester,
          onPage: (page) async => _page(page, const [_oldComic, _failedComic]),
        );

        await tester.tap(find.text('选择'));
        await tester.pump();
        await tester.tap(find.text(_failedComic.title));
        await tester.pump();
        expect(_renderedList(tester).selected, const [_failedComic]);

        await _drainDbBarrier(tester);
        await tester.runAsync(() => closeStorage());
        await tester.tap(find.text('下载'));
        await _waitUntil(
          tester,
          () => find.text('加入下载队列失败，请稍后重试').evaluate().isNotEmpty,
          reason: 'Enqueue failure toast did not appear',
        );
        expect(find.text('已经加入下载队列'), findsNothing);
        expect(_renderedList(tester).selected, const [_failedComic]);
        expect(_downloadAction(tester).onTap, isNotNull);
        await _drainToast(tester, '加入下载队列失败，请稍后重试');

        await tester.runAsync(() => initStorage(root: root!.path));
        await tester.tap(find.text('下载'));
        await _waitUntil(
          tester,
          () => find.text('已经加入下载队列').evaluate().isNotEmpty,
          reason: 'Retry enqueue did not succeed',
        );
        expect(_renderedList(tester).selected, isNull);
        await _drainDbBarrier(tester);
        final queued = await tester.runAsync(() => downloads.downloads());
        expect(queued!.downloads.map((item) => item.id).toSet(), {
          _failedComic.id,
        });
        await _drainToast(tester, '已经加入下载队列');
        expect(tester.takeException(), isNull);
      } finally {
        await stopDownloadsInZone(tester);
      }
    },
  );

  testWidgets(
    'F02 stream: pull-to-refresh preserves viewed marks on unchanged and partial updates',
    (tester) async {
      await initPagerEnv(
        tester,
        prefix: 'q3_f02_viewed_',
        mode: PagerControllerMode.stream,
        showViewed: true,
      );
      await tester.runAsync(() => history.saveViewInfo(_oldComic));

      var fetchCount = 0;
      try {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ComicPager(
                showViewedMark: true,
                prefetchConfig: const FeedPrefetchConfig(enabled: false),
                onPage: (page) async {
                  fetchCount++;
                  if (fetchCount <= 2) {
                    return _page(page, const [_oldComic, _failedComic]);
                  }
                  return _page(page, const [_oldComic, _freshComic]);
                },
              ),
            ),
          ),
        );

        await _waitUntil(
          tester,
          () =>
              find.text(_oldComic.title).evaluate().isNotEmpty &&
              find.byIcon(Icons.visibility).evaluate().length == 1,
          reason: 'Initial viewed mark did not render',
        );
        expect(_renderedList(tester).viewedMap['${_oldComic.id}'], isTrue);
        expect(_renderedList(tester).viewedMap['${_failedComic.id}'], isFalse);

        // Refresh returning the exact same first page must keep viewed mark.
        final firstRefresh = tester
            .widget<RefreshIndicator>(find.byType(RefreshIndicator))
            .onRefresh();
        await _awaitInZone(
          tester,
          firstRefresh,
          reason: 'First pull-to-refresh did not complete',
        );
        await tester.pump();
        expect(fetchCount, 2);
        expect(find.byIcon(Icons.visibility), findsOneWidget);
        expect(_renderedList(tester).viewedMap['${_oldComic.id}'], isTrue);

        // Refresh with partial replacement must keep existing viewed mark.
        final secondRefresh = tester
            .widget<RefreshIndicator>(find.byType(RefreshIndicator))
            .onRefresh();
        await _awaitInZone(
          tester,
          secondRefresh,
          reason: 'Second pull-to-refresh did not complete',
        );
        await tester.pump();
        expect(find.text(_freshComic.title), findsOneWidget);
        expect(find.byIcon(Icons.visibility), findsOneWidget);
        expect(_renderedList(tester).viewedMap['${_oldComic.id}'], isTrue);
        expect(_renderedList(tester).viewedMap['${_freshComic.id}'], isFalse);

        // Newly viewed item must also be picked up on refresh.
        await _drainDbBarrier(tester);
        await tester.runAsync(() => history.saveViewInfo(_freshComic));
        final thirdRefresh = tester
            .widget<RefreshIndicator>(find.byType(RefreshIndicator))
            .onRefresh();
        await _awaitInZone(
          tester,
          thirdRefresh,
          reason: 'Third pull-to-refresh did not complete',
        );
        await _waitUntil(
          tester,
          () => find.byIcon(Icons.visibility).evaluate().length == 2,
          reason: 'Refresh did not pick up newly viewed comic',
        );
        expect(tester.takeException(), isNull);
      } finally {
        await _unmountAndDrain(tester);
      }
    },
  );

  testWidgets(
    'F03 stream: does not duplicate page-2 fetch while awaiting viewed marks',
    (tester) async {
      await initPagerEnv(
        tester,
        prefix: 'q3_f03_stream_',
        mode: PagerControllerMode.stream,
        showViewed: true,
      );
      final page1Comics = _numberedComics(1, 20);
      final page2Comics = _numberedComics(2, 6);
      await tester.runAsync(() => history.saveViewInfo(page2Comics.first));

      final requested = <int>[];
      final page2Completer = Completer<FetchComicResult>();
      final networkPolicy = FeedNetworkPolicy.forTesting(
        loadProperty: () async => 'false',
        saveProperty: (_) async {},
        monitorNetwork: false,
      );
      final testDependencies = ComicPagerTestDependencies(
        enqueue: (_) async {},
        networkPolicy: networkPolicy,
        coverBuilder: (context, comic) => const SizedBox.shrink(),
      );

      try {
        await tester.runAsync(() async {
          await networkPolicy.ensureInitialized();
          networkPolicy.didChangeAppLifecycleState(AppLifecycleState.resumed);
          await Future<void>.delayed(Duration.zero);
        });

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ComicPager(
                showViewedMark: true,
                prefetchConfig: const FeedPrefetchConfig(enabled: true),
                testDependencies: testDependencies,
                onPage: (page) {
                  requested.add(page);
                  if (page == 1) {
                    return Future<FetchComicResult>.value(
                      _page(1, page1Comics, maxPage: 3),
                    );
                  }
                  if (page == 2) {
                    return page2Completer.future;
                  }
                  return Future<FetchComicResult>.value(
                    _page(page, _numberedComics(page, 6), maxPage: 3),
                  );
                },
              ),
            ),
          ),
        );

        await _waitUntil(
          tester,
          () => find.text(page1Comics.first.title).evaluate().isNotEmpty,
          reason: 'Stream page 1 did not load',
        );
        expect(requested, [1]);
        networkPolicy.debugSetKind(FeedNetworkKind.wifi);

        final scrollable = find.descendant(
          of: find.byType(ComicPager),
          matching: find.byType(Scrollable),
        );
        await tester.drag(scrollable, const Offset(0, -800));
        await tester.pump();
        expect(requested, [1, 2]);
        expect(find.text('加载中'), findsNothing);

        // Complete page 2 payload so background prefetch enters await hasViewLogs.
        page2Completer.complete(_page(2, page2Comics, maxPage: 3));
        await tester.pump();

        // Re-scroll inside prefetch window and reach bottom while viewed marks
        // are still pending; neither may issue a second onPage(2) request.
        await tester.drag(scrollable, const Offset(0, -150));
        await tester.pump();
        await tester.drag(scrollable, const Offset(0, -1400));
        await tester.pump();
        expect(requested.where((p) => p == 2).length, 1);

        await _waitUntil(
          tester,
          () =>
              find.text('已加载 2 / 3 页').evaluate().isNotEmpty &&
              _renderedList(tester).viewedMap['${page2Comics.first.id}'] ==
                  true,
          reason: 'Stream page 2 did not commit with viewed mark',
        );
        expect(requested.where((p) => p == 2).length, 1);
        expect(tester.takeException(), isNull);
      } finally {
        await _unmountAndDrain(tester);
        await tester.runAsync(() async {
          networkPolicy.dispose();
          await Future<void>.delayed(Duration.zero);
        });
      }
    },
  );

  testWidgets(
    'F03 pager: does not duplicate next-page fetch while awaiting viewed marks',
    (tester) async {
      await initPagerEnv(
        tester,
        prefix: 'q3_f03_pager_',
        mode: PagerControllerMode.pager,
        showViewed: true,
      );
      final page1Comics = _numberedComics(1, 20);
      final page2Comics = _numberedComics(2, 6);
      await tester.runAsync(() => history.saveViewInfo(page2Comics.first));

      final requested = <int>[];
      final page2Completer = Completer<FetchComicResult>();
      final networkPolicy = FeedNetworkPolicy.forTesting(
        loadProperty: () async => 'false',
        saveProperty: (_) async {},
        monitorNetwork: false,
      );
      final testDependencies = ComicPagerTestDependencies(
        enqueue: (_) async {},
        networkPolicy: networkPolicy,
        coverBuilder: (context, comic) => const SizedBox.shrink(),
      );

      try {
        await tester.runAsync(() async {
          await networkPolicy.ensureInitialized();
          networkPolicy.didChangeAppLifecycleState(AppLifecycleState.resumed);
          networkPolicy.debugSetKind(FeedNetworkKind.wifi);
          await Future<void>.delayed(Duration.zero);
        });

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ComicPager(
                showViewedMark: true,
                prefetchConfig: const FeedPrefetchConfig(enabled: true),
                testDependencies: testDependencies,
                onPage: (page) {
                  requested.add(page);
                  if (page == 1) {
                    return Future<FetchComicResult>.value(
                      _page(1, page1Comics, maxPage: 3),
                    );
                  }
                  if (page == 2) {
                    return page2Completer.future;
                  }
                  return Future<FetchComicResult>.value(
                    _page(page, _numberedComics(page, 6), maxPage: 3),
                  );
                },
              ),
            ),
          ),
        );

        await _waitUntil(
          tester,
          () => find.text(page1Comics.first.title).evaluate().isNotEmpty,
          reason: 'Pager page 1 did not load',
        );
        expect(requested, [1]);

        final scrollable = find.descendant(
          of: find.byType(ComicPager),
          matching: find.byType(Scrollable),
        );
        await tester.drag(scrollable, const Offset(0, -800));
        await tester.pump();
        expect(requested, [1, 2]);

        // Complete page 2 payload so background prefetch enters await hasViewLogs.
        page2Completer.complete(_page(2, page2Comics, maxPage: 3));
        await tester.pump();

        // Re-scroll and explicitly tap Next Page while viewed marks are pending.
        await tester.drag(scrollable, const Offset(0, -150));
        await tester.pump();
        await tester.tap(find.text('下一页'));
        await tester.pump();
        expect(requested.where((p) => p == 2).length, 1);

        await _waitUntil(
          tester,
          () =>
              find.text('第 2 / 3 页').evaluate().isNotEmpty &&
              find.text(page2Comics.first.title).evaluate().isNotEmpty &&
              find.byIcon(Icons.visibility).evaluate().length == 1,
          reason: 'Pager page 2 did not load with viewed mark',
        );
        expect(requested.where((p) => p == 2).length, 1);
        expect(
          _renderedList(tester).viewedMap['${page2Comics.first.id}'],
          isTrue,
        );
        expect(tester.takeException(), isNull);
      } finally {
        await _unmountAndDrain(tester);
        await tester.runAsync(() async {
          networkPolicy.dispose();
          await Future<void>.delayed(Duration.zero);
        });
      }
    },
  );

  testWidgets(
    'pager refresh: switching to next page during refresh ignores stale update and keeps refresh unlocked',
    (tester) async {
      await initPagerEnv(
        tester,
        prefix: 'q3_pager_refresh_next_',
        mode: PagerControllerMode.pager,
      );
      final controller = ComicPagerController();
      addTearDown(controller.dispose);

      final staleRefresh1 = Completer<FetchComicResult>();
      final requested = <int>[];
      var page1Calls = 0;
      var page2Calls = 0;

      await mountPager(
        tester,
        controller: controller,
        onPage: (page) {
          requested.add(page);
          if (page == 1) {
            page1Calls++;
            if (page1Calls == 1) {
              return Future<FetchComicResult>.value(
                _page(1, const [_oldComic], maxPage: 3),
              );
            }
            return staleRefresh1.future;
          }
          page2Calls++;
          return Future<FetchComicResult>.value(
            _page(
              2,
              page2Calls == 1 ? const [_failedComic] : const [_freshComic],
              maxPage: 3,
            ),
          );
        },
      );

      expect(find.text('第 1 / 3 页'), findsOneWidget);
      expect(_renderedList(tester).data, const [_oldComic]);

      final refreshingPage1 = tester
          .widget<RefreshIndicator>(find.byType(RefreshIndicator))
          .onRefresh();
      await tester.pump();
      expect(requested, [1, 1]);

      // Switch to page 2 while page 1 pull-to-refresh is still in flight.
      await tester.tap(find.text('下一页'));
      await tester.pumpAndSettle();
      expect(find.text('第 2 / 3 页'), findsOneWidget);
      expect(_renderedList(tester).data, const [_failedComic]);

      // Late stale refresh response for page 1 must not overwrite page 2.
      staleRefresh1.complete(_page(1, const [_revivedComic], maxPage: 3));
      await tester.pumpAndSettle();
      await refreshingPage1;
      expect(find.text('第 2 / 3 页'), findsOneWidget);
      expect(_renderedList(tester).data, const [_failedComic]);

      // Refresh lock must be clear so position capture and page-2 refresh work.
      expect(controller.captureCurrentPosition()?.page, 2);
      final refreshingPage2 = tester
          .widget<RefreshIndicator>(find.byType(RefreshIndicator))
          .onRefresh();
      await tester.pumpAndSettle();
      await refreshingPage2;
      expect(find.text('第 2 / 3 页'), findsOneWidget);
      expect(_renderedList(tester).data, const [_freshComic]);
      expect(requested, [1, 1, 2, 2]);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'pager refresh: prev-page error retry and jump during refresh ignore stale responses',
    (tester) async {
      await initPagerEnv(
        tester,
        prefix: 'q3_pager_refresh_jump_',
        mode: PagerControllerMode.pager,
      );
      final staleRefresh2 = Completer<FetchComicResult>();
      final staleRefresh1 = Completer<FetchComicResult>();
      final requested = <int>[];
      var page1Calls = 0;
      var page2Calls = 0;
      var page3Calls = 0;

      await mountPager(
        tester,
        onPage: (page) {
          requested.add(page);
          if (page == 1) {
            page1Calls++;
            if (page1Calls == 1) {
              return Future<FetchComicResult>.value(
                _page(1, const [_oldComic], maxPage: 3),
              );
            }
            if (page1Calls == 2) {
              return Future<FetchComicResult>.error(
                const SocketException('Temporary page 1 failure'),
              );
            }
            if (page1Calls == 3) {
              return Future<FetchComicResult>.value(
                _page(1, const [_oldComic], maxPage: 3),
              );
            }
            return staleRefresh1.future;
          }
          if (page == 2) {
            page2Calls++;
            if (page2Calls == 1) {
              return Future<FetchComicResult>.value(
                _page(2, const [_failedComic], maxPage: 3),
              );
            }
            return staleRefresh2.future;
          }
          page3Calls++;
          return Future<FetchComicResult>.value(
            _page(
              3,
              page3Calls == 1 ? const [_freshComic] : const [_revivedComic],
              maxPage: 3,
            ),
          );
        },
      );

      await tester.tap(find.text('下一页'));
      await tester.pumpAndSettle();
      expect(find.text('第 2 / 3 页'), findsOneWidget);

      // Start pull-to-refresh on page 2, then switch back to page 1 (which fails).
      final refreshingPage2 = tester
          .widget<RefreshIndicator>(find.byType(RefreshIndicator))
          .onRefresh();
      await tester.pump();
      await tester.tap(find.text('上一页'));
      await tester.pump();
      await tester.pump();
      expect(find.byType(ContentError), findsOneWidget);

      // Late stale refresh failure must be dropped silently.
      staleRefresh2.completeError(const SocketException('Stale refresh error'));
      await tester.pump();
      await refreshingPage2;
      expect(find.byType(ContentError), findsOneWidget);

      // Retry from ContentError must work (not blocked by stuck _refreshing).
      await tester.tap(find.text('(点击刷新)'));
      await tester.pumpAndSettle();
      expect(find.byType(ContentError), findsNothing);
      expect(find.text('第 1 / 3 页'), findsOneWidget);

      // Start pull-to-refresh on page 1, then jump to page 3 via page dialog.
      final refreshingPage1 = tester
          .widget<RefreshIndicator>(find.byType(RefreshIndicator))
          .onRefresh();
      await tester.pump();
      await tester.tap(find.text('第 1 / 3 页'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '3');
      await tester.tap(find.text('确定'));
      await tester.pumpAndSettle();
      expect(find.text('第 3 / 3 页'), findsOneWidget);
      expect(_renderedList(tester).data, const [_freshComic]);

      staleRefresh1.complete(_page(1, const [_oldComic], maxPage: 3));
      await tester.pumpAndSettle();
      await refreshingPage1;
      expect(find.text('第 3 / 3 页'), findsOneWidget);
      expect(_renderedList(tester).data, const [_freshComic]);

      // Subsequent pull-to-refresh on page 3 must succeed.
      final refreshingPage3 = tester
          .widget<RefreshIndicator>(find.byType(RefreshIndicator))
          .onRefresh();
      await tester.pumpAndSettle();
      await refreshingPage3;
      expect(_renderedList(tester).data, const [_revivedComic]);
      expect(requested, [1, 2, 2, 1, 1, 1, 3, 3]);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'stream refresh: confirming open jump dialog during refresh resets refreshing and drops stale response',
    (tester) async {
      await initPagerEnv(
        tester,
        prefix: 'q3_stream_refresh_jump_',
        mode: PagerControllerMode.stream,
      );
      final staleRefresh = Completer<FetchComicResult>();
      final requested = <int>[];
      var page1Calls = 0;

      await mountPager(
        tester,
        onPage: (page) {
          requested.add(page);
          if (page == 1) {
            page1Calls++;
            if (page1Calls == 1) {
              return Future<FetchComicResult>.value(
                _page(1, const [_oldComic], maxPage: 3),
              );
            }
            if (page1Calls == 2) {
              return staleRefresh.future;
            }
            return Future<FetchComicResult>.value(
              _page(1, const [_freshComic], maxPage: 3),
            );
          }
          return Future<FetchComicResult>.value(
            _page(page, const [_failedComic], maxPage: 3),
          );
        },
      );

      expect(find.text('已加载 1 / 3 页'), findsOneWidget);

      // Open jump dialog before refresh begins, then confirm during refresh.
      await tester.tap(find.text('已加载 1 / 3 页'));
      await tester.pumpAndSettle();
      final refreshing = tester
          .widget<RefreshIndicator>(find.byType(RefreshIndicator))
          .onRefresh();
      await tester.pump();
      expect(requested, [1, 1]);

      await tester.enterText(find.byType(TextField), '2');
      await tester.tap(find.text('确定'));
      await tester.pumpAndSettle();
      expect(find.text('已加载 2 / 3 页'), findsOneWidget);
      expect(_renderedList(tester).data, const [_failedComic]);

      staleRefresh.complete(_page(1, const [_revivedComic], maxPage: 3));
      await tester.pumpAndSettle();
      await refreshing;
      expect(find.text('已加载 2 / 3 页'), findsOneWidget);
      expect(_renderedList(tester).data, const [_failedComic]);

      final laterRefresh = tester
          .widget<RefreshIndicator>(find.byType(RefreshIndicator))
          .onRefresh();
      await tester.pumpAndSettle();
      await laterRefresh;
      expect(find.text('已加载 1 / 3 页'), findsOneWidget);
      expect(_renderedList(tester).data, const [_freshComic]);
      expect(requested, [1, 1, 2, 1]);
      expect(tester.takeException(), isNull);
    },
  );
}
