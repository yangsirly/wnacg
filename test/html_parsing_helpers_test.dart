import 'package:flutter_test/flutter_test.dart';
import 'package:html/parser.dart' as html_parser;
import 'package:wnacg/backend/html_parsing_helpers.dart';

void main() {
  group('effectivePort', () {
    test('returns explicit port when present', () {
      expect(effectivePort(Uri.parse('https://example.com:8443/a')), 8443);
      expect(effectivePort(Uri.parse('http://example.com:8080/a')), 8080);
    });

    test('returns default port for https and http', () {
      expect(effectivePort(Uri.parse('https://example.com/a')), 443);
      expect(effectivePort(Uri.parse('http://example.com/a')), 80);
    });
  });

  group('isAllowedSameOrigin', () {
    final httpsBase = Uri.parse('https://www.wnacg.com/');
    final httpBase = Uri.parse('http://www.wnacg.com/');

    test(
      'allows matching origin with case-insensitive host and default port',
      () {
        expect(
          isAllowedSameOrigin(
            httpsBase,
            Uri.parse('https://WWW.WNACG.COM:443/x'),
          ),
          isTrue,
        );
        expect(
          isAllowedSameOrigin(httpBase, Uri.parse('http://www.wnacg.com:80/x')),
          isTrue,
        );
      },
    );

    test('allows http to https upgrade only on default ports', () {
      expect(
        isAllowedSameOrigin(httpBase, Uri.parse('https://www.wnacg.com/x')),
        isTrue,
      );
      expect(
        isAllowedSameOrigin(
          Uri.parse('http://www.wnacg.com:8080/'),
          Uri.parse('https://www.wnacg.com/x'),
        ),
        isFalse,
      );
      expect(
        isAllowedSameOrigin(
          httpBase,
          Uri.parse('https://www.wnacg.com:8443/x'),
        ),
        isFalse,
      );
    });

    test(
      'rejects https downgrade, cross-host, userInfo, and non-http schemes',
      () {
        expect(
          isAllowedSameOrigin(httpsBase, Uri.parse('http://www.wnacg.com/x')),
          isFalse,
        );
        expect(
          isAllowedSameOrigin(httpsBase, Uri.parse('https://evil.example/x')),
          isFalse,
        );
        expect(
          isAllowedSameOrigin(
            httpsBase,
            Uri.parse('https://user:pass@www.wnacg.com/x'),
          ),
          isFalse,
        );
        expect(
          isAllowedSameOrigin(httpsBase, Uri.parse('ftp://www.wnacg.com/x')),
          isFalse,
        );
      },
    );
  });

  group('resolveSameOriginHref', () {
    final baseUri = Uri.parse('https://www.wnacg.com/albums.html');

    test('resolves relative and same-origin absolute URLs', () {
      expect(
        resolveSameOriginHref('/photos-index-aid-123.html', baseUri: baseUri),
        Uri.parse('https://www.wnacg.com/photos-index-aid-123.html'),
      );
      expect(
        resolveSameOriginHref(
          '  https://www.wnacg.com/albums-index-cate-1.html  ',
          baseUri: baseUri,
        ),
        Uri.parse('https://www.wnacg.com/albums-index-cate-1.html'),
      );
      expect(
        resolveSameOriginHref(
          '//www.wnacg.com/photos-index-aid-42.html',
          baseUri: baseUri,
        ),
        Uri.parse('https://www.wnacg.com/photos-index-aid-42.html'),
      );
    });

    test(
      'rejects null, empty, fragments, unsafe schemes, control chars, backslashes, and cross-origin',
      () {
        expect(resolveSameOriginHref(null, baseUri: baseUri), isNull);
        expect(resolveSameOriginHref('   ', baseUri: baseUri), isNull);
        expect(resolveSameOriginHref('#section', baseUri: baseUri), isNull);
        expect(
          resolveSameOriginHref('javascript:alert(1)', baseUri: baseUri),
          isNull,
        );
        expect(
          resolveSameOriginHref('DATA:text/html,hi', baseUri: baseUri),
          isNull,
        );
        expect(
          resolveSameOriginHref('mailto:a@b.com', baseUri: baseUri),
          isNull,
        );
        expect(resolveSameOriginHref('tel:12345', baseUri: baseUri), isNull);
        expect(resolveSameOriginHref('/bad\npath', baseUri: baseUri), isNull);
        expect(
          resolveSameOriginHref(r'\\evil.example\a', baseUri: baseUri),
          isNull,
        );
        expect(
          resolveSameOriginHref(
            'https://evil.example/photos-index-aid-1.html',
            baseUri: baseUri,
          ),
          isNull,
        );
      },
    );
  });

  group('cleanHtmlText', () {
    test('collapses contiguous whitespace and trims', () {
      expect(cleanHtmlText('  Hello \n\t  World  \r\n '), 'Hello World');
      expect(cleanHtmlText('   \t\n  '), '');
    });
  });

  group('extractImgSource', () {
    test(
      'prefers non-data src, then data-original, then data-src, then data src',
      () {
        final doc = html_parser.parse('''
        <img id="a" src=" https://img.example/a.jpg " data-original="/orig.jpg">
        <img id="b" src="data:image/gif;base64,R0lGODlhAQAB" data-original=" /orig.jpg " data-src="/lazy.jpg">
        <img id="c" src="data:image/gif;base64,R0lGODlhAQAB" data-src=" /lazy.jpg ">
        <img id="d" src="data:image/gif;base64,R0lGODlhAQAB">
        <img id="e">
      ''');

        expect(
          extractImgSource(doc.querySelector('#a')!),
          'https://img.example/a.jpg',
        );
        expect(extractImgSource(doc.querySelector('#b')!), '/orig.jpg');
        expect(extractImgSource(doc.querySelector('#c')!), '/lazy.jpg');
        expect(
          extractImgSource(doc.querySelector('#d')!),
          'data:image/gif;base64,R0lGODlhAQAB',
        );
        expect(extractImgSource(doc.querySelector('#e')!), isNull);
      },
    );
  });

  group('extractComicTitle', () {
    test(
      'follows precedence: picAnchor[title] -> info anchor title/text -> img[alt] -> picAnchor text',
      () {
        final doc = html_parser.parse('''
        <li id="c1">
          <div class="pic_box"><a title="  Pic   Title "><img alt="Img Alt">Anchor Text</a></div>
          <div class="info"><div class="title"><a title="Info Attr">Info Text</a></div></div>
        </li>
        <li id="c2">
          <div class="pic_box"><a><img alt="Img Alt">Anchor Text</a></div>
          <div class="info"><div class="title"><a title=" Info   Attr ">Info Text</a></div></div>
        </li>
        <li id="c3">
          <div class="pic_box"><a><img alt="Img Alt">Anchor Text</a></div>
          <div class="title"><a> Info \n Text </a></div>
        </li>
        <li id="c4">
          <div class="pic_box"><a><img alt=" Img \t Alt ">Anchor Text</a></div>
        </li>
        <li id="c5">
          <div class="pic_box"><a><img>  Anchor   Text </a></div>
        </li>
      ''');

        String titleFor(String id) {
          final item = doc.querySelector('#$id')!;
          return extractComicTitle(
            item,
            picAnchor: item.querySelector('.pic_box a')!,
            img: item.querySelector('img')!,
          );
        }

        expect(titleFor('c1'), 'Pic Title');
        expect(titleFor('c2'), 'Info Attr');
        expect(titleFor('c3'), 'Info Text');
        expect(titleFor('c4'), 'Img Alt');
        expect(titleFor('c5'), 'Anchor Text');
      },
    );
  });

  group('isBlockedAdNode and isInsideBlockedAdNode', () {
    test(
      'checks base ad class tokens case-insensitively and extraClassTokens explicitly',
      () {
        final doc = html_parser.parse('''
        <div class="Banner"><span id="in-banner">x</span></div>
        <div class="couplet"><span id="in-couplet">x</span></div>
        <div class="gg"><span id="in-gg">x</span></div>
        <div class="normal"><span id="in-normal">x</span></div>
      ''');

        expect(isInsideBlockedAdNode(doc.querySelector('#in-banner')!), isTrue);
        expect(
          isInsideBlockedAdNode(doc.querySelector('#in-normal')!),
          isFalse,
        );

        // 'couplet' is not in base tokens, only blocked when passed via extraClassTokens.
        expect(
          isInsideBlockedAdNode(doc.querySelector('#in-couplet')!),
          isFalse,
        );
        expect(
          isInsideBlockedAdNode(
            doc.querySelector('#in-couplet')!,
            extraClassTokens: const <String>{'couplet'},
          ),
          isTrue,
        );

        // 'gg' is only blocked when passed via extraClassTokens.
        expect(isBlockedAdNode(doc.querySelector('.gg')!), isFalse);
        expect(
          isInsideBlockedAdNode(
            doc.querySelector('#in-gg')!,
            extraClassTokens: const <String>{'gg', 'dlh'},
          ),
          isTrue,
        );
      },
    );

    test('respects checkAdIdPrefix and matchDataAdxadPrefix parameters', () {
      final doc = html_parser.parse('''
        <div id="ad-top"><span id="child-id-dash">x</span></div>
        <div id="AD_box"><span id="child-id-under">x</span></div>
        <div data-adxad-v3="1"><span id="child-v3">x</span></div>
        <div data-adxad-v4="1"><span id="child-v4">x</span></div>
      ''');

      expect(
        isInsideBlockedAdNode(doc.querySelector('#child-id-dash')!),
        isTrue,
      );
      expect(
        isInsideBlockedAdNode(doc.querySelector('#child-id-under')!),
        isTrue,
      );
      expect(
        isInsideBlockedAdNode(
          doc.querySelector('#child-id-dash')!,
          checkAdIdPrefix: false,
        ),
        isFalse,
      );

      expect(isInsideBlockedAdNode(doc.querySelector('#child-v3')!), isTrue);
      expect(isInsideBlockedAdNode(doc.querySelector('#child-v4')!), isFalse);
      expect(
        isInsideBlockedAdNode(
          doc.querySelector('#child-v4')!,
          matchDataAdxadPrefix: true,
        ),
        isTrue,
      );
    });
  });

  group('findChallengeMarker', () {
    test(
      'matches base markers case-insensitively and returns null for clean HTML',
      () {
        expect(findChallengeMarker('<html><body>Hello</body></html>'), isNull);
        expect(
          findChallengeMarker('<title>Just a Moment...</title>'),
          'just a moment...',
        );
        expect(
          findChallengeMarker('<div class="CF-TURNSTILE"></div>'),
          'cf-turnstile',
        );
      },
    );

    test('supports extraMarkers after base markers', () {
      const extras = <String>['g-recaptcha', '人机验证'];
      expect(findChallengeMarker('<div class="g-recaptcha"></div>'), isNull);
      expect(
        findChallengeMarker(
          '<div class="g-recaptcha"></div>',
          extraMarkers: extras,
        ),
        'g-recaptcha',
      );
      expect(
        findChallengeMarker('<p>请完成人机验证</p>', extraMarkers: extras),
        '人机验证',
      );
    });

    test('supports custom markers list overriding base markers', () {
      const accountMarkers = <String>[
        'cf-browser-verification',
        '/cdn-cgi/challenge-platform/',
        'attention required! | cloudflare',
        'just a moment...',
        'checking your browser before accessing',
        '_cf_chl_opt',
      ];

      expect(
        findChallengeMarker(
          '<div class="cf-turnstile"></div>',
          markers: accountMarkers,
        ),
        isNull,
      );
      expect(
        findChallengeMarker(
          '<script src="/challenge-platform/x.js"></script>',
          markers: accountMarkers,
        ),
        isNull,
      );
      expect(
        findChallengeMarker(
          '<script src="/cdn-cgi/challenge-platform/x.js"></script>',
          markers: accountMarkers,
        ),
        '/cdn-cgi/challenge-platform/',
      );
    });
  });
}
