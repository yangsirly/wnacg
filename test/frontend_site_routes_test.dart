import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/site.dart' as site;

const _origin = 'https://reader.example.com';
const _uploader = '/albums-user-uid-42.html';
const _next = '/albums-user-page-2-uid-42.html';

class _RejectHttp extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      throw const SocketException('This test only allows injected clients');
}

http.Response _html(String body) => http.Response.bytes(
  utf8.encode(body),
  200,
  headers: const {'content-type': 'text/html; charset=utf-8'},
);

String _card(String href, String source, {String title = '示例作品'}) => '''
<li class="gallary_item">
  <div class="pic_box"><a href="$href" title="$title"><img src="$source" /></a></div>
  <div class="info"><div class="title"><a href="$href">$title</a></div></div>
</li>
''';

String _listing(int id, String paginator) => '''
<html><body>
  <div class="gallary_wrap"><ul class="cc">
    ${_card('/photos-index-aid-$id.html', '/covers/$id.webp')}
  </ul></div>
  <div class="paginator">$paginator</div>
</body></html>
''';

void main() {
  HttpOverrides? previousOverrides;
  setUp(() {
    previousOverrides = HttpOverrides.current;
    HttpOverrides.global = _RejectHttp();
  });
  tearDown(() => HttpOverrides.global = previousOverrides);

  test('public uploader uses verified pagination and no account writes', () async {
    final requests = <Uri>[];
    final client = MockClient((request) async {
      expect(request.url.origin, _origin);
      expect(request.method, 'GET');
      expect(
        request.headers.keys.map((key) => key.toLowerCase()),
        isNot(contains('cookie')),
      );
      requests.add(request.url);
      return switch (request.url.path) {
        _uploader => _html(_listing(4101, '''
<span class="thispage">1</span>
<span class="next"><a href="$_next">下一页</a></span>
''')),
        _next => _html(_listing(4102, '''
<span class="prev"><a href="$_uploader">上一页</a></span>
<span class="thispage">2</span>
''')),
        _ => throw StateError('Unexpected fixture path: ${request.url.path}'),
      };
    });
    addTearDown(client.close);

    final first = await site.fetchUploaderComicPage(
      host: _origin,
      initialListPath: _uploader,
      client: client,
    );
    expect(first.page.comics.map((comic) => comic.id), [4101]);
    expect(first.nextPagePath, _next);
    await expectLater(
      site.fetchUploaderComicPage(
        host: _origin,
        initialListPath: _uploader,
        pageNumber: 2,
        client: client,
      ),
      throwsA(isA<site.SiteParseException>()),
    );
    expect(requests.map((uri) => uri.path), [_uploader]);

    final second = await site.fetchUploaderComicPage(
      host: _origin,
      initialListPath: _uploader,
      pageNumber: 2,
      pagePath: first.nextPagePath,
      client: client,
    );
    expect(second.page.comics.map((comic) => comic.id), [4102]);
    expect(second.page.currentPage, 2);
    expect(second.prevPagePath, _uploader);
    expect(second.nextPagePath, isNull);
    expect(requests.map((uri) => uri.path), [_uploader, _next]);
  });

  test('detail uses one response for cleaned labels, uploader and bounded preview', () async {
    final requests = <String>[];
    final pageCards = StringBuffer()
      ..write(_card('/photos-view-id-7020.html', '/covers/7000.webp'))
      ..write(_card('/photos-view-id-7021.html', 'https://other.example.net/untrusted.webp'));
    for (var i = 1; i <= 8; i++) {
      pageCards.write(_card('/photos-view-id-${7000 + i}.html', '/preview/$i.webp'));
      if (i == 1) {
        pageCards.write(_card('/photos-view-id-7022.html', '/preview/1.webp'));
      }
    }
    final client = MockClient((request) async {
      expect(request.url.origin, _origin);
      expect(request.method, 'GET');
      requests.add(request.url.path);
      expect(request.url.path, '/photos-index-aid-7000.html');
      return _html('''
<html><body>
  <div class="uwconn">
    <label>頁數：8P</label><label>編號：7000</label>
    <label class="inline_edit">+TAG</label>
    <label hidden>隐含控件</label>
    <p>简介：合成详情</p>
  </div>
  <div class="uwuinfo">
    <a href="/users-follow-uid-42.html">关注</a>
    <a href="$_uploader">测试上传者</a>
  </div>
  <div class="uwthumb"><img src="/covers/7000.webp" /></div>
  <div class="gallary_wrap"><ul class="cc">$pageCards</ul></div>
</body></html>
''');
    });
    addTearDown(client.close);

    final detail = await site.comicDetail(host: _origin, id: 7000, client: client);
    expect(requests, ['/photos-index-aid-7000.html']);
    expect(detail.info.comicInfo.labels, ['頁數：8P']);
    expect(detail.info.comicInfo.description, '合成详情');
    expect(detail.info.uploader.hasValidListRoute, isTrue);
    expect(detail.info.uploader.name, '测试上传者');
    expect(detail.info.uploader.listPath, _uploader);
    expect(detail.chapters.comics, isEmpty);
    final preview = detail.preview!;
    expect(preview.isSeries, isFalse);
    expect(preview.coverUrl, '$_origin/covers/7000.webp');
    expect(
      preview.thumbnails.map((thumb) => thumb.photoId),
      [7001, 7002, 7003, 7004, 7005, 7006],
    );
    expect(
      preview.thumbnails.every((thumb) => Uri.parse(thumb.url).origin == _origin),
      isTrue,
    );
  });

  test('preview URLs preserve signed parameters and reject unrelated resources', () {
    final origin = Uri.parse(_origin);
    expect(
      site.normalizePreviewImageUrl('/thumb/a%20b.webp?sign=x%2Fy', baseUri: origin),
      '$_origin/thumb/a%20b.webp?sign=x%2Fy',
    );
    expect(
      site.normalizePreviewImageUrl('https://img.wnimg2.cfd/cover.webp', baseUri: origin),
      'https://img.wnimg2.cfd/cover.webp',
    );
    for (final input in [
      'https://other.example.net/cover.webp',
      'https://reader.example.com:8443/cover.webp',
      '/thumb/document.html',
      'data:image/png;base64,AAAA',
    ]) {
      expect(
        site.normalizePreviewImageUrl(input, baseUri: origin),
        isNull,
        reason: input,
      );
    }
  });

  test(
    'uploader pagination rejects routes missing or mismatching expected uid',
    () async {
      final origin = Uri.parse(_origin);
      final requests = <Uri>[];
      final client = MockClient((request) async {
        requests.add(request.url);
        throw StateError('Rejected route must not send network request');
      });
      addTearDown(client.close);

      const rejectedPaths = <String>[
        '/albums-user-page-2.html',
        '/albums-user-other.html',
        '/albums-user-uid.html',
        '/albums-user-myuid-42.html',
        '/albums-user-page-2-uid-99.html',
        '/albums-user-uid-42-uid-99.html',
      ];
      for (final badPath in rejectedPaths) {
        await expectLater(
          site.fetchUploaderComicPage(
            host: _origin,
            initialListPath: _uploader,
            pageNumber: 2,
            pagePath: badPath,
            client: client,
          ),
          throwsA(isA<site.SiteParseException>()),
          reason: 'fetchUploaderComicPage must reject $badPath',
        );
        expect(
          () => site.parseUploaderComicListHtml(
            _listing(4201, ''),
            baseUri: origin,
            pageNumber: 2,
            currentPath: badPath,
            expectedUid: '42',
          ),
          throwsA(isA<site.SiteParseException>()),
          reason: 'parseUploaderComicListHtml must reject currentPath $badPath',
        );
        expect(
          () => site.parseUploaderComicListHtml(
            _listing(4201, ''),
            baseUri: origin,
            pageNumber: 2,
            currentPath: _next,
            expectedUid: '42',
            requestUri: origin.resolve(badPath),
          ),
          throwsA(isA<site.SiteParseException>()),
          reason: 'parseUploaderComicListHtml must reject requestUri $badPath',
        );
      }
      expect(requests, isEmpty);

      final parsed = site.parseUploaderComicListHtml(
        _listing(4202, '''
<span class="thispage">1</span>
<a href="/albums-user-page-2.html">2</a>
<a href="/albums-user-other.html">3</a>
<a href="/albums-user-page-4-uid-99.html">4</a>
<span class="next"><a href="/albums-user-page-2.html">下一页</a></span>
'''),
        baseUri: origin,
        pageNumber: 1,
        currentPath: _uploader,
        expectedUid: '42',
      );
      expect(parsed.nextPagePath, isNull);
      expect(parsed.pagePaths, const <int, String>{1: _uploader});
      expect(parsed.page.maxPage, 1);

      final verified = site.parseUploaderComicListHtml(
        _listing(4203, '''
<span class="thispage">1</span>
<a href="/albums-user-page-2.html">2</a>
<span class="next"><a href="$_next">下一页</a></span>
'''),
        baseUri: origin,
        pageNumber: 1,
        currentPath: _uploader,
        expectedUid: '42',
      );
      expect(verified.nextPagePath, _next);
      expect(verified.pagePaths, const <int, String>{1: _uploader, 2: _next});
    },
  );
}
