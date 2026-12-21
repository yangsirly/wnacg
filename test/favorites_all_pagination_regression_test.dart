import 'dart:async';
import 'dart:convert' show utf8;
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/downloads.dart' as downloads;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/download_thread_count.dart';
import 'package:wnacg/configs/feed_network.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/configs/login_state.dart' as login_state;
import 'package:wnacg/configs/pager_column_number.dart';
import 'package:wnacg/configs/pager_controller_mode.dart';
import 'package:wnacg/configs/pager_view_mode.dart';
import 'package:wnacg/configs/show_viewed_mark.dart';
import 'package:wnacg/configs/themes.dart';
import 'package:wnacg/configs/versions.dart';
import 'package:wnacg/screens/components/comic_pager.dart'
    show comicPagerLoadMoreKey;
import 'package:wnacg/screens/favourite_screen.dart';

const String _origin = 'https://www.wnacg.buzz';

class _RejectHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw const SocketException('Offline test forbids real network access');
  }
}

class _MemorySessionStore implements account.SessionStore {
  final Map<String, String> entries = <String, String>{};

  @override
  Future<String?> readCookie(String origin) async =>
      entries[account.normalizeHttpsOrigin(origin)];

  @override
  Future<void> writeCookie(String origin, String cookieHeader) async {
    entries[account.normalizeHttpsOrigin(origin)] = account
        .sanitizeCookieHeader(cookieHeader);
  }

  @override
  Future<void> deleteCookie(String origin) async {
    entries.remove(account.normalizeHttpsOrigin(origin));
  }
}

http.Response _utf8Html(
  String body, {
  int statusCode = 200,
  Map<String, String> headers = const <String, String>{},
}) {
  return http.Response.bytes(
    utf8.encode(body),
    statusCode,
    headers: <String, String>{
      'content-type': 'text/html; charset=utf-8',
      ...headers,
    },
  );
}

String _favPageHtml({
  required int comicId,
  required String title,
  required String paginatorHtml,
  String foldersHtml = '',
}) {
  return '''
<!doctype html>
<html>
  <body>
    <div class="user_name">AliceTester</div>
    <a href="/users-logout.html">退出</a>
    <div class="fav_sidebar">
      <a href="/users-users_fav.html">全部</a>
      $foldersHtml
    </div>
    <ul class="fav_list">
      <li class="gallary_item">
        <a href="/photos-index-aid-$comicId.html" title="$title">$title</a>
        <a href="/users-fav_del-aid-${9000 + comicId}.html">删除</a>
      </li>
    </ul>
    <div class="paginator">$paginatorHtml</div>
  </body>
</html>
''';
}

Future<account.AccountService> _authedService(
  Future<http.Response> Function(http.Request request) handler,
) async {
  final store = _MemorySessionStore();
  await store.writeCookie(_origin, 'MPIC_AUTH=synth_tok_all');
  return account.AccountService(
    store: store,
    client: MockClient((request) async {
      if (request.url.path == '/users-login.html') {
        return _utf8Html(
          '',
          statusCode: 302,
          headers: const <String, String>{'location': '/users-users_fav.html'},
        );
      }
      return handler(request);
    }),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AccountService partitionId=0 pagination normalization', () {
    test(
      'all favorites parses maxPage > 1 and loads page 2 for -c-0-page-2 links',
      () async {
        final requested = <String>[];
        final service = await _authedService((request) async {
          requested.add(request.url.toString());
          if (request.url.path == '/users-users_fav.html') {
            return _utf8Html(
              _favPageHtml(
                comicId: 1001,
                title: 'All Page 1',
                paginatorHtml:
                    '<span class="thispage">1</span>'
                    '<a href="/users-users_fav-c-0-page-2.html">2</a>',
              ),
            );
          }
          if (request.url.path == '/users-users_fav-c-0-page-2.html') {
            return _utf8Html(
              _favPageHtml(
                comicId: 1002,
                title: 'All Page 2',
                paginatorHtml:
                    '<a href="/users-users_fav-c-0-page-1.html">1</a>'
                    '<span class="thispage">2</span>',
              ),
            );
          }
          return _utf8Html('not found', statusCode: 404);
        });

        final p1 = await service.favoriteList(
          host: _origin,
          partitionId: 0,
          page: 1,
        );
        expect(p1.maxPage, 2);
        expect(p1.comics.map((c) => c.id), <int>[1001]);

        final p2 = await service.favoriteList(
          host: _origin,
          partitionId: 0,
          page: 2,
        );
        expect(p2.currentPage, 2);
        expect(p2.maxPage, 2);
        expect(p2.comics.map((c) => c.id), <int>[1002]);
        expect(
          requested,
          contains('$_origin/users-users_fav-c-0-page-2.html'),
        );
      },
    );

    test(
      'all favorites accepts query c=0/favc_id=0 pagination links on base page',
      () async {
        final service = await _authedService((request) async {
          if (request.url.path == '/users-users_fav.html') {
            final page = request.url.queryParameters['page'];
            if (page == '2') {
              return _utf8Html(
                _favPageHtml(
                  comicId: 2002,
                  title: 'Query Page 2',
                  paginatorHtml:
                      '<a href="/users-users_fav.html?favc_id=0&amp;page=1">1</a>',
                ),
              );
            }
            return _utf8Html(
              _favPageHtml(
                comicId: 2001,
                title: 'Query Page 1',
                paginatorHtml:
                    '<a href="/users-users_fav.html?favc_id=0&amp;page=2">2</a>',
              ),
            );
          }
          return _utf8Html('not found', statusCode: 404);
        });

        final p1 = await service.favoriteList(
          host: _origin,
          partitionId: 0,
          page: 1,
        );
        expect(p1.maxPage, 2);

        final p2 = await service.favoriteList(
          host: _origin,
          partitionId: 0,
          page: 2,
        );
        expect(p2.currentPage, 2);
        expect(p2.comics.map((c) => c.id), <int>[2002]);
      },
    );

    test(
      'non-zero folders, filters, and mixed c=0&c=99 links remain rejected',
      () async {
        final requested = <String>[];
        final service = await _authedService((request) async {
          requested.add(request.url.toString());
          if (request.url.path == '/users-users_fav.html') {
            return _utf8Html(
              _favPageHtml(
                comicId: 3001,
                title: 'Trap Page 1',
                paginatorHtml:
                    '<a href="/users-users_fav-c-99-page-2.html">2</a>'
                    '<a href="/users-users_fav.html?filter=x&amp;page=2">2</a>'
                    '<a href="/users-users_fav.html?c=0&amp;c=99&amp;page=2">2</a>',
              ),
            );
          }
          return _utf8Html('not found', statusCode: 404);
        });

        final p1 = await service.favoriteList(
          host: _origin,
          partitionId: 0,
          page: 1,
        );
        expect(p1.maxPage, 1);

        final p2 = await service.favoriteList(
          host: _origin,
          partitionId: 0,
          page: 2,
        );
        expect(p2.comics, isEmpty);
        expect(p2.maxPage, 1);
        expect(
          requested.every((u) => !u.contains('page-2') && !u.contains('page=2')),
          isTrue,
        );
      },
    );

    test(
      'favoritePageReader reads page 1 and page 2 for partitionId=0 with -c-0 links',
      () async {
        final service = await _authedService((request) async {
          if (request.url.path == '/users-users_fav.html') {
            return _utf8Html(
              _favPageHtml(
                comicId: 4001,
                title: 'Reader Page 1',
                paginatorHtml:
                    '<a href="/users-users_fav-c-0-page-2.html">2</a>',
              ),
            );
          }
          if (request.url.path == '/users-users_fav-c-0-page-2.html') {
            return _utf8Html(
              _favPageHtml(
                comicId: 4002,
                title: 'Reader Page 2',
                paginatorHtml:
                    '<a href="/users-users_fav-c-0-page-1.html">1</a>',
              ),
            );
          }
          return _utf8Html('not found', statusCode: 404);
        });

        final reader = service.favoritePageReader(
          host: _origin,
          partitionId: 0,
        );
        final p1 = await reader(1);
        expect(p1.maxPage, 2);
        expect(p1.comics.map((c) => c.id), <int>[4001]);

        final p2 = await reader(2);
        expect(p2.currentPage, 2);
        expect(p2.maxPage, 2);
        expect(p2.comics.map((c) => c.id), <int>[4002]);
      },
    );
  });

  final tempDirs = <Directory>[];
  HttpOverrides? previousHttpOverrides;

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
    fail('Condition not satisfied within ${timeout.inMilliseconds}ms');
  }

  Future<void> initEnv(WidgetTester tester, String suffix) async {
    final dir = await tester.runAsync(
      () => Directory.systemTemp.createTemp('wnacg_fav_all_page_$suffix'),
    );
    tempDirs.add(dir!);
    await tester.runAsync(() async {
      await initStorage(root: dir.path);
      await writeProperty('host', _origin);
      await writeProperty(
        'pager_controller_mode',
        PagerControllerMode.stream.toString(),
      );
      await writeProperty('pager_view_mode', PagerViewMode.info.toString());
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
      await feedNetwork.ensureInitialized();
      await feedNetwork.setAllowMobilePreload(false);
    });
    feedNetwork.debugSetKind(FeedNetworkKind.mobile);
  }

  group('FavouriteScreen all-favorites pagination widget regressions', () {
    setUp(() {
      previousHttpOverrides = HttpOverrides.current;
      HttpOverrides.global = _RejectHttpOverrides();
      cache.resetImageCacheForTest();
      cache.configureImageCacheForTest(
        httpClientFactory: () =>
            throw const SocketException('Offline image cache in widget test'),
      );
      downloads.resetDownloadManagerConfig();
      login_state.resetLoginStateForTest();
      resetContentConvertForTest();
    });

    tearDown(() async {
      await downloads.stopDownloads();
      downloads.resetDownloadManagerConfig();
      cache.resetImageCacheForTest();
      login_state.resetLoginStateForTest();
      account.resetAccountServiceForTest();
      await feedNetwork.debugResetForTest();
      site.setSiteHttpClient(null);
      site.closeSiteHttpClient();
      resetContentConvertForTest();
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

    testWidgets(
      'prefetch off on mobile shows load-more for all favorites (-c-0-page-2) and tapping loads page 2',
      (tester) async {
        await initEnv(tester, 'load_more');
        final store = _MemorySessionStore();
        await store.writeCookie(_origin, 'PHPSESSID=test-session');
        final requested = <String>[];
        account.configureAccountServiceForTest(
          account.AccountService(
            store: store,
            client: MockClient((request) async {
              requested.add(request.url.path);
              if (request.url.path == '/users-login.html' ||
                  request.url.path == '/users.html') {
                return _utf8Html(
                  '<html><body><p class="nikename_p">Alice</p>'
                  '<a href="/users-users_fav.html">我的收藏</a>'
                  '<a href="/users-logout.html">退出</a></body></html>',
                );
              }
              if (request.url.path == '/users-users_fav.html') {
                return _utf8Html(
                  _favPageHtml(
                    comicId: 5001,
                    title: 'All P1 Item',
                    paginatorHtml:
                        '<span class="thispage">1</span>'
                        '<a href="/users-users_fav-c-0-page-2.html">2</a>',
                  ),
                );
              }
              if (request.url.path == '/users-users_fav-c-0-page-2.html') {
                return _utf8Html(
                  _favPageHtml(
                    comicId: 5002,
                    title: 'All P2 Item',
                    paginatorHtml:
                        '<a href="/users-users_fav-c-0-page-1.html">1</a>'
                        '<span class="thispage">2</span>',
                  ),
                );
              }
              return _utf8Html('not found', statusCode: 404);
            }),
          ),
        );
        await tester.runAsync(() => login_state.reloadLogin());

        await tester.pumpWidget(
          const MaterialApp(home: FavouriteScreen(inMainTab: true)),
        );
        await pumpUntil(
          tester,
          () => find.text('已加载 1 / 2 页').evaluate().isNotEmpty,
        );
        expect(find.text('All P1 Item'), findsOneWidget);
        expect(requested, isNot(contains('/users-users_fav-c-0-page-2.html')));
        expect(find.byKey(comicPagerLoadMoreKey), findsOneWidget);
        expect(find.text('加载下一页'), findsOneWidget);

        await tester.tap(find.byKey(comicPagerLoadMoreKey));
        await pumpUntil(
          tester,
          () => find.text('已加载 2 / 2 页').evaluate().isNotEmpty,
        );
        expect(find.text('All P1 Item'), findsOneWidget);
        expect(find.text('All P2 Item'), findsOneWidget);
        expect(find.byKey(comicPagerLoadMoreKey), findsNothing);
        expect(requested, contains('/users-users_fav-c-0-page-2.html'));
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'switching back to all favorites ignores late response from previous folder session',
      (tester) async {
        await initEnv(tester, 'session_isolation');
        final store = _MemorySessionStore();
        await store.writeCookie(_origin, 'PHPSESSID=test-session');
        final staleFolderCompleter = Completer<http.Response>();
        var folder10Calls = 0;
        account.configureAccountServiceForTest(
          account.AccountService(
            store: store,
            client: MockClient((request) async {
              if (request.url.path == '/users-login.html' ||
                  request.url.path == '/users.html') {
                return _utf8Html(
                  '<html><body><p class="nikename_p">Alice</p>'
                  '<a href="/users-users_fav.html">我的收藏</a>'
                  '<a href="/users-logout.html">退出</a></body></html>',
                );
              }
              if (request.url.path == '/users-users_fav-c-10.html') {
                folder10Calls++;
                return staleFolderCompleter.future;
              }
              if (request.url.path == '/users-users_fav.html') {
                return _utf8Html(
                  _favPageHtml(
                    comicId: 6001,
                    title: 'All Fresh Item',
                    foldersHtml: '<a href="/users-users_fav-c-10.html">夹十</a>',
                    paginatorHtml:
                        '<a href="/users-users_fav-c-0-page-2.html">2</a>',
                  ),
                );
              }
              return _utf8Html('not found', statusCode: 404);
            }),
          ),
        );
        await tester.runAsync(() => login_state.reloadLogin());

        await tester.pumpWidget(
          const MaterialApp(home: FavouriteScreen(inMainTab: true)),
        );
        await pumpUntil(
          tester,
          () => find.text('All Fresh Item').evaluate().isNotEmpty,
        );

        // Switch to folder 10 whose response stays pending.
        await tester.tap(find.byKey(favouritePartitionSelectorKey));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await tester.ensureVisible(find.text('夹十'));
        await tester.tap(find.text('夹十'));
        await pumpUntil(tester, () => folder10Calls > 0);

        // Switch back to 全部 before folder 10 resolves.
        await tester.tap(find.byKey(favouritePartitionSelectorKey));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await tester.ensureVisible(find.text('全部').last);
        await tester.tap(find.text('全部').last);
        await pumpUntil(
          tester,
          () => find.text('已加载 1 / 2 页').evaluate().isNotEmpty,
        );

        // Complete stale folder 10 response with misleading data and maxPage 1.
        staleFolderCompleter.complete(
          _utf8Html(
            _favPageHtml(
              comicId: 9999,
              title: 'Stale Folder Item',
              foldersHtml: '<a href="/users-users_fav-c-10.html">夹十</a>',
              paginatorHtml: '<span class="thispage">1</span>',
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 200));

        expect(find.text('All Fresh Item'), findsOneWidget);
        expect(find.text('Stale Folder Item'), findsNothing);
        expect(find.text('已加载 1 / 2 页'), findsOneWidget);
        expect(find.byKey(comicPagerLoadMoreKey), findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  });
}
