import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/site.dart';
import 'package:wnacg/basic/entities.dart';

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

const String _standaloneHtml = '''
<!doctype html>
<html>
<body>
  <div class="asTB">
    <div class="asTBcell uwthumb"><img src="////t4.wnimg2.cfd/data/t/4130/56/cover.webp" /></div>
    <div class="asTBcell uwconn">
      <label>分類：同人誌 &amp; 漢化</label>
      <label>頁數：24P</label>
      <a class="tagshow" href="/albums-index-tag-%E6%BC%A2%E5%8C%96.html">漢化</a>
      <p>簡介：脱敏测试简介第一行</p>
    </div>
    <div class="asTBcell uwuinfo"><p>测试上传者</p></div>
  </div>
  <div class="gallary_wrap">
    <ul class="cc">
      <li class="li gallary_item">
        <div class="pic_box"><a href="/photos-view-id-900001.html"><img src="//t4.wnimg2.cfd/data/t/4130/56/001.webp" /></a></div>
        <div class="info"><div class="title"><span class="name">001</span></div></div>
      </li>
      <li class="li gallary_item">
        <div class="pic_box"><a href="/photos-view-id-900002.html"><img src="//t4.wnimg2.cfd/data/t/4130/56/002.webp" /></a></div>
        <div class="info"><div class="title"><span class="name">002</span></div></div>
      </li>
    </ul>
  </div>
</body>
</html>
''';

const String _seriesPage1Html = '''
<!doctype html>
<html>
<body>
  <div class="asTB">
    <div class="asTBcell uwthumb"><img src="//t4.wnimg2.cfd/data/t/7100/00/cover.webp" /></div>
    <div class="asTBcell uwconn">
      <label>分類：同人誌</label>
      <p>簡介：分页合集示例</p>
    </div>
    <div class="asTBcell uwuinfo"><p>分页合集上传者</p></div>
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

const String _seriesPage2Html = '''
<!doctype html>
<html>
<body>
  <div class="asTB">
    <div class="asTBcell uwconn">
      <label>分類：同人誌</label>
    </div>
  </div>
  <div class="cc filter sr_filter" id="sr_pub" data-order="asc" data-mode="list" data-aid="710000" data-page="2" data-total="4" data-per="2" data-pageurl="/photos-index-aid-710000-page-%5B%23page%23%5D.html"></div>
  <div class="sr_compact">
    <a class="tagshow" data-chid="710003" href="/photos-slide-aid-710003-sid-710000.html" title="第3話">第3話</a>
    <a class="tagshow" data-chid="710004" href="/photos-slide-aid-710004-sid-710000.html" title="第4話">第4話</a>
  </div>
  <div class="bot_toolbar cc">
    <div class="f_left paginator">
      <a href="/photos-index-aid-710000-page-1.html">1</a>
      <span class="thispage">2</span>
    </div>
  </div>
</body>
</html>
''';

void main() {
  tearDown(() {
    setSiteHttpClient(null);
    setSiteHtmlParseRunnerForTest(null);
    closeSiteHttpClient();
  });

  group('single-pass comic detail and chapter HTML parsing', () {
    test(
      'comicDetail and comicChapters parse each HTML response once and honor offload threshold',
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

        // 1. Small standalone detail (< 32 KiB) -> single inline parse.
        final smallClient = MockClient(
          (request) async => _utf8Response(_standaloneHtml),
        );
        await comicDetail(host: _testHost, id: 413056, client: smallClient);
        expect(offloadCalls, <bool>[false]);

        // 2. Small comicChapters (< 32 KiB) -> single inline parse.
        offloadCalls.clear();
        await comicChapters(host: _testHost, id: 413056, client: smallClient);
        expect(offloadCalls, <bool>[false]);

        // 3. Large standalone detail (>= 32 KiB) -> single offloaded parse.
        final padding = '<!-- ${'x' * defaultSiteHtmlIsolateOffloadBytes} -->';
        final largeStandaloneHtml = _standaloneHtml.replaceFirst(
          '</body>',
          '$padding</body>',
        );
        final largeClient = MockClient(
          (request) async => _utf8Response(largeStandaloneHtml),
        );
        offloadCalls.clear();
        await comicDetail(host: _testHost, id: 413056, client: largeClient);
        expect(offloadCalls, <bool>[true]);

        // 4. Multi-byte UTF-8 HTML whose UTF-16 length < 32 KiB but UTF-8 byte
        //    length >= 32 KiB still triggers offload.
        final cjkPadding =
            '<!-- ${'漢' * (defaultSiteHtmlIsolateOffloadBytes ~/ 3 + 16)} -->';
        final cjkHtml = _standaloneHtml.replaceFirst(
          '</body>',
          '$cjkPadding</body>',
        );
        expect(cjkHtml.length, lessThan(defaultSiteHtmlIsolateOffloadBytes));
        expect(
          utf8.encode(cjkHtml).length,
          greaterThanOrEqualTo(defaultSiteHtmlIsolateOffloadBytes),
        );
        final cjkClient = MockClient((request) async => _utf8Response(cjkHtml));
        offloadCalls.clear();
        await comicDetail(host: _testHost, id: 413056, client: cjkClient);
        expect(offloadCalls, <bool>[true]);

        // 5. Paginated HTML fallback: page 1 small (inline), page 2 large
        //    (offloaded) -> exactly 1 parse per fetched HTML response.
        final largePage2Html = _seriesPage2Html.replaceFirst(
          '</body>',
          '$padding</body>',
        );
        final paginatedClient = MockClient((request) async {
          if (request.url.path == '/' &&
              request.url.queryParameters['act'] == 'chapters') {
            return _utf8Response('{"code":404}', statusCode: 404);
          }
          if (request.url.path == '/photos-index-aid-710000.html') {
            return _utf8Response(_seriesPage1Html);
          }
          if (request.url.path == '/photos-index-aid-710000-page-2.html') {
            return _utf8Response(largePage2Html);
          }
          return _utf8Response('not found', statusCode: 404);
        });
        offloadCalls.clear();
        final detail = await comicDetail(
          host: _testHost,
          id: 710000,
          client: paginatedClient,
        );
        expect(offloadCalls, <bool>[false, true]);
        expect(detail.chapters.comics.map((c) => c.id).toList(), <int>[
          710001,
          710002,
          710003,
          710004,
        ]);
        expect(detail.preview?.isSeries, isTrue);
        expect(detail.preview?.chapterCount, 4);
      },
    );

    test(
      'Isolate.run offload matches inline parsing for large standalone, series JSON, and paginated HTML',
      () async {
        final largePadding =
            '<!-- ${'p' * (defaultSiteHtmlIsolateOffloadBytes + 1024)} -->';

        // 1. Standalone comic with cover + preview thumbnails.
        final standaloneLargeHtml = _standaloneHtml.replaceFirst(
          '</body>',
          '$largePadding</body>',
        );
        final inlineStandalone = await comicDetail(
          host: _testHost,
          id: 413056,
          client: MockClient((request) async => _utf8Response(_standaloneHtml)),
        );
        // Uses default Isolate.run runner because payload >= 32 KiB.
        final isolateStandalone = await comicDetail(
          host: _testHost,
          id: 413056,
          client: MockClient(
            (request) async => _utf8Response(standaloneLargeHtml),
          ),
        );

        expect(
          isolateStandalone.info.comicInfo.labels,
          inlineStandalone.info.comicInfo.labels,
        );
        expect(
          isolateStandalone.info.comicInfo.tags,
          inlineStandalone.info.comicInfo.tags,
        );
        expect(
          isolateStandalone.info.comicInfo.description,
          inlineStandalone.info.comicInfo.description,
        );
        expect(
          isolateStandalone.info.comicInfo.pageCount,
          inlineStandalone.info.comicInfo.pageCount,
        );
        expect(
          isolateStandalone.info.comicInfo.favoriteCount,
          inlineStandalone.info.comicInfo.favoriteCount,
        );
        expect(isolateStandalone.info.uploader, inlineStandalone.info.uploader);
        expect(
          isolateStandalone.chapters.comics,
          inlineStandalone.chapters.comics,
        );
        expect(isolateStandalone.preview?.isSeries, isFalse);
        expect(isolateStandalone.preview?.chapterCount, 0);
        expect(
          isolateStandalone.preview?.coverUrl,
          inlineStandalone.preview?.coverUrl,
        );
        expect(
          isolateStandalone.preview?.thumbnails,
          inlineStandalone.preview?.thumbnails,
        );
        expect(isolateStandalone.preview?.thumbnails, hasLength(2));

        // 2. Multi-page #sr_pub series via chapters JSON reconciles chapterCount
        //    and preserves coverUrl & isSeries across Isolate.run.
        final largeSeriesPage1Html = _seriesPage1Html.replaceFirst(
          '</body>',
          '$largePadding</body>',
        );
        final seriesJsonClient = MockClient((request) async {
          if (request.url.path == '/photos-index-aid-710000.html') {
            return _utf8Response(largeSeriesPage1Html);
          }
          if (request.url.path == '/' &&
              request.url.queryParameters['act'] == 'chapters') {
            return _utf8Response(
              jsonEncode(<String, dynamic>{
                'code': 0,
                'total': 4,
                'list': <Map<String, dynamic>>[
                  {'id': 710001, 'idx': 1, 'name': '第1話 JSON'},
                  {'id': 710002, 'idx': 2, 'name': '第2話 JSON'},
                  {'id': 710003, 'idx': 3, 'name': '第3話 JSON'},
                  {'id': 710004, 'idx': 4, 'name': '第4話 JSON'},
                ],
              }),
              headers: const <String, String>{
                'content-type': 'application/json',
              },
            );
          }
          return _utf8Response('not found', statusCode: 404);
        });
        final seriesDetail = await comicDetail(
          host: _testHost,
          id: 710000,
          client: seriesJsonClient,
        );
        expect(seriesDetail.chapters.comics, hasLength(4));
        expect(seriesDetail.preview?.isSeries, isTrue);
        expect(seriesDetail.preview?.chapterCount, 4);
        expect(seriesDetail.preview?.thumbnails, isEmpty);
        expect(
          seriesDetail.preview?.coverUrl,
          'https://t4.wnimg2.cfd/data/t/7100/00/cover.webp',
        );

        // 3. Large paginated HTML fallback in comicChapters works via Isolate.run.
        final largeSeriesPage2Html = _seriesPage2Html.replaceFirst(
          '</body>',
          '$largePadding</body>',
        );
        final seriesHtmlClient = MockClient((request) async {
          if (request.url.path == '/' &&
              request.url.queryParameters['act'] == 'chapters') {
            return _utf8Response('{"code":404}', statusCode: 404);
          }
          if (request.url.path == '/photos-index-aid-710000.html') {
            return _utf8Response(largeSeriesPage1Html);
          }
          if (request.url.path == '/photos-index-aid-710000-page-2.html') {
            return _utf8Response(largeSeriesPage2Html);
          }
          return _utf8Response('not found', statusCode: 404);
        });
        final seriesChapters = await comicChapters(
          host: _testHost,
          id: 710000,
          client: seriesHtmlClient,
        );
        expect(seriesChapters.comics, const <ComicSimple>[
          ComicSimple(id: 710001, cover: '', title: '第1話', favouriteId: 0),
          ComicSimple(id: 710002, cover: '', title: '第2話', favouriteId: 0),
          ComicSimple(id: 710003, cover: '', title: '第3話', favouriteId: 0),
          ComicSimple(id: 710004, cover: '', title: '第4話', favouriteId: 0),
        ]);

        // 4. Error parity across Isolate.run: SiteParseException & SiteChallengeException.
        final missingUwconnLargeClient = MockClient(
          (request) async =>
              _utf8Response('<html><body>broken$largePadding</body></html>'),
        );
        await expectLater(
          comicDetail(
            host: _testHost,
            id: 413056,
            client: missingUwconnLargeClient,
          ),
          throwsA(
            isA<SiteParseException>().having(
              (e) => e.message,
              'message',
              contains('missing .uwconn metadata container'),
            ),
          ),
        );
        await expectLater(
          comicChapters(
            host: _testHost,
            id: 413056,
            client: missingUwconnLargeClient,
          ),
          throwsA(
            isA<SiteParseException>().having(
              (e) => e.message,
              'message',
              contains('missing .uwconn detail container'),
            ),
          ),
        );

        final challengeLargeClient = MockClient(
          (request) async => _utf8Response(
            '<html><head><title>Just a moment...</title></head>'
            '<body><div id="cf-browser-verification">Checking...</div>'
            '$largePadding</body></html>',
          ),
        );
        await expectLater(
          comicDetail(
            host: _testHost,
            id: 413056,
            client: challengeLargeClient,
          ),
          throwsA(isA<SiteChallengeException>()),
        );
      },
    );
  });
}
