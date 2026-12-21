import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/site.dart';
import 'package:wnacg/basic/entities.dart';

const String _testHost = 'https://mirror.example.test';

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

void main() {
  tearDown(() {
    setSiteHttpClient(null);
    closeSiteHttpClient();
  });

  group('siteGet security, redirects, and timeouts', () {
    test('uses injected client, disables auto-redirect, and decodes UTF-8',
        () async {
      http.Request? captured;
      final client = MockClient((request) async {
        captured = request;
        // Omit charset in content-type to verify explicit UTF-8 decoding.
        return _utf8Response(
          '<html><body>中文测试标题</body></html>',
          headers: const <String, String>{'content-type': 'text/html'},
        );
      });

      final response = await siteGet(
        host: '$_testHost/',
        path: '/albums.html',
        client: client,
      );

      expect(captured, isNotNull);
      expect(captured!.method, 'GET');
      expect(captured!.followRedirects, isFalse);
      expect(captured!.url.toString(), '$_testHost/albums.html');
      expect(captured!.headers['Referer'], '$_testHost/');
      expect(response.statusCode, 200);
      expect(response.body, contains('中文测试标题'));
    });

    test('supports shared module-level client injection via setSiteHttpClient',
        () async {
      final requested = <Uri>[];
      setSiteHttpClient(
        MockClient((request) async {
          requested.add(request.url);
          return _utf8Response(_listHtmlPage1);
        }),
      );

      final result = await fetchComic(
        host: _testHost,
        filterName: '',
        filterValue: '',
        pageNumber: 1,
      );

      expect(requested.single.toString(), '$_testHost/albums.html');
      expect(result.comics, hasLength(2));
    });

    test('follows bounded same-origin redirects and returns final URI',
        () async {
      final visited = <String>[];
      final client = MockClient((request) async {
        visited.add(request.url.toString());
        if (request.url.path == '/albums.html') {
          return http.Response(
            '',
            302,
            headers: const <String, String>{'Location': '/albums-index.html'},
          );
        }
        return _utf8Response('ok');
      });

      final response = await siteGet(
        host: _testHost,
        path: '/albums.html',
        client: client,
      );

      expect(visited, <String>[
        '$_testHost/albums.html',
        '$_testHost/albums-index.html',
      ]);
      expect(response.uri.toString(), '$_testHost/albums-index.html');
      expect(response.body, 'ok');
    });

    test('blocks external cross-origin redirects without following them',
        () async {
      var requestCount = 0;
      final client = MockClient((request) async {
        requestCount++;
        return http.Response(
          '',
          302,
          headers: const <String, String>{
            'location': 'https://promo.external.test/landing',
          },
        );
      });

      await expectLater(
        siteGet(host: _testHost, path: '/albums.html', client: client),
        throwsA(isA<SiteCrossOriginException>()),
      );
      expect(requestCount, 1);
    });

    test('blocks protocol-relative external redirect and HTTPS downgrade',
        () async {
      final protocolRelativeClient = MockClient((request) async {
        return http.Response(
          '',
          301,
          headers: const <String, String>{'location': '//ad.external.test/go'},
        );
      });
      await expectLater(
        siteGet(
          host: _testHost,
          path: '/albums.html',
          client: protocolRelativeClient,
        ),
        throwsA(isA<SiteCrossOriginException>()),
      );

      final downgradeClient = MockClient((request) async {
        return http.Response(
          '',
          302,
          headers: const <String, String>{
            'location': 'http://mirror.example.test/albums.html',
          },
        );
      });
      await expectLater(
        siteGet(
          host: _testHost,
          path: '/albums.html',
          client: downgradeClient,
        ),
        throwsA(isA<SiteCrossOriginException>()),
      );
    });

    test('enforces request timeout and throws SiteTimeoutException', () async {
      final client = MockClient((request) async {
        await Future<void>.delayed(const Duration(milliseconds: 120));
        return _utf8Response('late');
      });

      await expectLater(
        siteGet(
          host: _testHost,
          path: '/albums.html',
          timeout: const Duration(milliseconds: 20),
          client: client,
        ),
        throwsA(
          allOf(isA<SiteTimeoutException>(), isA<TimeoutException>()),
        ),
      );
    });

    test('throws SiteHttpException on non-2xx HTTP status', () async {
      final client = MockClient((request) async => _utf8Response('err', statusCode: 503));

      await expectLater(
        siteGet(host: _testHost, path: '/albums.html', client: client),
        throwsA(
          isA<SiteHttpException>().having((e) => e.statusCode, 'statusCode', 503),
        ),
      );
    });

    test('rejects invalid host and non-relative path inputs', () async {
      final client = MockClient((request) async => _utf8Response('unexpected'));

      await expectLater(
        siteGet(host: 'javascript:alert(1)', path: '/albums.html', client: client),
        throwsA(isA<SiteException>()),
      );
      await expectLater(
        siteGet(host: '$_testHost/extra', path: '/albums.html', client: client),
        throwsA(isA<SiteException>()),
      );
      await expectLater(
        siteGet(host: _testHost, path: '//evil.example.test/x', client: client),
        throwsA(isA<SiteException>()),
      );
    });
  });

  group('list endpoints, pagination, and promo filtering', () {
    test('fetchComic parses page 1 (/albums.html) and page 21 without cap',
        () async {
      final requestedPaths = <String>[];
      final client = MockClient((request) async {
        requestedPaths.add(request.url.path);
        if (request.url.path == '/albums.html') {
          return _utf8Response(_listHtmlPage1);
        }
        if (request.url.path == '/albums-index-page-21.html') {
          return _utf8Response(_listHtmlPage21);
        }
        if (request.url.path == '/albums-index-page-50.html') {
          return _utf8Response(_listHtmlLastPage50);
        }
        return _utf8Response('not found', statusCode: 404);
      });

      final page1 = await fetchComic(
        host: _testHost,
        filterName: '',
        filterValue: '',
        pageNumber: 1,
        client: client,
      );
      expect(page1.currentPage, 1);
      expect(page1.maxPage, 50);
      expect(page1.comics, const <ComicSimple>[
        ComicSimple(
          id: 413056,
          cover: 'https://t4.cdn.example.test/data/t/4130/56/001.webp',
          title: '示例作品一 [漢化]',
          favouriteId: 0,
        ),
        ComicSimple(
          id: 413057,
          cover: 'https://t4.cdn.example.test/data/t/4130/57/002.webp?sig=k1',
          title: '示例作品二 & 特别篇',
          favouriteId: 0,
        ),
      ]);

      final page21 = await fetchComic(
        host: _testHost,
        filterName: '',
        filterValue: '',
        pageNumber: 21,
        client: client,
      );
      expect(page21.currentPage, 21);
      expect(page21.maxPage, 50);
      expect(page21.comics.single.id, 412021);
      expect(
        page21.comics.single.cover,
        'https://t4.cdn.example.test/data/t/4120/21/cover.webp',
      );

      final lastPage = await fetchComic(
        host: _testHost,
        filterName: '',
        filterValue: '',
        pageNumber: 50,
        client: client,
      );
      expect(lastPage.currentPage, 50);
      expect(lastPage.maxPage, 50);
      expect(lastPage.comics.single.id, 410050);

      expect(requestedPaths, <String>[
        '/albums.html',
        '/albums-index-page-21.html',
        '/albums-index-page-50.html',
      ]);
    });

    test('fetchComic builds category and tag paths correctly', () async {
      final requestedPaths = <String>[];
      final client = MockClient((request) async {
        requestedPaths.add(request.url.path);
        return _utf8Response(_listHtmlPage1);
      });

      await fetchComic(
        host: _testHost,
        filterName: 'cate',
        filterValue: '5',
        pageNumber: 1,
        client: client,
      );
      await fetchComic(
        host: _testHost,
        filterName: 'cate',
        filterValue: '5',
        pageNumber: 3,
        client: client,
      );
      await fetchComic(
        host: _testHost,
        filterName: 'tag',
        filterValue: '漢化',
        pageNumber: 1,
        client: client,
      );
      await fetchComic(
        host: _testHost,
        filterName: 'tag',
        filterValue: '漢化',
        pageNumber: 2,
        client: client,
      );

      expect(requestedPaths, <String>[
        '/albums-index-cate-5.html',
        '/albums-index-page-3-cate-5.html',
        '/albums-index-tag-%E6%BC%A2%E5%8C%96.html',
        '/albums-index-page-2-tag-%E6%BC%A2%E5%8C%96.html',
      ]);

      await expectLater(
        fetchComic(
          host: _testHost,
          filterName: 'cate',
          filterValue: '../evil',
          pageNumber: 1,
          client: client,
        ),
        throwsArgumentError,
      );
    });

    test('rankComic supports day, week, month, year and pagination', () async {
      final requestedPaths = <String>[];
      final client = MockClient((request) async {
        requestedPaths.add(request.url.path);
        return _utf8Response(_listHtmlPage1);
      });

      await rankComic(host: _testHost, query: 'day', pageNumber: 1, client: client);
      await rankComic(host: _testHost, query: 'week', pageNumber: 1, client: client);
      await rankComic(host: _testHost, query: 'month', pageNumber: 1, client: client);
      await rankComic(host: _testHost, query: 'year', pageNumber: 1, client: client);
      await rankComic(host: _testHost, query: 'week', pageNumber: 2, client: client);
      await rankComic(host: _testHost, query: 'year', pageNumber: 2, client: client);

      expect(requestedPaths, <String>[
        '/albums-favorite_ranking-type-day-cate.html',
        '/albums-favorite_ranking-type-week-cate.html',
        '/albums-favorite_ranking-type-month-cate.html',
        '/albums-favorite_ranking-type-year-cate.html',
        '/albums-favorite_ranking-page-2-type-week-cate.html',
        '/albums-favorite_ranking-page-2-type-year-cate.html',
      ]);

      await expectLater(
        rankComic(host: _testHost, query: 'alltime', pageNumber: 1, client: client),
        throwsArgumentError,
      );
    });

    test('rankComic supports optional validated category parameter', () async {
      final requestedPaths = <String>[];
      final client = MockClient((request) async {
        requestedPaths.add(request.url.path);
        return _utf8Response(_listHtmlPage1);
      });

      await rankComic(
        host: _testHost,
        query: 'day',
        pageNumber: 1,
        category: '',
        client: client,
      );
      await rankComic(
        host: _testHost,
        query: 'day',
        pageNumber: 1,
        category: '   ',
        client: client,
      );
      await rankComic(
        host: _testHost,
        query: 'day',
        pageNumber: 1,
        category: '5',
        client: client,
      );
      await rankComic(
        host: _testHost,
        query: 'day',
        pageNumber: 2,
        category: '5',
        client: client,
      );
      await rankComic(
        host: _testHost,
        query: 'month',
        pageNumber: 3,
        category: ' 12 ',
        client: client,
      );

      expect(requestedPaths, <String>[
        '/albums-favorite_ranking-type-day-cate.html',
        '/albums-favorite_ranking-type-day-cate.html',
        '/albums-favorite_ranking-type-day-cate-5.html',
        '/albums-favorite_ranking-page-2-type-day-cate-5.html',
        '/albums-favorite_ranking-page-3-type-month-cate-12.html',
      ]);

      for (final bad in const ['abc', '5/../1', '5-6', '-1']) {
        await expectLater(
          rankComic(
            host: _testHost,
            query: 'day',
            pageNumber: 1,
            category: bad,
            client: client,
          ),
          throwsArgumentError,
          reason: 'Expected ArgumentError for category "$bad"',
        );
      }
    });

    test('searchComicPage supports heat sorts and cursor deep pagination beyond page 10',
        () async {
      final requestedUris = <Uri>[];
      final client = MockClient((request) async {
        requestedUris.add(request.url);
        final p = request.url.queryParameters['p'] ?? '1';
        if (p == '1') {
          return _utf8Response(_searchCursorPage1Html);
        }
        if (p == '10') {
          return _utf8Response(_searchCursorPage10Html);
        }
        if (p == '11') {
          return _utf8Response(_searchCursorPage11Html);
        }
        return _utf8Response('not found', statusCode: 404);
      });

      final p1 = await searchComicPage(
        host: _testHost,
        query: '漢化',
        pageNumber: 1,
        sort: searchSortHeatWeekDesc,
        cursor: 'ignored_on_page_1',
        client: client,
      );
      expect(requestedUris[0].queryParameters['s'], searchSortHeatWeekDesc);
      expect(requestedUris[0].queryParameters.containsKey('c'), isFalse);
      expect(p1.page.maxPage, 10);
      expect(p1.pageCursors[10], 'a~0~1797142064413077~8');
      // External paginator cursor must be ignored.
      expect(p1.pageCursors.containsKey(99), isFalse);

      final p10 = await searchComicPage(
        host: _testHost,
        query: '漢化',
        pageNumber: 10,
        sort: searchSortHeatWeekDesc,
        cursor: p1.pageCursors[10],
        client: client,
      );
      expect(requestedUris[1].queryParameters['p'], '10');
      expect(requestedUris[1].queryParameters['c'], 'a~0~1797142064413077~8');
      expect(p10.page.maxPage, 14);
      expect(p10.pageCursors[11], 'a~0~1796837835411897~0');

      final p11 = await searchComicPage(
        host: _testHost,
        query: '漢化',
        pageNumber: 11,
        sort: searchSortHeatWeekDesc,
        cursor: p10.pageCursors[11],
        client: client,
      );
      expect(requestedUris[2].queryParameters['p'], '11');
      expect(requestedUris[2].queryParameters['c'], 'a~0~1796837835411897~0');
      expect(p11.page.maxPage, 15);
      expect(p11.page.comics.single.id, 411896);

      await expectLater(
        searchComicPage(
          host: _testHost,
          query: '漢化',
          pageNumber: 1,
          sort: 'invalid_sort',
          client: client,
        ),
        throwsArgumentError,
      );
    });

    test('searchComic sends expected query params and supports empty results',
        () async {
      final requestedUris = <Uri>[];
      final client = MockClient((request) async {
        requestedUris.add(request.url);
        if (request.url.queryParameters['q'] == '无结果关键词') {
          return _utf8Response(_emptySearchHtml);
        }
        return _utf8Response(_searchHtmlPage2);
      });

      final page1 = await searchComic(
        host: _testHost,
        query: '示例 关键词',
        pageNumber: 1,
        client: client,
      );
      expect(requestedUris[0].path, '/search/');
      expect(requestedUris[0].queryParameters, <String, String>{
        'q': '示例 关键词',
        'f': '_all',
        's': 'create_time_DESC',
        'syn': 'yes',
      });
      expect(page1.comics.single.id, 413099);

      final page2 = await searchComic(
        host: _testHost,
        query: '示例 关键词',
        pageNumber: 2,
        client: client,
      );
      expect(requestedUris[1].queryParameters['p'], '2');
      expect(page2.currentPage, 2);
      expect(page2.maxPage, 12);

      final empty = await searchComic(
        host: _testHost,
        query: '无结果关键词',
        pageNumber: 1,
        client: client,
      );
      expect(empty.comics, isEmpty);
      expect(empty.currentPage, 1);
      expect(empty.maxPage, 1);
    });

    test('filters mixed promotional/cross-origin cards and external paginator links',
        () async {
      final client = MockClient((request) async => _utf8Response(_mixedPromoListHtml));

      final result = await fetchComic(
        host: _testHost,
        filterName: '',
        filterValue: '',
        pageNumber: 1,
        client: client,
      );

      expect(result.comics.map((c) => c.id).toList(), <int>[500001, 500002, 500003]);
      expect(result.comics.map((c) => c.title).toList(), <String>[
        '正常作品甲',
        '正常作品乙',
        '正常作品丙',
      ]);
      expect(result.comics.map((c) => c.cover).toList(), <String>[
        'https://t4.cdn.example.test/data/t/5000/01/cover1.webp',
        'https://t4.cdn.example.test/data/t/5000/02/cover2.jpg',
        'https://mirror.example.test/data/t/5000/03/cover3.png',
      ]);
      // External paginator link pointing to 99999 must be ignored.
      expect(result.maxPage, 24);
    });

    test('throws instead of returning fake empty on abnormal or challenge HTML',
        () async {
      final changedMarkupClient = MockClient(
        (request) async => _utf8Response(
          '<html><body><div class="renamed_grid"><span>items</span></div></body></html>',
        ),
      );
      await expectLater(
        fetchComic(
          host: _testHost,
          filterName: '',
          filterValue: '',
          pageNumber: 1,
          client: changedMarkupClient,
        ),
        throwsA(isA<SiteParseException>()),
      );

      final onlyPromoCardsClient = MockClient(
        (request) async => _utf8Response(_onlyPromoCardsHtml),
      );
      await expectLater(
        fetchComic(
          host: _testHost,
          filterName: '',
          filterValue: '',
          pageNumber: 1,
          client: onlyPromoCardsClient,
        ),
        throwsA(isA<SiteParseException>()),
      );

      final challengeClient = MockClient(
        (request) async => _utf8Response(
          '<html><head><title>Just a moment...</title></head>'
          '<body><div id="cf-browser-verification">Checking...</div></body></html>',
        ),
      );
      await expectLater(
        fetchComic(
          host: _testHost,
          filterName: '',
          filterValue: '',
          pageNumber: 1,
          client: challengeClient,
        ),
        throwsA(isA<SiteChallengeException>()),
      );
    });
  });

  group('comicInfo and comicChapters', () {
    test('comicInfo parses .uwconn labels/tags/description and .uwuinfo uploader',
        () async {
      Uri? requested;
      final client = MockClient((request) async {
        requested = request.url;
        return _utf8Response(_comicDetailStandaloneHtml);
      });

      final info = await comicInfo(
        host: _testHost,
        id: 413056,
        client: client,
      );

      expect(requested?.path, '/photos-index-aid-413056.html');
      expect(info.comicInfo.labels, <String>[
        '分類：同人誌 & 漢化',
        '頁數：24P',
      ]);
      // External promo tag and '+' button must be excluded.
      expect(info.comicInfo.tags, <String>['漢化', '全彩']);
      expect(info.comicInfo.description, '脱敏测试简介第一行');
      expect(info.uploader.name, '测试上传者');
    });

    test('comicInfo throws SiteParseException when .uwconn is missing', () async {
      final client = MockClient(
        (request) async => _utf8Response('<html><body><div>404 deleted</div></body></html>'),
      );

      await expectLater(
        comicInfo(host: _testHost, id: 413056, client: client),
        throwsA(isA<SiteParseException>()),
      );
    });

    test('comicChapters returns empty list for standalone comic with photo views',
        () async {
      final requestedPaths = <String>[];
      final client = MockClient((request) async {
        requestedPaths.add(request.url.path);
        return _utf8Response(_comicDetailStandaloneHtml);
      });

      final chapters = await comicChapters(
        host: _testHost,
        id: 413056,
        client: client,
      );

      expect(chapters.comics, isEmpty);
      expect(chapters.currentPage, 1);
      expect(chapters.maxPage, 1);
      expect(requestedPaths, <String>['/photos-index-aid-413056.html']);
    });

    test('comicChapters ignores .ar_wrap recommendations and photo paginator on standalone comic',
        () async {
      final requestedPaths = <String>[];
      final client = MockClient((request) async {
        requestedPaths.add(request.url.path);
        return _utf8Response(_comicDetailStandaloneWithRecsAndPaginatorHtml);
      });

      final chapters = await comicChapters(
        host: _testHost,
        id: 413056,
        client: client,
      );

      expect(chapters.comics, isEmpty);
      expect(chapters.currentPage, 1);
      expect(chapters.maxPage, 1);
      expect(requestedPaths, <String>['/photos-index-aid-413056.html']);
    });

    test('comicChapters parses live .sr_compact series list in order and filters promos/recs',
        () async {
      final requestedPaths = <String>[];
      final client = MockClient((request) async {
        requestedPaths.add(request.url.path);
        return _utf8Response(_comicDetailSeriesCompactHtml);
      });

      final chapters = await comicChapters(
        host: _testHost,
        id: 700000,
        client: client,
      );

      expect(requestedPaths, <String>['/photos-index-aid-700000.html']);
      expect(chapters.currentPage, 1);
      expect(chapters.maxPage, 1);
      expect(chapters.comics, const <ComicSimple>[
        ComicSimple(
          id: 700001,
          cover: '',
          title: '第1話 示例首章',
          favouriteId: 0,
        ),
        ComicSimple(
          id: 700002,
          cover: '',
          title: '第2話 示例次章',
          favouriteId: 0,
        ),
        ComicSimple(
          id: 700003,
          cover: '',
          title: '第3話 终章标题',
          favouriteId: 0,
        ),
      ]);
    });

    test('comicChapters parses live series grid mode (.gallary_wrap.sr_tb) with slide hrefs',
        () async {
      final client = MockClient(
        (request) async => _utf8Response(_comicDetailSeriesGridHtml),
      );

      final chapters = await comicChapters(
        host: _testHost,
        id: 700000,
        client: client,
      );

      expect(chapters.currentPage, 1);
      expect(chapters.maxPage, 1);
      expect(chapters.comics, const <ComicSimple>[
        ComicSimple(
          id: 700001,
          cover: 'https://t4.cdn.example.test/data/t/7000/01/ch1.webp',
          title: '第1話 网格首章',
          favouriteId: 0,
        ),
        ComicSimple(
          id: 700002,
          cover: 'https://t4.cdn.example.test/data/t/7000/02/ch2.webp',
          title: '第2話 网格次章',
          favouriteId: 0,
        ),
      ]);
    });

    test('comicChapters prefers chapters JSON for multi-page series and comicDetail avoids duplicate GETs',
        () async {
      final requestedUris = <String>[];
      final client = MockClient((request) async {
        requestedUris.add('${request.url.path}${request.url.hasQuery ? '?${request.url.query}' : ''}');
        if (request.url.path == '/photos-index-aid-710000.html') {
          return _utf8Response(_comicDetailSeriesPaginatedPage1Html);
        }
        if (request.url.path == '/' &&
            request.url.queryParameters['ctl'] == 'photos' &&
            request.url.queryParameters['act'] == 'chapters' &&
            request.url.queryParameters['sid'] == '710000') {
          return _utf8Response(
            jsonEncode(<String, dynamic>{
              'code': 0,
              'total': 4,
              'list': <Map<String, dynamic>>[
                {'id': 710001, 'idx': 1, 'name': '第1話 JSON'},
                {'id': 710002, 'idx': 2, 'name': '第2話 JSON'},
                {'id': 710003, 'idx': 3, 'name': ''},
                {'id': 710004, 'idx': 4, 'name': '第4話 JSON'},
              ],
            }),
            headers: const <String, String>{'content-type': 'application/json'},
          );
        }
        return _utf8Response('not found', statusCode: 404);
      });

      final detail = await comicDetail(
        host: _testHost,
        id: 710000,
        client: client,
      );

      expect(requestedUris, <String>[
        '/photos-index-aid-710000.html',
        '/?ctl=photos&act=chapters&sid=710000',
      ]);
      expect(detail.info.comicInfo.labels, <String>['分類：同人誌']);
      expect(detail.chapters.comics.map((c) => c.id).toList(), <int>[710001, 710002, 710003, 710004]);
      expect(detail.chapters.comics[2].title, '第 3 話');

      // Single-page series only needs 1 GET total (no chapters JSON needed).
      final singleRequested = <String>[];
      final singleClient = MockClient((request) async {
        singleRequested.add(request.url.path);
        return _utf8Response(_comicDetailSeriesCompactHtml);
      });
      final singleDetail = await comicDetail(
        host: _testHost,
        id: 700000,
        client: singleClient,
      );
      expect(singleRequested, <String>['/photos-index-aid-700000.html']);
      expect(singleDetail.chapters.comics, hasLength(3));
      expect(singleDetail.info.uploader.name, '合集测试者');
      expect(singleDetail.info.comicInfo.description, '合集示例');
    });

    test('comicChapters falls back to HTML pagination when chapters JSON fails or is incomplete, and guards data-pageurl',
        () async {
      final requestedPaths = <String>[];
      final client = MockClient((request) async {
        requestedPaths.add(request.url.path);
        if (request.url.path == '/' &&
            request.url.queryParameters['act'] == 'chapters') {
          // Simulate incomplete JSON (2 < total 4) -> must fall back to HTML pagination.
          return _utf8Response(
            jsonEncode(<String, dynamic>{
              'code': 0,
              'total': 4,
              'list': <Map<String, dynamic>>[
                {'id': 710001, 'idx': 1, 'name': '第1話'},
                {'id': 710002, 'idx': 2, 'name': '第2話'},
              ],
            }),
            headers: const <String, String>{'content-type': 'application/json'},
          );
        }
        if (request.url.path == '/photos-index-aid-710000.html') {
          return _utf8Response(_comicDetailSeriesPaginatedPage1Html);
        }
        if (request.url.path == '/photos-index-aid-710000-page-2.html') {
          return _utf8Response(_comicDetailSeriesPaginatedPage2Html);
        }
        if (request.url.path == '/photos-item-aid-710001.html') {
          return _utf8Response(
            'mReader.initData({"page_url":["http://img5.cdn.example.test/data/7100/01/001.webp"]});',
          );
        }
        if (request.url.path == '/photos-item-aid-710002.html') {
          return _utf8Response(
            'mReader.initData({"page_url":["http://img5.cdn.example.test/data/7100/02/001.webp","http://img5.cdn.example.test/data/7100/02/002.webp"]});',
          );
        }
        return _utf8Response('not found', statusCode: 404);
      });

      final chapters = await comicChapters(
        host: _testHost,
        id: 710000,
        client: client,
      );

      expect(requestedPaths, <String>[
        '/photos-index-aid-710000.html',
        '/',
        '/photos-index-aid-710000-page-2.html',
      ]);
      expect(chapters.currentPage, 1);
      expect(chapters.maxPage, 2);
      expect(
        chapters.comics.map((c) => c.id).toList(),
        <int>[710001, 710002, 710003, 710004],
      );

      // Verify chapter switching loads distinct chapter page lists.
      final ch1Pages = await comicPages(
        host: _testHost,
        id: chapters.comics[0].id,
        client: client,
      );
      final ch2Pages = await comicPages(
        host: _testHost,
        id: chapters.comics[1].id,
        client: client,
      );
      expect(ch1Pages.pages, hasLength(1));
      expect(ch2Pages.pages, hasLength(2));
      expect(
        ch1Pages.pages.map((p) => p.url).toSet().intersection(
              ch2Pages.pages.map((p) => p.url).toSet(),
            ),
        isEmpty,
      );

      // External data-pageurl must never be followed; must fall back to same-origin path.
      final guardedPaths = <String>[];
      final guardedClient = MockClient((request) async {
        guardedPaths.add(request.url.toString());
        if (request.url.path == '/' &&
            request.url.queryParameters['act'] == 'chapters') {
          return _utf8Response('{"code":404}', statusCode: 404);
        }
        if (request.url.path == '/photos-index-aid-710000.html') {
          return _utf8Response(
            _comicDetailSeriesPaginatedPage1Html.replaceFirst(
              '/photos-index-aid-710000-page-%5B%23page%23%5D.html',
              'https://promo.external.test/photos-index-aid-710000-page-[#page#].html',
            ),
          );
        }
        return _utf8Response(_comicDetailSeriesPaginatedPage2Html);
      });

      final guarded = await comicChapters(
        host: _testHost,
        id: 710000,
        client: guardedClient,
      );
      expect(guarded.comics.map((c) => c.id).toList(), <int>[710001, 710002, 710003, 710004]);
      expect(guardedPaths, <String>[
        '$_testHost/photos-index-aid-710000.html',
        '$_testHost/?ctl=photos&act=chapters&sid=710000',
        '$_testHost/photos-index-aid-710000-page-2.html',
      ]);
    });

    test('comicChapters never silently drops chapters on maxPages cap or stalled HTML pagination',
        () async {
      // 1. maxPage exceeds maxPages when chapters JSON is unavailable -> throw SiteParseException.
      final capClient = MockClient((request) async {
        if (request.url.path == '/photos-index-aid-710000.html') {
          return _utf8Response(_comicDetailSeriesPaginatedPage1Html);
        }
        return _utf8Response('not found', statusCode: 404);
      });
      await expectLater(
        comicChapters(host: _testHost, id: 710000, maxPages: 1, client: capClient),
        throwsA(isA<SiteParseException>()),
      );

      // 2. Page 2 repeats page 1 chapters (added == 0 while merged < data-total) -> throw SiteParseException.
      final stalledClient = MockClient((request) async {
        if (request.url.path == '/photos-index-aid-710000.html') {
          return _utf8Response(_comicDetailSeriesPaginatedPage1Html);
        }
        if (request.url.path == '/photos-index-aid-710000-page-2.html') {
          return _utf8Response(_comicDetailSeriesPaginatedPage1Html);
        }
        return _utf8Response('not found', statusCode: 404);
      });
      await expectLater(
        comicChapters(host: _testHost, id: 710000, client: stalledClient),
        throwsA(isA<SiteParseException>()),
      );

      // 3. Page 2 only yields 1 new chapter (total 3 < data-total 4) -> throw SiteParseException.
      final shortClient = MockClient((request) async {
        if (request.url.path == '/photos-index-aid-710000.html') {
          return _utf8Response(_comicDetailSeriesPaginatedPage1Html);
        }
        if (request.url.path == '/photos-index-aid-710000-page-2.html') {
          return _utf8Response(
            _comicDetailSeriesPaginatedPage2Html.replaceFirst(
              '<a class="tagshow" data-chid="710004" href="/photos-slide-aid-710004-sid-710000.html" title="第4話">第4話</a>',
              '',
            ),
          );
        }
        return _utf8Response('not found', statusCode: 404);
      });
      await expectLater(
        comicChapters(host: _testHost, id: 710000, client: shortClient),
        throwsA(isA<SiteParseException>()),
      );
    });

    test('comicChapters extracts valid child chapters for collection sample',
        () async {
      final client = MockClient(
        (request) async => _utf8Response(_comicDetailCollectionHtml),
      );

      final chapters = await comicChapters(
        host: _testHost,
        id: 600000,
        client: client,
      );

      expect(chapters.comics, const <ComicSimple>[
        ComicSimple(
          id: 600001,
          cover: 'https://t4.cdn.example.test/data/t/6000/01/ch1.webp',
          title: '第 1 话',
          favouriteId: 0,
        ),
        ComicSimple(
          id: 600002,
          cover: 'https://t4.cdn.example.test/data/t/6000/02/ch2.webp',
          title: '第 2 话',
          favouriteId: 0,
        ),
      ]);
    });

    test('comicChapters throws SiteParseException on abnormal detail HTML',
        () async {
      final client = MockClient(
        (request) async => _utf8Response('<html><body>broken</body></html>'),
      );

      await expectLater(
        comicChapters(host: _testHost, id: 600000, client: client),
        throwsA(isA<SiteParseException>()),
      );
    });
  });

  group('comicPages mReader.initData JSON extraction', () {
    test('extracts JSON without JS execution, upgrades HTTP to HTTPS, and keeps signatures',
        () async {
      Uri? requested;
      final client = MockClient((request) async {
        requested = request.url;
        return _utf8Response(
          _readerInitDataScript,
          headers: const <String, String>{
            'content-type': 'application/javascript',
          },
        );
      });

      final result = await comicPages(
        host: _testHost,
        id: 413056,
        client: client,
      );

      expect(requested?.path, '/photos-item-aid-413056.html');
      expect(result.pages, const <ComicPage>[
        ComicPage(
          caption: '001',
          url:
              'https://img5.cdn.example.test/data/4130/56/001.webp?verify=1734000000-abc%2Bdef%3D',
        ),
        ComicPage(
          caption: '002 } ); caption',
          url:
              'https://img5.cdn.example.test/data/4130/56/002.webp?verify=sig%7D1);ok',
        ),
        ComicPage(
          caption: '003',
          url:
              'https://img5.cdn.example.test/data/4130/56/003.jpg?verify=keep_me&t=9',
        ),
      ]);
    });

    test('parses minimal mReader.initData payload without captions', () async {
      final client = MockClient(
        (request) async => _utf8Response(
          'mReader.initData({"page_url":["http://img5.cdn.example.test/data/4130/56/001.webp?verify=xxx"]});',
        ),
      );

      final result = await comicPages(
        host: _testHost,
        id: 413056,
        client: client,
      );

      expect(result.pages, const <ComicPage>[
        ComicPage(
          caption: '',
          url:
              'https://img5.cdn.example.test/data/4130/56/001.webp?verify=xxx',
        ),
      ]);
    });

    test('parses mReader.initData with nested trailing commas without altering strings',
        () async {
      final compactSampleClient = MockClient(
        (request) async => _utf8Response(
          'mReader.initData({"page_url":["http://img5.cdn.example.test/data/4130/56/001.webp?verify=X",],"page_size":[[1360,1920],],"chapter_type":0});',
        ),
      );

      final compactResult = await comicPages(
        host: _testHost,
        id: 413056,
        client: compactSampleClient,
      );
      expect(compactResult.pages, const <ComicPage>[
        ComicPage(
          caption: '',
          url: 'https://img5.cdn.example.test/data/4130/56/001.webp?verify=X',
        ),
      ]);

      final nestedAndEscapedClient = MockClient(
        (request) async => _utf8Response(r'''
mReader.initData({
  "page_caption": [
    "001 ,] ,} \",] keep\\",
    "002 , } plain",
  ],
  "page_url": [
    "http://img5.cdn.example.test/data/4130/56/001.webp?verify=1734000000-a,b%2B%3D,",
    "http://img5.cdn.example.test/data/4130/56/002.webp?verify=keep_sig_2",
  ],
  "page_size": [
    [1360, 1920,],
    [1360, 1920, ],
  ],
  "chapter_type": 0,
});
'''),
      );

      final nestedResult = await comicPages(
        host: _testHost,
        id: 413056,
        client: nestedAndEscapedClient,
      );
      expect(nestedResult.pages, const <ComicPage>[
        ComicPage(
          caption: '001 ,] ,} ",] keep\\',
          url:
              'https://img5.cdn.example.test/data/4130/56/001.webp?verify=1734000000-a,b%2B%3D,',
        ),
        ComicPage(
          caption: '002 , } plain',
          url:
              'https://img5.cdn.example.test/data/4130/56/002.webp?verify=keep_sig_2',
        ),
      ]);
    });

    test('throws SiteParseException on missing, empty, or non-JSON JS payload',
        () async {
      final nonJsonClient = MockClient(
        (request) async => _utf8Response(
          'mReader.initData({"page_url": [alert("xss"),]});',
        ),
      );
      await expectLater(
        comicPages(host: _testHost, id: 413056, client: nonJsonClient),
        throwsA(isA<SiteParseException>()),
      );

      final emptyArrayClient = MockClient(
        (request) async => _utf8Response('mReader.initData({"page_url":[]});'),
      );
      await expectLater(
        comicPages(host: _testHost, id: 413056, client: emptyArrayClient),
        throwsA(isA<SiteParseException>()),
      );

      final doubleCommaClient = MockClient(
        (request) async => _utf8Response(
          'mReader.initData({"page_url":["http://img5.cdn.example.test/data/4130/56/001.webp",,]});',
        ),
      );
      await expectLater(
        comicPages(host: _testHost, id: 413056, client: doubleCommaClient),
        throwsA(isA<SiteParseException>()),
      );

      final strayCommaClient = MockClient(
        (request) async => _utf8Response('mReader.initData({"page_url":[,]});'),
      );
      await expectLater(
        comicPages(host: _testHost, id: 413056, client: strayCommaClient),
        throwsA(isA<SiteParseException>()),
      );

      final onlyBlockedClient = MockClient(
        (request) async => _utf8Response(
          'mReader.initData({"page_url":["javascript:alert(1)","https://ads.external.test/banner.webp"]});',
        ),
      );
      await expectLater(
        comicPages(host: _testHost, id: 413056, client: onlyBlockedClient),
        throwsA(isA<SiteParseException>()),
      );

      final missingCallClient = MockClient(
        (request) async => _utf8Response('<html><body>maintenance</body></html>'),
      );
      await expectLater(
        comicPages(host: _testHost, id: 413056, client: missingCallClient),
        throwsA(isA<SiteParseException>()),
      );
    });
  });
}

const String _listHtmlPage1 = '''
<!doctype html>
<html>
<body>
  <div id="bodywrap">
    <div class="gallary_wrap">
      <ul class="cc">
        <li class="li gallary_item">
          <div class="pic_box">
            <a href="/photos-index-aid-413056.html" title="示例作品一 [漢化]">
              <img src="//t4.cdn.example.test/data/t/4130/56/001.webp" />
            </a>
          </div>
          <div class="info">
            <div class="title">
              <a href="/photos-index-aid-413056.html" title="示例作品一 [漢化]">示例作品一 [漢化]</a>
            </div>
          </div>
        </li>
        <li class="li gallary_item">
          <div class="pic_box">
            <a href="/photos-index-aid-413057.html" title="示例作品二 &amp; 特别篇">
              <img src="http://t4.cdn.example.test/data/t/4130/57/002.webp?sig=k1" />
            </a>
          </div>
        </li>
      </ul>
    </div>
    <div class="f_left paginator">
      <span class="thispage">1</span>
      <a href="/albums-index-page-2.html">2</a>
      <span class="break">...</span>
      <a href="/albums-index-page-50.html">50</a>
      <span class="next"><a href="/albums-index-page-2.html">後頁&gt;</a></span>
    </div>
  </div>
</body>
</html>
''';

const String _listHtmlPage21 = '''
<!doctype html>
<html>
<body>
  <div class="gallary_wrap">
    <ul class="cc">
      <li class="li gallary_item">
        <div class="pic_box">
          <a href="/photos-index-aid-412021.html" title="第二十一页示例">
            <img src="//t4.cdn.example.test/data/t/4120/21/cover.webp" />
          </a>
        </div>
      </li>
    </ul>
  </div>
  <div class="f_left paginator">
    <span class="prev"><a href="/albums-index-page-20.html">&lt;前頁</a></span>
    <a href="/albums-index-page-1.html">1</a>
    <a href="/albums-index-page-20.html">20</a>
    <span class="thispage">21</span>
    <a href="/albums-index-page-22.html">22</a>
    <a href="/albums-index-page-50.html">50</a>
  </div>
</body>
</html>
''';

const String _listHtmlLastPage50 = '''
<!doctype html>
<html>
<body>
  <div class="gallary_wrap">
    <ul class="cc">
      <li class="li gallary_item">
        <div class="pic_box">
          <a href="/photos-index-aid-410050.html" title="末页示例">
            <img src="//t4.cdn.example.test/data/t/4100/50/cover.webp" />
          </a>
        </div>
      </li>
    </ul>
  </div>
  <div class="f_left paginator">
    <span class="prev"><a href="/albums-index-page-49.html">&lt;前頁</a></span>
    <a href="/albums-index-page-1.html">1</a>
    <a href="/albums-index-page-49.html">49</a>
    <span class="thispage">50</span>
    <span class="next">後頁&gt;</span>
  </div>
</body>
</html>
''';

const String _searchHtmlPage2 = '''
<!doctype html>
<html>
<body>
  <form action="/search/" method="get"><input name="q" value="示例 关键词" /></form>
  <div class="gallary_wrap">
    <ul class="cc">
      <li class="li gallary_item">
        <div class="pic_box">
          <a href="/photos-index-aid-413099.html" title="示例 关键词 命中结果">
            <img src="//t4.cdn.example.test/data/t/4130/99/search.webp" />
          </a>
        </div>
      </li>
    </ul>
  </div>
  <div class="f_left paginator">
    <a href="/search/?q=%E7%A4%BA%E4%BE%8B&amp;f=_all&amp;s=create_time_DESC&amp;syn=yes&amp;p=1">1</a>
    <span class="thispage">2</span>
    <a href="/search/?q=%E7%A4%BA%E4%BE%8B&amp;f=_all&amp;s=create_time_DESC&amp;syn=yes&amp;p=12">12</a>
  </div>
</body>
</html>
''';

const String _searchCursorPage1Html = '''
<!doctype html>
<html>
<body>
  <div class="gallary_wrap">
    <ul class="cc">
      <li class="li gallary_item">
        <div class="pic_box">
          <a href="/photos-index-aid-413077.html" title="游标第一页">
            <img src="//t4.cdn.example.test/data/t/4130/77/cover.webp" />
          </a>
        </div>
      </li>
    </ul>
  </div>
  <div class="f_left paginator">
    <span class="thispage">1</span>
    <a href="/search/index.php?q=%E6%BC%A2%E5%8C%96&amp;f=_all&amp;s=heat_week_DESC&amp;syn=yes&amp;p=2&amp;c=a~0~1797142064413077~0">2</a>
    <a href="/search/index.php?q=%E6%BC%A2%E5%8C%96&amp;f=_all&amp;s=heat_week_DESC&amp;syn=yes&amp;p=10&amp;c=a~0~1797142064413077~8">10</a>
    <a href="https://promo.external.test/search/index.php?p=99&amp;c=evil">99</a>
  </div>
</body>
</html>
''';

const String _searchCursorPage10Html = '''
<!doctype html>
<html>
<body>
  <div class="gallary_wrap">
    <ul class="cc">
      <li class="li gallary_item">
        <div class="pic_box">
          <a href="/photos-index-aid-412012.html" title="游标第十页">
            <img src="//t4.cdn.example.test/data/t/4120/12/cover.webp" />
          </a>
        </div>
      </li>
    </ul>
  </div>
  <div class="f_left paginator">
    <a href="/search/index.php?q=%E6%BC%A2%E5%8C%96&amp;f=_all&amp;s=heat_week_DESC&amp;syn=yes&amp;p=9&amp;c=b~0~1796892022412012~0">9</a>
    <span class="thispage">10</span>
    <a href="/search/index.php?q=%E6%BC%A2%E5%8C%96&amp;f=_all&amp;s=heat_week_DESC&amp;syn=yes&amp;p=11&amp;c=a~0~1796837835411897~0">11</a>
    <a href="/search/index.php?q=%E6%BC%A2%E5%8C%96&amp;f=_all&amp;s=heat_week_DESC&amp;syn=yes&amp;p=14&amp;c=a~0~1796837835411897~3">14</a>
  </div>
</body>
</html>
''';

const String _searchCursorPage11Html = '''
<!doctype html>
<html>
<body>
  <div class="gallary_wrap">
    <ul class="cc">
      <li class="li gallary_item">
        <div class="pic_box">
          <a href="/photos-index-aid-411896.html" title="游标第十一页">
            <img src="//t4.cdn.example.test/data/t/4118/96/cover.webp" />
          </a>
        </div>
      </li>
    </ul>
  </div>
  <div class="f_left paginator">
    <a href="/search/index.php?q=%E6%BC%A2%E5%8C%96&amp;f=_all&amp;s=heat_week_DESC&amp;syn=yes&amp;p=10&amp;c=b~0~1796837835411896~0">10</a>
    <span class="thispage">11</span>
    <a href="/search/index.php?q=%E6%BC%A2%E5%8C%96&amp;f=_all&amp;s=heat_week_DESC&amp;syn=yes&amp;p=15&amp;c=a~0~1796800000411800~3">15</a>
  </div>
</body>
</html>
''';

const String _emptySearchHtml = '''
<!doctype html>
<html>
<body>
  <form action="/search/" method="get"><input name="q" value="无结果关键词" /></form>
  <div class="gallary_wrap">
    <ul class="cc"></ul>
  </div>
</body>
</html>
''';

const String _mixedPromoListHtml = '''
<!doctype html>
<html>
<body>
  <div class="banner">
    <a href="https://promo.external.test/top"><img src="https://promo.external.test/top.jpg" /></a>
  </div>
  <script src="https://tracker.external.test/analytics.js"></script>
  <div class="gallary_wrap">
    <ul class="cc">
      <li class="li gallary_item">
        <div class="pic_box">
          <a href="https://promo.external.test/click" title="外部推广一">
            <img src="//t4.cdn.example.test/data/t/9999/01/ad.webp" />
          </a>
        </div>
      </li>
      <li class="li gallary_item">
        <div class="pic_box">
          <a href="/photos-index-aid-500001.html" title="正常作品甲">
            <img src="//t4.cdn.example.test/data/t/5000/01/cover1.webp" />
          </a>
        </div>
      </li>
      <li class="li gallary_item">
        <div class="pic_box">
          <a href="https://evil.external.test/photos-index-aid-999999.html" title="跨域伪装卡">
            <img src="//t4.cdn.example.test/data/t/9999/99/spoof.webp" />
          </a>
        </div>
      </li>
      <li class="li gallary_item">
        <div class="pic_box">
          <a href="/go.php?url=https://promo.external.test" title="站内跳转推广">
            <img src="//t4.cdn.example.test/data/t/9999/02/go.webp" />
          </a>
        </div>
      </li>
      <li class="li gallary_item ad_item">
        <div class="pic_box">
          <a href="/photos-index-aid-999998.html" title="带广告类的卡片">
            <img src="//t4.cdn.example.test/data/t/9999/98/adclass.webp" />
          </a>
        </div>
      </li>
      <li class="li gallary_item">
        <div class="pic_box">
          <a href="/photos-index-aid-500002.html" title="正常作品乙">
            <img src="http://t4.cdn.example.test/data/t/5000/02/cover2.jpg" />
          </a>
        </div>
      </li>
      <li class="li gallary_item">
        <div class="pic_box">
          <a href="/photos-index-aid-500001.html" title="重复卡片应去重">
            <img src="//t4.cdn.example.test/data/t/5000/01/cover1.webp" />
          </a>
        </div>
      </li>
      <li class="li gallary_item">
        <div class="pic_box">
          <a href="/photos-index-aid-999997.html" title="追踪像素假卡">
            <img src="data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7" />
          </a>
        </div>
      </li>
      <li class="li gallary_item">
        <div class="pic_box">
          <a href="/photos-index-aid-999996.html" title="广告图床假卡">
            <img src="https://ads.external.test/banner/promo.webp" />
          </a>
        </div>
      </li>
      <li class="li gallary_item">
        <div class="pic_box">
          <a href="/photos-index-aid-500003.html" title="正常作品丙">
            <img src="/data/t/5000/03/cover3.png" />
          </a>
        </div>
      </li>
    </ul>
  </div>
  <div class="f_left paginator">
    <span class="thispage">1</span>
    <a href="/albums-index-page-24.html">24</a>
    <a href="https://promo.external.test/albums-index-page-99999.html">99999</a>
  </div>
</body>
</html>
''';

const String _onlyPromoCardsHtml = '''
<!doctype html>
<html>
<body>
  <div class="gallary_wrap">
    <ul class="cc">
      <li class="li gallary_item">
        <div class="pic_box">
          <a href="https://promo.external.test/click" title="纯推广">
            <img src="https://promo.external.test/ad.webp" />
          </a>
        </div>
      </li>
    </ul>
  </div>
</body>
</html>
''';

const String _comicDetailStandaloneHtml = '''
<!doctype html>
<html>
<body>
  <div class="asTB">
    <div class="asTBcell uwconn">
      <label>分類：同人誌 &amp; 漢化</label>
      <label>頁數：24P</label>
      <div class="addtags">
        標籤：
        <a class="tagshow" href="/albums-index-tag-%E6%BC%A2%E5%8C%96.html">漢化</a>
        <a class="tagshow" href="/albums-index-tag-%E5%85%A8%E5%BD%A9.html">全彩</a>
        <a class="tagshow" href="https://promo.external.test/albums-index-tag-ad.html">外链推广标签</a>
        <a class="tagadd" href="javascript:void(0);">+</a>
      </div>
      <p>簡介：脱敏测试简介第一行</p>
    </div>
    <div class="asTBcell uwuinfo">
      <a href="/albums-index-uid-12345.html"><img src="//t4.cdn.example.test/avatar/1.png" /></a>
      <p>测试上传者</p>
    </div>
  </div>
  <div class="gallary_wrap">
    <ul class="cc">
      <li class="li gallary_item">
        <div class="pic_box">
          <a href="/photos-view-id-900001.html" title="001">
            <img src="//t4.cdn.example.test/data/t/4130/56/001.webp" />
          </a>
        </div>
      </li>
    </ul>
  </div>
</body>
</html>
''';

const String _comicDetailCollectionHtml = '''
<!doctype html>
<html>
<body>
  <div class="asTB">
    <div class="asTBcell uwconn">
      <label>分類：單行本</label>
      <p>簡介：测试合集</p>
    </div>
    <div class="asTBcell uwuinfo">
      <p>合集上传者</p>
    </div>
  </div>
  <div class="gallary_wrap">
    <ul class="cc">
      <li class="li gallary_item">
        <div class="pic_box">
          <a href="/photos-index-aid-600000.html" title="自身链接应忽略">
            <img src="//t4.cdn.example.test/data/t/6000/00/self.webp" />
          </a>
        </div>
      </li>
      <li class="li gallary_item">
        <div class="pic_box">
          <a href="/photos-index-aid-600001.html" title="第 1 话">
            <img src="//t4.cdn.example.test/data/t/6000/01/ch1.webp" />
          </a>
        </div>
      </li>
      <li class="li gallary_item">
        <div class="pic_box">
          <a href="https://promo.external.test/photos-index-aid-699999.html" title="外链推广话">
            <img src="//t4.cdn.example.test/data/t/6999/99/ad.webp" />
          </a>
        </div>
      </li>
      <li class="li gallary_item">
        <div class="pic_box">
          <a href="/photos-index-aid-600002.html" title="第 2 话">
            <img src="http://t4.cdn.example.test/data/t/6000/02/ch2.webp" />
          </a>
        </div>
      </li>
    </ul>
  </div>
</body>
</html>
''';

const String _comicDetailStandaloneWithRecsAndPaginatorHtml = '''
<!doctype html>
<html>
<body>
  <div class="asTB">
    <div class="asTBcell uwconn">
      <label>分類：同人誌</label>
      <p>簡介：单本含推荐与多页预览</p>
    </div>
  </div>
  <div class="gallary_wrap">
    <ul class="cc">
      <li class="li gallary_item">
        <div class="pic_box">
          <a href="/photos-view-id-900001.html" title="001">
            <img src="//t4.cdn.example.test/data/t/4130/56/001.webp" />
          </a>
        </div>
      </li>
    </ul>
  </div>
  <div class="bot_toolbar cc">
    <div class="f_left paginator">
      <span class="thispage">1</span>
      <a href="/photos-index-page-2-aid-413056.html">2</a>
      <a href="/photos-index-page-54-aid-413056.html">54</a>
    </div>
  </div>
  <div class="ar_wrap">
    <div class="ar_hd">看過這本的人也看了</div>
    <div class="ar_grid">
      <a class="ar_item" href="/photos-index-aid-888881.html" title="推荐作品甲">
        <div class="ar_cover"><img src="//t4.cdn.example.test/data/t/8888/81/001.webp" /></div>
        <div class="ar_title">推荐作品甲</div>
      </a>
    </div>
  </div>
</body>
</html>
''';

const String _comicDetailSeriesCompactHtml = '''
<!doctype html>
<html>
<body>
  <div class="asTB">
    <div class="asTBcell uwconn">
      <label>分類：同人誌</label>
      <p>簡介：合集示例</p>
    </div>
    <div class="asTBcell uwuinfo">
      <p>合集测试者</p>
    </div>
  </div>
  <div class="cc filter sr_filter" id="sr_pub" data-order="asc" data-mode="list" data-aid="700000" data-page="1" data-total="3" data-per="12" data-pageurl="/photos-index-aid-700000-page-%5B%23page%23%5D.html">
    <span class="sr_label">章節目錄：</span>
  </div>
  <div class="sr_compact">
    <a class="tagshow" data-chid="700001" href="/photos-slide-aid-700001-sid-700000.html" title="第1話《完整工具提示》 24P">第1話 示例首章</a>
    <a class="tagshow" data-chid="700000" href="/photos-slide-aid-700000-sid-700000.html" title="自身应忽略">自身应忽略</a>
    <a class="tagshow" data-chid="700002" href="/photos-slide-aid-700002-sid-700000.html" title="第2話《完整工具提示》 19P">第2話 示例次章</a>
    <a class="tagshow" data-chid="700002" href="/photos-slide-aid-700002-sid-700000.html" title="重复章节应去重">重复章节应去重</a>
    <a class="tagshow" data-chid="700099" href="https://promo.external.test/photos-slide-aid-700099-sid-700000.html" title="外链推广">外链推广</a>
    <a class="tagshow" data-chid="700098" href="/photos-slide-aid-700098-sid-999999.html" title="跨合集链接">跨合集链接</a>
    <a class="tagshow" data-chid="700097" href="/photos-slide-aid-700096-sid-700000.html" title="chid不一致">chid不一致</a>
    <a class="tagshow" data-chid="700003" href="/photos-slide-aid-700003-sid-700000.html" title="第3話 终章标题"></a>
    <div class="clear"></div>
  </div>
  <div class="bot_toolbar cc">
    <div class="f_left paginator"><span class="thispage">1</span></div>
    <div class="f_right sr_count">共 3 話</div>
  </div>
  <div class="ar_wrap">
    <div class="ar_grid">
      <a class="ar_item" href="/photos-index-aid-888882.html" title="推荐不应混入章节">
        <div class="ar_title">推荐不应混入章节</div>
      </a>
    </div>
  </div>
</body>
</html>
''';

const String _comicDetailSeriesGridHtml = '''
<!doctype html>
<html>
<body>
  <div class="asTB">
    <div class="asTBcell uwconn">
      <label>分類：同人誌</label>
      <p>簡介：网格合集示例</p>
    </div>
  </div>
  <div class="cc filter sr_filter" id="sr_pub" data-order="asc" data-mode="grid" data-aid="700000" data-page="1" data-total="2" data-per="12" data-pageurl="/photos-index-aid-700000-page-%5B%23page%23%5D-mode-grid.html"></div>
  <div class="gallary_wrap tb sr_tb">
    <ul class="cc">
      <li class="li tb gallary_item" data-chid="700001">
        <div class="pic_box tb">
          <a href="/photos-slide-aid-700001-sid-700000.html" title="第1話 网格首章">
            <img src="//t4.cdn.example.test/data/t/7000/01/ch1.webp" />
            <span class="sr_ep">第1話</span>
          </a>
        </div>
        <div class="info">
          <div class="title tb"><span class="name tb"><a href="/photos-slide-aid-700001-sid-700000.html" title="第1話 网格首章">第1話 网格首章</a></span></div>
        </div>
      </li>
      <li class="li tb gallary_item" data-chid="700099">
        <div class="pic_box tb">
          <a href="https://promo.external.test/photos-slide-aid-700099-sid-700000.html" title="网格外链推广">
            <img src="//t4.cdn.example.test/data/t/7000/99/ad.webp" />
          </a>
        </div>
      </li>
      <li class="li tb gallary_item" data-chid="700002">
        <div class="pic_box tb">
          <a href="/photos-slide-aid-700002-sid-700000.html" title="第2話 网格次章">
            <img src="http://t4.cdn.example.test/data/t/7000/02/ch2.webp" />
            <span class="sr_ep">第2話</span>
          </a>
        </div>
        <div class="info">
          <div class="title tb"><span class="name tb"><a href="/photos-slide-aid-700002-sid-700000.html" title="第2話 网格次章">第2話 网格次章</a></span></div>
        </div>
      </li>
    </ul>
  </div>
  <div class="ar_wrap">
    <div class="ar_grid">
      <a class="ar_item" href="/photos-index-aid-888883.html" title="推荐不应混入章节">
        <div class="ar_title">推荐不应混入章节</div>
      </a>
    </div>
  </div>
</body>
</html>
''';

const String _comicDetailSeriesPaginatedPage1Html = '''
<!doctype html>
<html>
<body>
  <div class="asTB">
    <div class="asTBcell uwconn"><label>分類：同人誌</label></div>
  </div>
  <div class="cc filter sr_filter" id="sr_pub" data-order="asc" data-mode="list" data-aid="710000" data-page="1" data-total="4" data-per="2" data-pageurl="/photos-index-aid-710000-page-%5B%23page%23%5D.html"></div>
  <div class="sr_compact">
    <a class="tagshow" data-chid="710001" href="/photos-slide-aid-710001-sid-710000.html" title="第1話">第1話</a>
    <a class="tagshow" data-chid="710002" href="/photos-slide-aid-710002-sid-710000.html" title="第2話">第2話</a>
  </div>
  <div class="bot_toolbar cc">
    <div class="f_left paginator">
      <span class="thispage">1</span>
      <a href="/photos-index-aid-710000-page-2.html">2</a>
    </div>
  </div>
</body>
</html>
''';

const String _comicDetailSeriesPaginatedPage2Html = '''
<!doctype html>
<html>
<body>
  <div class="asTB">
    <div class="asTBcell uwconn"><label>分類：同人誌</label></div>
  </div>
  <div class="cc filter sr_filter" id="sr_pub" data-order="asc" data-mode="list" data-aid="710000" data-page="2" data-total="4" data-per="2" data-pageurl="/photos-index-aid-710000-page-%5B%23page%23%5D.html"></div>
  <div class="sr_compact">
    <a class="tagshow" data-chid="710002" href="/photos-slide-aid-710002-sid-710000.html" title="跨页重复第2話">第2話</a>
    <a class="tagshow" data-chid="710003" href="/photos-slide-aid-710003-sid-710000.html" title="第3話">第3話</a>
    <a class="tagshow" data-chid="710004" href="/photos-slide-aid-710004-sid-710000.html" title="第4話">第4話</a>
  </div>
  <div class="bot_toolbar cc">
    <div class="f_left paginator">
      <a href="/photos-index-aid-710000.html">1</a>
      <span class="thispage">2</span>
    </div>
  </div>
</body>
</html>
''';

const String _readerInitDataScript = r'''
// comment mentioning mReader.initData({not_json});
var _ignored = "noop";
mReader.initData({
  "aid": 413056,
  "page_caption": ["001", "ignored_ad", "002 } ); caption", "ignored_js", "003"],
  "page_url": [
    "http:\/\/img5.cdn.example.test\/data\/4130\/56\/001.webp?verify=1734000000-abc%2Bdef%3D",
    "https://ads.external.test/banner/slot1.webp",
    "//img5.cdn.example.test/data/4130/56/002.webp?verify=sig%7D1);ok",
    "javascript:alert(1)",
    "http://img5.cdn.example.test:80/data/4130/56/003.jpg?verify=keep_me&t=9"
  ]
});
''';
