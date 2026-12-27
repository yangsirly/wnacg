import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/site.dart' as site;

String _buildDocWritelnGalleryScript(
  List<({String url, String caption})> entries,
) {
  final items = entries
      .map(
        (e) =>
            '{ url: fast_img_host+\\"${e.url}\\", caption: \\"${e.caption}\\"}',
      )
      .join(',');
  final lines = <String>[
    'document.writeln("\\t<script type=\\"text/javascript\\">");',
    'document.writeln("\\t\\tvar fast_img_host=\\"\\";");',
    'document.writeln("\\t\\tvar imglist = [$items];");',
    'document.writeln("\\t\\t\$(function(){");',
    'document.writeln("\\t\\t\\timgscroll.beLoad(\$(\\"#img_list\\"),imglist,hash);");',
    'document.writeln("\\t\\t});");',
    'document.writeln("\\t</script>");',
  ];
  return lines.join('\n');
}

String _buildTruncatedItemScript({
  required int aid,
  required int totalPages,
  bool includePEnc = true,
}) {
  final previewUrls = List<String>.generate(
    3,
    (i) =>
        'http://img5.wnimg2.cfd/data/4190/$aid/${(i + 1).toString().padLeft(3, '0')}.jpg?verify=1798329600-prev$i',
  );
  final pEnc = includePEnc
      ? List<List<Object>>.generate(
          totalPages - 3,
          (i) => <Object>[0, 'enc_payload_$i=='],
        )
      : <Object>[];
  final pageSize = List<List<int>>.generate(
    totalPages,
    (_) => const <int>[1200, 1680],
  );
  final payload = <String, Object>{
    'page_url': previewUrls,
    'h_map': const <String>['http://img5.wnimg2.cfd'],
    if (includePEnc) 'p_enc': pEnc,
    'h_sig': '2c6f8fb1',
    'page_size': pageSize,
    'sum_pages': 0,
    'picnum': 0,
  };
  return '\$(document).ready(function(){ mReader.initData(${jsonEncode(payload)}); });';
}

void main() {
  final baseUri = Uri.parse('https://www.wnacg.buzz');

  group('parseComicGalleryScript', () {
    test(
      'parses 25-page document.writeln gallery script and filters shoucang banner',
      () {
        final entries = <({String url, String caption})>[
          for (var i = 1; i <= 25; i++)
            (
              url:
                  '//img5.wnimg2.cfd/data/4190/58/${i.toString().padLeft(3, '0')}.jpg?verify=1798329600-tok$i',
              caption: '[${i.toString().padLeft(3, '0')}]',
            ),
          (
            url: '/themes/weitu/images/bg/shoucang.jpg',
            caption: '喜歡紳士漫畫的同學請加入收藏哦！',
          ),
        ];

        final result = site.parseComicGalleryScript(
          _buildDocWritelnGalleryScript(entries),
          baseUri: baseUri,
        );

        expect(result.pages.length, 25);
        expect(
          result.pages.first.url,
          'https://img5.wnimg2.cfd/data/4190/58/001.jpg?verify=1798329600-tok1',
        );
        expect(result.pages.first.caption, '[001]');
        expect(
          result.pages.last.url,
          'https://img5.wnimg2.cfd/data/4190/58/025.jpg?verify=1798329600-tok25',
        );
        expect(result.pages.last.caption, '[025]');
        expect(
          result.pages.any((p) => p.url.contains('shoucang.jpg')),
          isFalse,
        );
      },
    );

    test('parses raw non-writeln imglist with 40 pages', () {
      final items = List<String>.generate(
        40,
        (i) =>
            '{ url: fast_img_host+"//img5.wnimg2.cfd/data/4190/50/${(i + 1).toString().padLeft(3, '0')}.webp?verify=v$i", caption: "P${i + 1}"}',
      ).join(',');
      final script =
          '<script>var fast_img_host=""; var imglist = [$items];</script>';

      final result = site.parseComicGalleryScript(script, baseUri: baseUri);

      expect(result.pages.length, 40);
      expect(
        result.pages[0].url,
        'https://img5.wnimg2.cfd/data/4190/50/001.webp?verify=v0',
      );
      expect(
        result.pages[39].url,
        'https://img5.wnimg2.cfd/data/4190/50/040.webp?verify=v39',
      );
    });

    test('throws SiteChallengeException on Cloudflare challenge', () {
      expect(
        () => site.parseComicGalleryScript(
          '<html><title>Just a moment...</title>cf-browser-verification</html>',
          baseUri: baseUri,
        ),
        throwsA(isA<site.SiteChallengeException>()),
      );
    });

    test('throws SiteParseException when imglist is missing', () {
      expect(
        () => site.parseComicGalleryScript(
          'document.writeln("console.log(1);");',
          baseUri: baseUri,
        ),
        throwsA(isA<site.SiteParseException>()),
      );
    });
  });

  group('comicPages gallery fallback', () {
    test(
      'fetches full 20 pages from photos-gallery when photos-item has p_enc',
      () async {
        final requestedPaths = <String>[];
        final client = MockClient((request) async {
          requestedPaths.add(request.url.path);
          if (request.url.path == '/photos-item-aid-419058.html') {
            return http.Response(
              _buildTruncatedItemScript(aid: 58, totalPages: 20),
              200,
              headers: const {'content-type': 'text/html; charset=utf-8'},
            );
          }
          if (request.url.path == '/photos-gallery-aid-419058.html') {
            final entries = <({String url, String caption})>[
              for (var i = 1; i <= 20; i++)
                (
                  url:
                      '//img5.wnimg2.cfd/data/4190/58/${i.toString().padLeft(3, '0')}.jpg?verify=1798329600-p$i',
                  caption: '[${i.toString().padLeft(3, '0')}]',
                ),
              (
                url: '/themes/weitu/images/bg/shoucang.jpg',
                caption: '喜歡紳士漫畫的同學請加入收藏哦！',
              ),
            ];
            return http.Response(
              _buildDocWritelnGalleryScript(entries),
              200,
              headers: const {'content-type': 'application/javascript; charset=utf-8'},
            );
          }
          return http.Response('not found', 404);
        });

        final result = await site.comicPages(
          host: 'https://www.wnacg.buzz',
          id: 419058,
          client: client,
        );

        expect(requestedPaths, <String>[
          '/photos-item-aid-419058.html',
          '/photos-gallery-aid-419058.html',
        ]);
        expect(result.pages.length, 20);
        expect(result.pages.last.caption, '[020]');
        expect(
          result.pages.any((p) => p.url.contains('shoucang.jpg')),
          isFalse,
        );
      },
    );

    test(
      'fetches photos-gallery when page_size exceeds page_url even without p_enc',
      () async {
        final requestedPaths = <String>[];
        final client = MockClient((request) async {
          requestedPaths.add(request.url.path);
          if (request.url.path == '/photos-item-aid-419057.html') {
            return http.Response(
              _buildTruncatedItemScript(
                aid: 57,
                totalPages: 30,
                includePEnc: false,
              ),
              200,
            );
          }
          if (request.url.path == '/photos-gallery-aid-419057.html') {
            final entries = <({String url, String caption})>[
              for (var i = 1; i <= 30; i++)
                (
                  url:
                      '//img5.wnimg2.cfd/data/4190/57/${i.toString().padLeft(3, '0')}.webp?verify=tok$i',
                  caption: '[$i]',
                ),
            ];
            return http.Response(
              _buildDocWritelnGalleryScript(entries),
              200,
            );
          }
          return http.Response('not found', 404);
        });

        final result = await site.comicPages(
          host: 'https://www.wnacg.buzz',
          id: 419057,
          client: client,
        );

        expect(requestedPaths, <String>[
          '/photos-item-aid-419057.html',
          '/photos-gallery-aid-419057.html',
        ]);
        expect(result.pages.length, 30);
      },
    );

    test(
      'does not fetch photos-gallery for a genuine 3-page comic without p_enc',
      () async {
        final requestedPaths = <String>[];
        final client = MockClient((request) async {
          requestedPaths.add(request.url.path);
          if (request.url.path == '/photos-item-aid-419055.html') {
            return http.Response(
              _buildTruncatedItemScript(
                aid: 55,
                totalPages: 3,
                includePEnc: false,
              ),
              200,
            );
          }
          return http.Response('unexpected request', 500);
        });

        final result = await site.comicPages(
          host: 'https://www.wnacg.buzz',
          id: 419055,
          client: client,
        );

        expect(requestedPaths, <String>['/photos-item-aid-419055.html']);
        expect(result.pages.length, 3);
      },
    );
  });
}
