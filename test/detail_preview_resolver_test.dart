import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/screens/components/detail_preview.dart';

const String _origin = 'https://www.wnacg.site';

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

const String _pageOnePaginator =
    '<div class="paginator"><span class="thispage">1</span></div>';

String _liveGalleryHtml({
  required String coverSrc,
  required List<({int photoId, String src, String label})> items,
  String extraBefore = '',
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
  <div class="uwuinfo"><p>上传者</p></div>
  <div class="uwthumb"><img src="$coverSrc" /></div>
  $extraBefore
  <div class="gallary_wrap"><ul class="cc">$cards</ul></div>
  $paginatorHtml
</body></html>
''';
}

String _rawGalleryHtml({
  required String cardsHtml,
  String coverSrc = '//t9.wnimg2.cfd/data/t/2026/05/cover_other.webp',
  String paginatorHtml = '',
}) => '''
<!doctype html>
<html><body>
  <div class="uwconn"><label>頁數：3P</label></div>
  <div class="uwthumb"><img src="$coverSrc" /></div>
  <div class="gallary_wrap"><ul class="cc">$cardsHtml</ul></div>
  $paginatorHtml
</body></html>
''';

String _galleryCard({required String src, String? href, String label = ''}) {
  final image = '<img src="$src" />';
  final content = href == null ? image : '<a href="$href">$image</a>';
  return '''
<li class="li gallary_item">
  <div class="pic_box">$content</div>
  <div class="info"><div class="title"><span class="name">$label</span></div></div>
</li>''';
}

ComicPagesResult _livePages(List<String> urls) {
  final payload = jsonEncode(<String, Object>{'aid': 55001, 'page_url': urls});
  return site.parseComicPagesScript(
    '<script>mReader.initData($payload);</script>',
    baseUri: Uri.parse(_origin),
  );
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

  group('quadruple-slash cover normalization and host defenses', () {
    test(
      'normalizes ////host image URLs while preserving host/port/path guards',
      () {
        final base = Uri.parse(_origin);
        expect(
          site.normalizeSiteImageUrl(
            '////t4.wnimg2.cfd/data/t/2026/05/17654321098765432.webp',
            baseUri: base,
          ),
          'https://t4.wnimg2.cfd/data/t/2026/05/17654321098765432.webp',
        );
        expect(
          site.normalizePreviewImageUrl(
            '////t4.wnimg2.cfd/data/t/2026/05/17654321098765432.webp',
            baseUri: base,
          ),
          'https://t4.wnimg2.cfd/data/t/2026/05/17654321098765432.webp',
        );
        expect(
          site.normalizePreviewImageUrl(
            '////t1.wnacg.site/data/t/2026/05/17654321098765432.webp',
            baseUri: base,
          ),
          'https://t1.wnacg.site/data/t/2026/05/17654321098765432.webp',
        );
        for (final rejected in const <String>[
          '///data/2026/05/0001.webp',
          '////',
          '////evil.example.net/data/t/2026/05/0001.webp',
          '////127.0.0.1/data/t/2026/05/0001.webp',
          '////user:pass@t4.wnimg2.cfd/data/t/2026/05/0001.webp',
          '////t4.wnimg2.cfd:8443/data/t/2026/05/0001.webp',
          '////www.wnacg.buzz/data/t/2026/05/0001.webp',
        ]) {
          expect(
            site.normalizePreviewImageUrl(rejected, baseUri: base),
            isNull,
            reason: 'Expected rejected URL: $rejected',
          );
        }
      },
    );
  });

  group('live detail HTML to reader page mapping', () {
    test(
      'maps live //// cover deduped 17-digit thumbnails to exact shifted pages 1..6',
      () async {
        const exts = <String>[
          'webp',
          'webp',
          'jpg',
          'jpg',
          'webp',
          'webp',
          'webp',
          'webp',
        ];
        final items = List<({int photoId, String src, String label})>.generate(
          exts.length,
          (i) => (
            photoId: 900100 + i,
            src:
                '//t1.wnimg2.cfd/data/t/2026/05/${17654321098765400 + i}.${exts[i]}',
            label: i == 0 ? '封面1' : (i + 1).toString().padLeft(4, '0'),
          ),
        );
        final html = _liveGalleryHtml(
          coverSrc: '////t1.wnimg2.cfd/data/t/2026/05/17654321098765400.webp',
          items: items,
          extraBefore: '''
<div class="ar_wrap gallary_wrap"><ul class="cc">
  <li class="gallary_item"><div class="pic_box"><a href="/photos-view-id-1.html"><img src="//t1.wnimg2.cfd/data/t/2026/05/99999999999999991.webp" /></a></div></li>
</ul></div>
<div class="gallary_wrap"><ul class="cc">
  <li class="gallary_item ad_item"><div class="pic_box"><a href="/photos-view-id-2.html"><img src="//t1.wnimg2.cfd/data/t/2026/05/99999999999999992.webp" /></a></div></li>
  <li class="gallary_item promo"><div class="pic_box"><a href="/photos-view-id-4.html"><img src="//t1.wnimg2.cfd/data/t/2026/05/99999999999999994.webp" /></a></div></li>
  <li class="gallary_item" style="display:none"><div class="pic_box"><a href="/photos-view-id-3.html"><img src="//t1.wnimg2.cfd/data/t/2026/05/99999999999999993.webp" /></a></div></li>
</ul></div>
''',
        );
        final client = MockClient((request) async => _utf8Html(html));
        addTearDown(client.close);

        final detail = await site.comicDetail(
          host: _origin,
          id: 55001,
          client: client,
        );
        final preview = detail.preview!;
        expect(
          preview.coverUrl,
          'https://t1.wnimg2.cfd/data/t/2026/05/17654321098765400.webp',
        );
        expect(preview.thumbnails, hasLength(6));
        expect(
          preview.thumbnails.map((thumb) => thumb.pageIndex).toList(),
          equals(<int>[1, 2, 3, 4, 5, 6]),
        );

        final pages = _livePages(
          List<String>.generate(
            exts.length,
            (i) =>
                'http://img4.wnimg2.cfd/data/2026/05/${(i + 1).toString().padLeft(4, '0')}.${exts[i]}?verify=sig$i',
          ),
        );
        expect(
          preview.thumbnails
              .map((thumb) => resolveDetailPreviewPageIndex(thumb, pages.pages))
              .toList(),
          equals(<int>[1, 2, 3, 4, 5, 6]),
        );
      },
    );

    test(
      'maps live thumbnails 0..5 when cover is distinct from dom[0]',
      () async {
        final items = List<({int photoId, String src, String label})>.generate(
          6,
          (i) => (
            photoId: 910100 + i,
            src: '//t2.wnimg2.cfd/data/t/2026/05/${1765432109876550 + i}.webp',
            label: i == 0 ? '封面1' : (i + 1).toString().padLeft(4, '0'),
          ),
        );
        final html = _liveGalleryHtml(
          coverSrc: '////t9.wnimg2.cfd/data/t/2026/05/17654321098765999.webp',
          items: items,
        );
        final client = MockClient((request) async => _utf8Html(html));
        addTearDown(client.close);

        final detail = await site.comicDetail(
          host: _origin,
          id: 55002,
          client: client,
        );
        final preview = detail.preview!;
        expect(
          preview.thumbnails.map((thumb) => thumb.pageIndex).toList(),
          equals(<int>[0, 1, 2, 3, 4, 5]),
        );

        final pages = _livePages(
          List<String>.generate(
            16,
            (i) =>
                'http://img5.wnimg2.cfd/data/2026/05/${(i + 1).toString().padLeft(4, '0')}.webp?verify=v$i',
          ),
        );
        expect(
          preview.thumbnails
              .map((thumb) => resolveDetailPreviewPageIndex(thumb, pages.pages))
              .toList(),
          equals(<int>[0, 1, 2, 3, 4, 5]),
        );
      },
    );

    test(
      'drops positional pageIndex on non-page-1 detail or after an untrusted gallery slot',
      () async {
        final items = <({int photoId, String src, String label})>[
          (
            photoId: 920001,
            src: '//t1.wnimg2.cfd/data/t/2026/05/17654321098765601.webp',
            label: '0001',
          ),
          (
            photoId: 920002,
            src:
                'https://evil.example.net/data/t/2026/05/17654321098765602.webp',
            label: '0002',
          ),
          (
            photoId: 920003,
            src: '//t1.wnimg2.cfd/data/t/2026/05/17654321098765603.webp',
            label: '0003',
          ),
        ];
        final taintedHtml = _liveGalleryHtml(
          coverSrc: '//t1.wnimg2.cfd/data/t/2026/05/cover_other.webp',
          items: items,
        );
        final pageTwoHtml = _liveGalleryHtml(
          coverSrc: '//t1.wnimg2.cfd/data/t/2026/05/cover_other.webp',
          items: <({int photoId, String src, String label})>[items.first],
          paginatorHtml:
              '<div class="paginator"><span class="thispage">2</span></div>',
        );
        final client = MockClient(
          (request) async => _utf8Html(
            request.url.path.contains('55003') ? taintedHtml : pageTwoHtml,
          ),
        );
        addTearDown(client.close);

        final tainted = await site.comicDetail(
          host: _origin,
          id: 55003,
          client: client,
        );
        expect(tainted.preview!.thumbnails, hasLength(2));
        expect(tainted.preview!.thumbnails[0].pageIndex, 0);
        expect(tainted.preview!.thumbnails[1].pageIndex, isNull);

        final pages = _livePages(const <String>[
          'http://img4.wnimg2.cfd/data/2026/05/0001.webp?verify=a',
          'http://img4.wnimg2.cfd/data/2026/05/0002.webp?verify=b',
          'http://img4.wnimg2.cfd/data/2026/05/0003.webp?verify=c',
        ]);
        expect(
          resolveDetailPreviewPageIndex(
            tainted.preview!.thumbnails[0],
            pages.pages,
          ),
          0,
        );
        expect(
          resolveDetailPreviewPageIndex(
            tainted.preview!.thumbnails[1],
            pages.pages,
          ),
          isNull,
        );

        final pageTwo = await site.comicDetail(
          host: _origin,
          id: 55004,
          client: client,
        );
        expect(pageTwo.preview!.thumbnails.single.pageIndex, isNull);
        expect(
          resolveDetailPreviewPageIndex(
            pageTwo.preview!.thumbnails.single,
            pages.pages,
          ),
          isNull,
        );
      },
    );

    test(
      'trusts unpaginated first-page context but fails closed on explicit later/malformed paginator and malformed slots',
      () async {
        final pages = _livePages(const <String>[
          'http://img4.wnimg2.cfd/data/2026/05/0001.webp?verify=a',
          'http://img4.wnimg2.cfd/data/2026/05/0002.webp?verify=b',
          'http://img4.wnimg2.cfd/data/2026/05/0003.webp?verify=c',
        ]).pages;
        const coverSrc = '//t9.wnimg2.cfd/data/t/2026/05/cover_other.webp';
        const thumbA = '//t1.wnimg2.cfd/data/t/2026/05/17654321098765701.webp';
        const thumbB = '//t1.wnimg2.cfd/data/t/2026/05/17654321098765702.webp';
        const thumbC = '//t1.wnimg2.cfd/data/t/2026/05/17654321098765703.webp';

        Future<site.ComicDetailResult> parse(int id, String html) {
          final client = MockClient((_) async => _utf8Html(html));
          addTearDown(client.close);
          return site.comicDetail(host: _origin, id: id, client: client);
        }

        final trustedCards = [
          _galleryCard(
            src: thumbA,
            href: '/photos-view-id-960001.html',
            label: '0001',
          ),
          _galleryCard(
            src: thumbB,
            href: '/photos-view-id-960002.html',
            label: '0002',
          ),
          _galleryCard(
            src: thumbC,
            href: '/photos-view-id-960003.html',
            label: '0003',
          ),
        ];

        final unpaginatedFirstPage = await parse(
          55101,
          _rawGalleryHtml(
            cardsHtml: trustedCards.join('\n'),
            coverSrc: coverSrc,
            paginatorHtml: '',
          ),
        );
        expect(
          unpaginatedFirstPage.preview!.thumbnails
              .map((thumb) => thumb.pageIndex)
              .toList(),
          equals(<int?>[0, 1, 2]),
        );
        expect(
          unpaginatedFirstPage.preview!.thumbnails
              .map((thumb) => resolveDetailPreviewPageIndex(thumb, pages))
              .toList(),
          equals(<int?>[0, 1, 2]),
        );

        final explicitPageOne = await parse(
          55107,
          _rawGalleryHtml(
            cardsHtml: trustedCards.join('\n'),
            coverSrc: coverSrc,
            paginatorHtml: _pageOnePaginator,
          ),
        );
        expect(
          explicitPageOne.preview!.thumbnails
              .map((thumb) => thumb.pageIndex)
              .toList(),
          equals(<int?>[0, 1, 2]),
        );

        final explicitLaterPage = await parse(
          55108,
          _rawGalleryHtml(
            cardsHtml: trustedCards.join('\n'),
            coverSrc: coverSrc,
            paginatorHtml:
                '<div class="paginator"><span class="thispage">2</span></div>',
          ),
        );
        expect(
          explicitLaterPage.preview!.thumbnails
              .map((thumb) => thumb.pageIndex)
              .toList(),
          everyElement(isNull),
        );

        final malformedPaginator = await parse(
          55109,
          _rawGalleryHtml(
            cardsHtml: trustedCards.join('\n'),
            coverSrc: coverSrc,
            paginatorHtml: '<div class="paginator"></div>',
          ),
        );
        expect(
          malformedPaginator.preview!.thumbnails
              .map((thumb) => thumb.pageIndex)
              .toList(),
          everyElement(isNull),
        );

        final malformedNoPicBoxCards = [
          _galleryCard(
            src: thumbA,
            href: '/photos-view-id-960001.html',
            label: '0001',
          ),
          '''
<li class="gallary_item">
  <a href="/photos-view-id-960002.html"><img src="$thumbB" /></a>
</li>''',
          _galleryCard(
            src: thumbC,
            href: '/photos-view-id-960003.html',
            label: '0003',
          ),
        ];
        final malformedNoPicBox = await parse(
          55110,
          _rawGalleryHtml(
            cardsHtml: malformedNoPicBoxCards.join('\n'),
            coverSrc: coverSrc,
          ),
        );
        expect(
          malformedNoPicBox.preview!.thumbnails
              .map((thumb) => thumb.pageIndex)
              .toList(),
          equals(<int?>[0, null]),
        );

        final nonPhotoLinkCards = [
          _galleryCard(
            src: thumbA,
            href: '/photos-view-id-960001.html',
            label: '0001',
          ),
          _galleryCard(
            src: thumbB,
            href: '/photos-gallery-aid-960002.html',
            label: '0002',
          ),
          _galleryCard(
            src: thumbC,
            href: '/photos-view-id-960003.html',
            label: '0003',
          ),
        ];
        final nonPhotoLink = await parse(
          55111,
          _rawGalleryHtml(
            cardsHtml: nonPhotoLinkCards.join('\n'),
            coverSrc: coverSrc,
          ),
        );
        expect(
          nonPhotoLink.preview!.thumbnails
              .map((thumb) => thumb.pageIndex)
              .toList(),
          equals(<int?>[0, null]),
        );

        final misalignedLabelCards = [
          _galleryCard(
            src: thumbA,
            href: '/photos-view-id-960001.html',
            label: '0003',
          ),
          _galleryCard(
            src: thumbB,
            href: '/photos-view-id-960002.html',
            label: '0004',
          ),
          _galleryCard(
            src: thumbC,
            href: '/photos-view-id-960003.html',
            label: '0005',
          ),
        ];
        final misalignedLabels = await parse(
          55112,
          _rawGalleryHtml(
            cardsHtml: misalignedLabelCards.join('\n'),
            coverSrc: coverSrc,
          ),
        );
        expect(
          misalignedLabels.preview!.thumbnails
              .map((thumb) => thumb.pageIndex)
              .toList(),
          everyElement(isNull),
        );

        final mixedLabelOffsetCards = [
          _galleryCard(
            src: thumbA,
            href: '/photos-view-id-960001.html',
            label: '0001',
          ),
          _galleryCard(
            src: thumbB,
            href: '/photos-view-id-960002.html',
            label: '0001',
          ),
          _galleryCard(
            src: thumbC,
            href: '/photos-view-id-960003.html',
            label: '0003',
          ),
        ];
        final mixedLabelOffsets = await parse(
          55113,
          _rawGalleryHtml(
            cardsHtml: mixedLabelOffsetCards.join('\n'),
            coverSrc: coverSrc,
          ),
        );
        expect(
          mixedLabelOffsets.preview!.thumbnails
              .map((thumb) => thumb.pageIndex)
              .toList(),
          equals(<int?>[0, null, null]),
        );

        final queryCards = [
          _galleryCard(
            src: thumbA,
            href: '/photos-view-id-960001.html',
            label: '0001',
          ),
          _galleryCard(
            src: thumbB,
            href: '/photos-view-id-960002.html?page=1',
            label: '0002',
          ),
          _galleryCard(
            src: thumbC,
            href: '/photos-view-id-960003.html',
            label: '0003',
          ),
        ];
        final queryShift = await parse(
          55102,
          _rawGalleryHtml(cardsHtml: queryCards.join('\n'), coverSrc: coverSrc),
        );
        expect(
          queryShift.preview!.thumbnails
              .map((thumb) => thumb.pageIndex)
              .toList(),
          equals(<int?>[0, null]),
        );
        expect(
          queryShift.preview!.thumbnails
              .map((thumb) => resolveDetailPreviewPageIndex(thumb, pages))
              .toList(),
          equals(<int?>[0, null]),
        );

        final fragmentCards = [
          _galleryCard(
            src: thumbA,
            href: '/photos-view-id-960001.html',
            label: '0001',
          ),
          _galleryCard(
            src: thumbB,
            href: '/photos-view-id-960002.html#p2',
            label: '0002',
          ),
          _galleryCard(
            src: thumbC,
            href: '/photos-view-id-960003.html',
            label: '0003',
          ),
        ];
        final fragmentShift = await parse(
          55103,
          _rawGalleryHtml(
            cardsHtml: fragmentCards.join('\n'),
            coverSrc: coverSrc,
          ),
        );
        expect(
          fragmentShift.preview!.thumbnails
              .map((thumb) => thumb.pageIndex)
              .toList(),
          equals(<int?>[0, null]),
        );

        final missingLinkCards = [
          _galleryCard(
            src: thumbA,
            href: '/photos-view-id-960001.html',
            label: '0001',
          ),
          _galleryCard(src: thumbB, label: '0002'),
          _galleryCard(
            src: thumbC,
            href: '/photos-view-id-960003.html',
            label: '0003',
          ),
        ];
        final missingLinkShift = await parse(
          55104,
          _rawGalleryHtml(
            cardsHtml: missingLinkCards.join('\n'),
            coverSrc: coverSrc,
          ),
        );
        expect(
          missingLinkShift.preview!.thumbnails
              .map((thumb) => thumb.pageIndex)
              .toList(),
          equals(<int?>[0, null]),
        );

        final invalidHrefCards = [
          _galleryCard(
            src: thumbA,
            href: '/photos-view-id-960001.html',
            label: '0001',
          ),
          _galleryCard(
            src: thumbB,
            href: 'https://evil.example.net/photos-view-id-960002.html',
            label: '0002',
          ),
          _galleryCard(
            src: thumbC,
            href: '/photos-view-id-960003.html',
            label: '0003',
          ),
        ];
        final invalidHrefShift = await parse(
          55105,
          _rawGalleryHtml(
            cardsHtml: invalidHrefCards.join('\n'),
            coverSrc: coverSrc,
          ),
        );
        expect(
          invalidHrefShift.preview!.thumbnails
              .map((thumb) => thumb.pageIndex)
              .toList(),
          equals(<int?>[0, null]),
        );

        final repeatedIdCards = [
          _galleryCard(
            src: thumbA,
            href: '/photos-view-id-960001.html',
            label: '0001',
          ),
          _galleryCard(
            src: thumbB,
            href: '/photos-view-id-960001.html',
            label: '0002',
          ),
          _galleryCard(
            src: thumbC,
            href: '/photos-view-id-960003.html',
            label: '0003',
          ),
        ];
        final repeatedIdShift = await parse(
          55106,
          _rawGalleryHtml(
            cardsHtml: repeatedIdCards.join('\n'),
            coverSrc: coverSrc,
          ),
        );
        expect(
          repeatedIdShift.preview!.thumbnails
              .map((thumb) => thumb.pageIndex)
              .toList(),
          equals(<int?>[0, null]),
        );
        expect(
          repeatedIdShift.preview!.thumbnails
              .map((thumb) => resolveDetailPreviewPageIndex(thumb, pages))
              .toList(),
          equals(<int?>[0, null]),
        );
      },
    );
  });

  group('canonical path normalization and fail-closed invariants', () {
    test(
      'normalizes prefixes, dot segments, encodings, resize suffixes, and unique transcodes',
      () {
        const pages = <ComicPage>[
          ComicPage(
            caption: '',
            url:
                'https://img4.wnimg2.cfd/metadata/99/data/2588/65/page%20%5B1%5D.jpg.w1200.webp?verify=1',
          ),
          ComicPage(
            caption: '',
            url:
                'https://img4.wnimg2.cfd/data/2588/65/%E7%AC%AC2%E9%A1%B5.png?verify=2',
          ),
          ComicPage(
            caption: '',
            url: 'https://img4.wnimg2.cfd/data/2588/65/003.jpg.webp?verify=3',
          ),
          ComicPage(
            caption: '',
            url: 'https://img4.wnimg2.cfd/data/2588/65/004.png?verify=4',
          ),
        ];

        expect(
          resolveDetailPreviewPageIndex(
            const site.ComicPreviewThumbnail(
              photoId: 1,
              url:
                  'https://t1.wnimg2.cfd/t/data/2588/./x/../65/page%20%5b1%5d.jpg',
            ),
            pages,
          ),
          0,
        );
        expect(
          resolveDetailPreviewPageIndex(
            const site.ComicPreviewThumbnail(
              photoId: 2,
              url:
                  'https://t1.wnimg2.cfd/data/t/2588/65/%e7%ac%ac2%e9%a1%b5.png',
            ),
            pages,
          ),
          1,
        );
        expect(
          resolveDetailPreviewPageIndex(
            const site.ComicPreviewThumbnail(
              photoId: 3,
              url: 'https://t1.wnimg2.cfd/t/2588/65/003.JPG',
            ),
            pages,
          ),
          2,
        );
        expect(
          resolveDetailPreviewPageIndex(
            const site.ComicPreviewThumbnail(
              photoId: 4,
              url: 'https://t1.wnimg2.cfd/data/t/2588/65/004.webp',
            ),
            pages,
          ),
          3,
        );
      },
    );

    test(
      'Tier 1 exact/canonical match beats pageIndex on reordered galleries and rejects all ambiguous/mismatched inputs',
      () {
        const reorderedPages = <ComicPage>[
          ComicPage(
            caption: '',
            url: 'https://img4.wnimg2.cfd/data/2026/05/0001.webp',
          ),
          ComicPage(
            caption: '',
            url: 'https://img4.wnimg2.cfd/data/2026/05/0002.webp',
          ),
          ComicPage(
            caption: '',
            url: 'https://img4.wnimg2.cfd/data/2026/05/0003.webp',
          ),
          ComicPage(
            caption: '',
            url: 'https://img4.wnimg2.cfd/data/2026/05/0004.webp',
          ),
        ];
        // Reordered thumb: pageIndex=0, but URL matches 0004.webp at index 3.
        expect(
          resolveDetailPreviewPageIndex(
            const site.ComicPreviewThumbnail(
              photoId: 10,
              url: 'https://t1.wnimg2.cfd/data/t/2026/05/0004.webp',
              pageIndex: 0,
            ),
            reorderedPages,
          ),
          3,
        );

        // Ambiguous duplicate URL in Tier 1 fails closed even with valid pageIndex.
        const dupPages = <ComicPage>[
          ComicPage(
            caption: '',
            url: 'https://img4.wnimg2.cfd/data/2026/05/0001.webp',
          ),
          ComicPage(
            caption: '',
            url: 'https://img4.wnimg2.cfd/data/2026/05/0002.webp',
          ),
          ComicPage(
            caption: '',
            url: 'https://img4.wnimg2.cfd/data/2026/05/0002.webp',
          ),
        ];
        expect(
          resolveDetailPreviewPageIndex(
            const site.ComicPreviewThumbnail(
              photoId: 11,
              url: 'https://t1.wnimg2.cfd/data/t/2026/05/0002.webp',
              pageIndex: 1,
            ),
            dupPages,
          ),
          isNull,
        );
        // Duplicate candidate page URL in Tier 2 also fails closed.
        expect(
          resolveDetailPreviewPageIndex(
            const site.ComicPreviewThumbnail(
              photoId: 12,
              url:
                  'https://t1.wnimg2.cfd/data/t/2026/05/17654321098765432.webp',
              pageIndex: 1,
            ),
            dupPages,
          ),
          isNull,
        );

        // Ambiguous extension transcode in Tier 1c fails closed.
        const transcodeConflictPages = <ComicPage>[
          ComicPage(
            caption: '',
            url: 'https://img4.wnimg2.cfd/data/2026/05/0004.jpg',
          ),
          ComicPage(
            caption: '',
            url: 'https://img4.wnimg2.cfd/data/2026/05/0004.png',
          ),
        ];
        expect(
          resolveDetailPreviewPageIndex(
            const site.ComicPreviewThumbnail(
              photoId: 13,
              url: 'https://t1.wnimg2.cfd/data/t/2026/05/0004.webp',
              pageIndex: 0,
            ),
            transcodeConflictPages,
          ),
          isNull,
        );

        // Stale/wrong directory in Tier 2 fails closed.
        expect(
          resolveDetailPreviewPageIndex(
            const site.ComicPreviewThumbnail(
              photoId: 14,
              url:
                  'https://t1.wnimg2.cfd/data/t/2025/11/17654321098765432.webp',
              pageIndex: 0,
            ),
            reorderedPages,
          ),
          isNull,
        );

        // Short mismatched numeric stem fails closed (never guesses bare index).
        expect(
          resolveDetailPreviewPageIndex(
            const site.ComicPreviewThumbnail(
              photoId: 15,
              url: 'https://t1.wnimg2.cfd/data/t/2026/05/0099.webp',
              pageIndex: 0,
            ),
            reorderedPages,
          ),
          isNull,
        );

        // Out-of-bounds pageIndex and empty candidate URL fail closed.
        expect(
          resolveDetailPreviewPageIndex(
            const site.ComicPreviewThumbnail(
              photoId: 16,
              url:
                  'https://t1.wnimg2.cfd/data/t/2026/05/17654321098765432.webp',
              pageIndex: 9,
            ),
            reorderedPages,
          ),
          isNull,
        );
        expect(
          resolveDetailPreviewPageIndex(
            const site.ComicPreviewThumbnail(
              photoId: 17,
              url:
                  'https://t1.wnimg2.cfd/data/t/2026/05/17654321098765432.webp',
              pageIndex: 0,
            ),
            const <ComicPage>[ComicPage(caption: '', url: '   ')],
          ),
          isNull,
        );
      },
    );

    test(
      'numeric labels must agree with candidate position and filename; same-stem extensions are ambiguous',
      () {
        const labelPages = <ComicPage>[
          ComicPage(
            caption: '',
            url: 'https://img4.wnimg2.cfd/data/2026/05/0001.webp',
          ),
          ComicPage(
            caption: '',
            url: 'https://img4.wnimg2.cfd/data/2026/05/0002.webp',
          ),
          ComicPage(
            caption: '',
            url: 'https://img4.wnimg2.cfd/data/2026/05/0003.webp',
          ),
          ComicPage(
            caption: '',
            url: 'https://img4.wnimg2.cfd/data/2026/05/0004.webp',
          ),
        ];
        const opaque =
            'https://t1.wnimg2.cfd/data/t/2026/05/17654321098765432.webp';

        expect(
          resolveDetailPreviewPageIndex(
            const site.ComicPreviewThumbnail(
              photoId: 21,
              url: opaque,
              label: '0003',
              pageIndex: 2,
            ),
            labelPages,
          ),
          2,
        );
        // Zero-offset label scheme: label 0001 at 0-based index 1 whose
        // filename stem is 1-based 0002.
        expect(
          resolveDetailPreviewPageIndex(
            const site.ComicPreviewThumbnail(
              photoId: 22,
              url: opaque,
              label: '0001',
              pageIndex: 1,
            ),
            labelPages,
          ),
          1,
        );
        // Conflict with both position and filename.
        expect(
          resolveDetailPreviewPageIndex(
            const site.ComicPreviewThumbnail(
              photoId: 23,
              url: opaque,
              label: '0003',
              pageIndex: 1,
            ),
            labelPages,
          ),
          isNull,
        );
        // Conflict with the candidate filename position.
        expect(
          resolveDetailPreviewPageIndex(
            const site.ComicPreviewThumbnail(
              photoId: 24,
              url: opaque,
              label: '0002',
              pageIndex: 0,
            ),
            labelPages,
          ),
          isNull,
        );
        // Reordered page list conflicts with the thumbnail's numeric label.
        const reorderedLabelPages = <ComicPage>[
          ComicPage(
            caption: '',
            url: 'https://img4.wnimg2.cfd/data/2026/05/0001.webp',
          ),
          ComicPage(
            caption: '',
            url: 'https://img4.wnimg2.cfd/data/2026/05/0004.webp',
          ),
          ComicPage(
            caption: '',
            url: 'https://img4.wnimg2.cfd/data/2026/05/0003.webp',
          ),
          ComicPage(
            caption: '',
            url: 'https://img4.wnimg2.cfd/data/2026/05/0002.webp',
          ),
        ];
        expect(
          resolveDetailPreviewPageIndex(
            const site.ComicPreviewThumbnail(
              photoId: 25,
              url: opaque,
              label: '0002',
              pageIndex: 1,
            ),
            reorderedLabelPages,
          ),
          isNull,
        );
        // Non-numeric cover labels keep the conservative structural check.
        expect(
          resolveDetailPreviewPageIndex(
            const site.ComicPreviewThumbnail(
              photoId: 26,
              url: opaque,
              label: '封面1',
              pageIndex: 1,
            ),
            labelPages,
          ),
          1,
        );
        // Unparseable numeric labels fail closed.
        expect(
          resolveDetailPreviewPageIndex(
            const site.ComicPreviewThumbnail(
              photoId: 27,
              url: opaque,
              label: '999999999999999999999999999999',
              pageIndex: 1,
            ),
            labelPages,
          ),
          isNull,
        );
        // Exact URL evidence takes precedence over a conflicting label.
        expect(
          resolveDetailPreviewPageIndex(
            const site.ComicPreviewThumbnail(
              photoId: 28,
              url: 'https://t1.wnimg2.cfd/data/t/2026/05/0004.webp',
              label: '0001',
              pageIndex: 0,
            ),
            labelPages,
          ),
          3,
        );
        // Same stem across extensions makes the Tier 2 candidate ambiguous.
        const sameStemPages = <ComicPage>[
          ComicPage(
            caption: '',
            url: 'https://img4.wnimg2.cfd/data/2026/05/0001.webp',
          ),
          ComicPage(
            caption: '',
            url: 'https://img4.wnimg2.cfd/data/2026/05/0002.webp',
          ),
          ComicPage(
            caption: '',
            url: 'https://img4.wnimg2.cfd/data/2026/05/0002.jpg',
          ),
        ];
        expect(
          resolveDetailPreviewPageIndex(
            const site.ComicPreviewThumbnail(
              photoId: 29,
              url: opaque,
              label: '0002',
              pageIndex: 1,
            ),
            sameStemPages,
          ),
          isNull,
        );
        expect(
          resolveDetailPreviewPageIndex(
            const site.ComicPreviewThumbnail(
              photoId: 30,
              url: opaque,
              label: '0002',
              pageIndex: 2,
            ),
            sameStemPages,
          ),
          isNull,
        );
      },
    );
  });

  testWidgets(
    'DetailPreview under RTL delivers exact tapped thumbnail metadata and logical reader index',
    (tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final cover = ValueNotifier<bool>(false);
      addTearDown(cover.dispose);

      const thumbnails = <site.ComicPreviewThumbnail>[
        site.ComicPreviewThumbnail(
          photoId: 7001,
          url: 'https://t1.wnimg2.cfd/data/t/2026/05/17654321098765701.webp',
          pageIndex: 1,
        ),
        site.ComicPreviewThumbnail(
          photoId: 7002,
          url: 'https://t1.wnimg2.cfd/data/t/2026/05/17654321098765702.jpg',
          pageIndex: 2,
        ),
        site.ComicPreviewThumbnail(
          photoId: 7003,
          url: 'https://t1.wnimg2.cfd/data/t/2026/05/17654321098765703.webp',
          pageIndex: 3,
        ),
      ];
      const pages = <ComicPage>[
        ComicPage(
          caption: '',
          url: 'https://img4.wnimg2.cfd/data/2026/05/0001.webp?verify=0',
        ),
        ComicPage(
          caption: '',
          url: 'https://img4.wnimg2.cfd/data/2026/05/0002.webp?verify=1',
        ),
        ComicPage(
          caption: '',
          url: 'https://img4.wnimg2.cfd/data/2026/05/0003.jpg?verify=2',
        ),
        ComicPage(
          caption: '',
          url: 'https://img4.wnimg2.cfd/data/2026/05/0004.webp?verify=3',
        ),
      ];
      final resolvedIndices = <int?>[];

      await tester.pumpWidget(
        MaterialApp(
          home: Directionality(
            textDirection: TextDirection.rtl,
            child: Scaffold(
              body: SingleChildScrollView(
                child: DetailPreview(
                  preview: site.ComicPreviewResult(
                    comicId: 700,
                    thumbnails: thumbnails,
                  ),
                  coverSettled: cover,
                  onOpenPage: (thumb) => resolvedIndices.add(
                    resolveDetailPreviewPageIndex(thumb, pages),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // In RTL, tile 7001 sits to the right of tile 7003, and each tap still
      // resolves to its exact logical 0-based page index (not mirrored).
      final rect1 = tester.getRect(
        find.byKey(const ValueKey<String>('DETAIL_PREVIEW_TILE_7001')),
      );
      final rect3 = tester.getRect(
        find.byKey(const ValueKey<String>('DETAIL_PREVIEW_TILE_7003')),
      );
      expect(rect1.left, greaterThan(rect3.left));

      await tester.tap(
        find.byKey(const ValueKey<String>('DETAIL_PREVIEW_TILE_7001')),
      );
      await tester.tap(
        find.byKey(const ValueKey<String>('DETAIL_PREVIEW_TILE_7002')),
      );
      await tester.tap(
        find.byKey(const ValueKey<String>('DETAIL_PREVIEW_TILE_7003')),
      );
      await tester.pumpAndSettle();

      expect(resolvedIndices, equals(<int?>[1, 2, 3]));
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
