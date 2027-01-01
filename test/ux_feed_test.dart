import 'dart:async';
import 'dart:convert' show utf8;
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/favorite_membership.dart' as fm;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/commons.dart' show routeObserver;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/download_thread_count.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/configs/login_state.dart' as login_state;
import 'package:wnacg/configs/pager_column_number.dart';
import 'package:wnacg/configs/pager_controller_mode.dart';
import 'package:wnacg/configs/pager_view_mode.dart';
import 'package:wnacg/configs/show_viewed_mark.dart';
import 'package:wnacg/configs/themes.dart';
import 'package:wnacg/configs/versions.dart';
import 'package:wnacg/screens/browser_screen.dart';
import 'package:wnacg/screens/components/comic_list.dart';
import 'package:wnacg/screens/components/comic_pager.dart';
import 'package:wnacg/screens/components/skeleton_loader.dart';
import 'package:wnacg/screens/components/images.dart';
import 'package:wnacg/screens/favourite_screen.dart';

const String _testHost = 'https://www.wnacg.buzz';

http.Response _utf8Html(String body, {int statusCode = 200}) {
  return http.Response.bytes(
    utf8.encode(body),
    statusCode,
    headers: const <String, String>{'content-type': 'text/html; charset=utf-8'},
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final tempDirs = <Directory>[];
  HttpOverrides? previousHttpOverrides;

  Future<void> initEnv(
    WidgetTester tester,
    String suffix, {
    PagerControllerMode controllerMode = PagerControllerMode.stream,
    PagerViewMode viewMode = PagerViewMode.info,
    int columns = 3,
  }) async {
    final dir = await tester.runAsync(
      () => Directory.systemTemp.createTemp('wnacg_ux_feed_$suffix'),
    );
    if (dir == null) {
      fail('Failed to create temp directory');
    }
    tempDirs.add(dir);
    await tester.runAsync(() async {
      await initStorage(root: dir.path);
      await writeProperty('host', _testHost);
      await writeProperty('pager_controller_mode', controllerMode.toString());
      await writeProperty('pager_view_mode', viewMode.toString());
      await writeProperty('pager_column_number', '$columns');
      await writeProperty('show_viewed_mark', 'false');
      await host_config.initHost();
      await initTheme();
      await initVersion();
      await initPagerControllerMode();
      await initPagerViewMode();
      await initPagerColumnCount();
      await initShowViewedMark();
      await initDownloadThreadCount();
      await initContentConvert();
    });
    clearResolvedImageMemoryCache();
    PaintingBinding.instance.imageCache.clear();
  }

  Future<void> pumpUntil(
    WidgetTester tester,
    bool Function() predicate, {
    Duration timeout = const Duration(seconds: 8),
  }) async {
    final sw = Stopwatch()..start();
    while (sw.elapsed < timeout) {
      await tester.pump();
      if (predicate()) return;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump(const Duration(milliseconds: 20));
      if (predicate()) return;
    }
    fail('Condition not satisfied within ${timeout.inMilliseconds}ms');
  }

  Future<void> unmountAndDrain(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await tester.pump(const Duration(seconds: 5));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(seconds: 1));
  }

  setUp(() {
    previousHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = _RejectHttpOverrides();
    cache.resetImageCacheForTest();
    cache.configureImageCacheForTest(
      httpClientFactory: () =>
          throw const SocketException('Offline image cache in ux_feed_test'),
    );
    login_state.resetLoginStateForTest();
    account.resetAccountServiceForTest();
    fm.resetFavoriteMembershipForTest();
    resetContentConvertForTest();
    clearResolvedImageMemoryCache();
    PaintingBinding.instance.imageCache.clear();
  });

  tearDown(() async {
    cache.resetImageCacheForTest();
    site.setSiteHttpClient(null);
    site.closeSiteHttpClient();
    login_state.resetLoginStateForTest();
    account.resetAccountServiceForTest();
    fm.resetFavoriteMembershipForTest();
    resetContentConvertForTest();
    clearResolvedImageMemoryCache();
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

  group('Stream loading / empty / error / pull-to-refresh states', () {
    testWidgets(
      'distinguishes loading, truly empty, and error states; pull-to-refresh preserves existing data on failure and avoids duplicate requests',
      (tester) async {
        await initEnv(tester, 'stream_states_');

        final firstLoadCompleter = Completer<FetchComicResult>();
        var callCount = 0;
        var mode = 'empty'; // 'empty' | 'ok' | 'fail' | 'updated'
        Completer<FetchComicResult>? refreshGate;

        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [routeObserver],
            home: Scaffold(
              body: ComicPager(
                showViewedMark: false,
                emptyTitle: '暂无漫画',
                onPage: (page) {
                  callCount++;
                  if (callCount == 1) {
                    return firstLoadCompleter.future;
                  }
                  if (refreshGate != null) {
                    final gate = refreshGate!;
                    refreshGate = null;
                    return gate.future;
                  }
                  if (mode == 'fail') {
                    return Future<FetchComicResult>.error(
                      const SocketException('Simulated offline refresh'),
                    );
                  }
                  if (mode == 'ok') {
                    return Future<FetchComicResult>.value(
                      const FetchComicResult(
                        comics: [
                          ComicSimple(
                            id: 101,
                            cover: '',
                            title: '初始作品-A',
                            favouriteId: 0,
                          ),
                          ComicSimple(
                            id: 102,
                            cover: '',
                            title: '初始作品-B',
                            favouriteId: 0,
                          ),
                        ],
                        currentPage: 1,
                        maxPage: 1,
                      ),
                    );
                  }
                  return Future<FetchComicResult>.value(
                    const FetchComicResult(
                      comics: [
                        ComicSimple(
                          id: 201,
                          cover: '',
                          title: '刷新后新作品',
                          favouriteId: 0,
                        ),
                      ],
                      currentPage: 1,
                      maxPage: 1,
                    ),
                  );
                },
              ),
            ),
          ),
        );

        // 1) Initial unloaded state shows ComicFeedSkeleton, NOT empty state.
        await tester.pump();
        expect(find.byType(ComicFeedSkeleton), findsOneWidget);
        expect(find.byKey(comicPagerEmptyKey), findsNothing);

        // 2) Resolve empty -> shows clear empty state + refresh CTA.
        firstLoadCompleter.complete(
          const FetchComicResult(comics: [], currentPage: 1, maxPage: 1),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(comicPagerEmptyKey), findsOneWidget);
        expect(find.text('暂无漫画'), findsOneWidget);
        expect(find.text('点击刷新'), findsOneWidget);

        // 3) Tap refresh -> loads data.
        mode = 'ok';
        await tester.tap(find.text('点击刷新'));
        await tester.pumpAndSettle();
        expect(find.text('初始作品-A'), findsOneWidget);
        expect(find.text('初始作品-B'), findsOneWidget);
        expect(find.byKey(comicPagerEmptyKey), findsNothing);

        // 4) Pull-to-refresh FAILS -> existing content is strictly preserved!
        mode = 'fail';
        final callsBeforeFailRefresh = callCount;
        await tester.fling(find.text('初始作品-A'), const Offset(0, 400), 1000);
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        await tester.pump(const Duration(seconds: 5));
        expect(callCount, callsBeforeFailRefresh + 1);
        expect(find.text('初始作品-A'), findsOneWidget);
        expect(find.text('初始作品-B'), findsOneWidget);

        // 5) Pull-to-refresh SUCCEEDS without duplicate in-flight calls.
        final gate = Completer<FetchComicResult>();
        refreshGate = gate;
        final callsBeforeOkRefresh = callCount;
        await tester.fling(find.text('初始作品-A'), const Offset(0, 400), 1000);
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        expect(callCount, callsBeforeOkRefresh + 1);
        // Existing items remain visible while refresh is in flight (no blank jump).
        expect(find.text('初始作品-A'), findsOneWidget);

        gate.complete(
          const FetchComicResult(
            comics: [
              ComicSimple(id: 201, cover: '', title: '刷新后新作品', favouriteId: 0),
            ],
            currentPage: 1,
            maxPage: 1,
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('刷新后新作品'), findsOneWidget);
        expect(find.text('初始作品-A'), findsNothing);
        expect(callCount, callsBeforeOkRefresh + 1);

        await unmountAndDrain(tester);
      },
    );

    testWidgets(
      'stream initial failure renders clear centered retry view and recovers on tap',
      (tester) async {
        await initEnv(tester, 'stream_init_err_');
        var attempts = 0;

        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [routeObserver],
            home: Scaffold(
              body: ComicPager(
                showViewedMark: false,
                onPage: (page) async {
                  attempts++;
                  if (attempts == 1) {
                    throw const SocketException('Offline');
                  }
                  return const FetchComicResult(
                    comics: [
                      ComicSimple(
                        id: 301,
                        cover: '',
                        title: '恢复后漫画',
                        favouriteId: 0,
                      ),
                    ],
                    currentPage: 1,
                    maxPage: 1,
                  );
                },
              ),
            ),
          ),
        );

        await tester.pumpAndSettle();
        expect(find.byKey(comicPagerRetryKey), findsOneWidget);
        expect(find.text('连接不上啦, 请检查网络'), findsOneWidget);
        expect(find.text('(点击重试)'), findsOneWidget);

        await tester.tap(find.byKey(comicPagerRetryKey));
        await tester.pumpAndSettle();
        expect(find.text('恢复后漫画'), findsOneWidget);
        expect(attempts, 2);

        await unmountAndDrain(tester);
      },
    );
  });

  group('Bookshelf & History immediate delete, partial failure & pagination', () {
    testWidgets(
      'FavouriteScreen single delete & batch delete remove succeeded items immediately, keep failed items, backfill emptied page, and show empty state cleanly',
      (tester) async {
        await initEnv(tester, 'fav_delete_');

        final serverItems = <ComicSimple>[
          const ComicSimple(id: 1, cover: '', title: '书架本-1', favouriteId: 101),
          const ComicSimple(id: 2, cover: '', title: '书架本-2', favouriteId: 102),
          const ComicSimple(id: 3, cover: '', title: '书架本-3', favouriteId: 103),
          const ComicSimple(id: 4, cover: '', title: '书架本-4', favouriteId: 104),
        ];
        final failDeleteFavIds = <int>{102};
        final deletedFavCalls = <int>[];
        var favListCalls = 0;

        final store = _MemorySessionStore();
        await store.writeCookie(_testHost, 'MPIC_AUTH=tok_fav_ux');
        final service = account.AccountService(
          store: store,
          client: MockClient((request) async {
            if (request.url.path == '/users-login.html' ||
                request.url.path == '/users.html') {
              return _utf8Html(
                '<html><body><p class="nikename_p">Reader</p>'
                '<a href="/users-users_fav.html">我的收藏</a>'
                '<a href="/?ctl=users&amp;act=logout">退出登錄</a></body></html>',
              );
            }
            if (request.url.path.startsWith('/users-fav_del-aid-')) {
              final m = RegExp(r'aid-(\d+)').firstMatch(request.url.path);
              final favId = int.parse(m!.group(1)!);
              deletedFavCalls.add(favId);
              if (failDeleteFavIds.contains(favId)) {
                return _utf8Html('error', statusCode: 500);
              }
              serverItems.removeWhere((e) => e.favouriteId == favId);
              return _utf8Html(
                '<!doctype html><html><body>'
                '<div class="user_name">Reader</div>'
                '<a href="/users-logout.html">退出登錄</a>'
                '<p>刪除成功</p>'
                '<div class="fav_list"></div>'
                '</body></html>',
              );
            }
            if (request.url.path.startsWith('/users-users_fav')) {
              favListCalls++;
              final pageMatch = RegExp(
                r'page-(\d+)',
              ).firstMatch(request.url.path);
              final page = pageMatch != null
                  ? int.parse(pageMatch.group(1)!)
                  : 1;
              const pageSize = 2;
              final maxPage = serverItems.isEmpty
                  ? 1
                  : ((serverItems.length + pageSize - 1) ~/ pageSize);
              final start = (page - 1) * pageSize;
              final slice = start < serverItems.length
                  ? serverItems.sublist(
                      start,
                      (start + pageSize).clamp(0, serverItems.length),
                    )
                  : const <ComicSimple>[];
              return _utf8Html(
                _favPageHtml(slice, currentPage: page, maxPage: maxPage),
              );
            }
            return _utf8Html('not found', statusCode: 404);
          }),
        );
        account.configureAccountServiceForTest(service);
        await tester.runAsync(() => login_state.initLogin());

        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [routeObserver],
            home: const FavouriteScreen(inMainTab: true),
          ),
        );

        await pumpUntil(tester, () => find.text('书架本-1').evaluate().isNotEmpty);
        expect(find.text('书架本-2'), findsOneWidget);
        expect(find.text('已加载 1 / 2 页'), findsOneWidget);

        // 1) Single delete item 1 via direct long-press selection -> confirm -> immediately removed WITHOUT page refresh!
        final listCallsBeforeSingle = favListCalls;
        await tester.longPress(find.text('书架本-1'));
        await tester.pumpAndSettle();
        expect(find.text('已选 1'), findsOneWidget);
        await tester.tap(find.text('移除收藏'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('确定'));
        await pumpUntil(tester, () => find.text('书架本-1').evaluate().isEmpty);
        expect(deletedFavCalls, equals(<int>[101]));
        expect(favListCalls, listCallsBeforeSingle); // No unnecessary refetch!
        expect(find.text('书架本-2'), findsOneWidget);

        // 2) Batch delete with failure on 102 -> item 102 is RETAINED!
        await tester.tap(find.text('选择'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('全选'));
        await tester.pumpAndSettle();
        expect(find.text('已选 1'), findsOneWidget);
        await tester.tap(find.text('移除收藏'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('确定'));
        await tester.pumpAndSettle();
        expect(deletedFavCalls, equals(<int>[101, 102]));
        expect(find.text('书架本-2'), findsOneWidget); // Failed item retained!

        // 3) Allow 102 to succeed -> page 1 becomes empty while maxPage=2 -> auto-backfills page 2 items (3 & 4)!
        failDeleteFavIds.clear();
        await tester.tap(find.text('移除收藏'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('确定'));
        await pumpUntil(
          tester,
          () =>
              find.text('书架本-2').evaluate().isEmpty &&
              find.text('书架本-3').evaluate().isNotEmpty,
        );
        expect(find.text('书架本-4'), findsOneWidget);

        // 4) Batch delete ALL remaining items (3 & 4, now maxPage=1) -> shows empty state with ZERO extra list requests!
        final listCallsBeforeEmpty = favListCalls;
        await tester.tap(find.text('选择'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('全选'));
        await tester.pumpAndSettle();
        expect(find.text('已选 2'), findsOneWidget);
        await tester.tap(find.text('移除收藏'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('确定'));
        await pumpUntil(
          tester,
          () => find.byKey(comicPagerEmptyKey).evaluate().isNotEmpty,
        );
        expect(find.text('暂无收藏'), findsOneWidget);
        expect(favListCalls, listCallsBeforeEmpty);

        await unmountAndDrain(tester);
      },
    );

    testWidgets(
      'History pager supports immediate single & batch delete in place without resetting pager',
      (tester) async {
        await initEnv(tester, 'history_delete_');
        await tester.runAsync(() async {
          await methods.saveViewInfo(
            const ComicSimple(
              id: 501,
              cover: '',
              title: '历史本-1',
              favouriteId: 0,
            ),
          );
          await methods.saveViewInfo(
            const ComicSimple(
              id: 502,
              cover: '',
              title: '历史本-2',
              favouriteId: 0,
            ),
          );
          await methods.saveViewInfo(
            const ComicSimple(
              id: 503,
              cover: '',
              title: '历史本-3',
              favouriteId: 0,
            ),
          );
        });

        var pageLoadCalls = 0;
        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [routeObserver],
            home: Scaffold(
              body: ComicPager(
                showViewedMark: false,
                emptyTitle: '暂无历史记录',
                onPage: (page) {
                  pageLoadCalls++;
                  return methods.fetchHistory(page);
                },
                menus: [PagerMenu(name: '删除此条历史记录', callback: (_) {})],
              ),
            ),
          ),
        );

        await pumpUntil(tester, () => find.text('历史本-1').evaluate().isNotEmpty);
        expect(pageLoadCalls, 1);

        // Single delete removes immediately in-place without triggering a full page reload.
        await tester.longPress(find.text('历史本-1'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('删除此条历史记录'));
        await pumpUntil(tester, () => find.text('历史本-1').evaluate().isEmpty);
        expect(pageLoadCalls, 1);
        expect(find.text('历史本-2'), findsOneWidget);

        // Batch delete remaining items -> immediately shows empty state.
        await tester.tap(find.text('选择'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('全选'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('删除'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('确定'));
        await pumpUntil(
          tester,
          () => find.byKey(comicPagerEmptyKey).evaluate().isNotEmpty,
        );
        expect(find.text('暂无历史记录'), findsOneWidget);
        expect(pageLoadCalls, 1);

        await unmountAndDrain(tester);
      },
    );

    testWidgets(
      'Pager mode pull-to-refresh preserves content on failure and emptying last page steps back cleanly',
      (tester) async {
        await initEnv(
          tester,
          'pager_delete_last_',
          controllerMode: PagerControllerMode.pager,
          viewMode: PagerViewMode.info,
        );

        var failRefresh = false;
        final pages = <int, List<ComicSimple>>{
          1: [
            const ComicSimple(
              id: 11,
              cover: '',
              title: '页1-作品',
              favouriteId: 11,
            ),
          ],
          2: [
            const ComicSimple(
              id: 21,
              cover: '',
              title: '页2-末页作品',
              favouriteId: 21,
            ),
          ],
        };

        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [routeObserver],
            home: Scaffold(
              body: ComicPager(
                showViewedMark: false,
                onPage: (page) async {
                  if (failRefresh) {
                    throw const SocketException('Refresh failed');
                  }
                  final maxPage = pages[2]!.isEmpty ? 1 : 2;
                  return FetchComicResult(
                    comics: List<ComicSimple>.from(pages[page] ?? const []),
                    currentPage: page,
                    maxPage: maxPage,
                  );
                },
                onDeleteItems: (items) async {
                  for (final item in items) {
                    pages[1]!.removeWhere((e) => e.id == item.id);
                    pages[2]!.removeWhere((e) => e.id == item.id);
                  }
                  return ComicDeleteResult(removed: items);
                },
              ),
            ),
          ),
        );

        await tester.pumpAndSettle();
        expect(find.text('第 1 / 2 页'), findsOneWidget);
        expect(find.text('页1-作品'), findsOneWidget);

        // Pull-to-refresh failure keeps existing page 1 item visible.
        failRefresh = true;
        await tester.fling(find.text('页1-作品'), const Offset(0, 400), 1000);
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        expect(find.text('页1-作品'), findsOneWidget);
        failRefresh = false;

        // Go to last page (page 2) and delete its only item -> steps back to page 1!
        await tester.tap(find.text('下一页'));
        await tester.pumpAndSettle();
        expect(find.text('第 2 / 2 页'), findsOneWidget);
        expect(find.text('页2-末页作品'), findsOneWidget);

        await tester.tap(find.text('选择'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('全选'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('删除'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('确定'));
        await pumpUntil(tester, () => find.text('页1-作品').evaluate().isNotEmpty);
        expect(find.text('第 1 / 1 页'), findsOneWidget);

        await unmountAndDrain(tester);
      },
    );
  });

  group('BrowserScreen tag action & selection bar touch target / 320dp layout', () {
    testWidgets(
      'BrowserScreen hides no-op category picker on tag pages and selection bar keeps >=44dp targets without 320dp overflow',
      (tester) async {
        await initEnv(tester, 'browser_tag_320_');
        site.setSiteHttpClient(
          MockClient((request) async {
            return _utf8Html('''
<!doctype html><html><body>
  <div class="gallary_wrap"><ul class="cc">
    <li class="li gallary_item">
      <div class="pic_box"><a href="/photos-index-aid-901.html" title="标签作品"><img src="//t4.wnimg2.cfd/data/t/9/cover.webp" /></a></div>
      <div class="info"><div class="title"><a href="/photos-index-aid-901.html">标签作品</a></div></div>
    </li>
  </ul></div>
  <div class="f_left paginator"><span class="thispage">1</span></div>
</body></html>
''');
          }),
        );

        tester.view.physicalSize = const Size(320, 568);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [routeObserver],
            home: const BrowserScreen(tag: '测试标签'),
          ),
        );
        await pumpUntil(tester, () => find.text('标签作品').evaluate().isNotEmpty);
        // Tag page must not show the no-op category picker icon.
        expect(find.byIcon(Icons.category), findsNothing);
        expect(tester.takeException(), isNull);

        // Selection bar button has >= 44dp touch target and no overflow on 320dp.
        final selectFinder = find.ancestor(
          of: find.text('选择'),
          matching: find.byType(InkWell),
        );
        final selectSize = tester.getSize(selectFinder.first);
        expect(selectSize.height, greaterThanOrEqualTo(44));
        expect(selectSize.width, greaterThanOrEqualTo(44));

        await tester.tap(find.text('选择'));
        await tester.pumpAndSettle();
        expect(find.text('全选'), findsOneWidget);
        expect(find.text('取消'), findsOneWidget);
        expect(tester.takeException(), isNull);

        await unmountAndDrain(tester);
      },
    );
  });
}

String _favPageHtml(
  List<ComicSimple> items, {
  required int currentPage,
  required int maxPage,
}) {
  final rows = StringBuffer();
  for (final item in items) {
    rows.writeln('''
<li class="gallary_item">
  <a href="/photos-index-aid-${item.id}.html" title="${item.title}">
    <img src="//t4.wnimg2.cfd/data/t/${item.id}/cover.webp" />
  </a>
  <a href="/users-fav_del-aid-${item.favouriteId}.html">删除</a>
</li>
''');
  }
  final pages = StringBuffer();
  for (var p = 1; p <= maxPage; p++) {
    if (p == currentPage) {
      pages.write('<span class="thispage">$p</span>');
    } else {
      pages.write('<a href="/users-users_fav-page-$p.html">$p</a>');
    }
  }
  return '''
<!doctype html><html><body>
  <div class="user_name">Reader</div>
  <a href="/users-logout.html">退出登錄</a>
  <div class="fav_sidebar"><a href="/users-users_fav.html">全部</a></div>
  <ul class="fav_list">$rows</ul>
  <div class="paginator">$pages</div>
</body></html>
''';
}

class _MemorySessionStore implements account.SessionStore {
  final Map<String, String> _entries = <String, String>{};

  @override
  Future<String?> readCookie(String origin) async {
    return _entries[account.normalizeHttpsOrigin(origin)];
  }

  @override
  Future<void> writeCookie(String origin, String cookieHeader) async {
    _entries[account.normalizeHttpsOrigin(origin)] = account
        .sanitizeCookieHeader(cookieHeader);
  }

  @override
  Future<void> deleteCookie(String origin) async {
    _entries.remove(account.normalizeHttpsOrigin(origin));
  }
}

class _RejectHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw const SocketException('Direct network calls disabled in test');
  }
}
