import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/account.dart';
import 'package:wnacg/backend/home.dart';
import 'package:wnacg/backend/site.dart';

const String _testHost = 'https://www.wnacg.site';

http.Response _utf8Response(
  String body, {
  int statusCode = 200,
  Map<String, String>? headers,
}) {
  return http.Response.bytes(
    utf8.encode(body),
    statusCode,
    headers: headers ?? const <String, String>{'content-type': 'text/html'},
  );
}

String _padAscii(String html) {
  final padding =
      '<!-- ${'x' * (defaultSiteHtmlIsolateOffloadBytes + 512)} -->';
  return html.replaceFirst('</body>', '$padding</body>');
}

String _padMultiByteUtf8(String html) {
  final padding =
      '<!-- ${'漢' * (defaultSiteHtmlIsolateOffloadBytes ~/ 3 + 32)} -->';
  final padded = html.replaceFirst('</body>', '$padding</body>');
  expect(padded.length, lessThan(defaultSiteHtmlIsolateOffloadBytes));
  expect(
    utf8.encode(padded).length,
    greaterThanOrEqualTo(defaultSiteHtmlIsolateOffloadBytes),
  );
  return padded;
}

const String _comicListHtml = '''
<!doctype html>
<html>
<body>
  <div class="gallary_wrap">
    <ul class="cc">
      <li class="li gallary_item">
        <div class="pic_box">
          <a href="/photos-index-aid-510001.html" title="测试列表作品一">
            <img src="//t4.wnimg2.cfd/data/t/5100/01/cover.webp" />
          </a>
        </div>
        <div class="info">
          <div class="title"><a href="/photos-index-aid-510001.html">测试列表作品一</a></div>
          <div class="info_col">24張照片，創建於2026-01-10</div>
        </div>
      </li>
    </ul>
  </div>
  <div class="f_left paginator">
    <span class="thispage">1</span>
    <a href="/albums-index-page-2.html">2</a>
  </div>
</body>
</html>
''';

const String _searchListHtml = '''
<!doctype html>
<html>
<body>
  <div class="gallary_wrap">
    <ul class="cc">
      <li class="li gallary_item">
        <div class="pic_box">
          <a href="/photos-index-aid-520001.html" title="测试搜索作品一">
            <img src="//t4.wnimg2.cfd/data/t/5200/01/cover.webp" />
          </a>
        </div>
      </li>
    </ul>
  </div>
  <div class="f_left paginator">
    <span class="thispage">1</span>
    <a href="/search/index.php?q=%E6%B5%8B%E8%AF%95&amp;f=_all&amp;s=create_time_DESC&amp;syn=yes&amp;p=2&amp;c=a~0~cursor_p2~0">2</a>
  </div>
</body>
</html>
''';

const String _comicInfoHtml = '''
<!doctype html>
<html>
<body>
  <div class="asTB">
    <div class="asTBcell uwthumb"><img src="//t4.wnimg2.cfd/data/t/5300/01/cover.webp" /></div>
    <div class="asTBcell uwconn">
      <label>分類：同人誌 &amp; 漢化</label>
      <label>頁數：32P</label>
      <a class="tagshow" href="/albums-index-tag-%E6%BC%A2%E5%8C%96.html">漢化</a>
      <p>簡介：作品详情简介</p>
    </div>
    <div class="asTBcell uwuinfo"><p>详情上传者</p></div>
  </div>
</body>
</html>
''';

const String _uploaderListHtml = '''
<!doctype html>
<html>
<body>
  <div class="gallary_wrap">
    <ul class="cc">
      <li class="li gallary_item">
        <div class="pic_box">
          <a href="/photos-index-aid-540001.html" title="上传者作品一">
            <img src="//t4.wnimg2.cfd/data/t/5400/01/cover.webp" />
          </a>
        </div>
      </li>
    </ul>
  </div>
  <div class="f_left paginator">
    <span class="thispage">1</span>
    <a href="/albums-user-uid-7788-page-2.html">2</a>
  </div>
</body>
</html>
''';

const String _homePageHtml = '''
<!doctype html>
<html>
<body>
  <div class="title_sort">
    <div class="title_h2">最新更新</div>
    <div class="r"><a href="/albums.html">更多</a></div>
  </div>
  <div class="bodywrap">
    <ul class="cc">
      <li class="li gallary_item">
        <div class="pic_box">
          <a href="/photos-index-aid-550001.html" title="首页作品一">
            <img src="//t4.wnimg2.cfd/data/t/5500/01/cover.webp" />
          </a>
        </div>
        <div class="info">
          <div class="info_col">18P</div>
          <div class="sr_tags"><span>漢化</span></div>
        </div>
      </li>
    </ul>
  </div>
</body>
</html>
''';

String _favoritesPageHtml({
  required int comicId,
  required String title,
  required int currentPage,
  String paginationLinks = '',
  String folderLinks = '<a href="/users-users_fav-c-12.html">精选文件夹</a>',
  String extraBody = '',
}) {
  return '''
<!doctype html>
<html>
<body>
  <div class="user_bar">
    <p class="nikename_p">FavTester</p>
    <a href="/?ctl=users&amp;act=logout">退出登錄</a>
  </div>
  <div class="fav_nav">
    <a href="/users-users_fav.html">全部收藏</a>
    $folderLinks
  </div>
  <div class="fav_list">
    <div class="asTB">
      <div class="asTBcell">
        <a href="/photos-index-aid-$comicId.html" title="$title">
          <img src="//t4.wnimg2.cfd/data/t/6000/$comicId/cover.webp" />
        </a>
        <a href="/users-fav_del-aid-$comicId.html">刪除</a>
      </div>
    </div>
  </div>
  <div class="paginator">
    <span class="thispage">$currentPage</span>
    $paginationLinks
  </div>
  $extraBody
</body>
</html>
''';
}

const String _mobileUnrecognizedFavoritesShellHtml = '''
<!doctype html>
<html>
<body>
  <div class="user_bar">
    <p class="nikename_p">FavTester</p>
    <a href="/?ctl=users&amp;act=logout">退出登錄</a>
  </div>
  <div class="fav_nav">
    <a href="/users-users_fav-c-12.html">精选文件夹</a>
  </div>
  <div class="mobile_shell">
    <p>Mobile list placeholder</p>
  </div>
</body>
</html>
''';

class _InMemorySessionStore implements SessionStore {
  final Map<String, String> _cookies = <String, String>{};

  @override
  Future<String?> readCookie(String origin) async =>
      _cookies[normalizeHttpsOrigin(origin)];

  @override
  Future<void> writeCookie(String origin, String cookieHeader) async {
    _cookies[normalizeHttpsOrigin(origin)] = sanitizeCookieHeader(cookieHeader);
  }

  @override
  Future<void> deleteCookie(String origin) async {
    _cookies.remove(normalizeHttpsOrigin(origin));
  }
}

void main() {
  tearDown(() {
    setSiteHttpClient(null);
    setSiteHtmlParseRunnerForTest(null);
    closeSiteHttpClient();
  });

  group('shared html_parse_runner threshold & browsing endpoints', () {
    test(
      'fetchComic, searchComicPage, rankComic, comicInfo, fetchUploaderComicPage, and fetchHomePage honor 32 KiB UTF-8 offload threshold',
      () async {
        final offloadCalls = <bool>[];
        setSiteHtmlParseRunnerForTest(<Q, R>(
          R Function(Q request) task,
          Q request, {
          required bool offload,
        }) async {
          offloadCalls.add(offload);
          return task(request);
        });

        Future<void> verifyEndpoint(
          String smallHtml,
          Future<Object> Function(http.Client client) call,
        ) async {
          offloadCalls.clear();
          await call(MockClient((_) async => _utf8Response(smallHtml)));
          expect(offloadCalls, <bool>[false]);

          offloadCalls.clear();
          await call(
            MockClient((_) async => _utf8Response(_padAscii(smallHtml))),
          );
          expect(offloadCalls, <bool>[true]);

          offloadCalls.clear();
          await call(
            MockClient(
              (_) async => _utf8Response(_padMultiByteUtf8(smallHtml)),
            ),
          );
          expect(offloadCalls, <bool>[true]);
        }

        await verifyEndpoint(
          _comicListHtml,
          (client) => fetchComic(
            host: _testHost,
            filterName: 'cate',
            filterValue: '5',
            pageNumber: 1,
            client: client,
          ),
        );
        await verifyEndpoint(
          _searchListHtml,
          (client) => searchComicPage(
            host: _testHost,
            query: '测试',
            pageNumber: 1,
            client: client,
          ),
        );
        await verifyEndpoint(
          _comicListHtml,
          (client) => rankComic(
            host: _testHost,
            query: 'day',
            pageNumber: 1,
            client: client,
          ),
        );
        await verifyEndpoint(
          _comicInfoHtml,
          (client) => comicInfo(host: _testHost, id: 530001, client: client),
        );
        await verifyEndpoint(
          _uploaderListHtml,
          (client) => fetchUploaderComicPage(
            host: _testHost,
            initialListPath: '/albums-user-uid-7788.html',
            pageNumber: 1,
            client: client,
          ),
        );
        await verifyEndpoint(
          _homePageHtml,
          (client) => fetchHomePage(host: _testHost, client: client),
        );
      },
    );

    test(
      'Isolate.run offload matches inline parsing and preserves exceptions across site, uploader, and home endpoints',
      () async {
        // fetchComic
        final inlineList = await fetchComic(
          host: _testHost,
          filterName: 'cate',
          filterValue: '5',
          pageNumber: 1,
          client: MockClient((_) async => _utf8Response(_comicListHtml)),
        );
        final isolateList = await fetchComic(
          host: _testHost,
          filterName: 'cate',
          filterValue: '5',
          pageNumber: 1,
          client: MockClient(
            (_) async => _utf8Response(_padAscii(_comicListHtml)),
          ),
        );
        expect(isolateList.comics, inlineList.comics);
        expect(isolateList.maxPage, inlineList.maxPage);

        // searchComicPage
        final inlineSearch = await searchComicPage(
          host: _testHost,
          query: '测试',
          pageNumber: 1,
          client: MockClient((_) async => _utf8Response(_searchListHtml)),
        );
        final isolateSearch = await searchComicPage(
          host: _testHost,
          query: '测试',
          pageNumber: 1,
          client: MockClient(
            (_) async => _utf8Response(_padAscii(_searchListHtml)),
          ),
        );
        expect(isolateSearch.page.comics, inlineSearch.page.comics);
        expect(isolateSearch.pageCursors, inlineSearch.pageCursors);
        expect(isolateSearch.pageCursors[2], 'a~0~cursor_p2~0');
        expect(isolateSearch.sort, inlineSearch.sort);

        // rankComic
        final inlineRank = await rankComic(
          host: _testHost,
          query: 'week',
          pageNumber: 1,
          client: MockClient((_) async => _utf8Response(_comicListHtml)),
        );
        final isolateRank = await rankComic(
          host: _testHost,
          query: 'week',
          pageNumber: 1,
          client: MockClient(
            (_) async => _utf8Response(_padAscii(_comicListHtml)),
          ),
        );
        expect(isolateRank.comics, inlineRank.comics);

        // comicInfo
        final inlineInfo = await comicInfo(
          host: _testHost,
          id: 530001,
          client: MockClient((_) async => _utf8Response(_comicInfoHtml)),
        );
        final isolateInfo = await comicInfo(
          host: _testHost,
          id: 530001,
          client: MockClient(
            (_) async => _utf8Response(_padAscii(_comicInfoHtml)),
          ),
        );
        expect(isolateInfo.comicInfo.labels, inlineInfo.comicInfo.labels);
        expect(isolateInfo.comicInfo.tags, inlineInfo.comicInfo.tags);
        expect(
          isolateInfo.comicInfo.description,
          inlineInfo.comicInfo.description,
        );
        expect(isolateInfo.uploader, inlineInfo.uploader);

        // fetchUploaderComicPage
        final inlineUploader = await fetchUploaderComicPage(
          host: _testHost,
          initialListPath: '/albums-user-uid-7788.html',
          pageNumber: 1,
          client: MockClient((_) async => _utf8Response(_uploaderListHtml)),
        );
        final isolateUploader = await fetchUploaderComicPage(
          host: _testHost,
          initialListPath: '/albums-user-uid-7788.html',
          pageNumber: 1,
          client: MockClient(
            (_) async => _utf8Response(_padAscii(_uploaderListHtml)),
          ),
        );
        expect(isolateUploader.page.comics, inlineUploader.page.comics);
        expect(isolateUploader.nextPagePath, inlineUploader.nextPagePath);
        expect(isolateUploader.pagePaths, inlineUploader.pagePaths);

        // fetchHomePage
        final inlineHome = await fetchHomePage(
          host: _testHost,
          client: MockClient((_) async => _utf8Response(_homePageHtml)),
        );
        final isolateHome = await fetchHomePage(
          host: _testHost,
          client: MockClient(
            (_) async => _utf8Response(_padAscii(_homePageHtml)),
          ),
        );
        expect(isolateHome.sections.length, inlineHome.sections.length);
        expect(
          isolateHome.sections.first.items.map((e) => e.comic).toList(),
          inlineHome.sections.first.items.map((e) => e.comic).toList(),
        );
        expect(
          isolateHome.sections.first.title,
          inlineHome.sections.first.title,
        );

        // Exception parity across Isolate.run
        final challengeHtml = _padAscii(
          '<html><head><title>Just a moment...</title></head>'
          '<body><div id="cf-browser-verification">Checking</div></body></html>',
        );
        await expectLater(
          fetchHomePage(
            host: _testHost,
            client: MockClient((_) async => _utf8Response(challengeHtml)),
          ),
          throwsA(isA<SiteChallengeException>()),
        );
        await expectLater(
          fetchComic(
            host: _testHost,
            filterName: 'cate',
            filterValue: '5',
            pageNumber: 1,
            client: MockClient(
              (_) async =>
                  _utf8Response(_padAscii('<html><body>broken</body></html>')),
            ),
          ),
          throwsA(isA<SiteParseException>()),
        );
      },
    );
  });

  group('account.dart hot favorites isolate offload & pagination snapshots', () {
    test(
      'favoritesPartitions, favoriteList folder switching, and favoritePageReader honor 32 KiB UTF-8 threshold and resolve multi-page snapshots',
      () async {
        final offloadCalls = <bool>[];
        setSiteHtmlParseRunnerForTest(<Q, R>(
          R Function(Q request) task,
          Q request, {
          required bool offload,
        }) async {
          offloadCalls.add(offload);
          return task(request);
        });

        final store = _InMemorySessionStore();
        await store.writeCookie(_testHost, 'MPIC_AUTH=tok_fav');

        final smallBaseFav = _favoritesPageHtml(
          comicId: 610001,
          title: '收藏作品一',
          currentPage: 1,
          paginationLinks: '<a href="/users-users_fav-page-2.html">2</a>',
        );
        final largeFolderPage1 = _padAscii(
          _favoritesPageHtml(
            comicId: 620001,
            title: '文件夹作品一',
            currentPage: 1,
            paginationLinks:
                '<a href="/users-users_fav-c-12-page-2.html">2</a>',
          ),
        );
        final cjkFolderPage2 = _padMultiByteUtf8(
          _favoritesPageHtml(
            comicId: 620002,
            title: '文件夹作品二',
            currentPage: 2,
            paginationLinks:
                '<a href="/users-users_fav-c-12-page-1.html">1</a>'
                '<a href="/users-users_fav-c-12-page-3.html">3</a>',
          ),
        );
        final smallFolderPage3 = _favoritesPageHtml(
          comicId: 620003,
          title: '文件夹作品三',
          currentPage: 3,
          paginationLinks: '<a href="/users-users_fav-c-12-page-2.html">2</a>',
        );

        final service = AccountService(
          store: store,
          client: MockClient((request) async {
            switch (request.url.path) {
              case '/users-login.html':
              case '/users.html':
                return _utf8Response(
                  '<html><body><p class="nikename_p">FavTester</p>'
                  '<a href="/?ctl=users&amp;act=logout">退出登錄</a>'
                  '<a href="/users-users_fav.html">我的收藏</a></body></html>',
                );
              case '/users-users_fav.html':
                return _utf8Response(smallBaseFav);
              case '/users-users_fav-c-12.html':
                return _utf8Response(largeFolderPage1);
              case '/users-users_fav-c-12-page-2.html':
                return _utf8Response(cjkFolderPage2);
              case '/users-users_fav-c-12-page-3.html':
                return _utf8Response(smallFolderPage3);
              default:
                return _utf8Response('not found', statusCode: 404);
            }
          }),
        );

        // Warm route cache via favoritesPartitions (small -> inline).
        offloadCalls.clear();
        final partitions = await service.favoritesPartitions(host: _testHost);
        expect(partitions.partitionList.map((p) => p.id).toList(), <int>[12]);
        expect(offloadCalls, <bool>[false]);

        // favoritePageReader on folder 12:
        // - base /users-users_fav.html is small -> false
        // - folder 12 page 1 is large ASCII -> true
        // - folder 12 page 2 is large CJK UTF-8 -> true (and refreshes pagination snapshot to expose page 3)
        // - folder 12 page 3 is small -> false (resolved from latestPagination snapshot)
        offloadCalls.clear();
        final reader = service.favoritePageReader(
          host: _testHost,
          partitionId: 12,
        );
        final p1 = await reader(1);
        expect(p1.comics.map((c) => c.id).toList(), <int>[620001]);
        expect(p1.maxPage, 2);
        expect(offloadCalls, <bool>[false, true]);

        offloadCalls.clear();
        final p2 = await reader(2);
        expect(p2.comics.map((c) => c.id).toList(), <int>[620002]);
        expect(p2.maxPage, 3);
        expect(offloadCalls, <bool>[true]);

        offloadCalls.clear();
        final p3 = await reader(3);
        expect(p3.comics.map((c) => c.id).toList(), <int>[620003]);
        expect(offloadCalls, <bool>[false]);
      },
    );

    test(
      'Isolate.run offload preserves desktop fallback parsing and AccountException diagnostics',
      () async {
        final store = _InMemorySessionStore();
        await store.writeCookie(_testHost, 'MPIC_AUTH=tok_fallback');

        final largeMobileShell = _padAscii(
          _mobileUnrecognizedFavoritesShellHtml,
        );
        final largeDesktopPage1 = _padAscii(
          _favoritesPageHtml(
            comicId: 630001,
            title: '桌面回退作品一',
            currentPage: 1,
            paginationLinks: '<a href="/users-users_fav-page-2.html">2</a>',
          ),
        );
        final largeDesktopPage2 = _padAscii(
          _favoritesPageHtml(
            comicId: 630002,
            title: '桌面回退作品二',
            currentPage: 2,
            paginationLinks: '<a href="/users-users_fav-page-1.html">1</a>',
          ),
        );

        final service = AccountService(
          store: store,
          client: MockClient((request) async {
            final isDesktop =
                request.headers['User-Agent'] == accountDesktopUserAgent;
            if (request.url.path == '/users-login.html' ||
                request.url.path == '/users.html') {
              return _utf8Response(
                '<html><body><p class="nikename_p">FavTester</p>'
                '<a href="/?ctl=users&amp;act=logout">退出登錄</a>'
                '<a href="/users-users_fav.html">我的收藏</a></body></html>',
              );
            }
            if (request.url.path == '/users-users_fav.html') {
              return _utf8Response(
                isDesktop ? largeDesktopPage1 : largeMobileShell,
              );
            }
            if (request.url.path == '/users-users_fav-page-2.html') {
              expect(isDesktop, isTrue);
              return _utf8Response(largeDesktopPage2);
            }
            return _utf8Response('not found', statusCode: 404);
          }),
        );

        // Real Isolate.run (no test runner override) on >= 32 KiB payloads.
        final reader = service.favoritePageReader(
          host: _testHost,
          partitionId: 0,
        );
        final p1 = await reader(1);
        expect(p1.comics.map((c) => c.id).toList(), <int>[630001]);
        expect(p1.maxPage, 2);

        final p2 = await reader(2);
        expect(p2.comics.map((c) => c.id).toList(), <int>[630002]);

        // Challenge exception parity across Isolate.run.
        final challengeService = AccountService(
          store: store,
          client: MockClient((request) async {
            if (request.url.path == '/users-login.html' ||
                request.url.path == '/users.html') {
              return _utf8Response(
                '<html><body><p class="nikename_p">FavTester</p>'
                '<a href="/?ctl=users&amp;act=logout">退出登錄</a>'
                '<a href="/users-users_fav.html">我的收藏</a></body></html>',
              );
            }
            return _utf8Response(
              _padAscii(
                '<html><head><title>Just a moment...</title></head>'
                '<body><div id="cf-browser-verification">Checking</div></body></html>',
              ),
            );
          }),
        );
        await expectLater(
          challengeService.favoriteList(
            host: _testHost,
            partitionId: 0,
            page: 1,
          ),
          throwsA(
            isA<AccountException>()
                .having((e) => e.kind, 'kind', AccountErrorKind.network)
                .having(
                  (e) => e.stage,
                  'stage',
                  AccountFailureStage.challengeOrBlocked,
                ),
          ),
        );
      },
    );
  });
}
