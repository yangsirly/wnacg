import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/screens/components/detail_preview.dart';

const String _origin = 'https://www.wnacg.site';
const String _pageOnePaginator =
    '<div class="paginator"><span class="thispage">1</span></div>';
const String _pageTwoPaginator =
    '<div class="paginator"><span class="thispage">2</span></div>';

class _RejectHttp extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      throw const SocketException('Offline test must not access network');
}

http.Response _utf8Html(String body) => http.Response.bytes(
  utf8.encode(body),
  200,
  headers: const <String, String>{'content-type': 'text/html; charset=utf-8'},
);

String _extAt(int index) => index % 5 == 2 ? 'jpg' : 'webp';

String _galleryHtml({
  required String coverSrc,
  required List<({int photoId, String src, String label})> items,
  String paginatorHtml = '',
}) {
  final cards = items
      .map(
        (item) =>
            '''
<li class="li gallary_item">
  <div class="pic_box"><a href="/photos-view-id-${item.photoId}.html"><img src="${item.src}" /></a></div>
  <div class="info"><div class="title"><span class="name">${item.label}</span></div></div>
</li>''',
      )
      .join('\n');
  return '''
<!doctype html>
<html><body>
  <div class="uwconn"><label>頁數：${items.length}P</label></div>
  <div class="uwuinfo"><p>uploader</p></div>
  <div class="uwthumb"><img src="$coverSrc" /></div>
  <div class="gallary_wrap"><ul class="cc">$cards</ul></div>
  $paginatorHtml
</body></html>
''';
}

Future<site.ComicDetailResult> _detail(int id, String html) async {
  final client = MockClient((_) async => _utf8Html(html));
  addTearDown(client.close);
  return site.comicDetail(host: _origin, id: id, client: client);
}

ComicPagesResult _pages(List<String> urls) {
  final payload = jsonEncode(<String, Object>{
    'aid': 43001,
    'page_url': urls,
  });
  return site.parseComicPagesScript(
    '<script>mReader.initData($payload);</script>',
    baseUri: Uri.parse(_origin),
  );
}

List<String> _singlePageUrls() => List<String>.generate(
  26,
  (i) =>
      'http://img4.wnimg2.cfd/data/2026/05/${(i + 1).toString().padLeft(4, '0')}.${_extAt(i)}?verify=single$i',
);

List<String> _seriesPageUrls() => List<String>.generate(
  44,
  (i) =>
      'http://img4.wnimg2.cfd/data/2026/06/${(i + 1).toString().padLeft(2, '0')}.${_extAt(i)}?verify=series$i',
);

String _thumbUrl({required bool single, required int index}) {
  final stem = single
      ? (index < 2
                ? 1765432100000000 + index
                : 17654321000000000 + index)
            .toString()
      : (index < 4
                ? 1765432100000 + index
                : 17654321000000 + index)
            .toString();
  final directory = single ? '2026/05' : '2026/06';
  return '//t1.wnimg2.cfd/data/t/$directory/$stem.${_extAt(index)}';
}

String _coverUrl({required bool single}) => single
    ? '////t9.wnimg2.cfd/data/t/2026/05/1765432100000099.webp'
    : '////t9.wnimg2.cfd/data/t/2026/06/1765432100099.webp';

List<({int photoId, String src, String label})> _liveItems({
  required bool single,
}) => List<({int photoId, String src, String label})>.generate(12, (i) {
  final number = (i + 1).toString();
  final label = i == 0
      ? '封面'
      : (single ? number.padLeft(4, '0') : number.padLeft(2, '0'));
  return (
    photoId: (single ? 430100 : 430200) + i,
    src: _thumbUrl(single: single, index: i),
    label: label,
  );
});

void _expectFirstSixLivePreviews(
  site.ComicDetailResult result,
  ComicPagesResult pages, {
  required bool single,
}) {
  final preview = result.preview!;
  expect(preview.coverUrl, startsWith('https://t9.wnimg2.cfd/data/t/'));
  expect(preview.thumbnails, hasLength(6));
  expect(
    preview.thumbnails.map((thumb) => thumb.pageIndex).toList(),
    equals(<int?>[0, 1, 2, 3, 4, 5]),
  );
  expect(
    preview.thumbnails.map((thumb) => thumb.label).toList(),
    equals(<String>[
      '封面',
      for (var i = 1; i < 6; i++)
        single
            ? (i + 1).toString().padLeft(4, '0')
            : (i + 1).toString().padLeft(2, '0'),
    ]),
  );

  final resolved = preview.thumbnails
      .map((thumb) => resolveDetailPreviewPageIndex(thumb, pages.pages))
      .toList();
  expect(resolved, equals(<int?>[0, 1, 2, 3, 4, 5]));

  final directory = single ? '2026/05' : '2026/06';
  for (var i = 0; i < 6; i++) {
    final pageIndex = resolved[i]!;
    expect(pageIndex, i);
    final expectedStem = single
        ? (i + 1).toString().padLeft(4, '0')
        : (i + 1).toString().padLeft(2, '0');
    final pageUri = Uri.parse(pages.pages[pageIndex].url);
    expect(pageUri.scheme, 'https');
    expect(pageUri.host, 'img4.wnimg2.cfd');
    expect(
      pageUri.path,
      '/data/$directory/$expectedStem.${_extAt(i)}',
      reason: 'Preview $i must open real 1-based page ${i + 1}',
    );
    expect(
      pageUri.queryParameters['verify'],
      single ? 'single$i' : 'series$i',
    );
  }
}

void main() {
  HttpOverrides? previousOverrides;

  setUp(() {
    previousOverrides = HttpOverrides.current;
    HttpOverrides.global = _RejectHttp();
    host_config.host = _origin;
    site.setSiteHttpClient(null);
  });

  tearDown(() {
    site.setSiteHttpClient(null);
    HttpOverrides.global = previousOverrides;
  });

  test(
    '26-page single live shape with unpaginated page-one route resolves six previews',
    () async {
      final result = await _detail(
        43001,
        _galleryHtml(
          coverSrc: _coverUrl(single: true),
          items: _liveItems(single: true),
        ),
      );
      final pages = _pages(_singlePageUrls());
      _expectFirstSixLivePreviews(result, pages, single: true);
    },
  );

  test(
    '44-page chapter live shape with 13/14-digit thumbs and 2-digit stems resolves six previews',
    () async {
      final result = await _detail(
        43002,
        _galleryHtml(
          coverSrc: _coverUrl(single: false),
          items: _liveItems(single: false),
          paginatorHtml: _pageOnePaginator,
        ),
      );
      final pages = _pages(_seriesPageUrls());
      _expectFirstSixLivePreviews(result, pages, single: false);
    },
  );

  test(
    'live shape fails closed for wrong directory, wrong label, and true later page',
    () async {
      final pages = _pages(_singlePageUrls());
      final result = await _detail(
        43003,
        _galleryHtml(
          coverSrc: _coverUrl(single: true),
          items: _liveItems(single: true),
          paginatorHtml: _pageOnePaginator,
        ),
      );
      final thumbnails = result.preview!.thumbnails;
      expect(thumbnails, hasLength(6));

      final wrongDirectoryUrls = _singlePageUrls();
      wrongDirectoryUrls[0] =
          'http://img4.wnimg2.cfd/data/2025/11/0001.webp?verify=wrongdir0';
      wrongDirectoryUrls[1] =
          'http://img4.wnimg2.cfd/data/2025/11/0002.webp?verify=wrongdir1';
      final wrongDirectoryPages = _pages(wrongDirectoryUrls);
      expect(
        resolveDetailPreviewPageIndex(thumbnails[0], wrongDirectoryPages.pages),
        isNull,
      );
      expect(
        resolveDetailPreviewPageIndex(thumbnails[1], wrongDirectoryPages.pages),
        isNull,
      );

      final wrongLabel = site.ComicPreviewThumbnail(
        photoId: thumbnails[1].photoId,
        url: thumbnails[1].url,
        label: '0012',
        pageIndex: thumbnails[1].pageIndex,
      );
      expect(resolveDetailPreviewPageIndex(wrongLabel, pages.pages), isNull);

      final laterPageResult = await _detail(
        43004,
        _galleryHtml(
          coverSrc: _coverUrl(single: true),
          items: _liveItems(single: true),
          paginatorHtml: _pageTwoPaginator,
        ),
      );
      final laterThumbnails = laterPageResult.preview!.thumbnails;
      expect(laterThumbnails, hasLength(6));
      expect(
        laterThumbnails.map((thumb) => thumb.pageIndex),
        everyElement(isNull),
      );
      expect(
        laterThumbnails
            .map((thumb) => resolveDetailPreviewPageIndex(thumb, pages.pages))
            .toList(),
        everyElement(isNull),
      );
    },
  );
}
