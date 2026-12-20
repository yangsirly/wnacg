import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/ai.dart' as ai;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/configs/host.dart' as host_config;

class _RejectHttp extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      throw const SocketException('Offline test must not access network');
}

http.Response _html(String body) => http.Response.bytes(
  utf8.encode(body),
  200,
  headers: const {'content-type': 'text/html; charset=utf-8'},
);

String _previewCard(String href, String src) => '''
<li class="gallary_item">
  <div class="pic_box"><a href="$href"><img src="$src" /></a></div>
</li>
''';

void main() {
  HttpOverrides? previousOverrides;
  setUp(() {
    previousOverrides = HttpOverrides.current;
    HttpOverrides.global = _RejectHttp();
  });
  tearDown(() => HttpOverrides.global = previousOverrides);

  test(
    'www preset hosts constrain previews while AI colors accept public HTTPS sources',
    () {
      expect(
        host_config.normalizeValidHttpsHost(host_config.defaultSiteHost),
        'https://www.wnacg.buzz',
      );
      expect(
        host_config.presetHostMap.keys,
        containsAll(<String>[
          'https://www.wnacg.buzz',
          'https://www.wnacg.site',
        ]),
      );

      final buzzOrigin = site.normalizeSiteHost(host_config.defaultSiteHost);
      final allowedCases = <String, String>{
        '/data/t/01.webp?sign=x%2Fy':
            'https://www.wnacg.buzz/data/t/01.webp?sign=x%2Fy',
        'https://www.wnacg.buzz/data/t/01.webp':
            'https://www.wnacg.buzz/data/t/01.webp',
        'https://img.www.wnacg.buzz/data/t/01.webp':
            'https://img.www.wnacg.buzz/data/t/01.webp',
        'https://wnacg.buzz/data/t/01.webp':
            'https://wnacg.buzz/data/t/01.webp',
        'https://t1.wnacg.buzz/data/t/01.webp?t=1&sign=abc':
            'https://t1.wnacg.buzz/data/t/01.webp?t=1&sign=abc',
        '//t2.wnacg.buzz/data/t/02.webp': 'https://t2.wnacg.buzz/data/t/02.webp',
        'https://img4.wnimg2.cfd/data/t/03.webp':
            'https://img4.wnimg2.cfd/data/t/03.webp',
        '//t4.wnimg2.cfd/data/t/04.webp': 'https://t4.wnimg2.cfd/data/t/04.webp',
      };
      for (final entry in allowedCases.entries) {
        expect(
          site.normalizePreviewImageUrl(entry.key, baseUri: buzzOrigin),
          entry.value,
          reason: 'Expected preview URL to be allowed: ${entry.key}',
        );
        expect(
          ai
              .validateAiColorImageUrl(
                entry.key,
                siteHost: host_config.defaultSiteHost,
              )
              .allowed,
          isTrue,
          reason: 'Expected valid AI color source: ${entry.key}',
        );
      }

      const publicHttpsAiSources = <String>[
        'https://www.wnacg.site/data/t/01.webp',
        'https://wnacg.site/data/t/01.webp',
        'https://t1.wnacg.site/data/t/01.webp',
        'https://cdn.example.net/data/t/01.webp',
        'https://evil-wnacg.buzz/data/t/01.webp',
        'https://mywnacg.buzz/data/t/01.webp',
        'https://wnacg.buzz.evil.com/data/t/01.webp',
        'https://wnimg2.cfd/data/t/01.webp',
        'https://evilwnimg2.cfd/data/t/01.webp',
        'https://img4.wnimg2.cfd.evil.com/data/t/01.webp',
        'https://img4.wnimg3.cfd/data/t/01.webp',
      ];
      for (final url in publicHttpsAiSources) {
        expect(
          site.normalizePreviewImageUrl(url, baseUri: buzzOrigin),
          isNull,
          reason: 'Expected preview URL to remain rejected: $url',
        );
        expect(
          ai
              .validateAiColorImageUrl(
                url,
                siteHost: host_config.defaultSiteHost,
              )
              .allowed,
          isTrue,
          reason: 'Expected public HTTPS AI color source to be allowed: $url',
        );
      }

      const intrinsicallyInvalid = <String>[
        'https://t1.wnacg.buzz:8443/data/t/01.webp',
        'https://user:pass@t1.wnacg.buzz/data/t/01.webp',
        'https://127.0.0.1/data/t/01.webp',
        'https://localhost/data/t/01.webp',
        'https://t1.wnacg.local/data/t/01.webp',
        'https://t1.wnacg.internal/data/t/01.webp',
      ];
      for (final url in intrinsicallyInvalid) {
        expect(
          site.normalizePreviewImageUrl(url, baseUri: buzzOrigin),
          isNull,
          reason: 'Expected preview URL to be rejected: $url',
        );
        expect(
          ai
              .validateAiColorImageUrl(
                url,
                siteHost: host_config.defaultSiteHost,
              )
              .allowed,
          isFalse,
          reason: 'Expected intrinsically invalid AI source to be rejected: $url',
        );
      }

      final siteOrigin = site.normalizeSiteHost('https://www.wnacg.site');
      expect(
        site.normalizePreviewImageUrl(
          'https://t1.wnacg.site/data/t/01.webp',
          baseUri: siteOrigin,
        ),
        'https://t1.wnacg.site/data/t/01.webp',
      );
      expect(
        site.normalizePreviewImageUrl(
          'https://wnacg.site/data/t/01.webp',
          baseUri: siteOrigin,
        ),
        'https://wnacg.site/data/t/01.webp',
      );
      expect(
        site.normalizePreviewImageUrl(
          'https://t1.wnacg.buzz/data/t/01.webp',
          baseUri: siteOrigin,
        ),
        isNull,
      );
    },
  );

  test(
    'does not widen public suffixes, non-www subdomains, or invalid base origins',
    () {
      for (final suffix in const <String>['co.uk', 'com.cn', 'co.jp']) {
        final origin = Uri.parse('https://www.$suffix');
        expect(
          site.normalizePreviewImageUrl(
            'https://www.$suffix/thumb.webp',
            baseUri: origin,
          ),
          'https://www.$suffix/thumb.webp',
        );
        expect(
          site.normalizePreviewImageUrl(
            'https://img.www.$suffix/thumb.webp',
            baseUri: origin,
          ),
          'https://img.www.$suffix/thumb.webp',
        );
        expect(
          site.normalizePreviewImageUrl(
            'https://$suffix/thumb.webp',
            baseUri: origin,
          ),
          isNull,
          reason: 'Must not widen bare public suffix $suffix',
        );
        expect(
          site.normalizePreviewImageUrl(
            'https://evil.$suffix/thumb.webp',
            baseUri: origin,
          ),
          isNull,
          reason: 'Must not widen sibling on public suffix $suffix',
        );
      }

      final singleTldWww = Uri.parse('https://www.com');
      expect(
        site.normalizePreviewImageUrl(
          'https://www.com/thumb.webp',
          baseUri: singleTldWww,
        ),
        'https://www.com/thumb.webp',
      );
      expect(
        site.normalizePreviewImageUrl(
          'https://evil.com/thumb.webp',
          baseUri: singleTldWww,
        ),
        isNull,
      );

      final nonWwwSub = Uri.parse('https://m.wnacg.buzz');
      expect(
        site.normalizePreviewImageUrl(
          'https://img.m.wnacg.buzz/thumb.webp',
          baseUri: nonWwwSub,
        ),
        'https://img.m.wnacg.buzz/thumb.webp',
      );
      for (final url in const <String>[
        'https://wnacg.buzz/thumb.webp',
        'https://t1.wnacg.buzz/thumb.webp',
        'https://www.wnacg.buzz/thumb.webp',
      ]) {
        expect(
          site.normalizePreviewImageUrl(url, baseUri: nonWwwSub),
          isNull,
          reason: 'Must not strip non-www subdomain for $url',
        );
      }

      final bareOrigin = Uri.parse('https://wnacg.buzz');
      expect(
        site.normalizePreviewImageUrl(
          'https://www.wnacg.buzz/thumb.webp',
          baseUri: bareOrigin,
        ),
        'https://www.wnacg.buzz/thumb.webp',
      );
      expect(
        site.normalizePreviewImageUrl(
          'https://t1.wnacg.buzz/thumb.webp',
          baseUri: bareOrigin,
        ),
        'https://t1.wnacg.buzz/thumb.webp',
      );
      expect(
        site.normalizePreviewImageUrl(
          'https://evil-wnacg.buzz/thumb.webp',
          baseUri: bareOrigin,
        ),
        isNull,
      );

      for (final badBase in <Uri>[
        Uri.parse('http://www.wnacg.buzz'),
        Uri.parse('https://www.wnacg.buzz:8443'),
        Uri.parse('https://user:pass@www.wnacg.buzz'),
        Uri.parse('https://127.0.0.1'),
        Uri.parse('https://www.localhost'),
      ]) {
        expect(
          site.normalizePreviewImageUrl(
            'https://t1.wnacg.buzz/thumb.webp',
            baseUri: badBase,
          ),
          isNull,
          reason: 'Must reject invalid baseUri $badBase',
        );
        expect(
          site.normalizePreviewImageUrl(
            'https://img4.wnimg2.cfd/thumb.webp',
            baseUri: badBase,
          ),
          isNull,
          reason: 'Must reject CDN under invalid baseUri $badBase',
        );
      }
    },
  );

  test(
    'comicDetail accepts same-root preview thumbnails while keeping uploader routes strict same-origin',
    () async {
      const origin = 'https://www.wnacg.buzz';
      final originUri = Uri.parse(origin);
      expect(
        site.parseUploaderListRoute(
          'https://wnacg.buzz/albums-user-uid-42.html',
          baseUri: originUri,
        ),
        isNull,
      );
      expect(
        site.parseUploaderListRoute(
          'https://www.wnacg.buzz/albums-user-uid-42.html',
          baseUri: originUri,
        ),
        (uid: '42', path: '/albums-user-uid-42.html'),
      );

      final cards = StringBuffer()
        ..write(
          _previewCard(
            '/photos-view-id-8000.html',
            'https://t1.wnacg.buzz/data/t/8000/cover.webp',
          ),
        )
        ..write(
          _previewCard(
            '/photos-view-id-8001.html',
            'https://t1.wnacg.buzz/data/t/8000/01.webp',
          ),
        )
        ..write(
          _previewCard(
            '/photos-view-id-8002.html',
            'https://wnacg.buzz/data/t/8000/02.webp',
          ),
        )
        ..write(
          _previewCard(
            '/photos-view-id-8003.html',
            '//img4.wnimg2.cfd/data/t/8000/03.webp',
          ),
        )
        ..write(
          _previewCard(
            '/photos-view-id-8004.html',
            'https://www.wnacg.site/data/t/8000/04.webp',
          ),
        )
        ..write(
          _previewCard(
            '/photos-view-id-8005.html',
            'https://evil-wnacg.buzz/data/t/8000/05.webp',
          ),
        )
        ..write(
          _previewCard(
            '/photos-view-id-8006.html',
            'https://wnimg2.cfd/data/t/8000/06.webp',
          ),
        );

      final client = MockClient((request) async {
        expect(request.url.origin, origin);
        expect(request.url.path, '/photos-index-aid-8000.html');
        return _html('''
<html><body>
  <div class="uwconn"><label>頁數：3P</label></div>
  <div class="uwuinfo">
    <a href="https://wnacg.buzz/albums-user-uid-99.html">跨站上传者</a>
    <a href="/albums-user-uid-42.html">同源上传者</a>
  </div>
  <div class="uwthumb"><img src="//t1.wnacg.buzz/data/t/8000/cover.webp" /></div>
  <div class="gallary_wrap"><ul class="cc">$cards</ul></div>
</body></html>
''');
      });
      addTearDown(client.close);

      final detail = await site.comicDetail(
        host: origin,
        id: 8000,
        client: client,
      );
      expect(detail.info.uploader.uid, '42');
      expect(detail.info.uploader.name, '同源上传者');
      expect(detail.info.uploader.listPath, '/albums-user-uid-42.html');

      final preview = detail.preview!;
      expect(preview.coverUrl, 'https://t1.wnacg.buzz/data/t/8000/cover.webp');
      expect(
        preview.thumbnails.map((thumb) => (thumb.photoId, thumb.url)).toList(),
        <(int, String)>[
          (8001, 'https://t1.wnacg.buzz/data/t/8000/01.webp'),
          (8002, 'https://wnacg.buzz/data/t/8000/02.webp'),
          (8003, 'https://img4.wnimg2.cfd/data/t/8000/03.webp'),
        ],
      );
    },
  );

  test(
    'shared image domain policy matches exact same-site and verified CDN limits',
    () {
      expect(site.isValidPublicImageHostname('www.wnacg.buzz'), isTrue);
      expect(site.isValidPublicImageHostname('127.0.0.1'), isFalse);
      expect(site.isValidPublicImageHostname('localhost'), isFalse);
      expect(site.isValidPublicImageHostname('host.local'), isFalse);

      final buzzDomains = site.deriveAllowedImageSiteDomains('www.wnacg.buzz');
      expect(buzzDomains, equals(<String>{'www.wnacg.buzz', 'wnacg.buzz'}));
      expect(site.isAllowedSiteImageHost('t1.wnacg.buzz', buzzDomains), isTrue);
      expect(site.isAllowedSiteImageHost('img4.wnimg2.cfd', buzzDomains), isTrue);
      expect(site.isAllowedSiteImageHost('wnimg2.cfd', buzzDomains), isFalse);
      expect(site.isAllowedSiteImageHost('www.wnacg.site', buzzDomains), isFalse);

      expect(
        site.deriveAllowedImageSiteDomains('www.co.uk'),
        equals(<String>{'www.co.uk'}),
      );
      expect(
        site.deriveAllowedImageSiteDomains('m.wnacg.buzz'),
        equals(<String>{'m.wnacg.buzz'}),
      );
    },
  );
}
