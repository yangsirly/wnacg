import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/jm_bridge.dart';
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/configs/numeric_search_source.dart';
import 'package:wnacg/configs/pager_column_number.dart';
import 'package:wnacg/configs/pager_controller_mode.dart';
import 'package:wnacg/configs/pager_view_mode.dart';
import 'package:wnacg/configs/show_viewed_mark.dart';
import 'package:wnacg/screens/components/jm_bridge_dialog.dart';
import 'package:wnacg/screens/search_screen.dart';

const _hostA = 'jm-a.example.test';
const _hostB = 'jm-b.example.test';

http.Response _htmlResponse(String html, {int statusCode = 200}) {
  return http.Response.bytes(
    utf8.encode(html),
    statusCode,
    headers: const {'content-type': 'text/html; charset=utf-8'},
  );
}

void main() {
  group('JM ID parsing', () {
    test('accepts valid numeric IDs and prefixed forms', () {
      expect(parseJmId('123456'), '123456');
      expect(parseJmId('  420  '), '420');
      expect(parseJmId('JM123456'), '123456');
      expect(parseJmId('jm: 98765'), '98765');
      expect(parseJmId('禁漫123456'), '123456');
      expect(parseJmId('禁漫号：55512'), '55512');
    });

    test('rejects invalid IDs and keeps bare numbers out of explicit queries', () {
      for (final bad in const [
        '',
        '   ',
        '0',
        '00123',
        '-12',
        '123abc',
        '123/456',
        'https://example.test/album/123',
        '12345678901',
      ]) {
        expect(parseJmId(bad), isNull, reason: 'Expected null for "$bad"');
      }

      // Bare numbers must not be hijacked as JM queries.
      expect(parseExplicitJmQuery('123456'), isNull);
      expect(parseExplicitJmQuery('JM123456'), '123456');
      expect(parseExplicitJmQuery('禁漫号:777'), '777');
    });
  });

  group('parseJmAlbumMetadata', () {
    test('parses title, author, and verified canonical ID from synthetic HTML', () {
      const html = '''
<html>
<head>
  <link rel="canonical" href="https://$_hostA/album/123456/" />
  <title>Ignored Title - 禁漫天堂</title>
</head>
<body>
  <h1 id="book-name">  測試標題   第一話 </h1>
  <span itemprop="author"><a href="/search/photos?search_query=Tester">作者A</a></span>
  <img src="https://cdn.example.test/should-not-be-used.webp" />
</body>
</html>''';
      final metadata = parseJmAlbumMetadata(
        html,
        expectedId: '123456',
        sourceUri: Uri.https(_hostA, '/album/123456/'),
      );
      expect(metadata.jmId, '123456');
      expect(metadata.title, '測試標題 第一話');
      expect(metadata.author, '作者A');
      expect(metadata.searchKeyword, '測試標題 第一話');
    });

    test('falls back to title suffix stripping and tag-block author', () {
      const html = '''
<html>
<head>
  <title>Fallback Work - 18comic</title>
</head>
<body>
  <div class="tag-block">作者：<a href="/search">筆名B</a></div>
</body>
</html>''';
      final metadata = parseJmAlbumMetadata(html, expectedId: '654321');
      expect(metadata.jmId, '654321');
      expect(metadata.title, 'Fallback Work');
      expect(metadata.author, '筆名B');
    });

    test('treats empty or placeholder author as null', () {
      const html = '''
<html>
<head><meta property="og:title" content="Solo Work" /></head>
<body><span data-type="author">無</span></body>
</html>''';
      final metadata = parseJmAlbumMetadata(html, expectedId: '100');
      expect(metadata.title, 'Solo Work');
      expect(metadata.author, isNull);
    });

    test('rejects mismatched canonical album ID', () {
      const html = '''
<html>
<head>
  <link rel="canonical" href="https://$_hostA/album/999999/" />
  <title>Wrong Work</title>
</head>
<body><h1 id="book-name">Wrong Work</h1></body>
</html>''';
      expect(
        () => parseJmAlbumMetadata(html, expectedId: '123456'),
        throwsA(isA<JmBridgeParseException>()),
      );
    });

    test('rejects anti-bot challenge HTML and missing title', () {
      expect(
        () => parseJmAlbumMetadata(
          '<html><body>Checking your browser before accessing</body></html>',
          expectedId: '123456',
        ),
        throwsA(isA<JmBridgeChallengeException>()),
      );
      expect(
        () => parseJmAlbumMetadata('<html><body></body></html>', expectedId: '123456'),
        throwsA(isA<JmBridgeParseException>()),
      );
    });
  });

  group('fetchJmAlbumMetadata', () {
    test('performs cookie-less HTTPS GET and follows allowlisted redirect', () async {
      final seenRequests = <http.BaseRequest>[];
      final client = MockClient((request) async {
        seenRequests.add(request);
        if (request.url.host == _hostA) {
          return http.Response(
            '',
            302,
            headers: const {'location': 'https://$_hostB/album/123456/'},
          );
        }
        return _htmlResponse('''
<html>
<head><link rel="canonical" href="https://$_hostB/album/123456/" /></head>
<body><h1 id="book-name">Redirected Title</h1><span itemprop="author">Auth</span></body>
</html>''');
      });

      final metadata = await fetchJmAlbumMetadata(
        'JM123456',
        client: client,
        allowedHosts: const [_hostA, _hostB],
      );

      expect(metadata.jmId, '123456');
      expect(metadata.title, 'Redirected Title');
      expect(metadata.author, 'Auth');
      expect(metadata.sourceUri, Uri.https(_hostB, '/album/123456/'));
      expect(seenRequests, hasLength(2));
      for (final req in seenRequests) {
        expect(req.method, 'GET');
        expect(req.url.scheme, 'https');
        expect(req.url.path, '/album/123456/');
        expect(req.headers.containsKey('cookie'), isFalse);
        expect(req.headers.containsKey('authorization'), isFalse);
        expect(req.headers.containsKey('referer'), isFalse);
      }
    });

    test('blocks redirects outside allowlist or downgrading to HTTP', () async {
      final offHostClient = MockClient((request) async {
        return http.Response(
          '',
          302,
          headers: const {'location': 'https://evil.example.test/album/123456/'},
        );
      });
      await expectLater(
        fetchJmAlbumMetadata(
          '123456',
          client: offHostClient,
          allowedHosts: const [_hostA],
        ),
        throwsA(isA<JmBridgeHostNotAllowedException>()),
      );

      final httpDowngradeClient = MockClient((request) async {
        return http.Response(
          '',
          302,
          headers: const {'location': 'http://$_hostA/album/123456/'},
        );
      });
      await expectLater(
        fetchJmAlbumMetadata(
          '123456',
          client: httpDowngradeClient,
          allowedHosts: const [_hostA],
        ),
        throwsA(isA<JmBridgeHostNotAllowedException>()),
      );
    });

    test('falls back on HTTP 500 but stops immediately on challenge', () async {
      var calls = 0;
      final fallbackClient = MockClient((request) async {
        calls++;
        if (request.url.host == _hostA) {
          return _htmlResponse('error', statusCode: 500);
        }
        return _htmlResponse('<h1 id="book-name">Mirror Title</h1>');
      });
      final fallback = await fetchJmAlbumMetadata(
        '42',
        client: fallbackClient,
        allowedHosts: const [_hostA, _hostB],
      );
      expect(calls, 2);
      expect(fallback.title, 'Mirror Title');

      var challengeCalls = 0;
      final challengeClient = MockClient((request) async {
        challengeCalls++;
        return _htmlResponse('<html><body>cf-turnstile</body></html>');
      });
      await expectLater(
        fetchJmAlbumMetadata(
          '42',
          client: challengeClient,
          allowedHosts: const [_hostA, _hostB],
        ),
        throwsA(isA<JmBridgeChallengeException>()),
      );
      expect(challengeCalls, 1);
    });
  });

  group('JmBridgeDialog widget', () {
    testWidgets('looks up metadata and returns title on 320dp large text', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      String? returnedTitle;
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(320, 720),
              textScaler: TextScaler.linear(1.8),
            ),
            child: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    onPressed: () async {
                      returnedTitle = await showJmBridgeDialog(
                        context: context,
                        fetchMetadata: (id) async => JmAlbumMetadata(
                          jmId: id,
                          title: 'Parsed Comic Title',
                          author: 'Author Name',
                          sourceUri: Uri.https(_hostA, '/album/$id/'),
                        ),
                      );
                    },
                    child: const Text('open'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.byKey(jmBridgeDialogKey), findsOneWidget);

      await tester.enterText(find.byKey(jmBridgeIdInputKey), 'abc');
      await tester.tap(find.byKey(jmBridgeLookupButtonKey));
      await tester.pumpAndSettle();
      expect(find.byKey(jmBridgeErrorTextKey), findsOneWidget);

      await tester.enterText(find.byKey(jmBridgeIdInputKey), 'JM123456');
      await tester.tap(find.byKey(jmBridgeLookupButtonKey));
      await tester.pumpAndSettle();

      expect(find.byKey(jmBridgeResultCardKey), findsOneWidget);
      expect(find.text('JM 123456'), findsOneWidget);
      expect(find.text('Parsed Comic Title'), findsOneWidget);
      expect(find.text('作者：Author Name'), findsOneWidget);

      await tester.tap(find.byKey(jmBridgeSearchWnacgButtonKey));
      await tester.pumpAndSettle();
      expect(returnedTitle, 'Parsed Comic Title');
      expect(tester.takeException(), isNull);
    });
  });

  group('SearchScreen JM numeric bridge UX', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('wnacg_jm_search_test_');
      await initStorage(root: tempDir.path);
      await writeProperty(
        'pager_controller_mode',
        PagerControllerMode.pager.toString(),
      );
      await writeProperty('pager_view_mode', PagerViewMode.info.toString());
      await initPagerControllerMode();
      await initPagerViewMode();
      await initPagerColumnCount();
      await initShowViewedMark();
      await writeProperty(
        numericSearchSourcePropertyKey,
        NumericSearchSource.both.toString(),
      );
      await initNumericSearchSource();
      await host_config.initHost();
    });

    tearDown(() async {
      site.setSiteHttpClient(null);
      site.closeSiteHttpClient();
      cache.resetImageCacheForTest();
      await closeStorage();
      if (tempDir.existsSync()) {
        try {
          await tempDir.delete(recursive: true);
        } catch (_) {}
      }
    });

    String fakeSearchHtml(int id, String title) => '''
<!doctype html><html><body>
<div class="gallary_wrap"><ul class="cc">
  <li class="li gallary_item"><div class="pic_box">
    <a href="/photos-index-aid-$id.html" title="$title">
      <img src="https://t4.cdn.example.test/data/t/$id/cover.webp" />
    </a>
  </div></li>
</ul></div>
<div class="f_left paginator"><span class="thispage">1</span></div>
</body></html>''';

    String fakeEmptySearchHtml() => '''
<!doctype html><html><body>
<div class="gallary_wrap"><ul class="cc"></ul></div>
<div class="f_left paginator"><span class="thispage">1</span></div>
</body></html>''';

    testWidgets(
      'bare numeric non-empty result skips JM banner/lookup and keeps manual AppBar action',
      (tester) async {
        final seenQueries = <String?>[];
        final jmLookups = <String>[];
        site.setSiteHttpClient(
          MockClient((request) async {
            final q = request.url.queryParameters['q'];
            seenQueries.add(q);
            return _htmlResponse(fakeSearchHtml(123456, 'WNACG Result for $q'));
          }),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: SearchScreen(
              keyword: '123456',
              jmMetadataFetcher: (id) async {
                jmLookups.add(id);
                return JmAlbumMetadata(
                  jmId: id,
                  title: 'JM Resolved Title',
                  sourceUri: Uri.https(_hostA, '/album/$id/'),
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(seenQueries, ['123456']);
        expect(find.text('WNACG Result for 123456'), findsOneWidget);
        expect(jmLookups, isEmpty);
        expect(find.byKey(searchJmHintBannerKey), findsNothing);
        expect(find.byKey(jmBridgeDialogKey), findsNothing);

        // Manual AppBar fallback action remains available and pre-fills the ID.
        expect(find.byKey(searchJmBridgeActionKey), findsOneWidget);
        await tester.tap(find.byKey(searchJmBridgeActionKey));
        await tester.pumpAndSettle();
        expect(find.byKey(jmBridgeDialogKey), findsOneWidget);
        final input = tester.widget<TextField>(find.byKey(jmBridgeIdInputKey));
        expect(input.controller?.text, '123456');
        expect(jmLookups, isEmpty);

        // Drain the unawaited sqflite lock-warning timer from creator observation.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 11));
      },
    );

    testWidgets(
      'bare numeric empty result shows non-blocking JM retry action and searches by parsed title',
      (tester) async {
        final seenQueries = <String?>[];
        final jmLookups = <String>[];
        site.setSiteHttpClient(
          MockClient((request) async {
            final q = request.url.queryParameters['q'];
            seenQueries.add(q);
            if (q == '123456') {
              return _htmlResponse(fakeEmptySearchHtml());
            }
            return _htmlResponse(fakeSearchHtml(777, 'WNACG Result for $q'));
          }),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: SearchScreen(
              keyword: '123456',
              jmMetadataFetcher: (id) async {
                jmLookups.add(id);
                return JmAlbumMetadata(
                  jmId: id,
                  title: 'JM Resolved Title',
                  sourceUri: Uri.https(_hostA, '/album/$id/'),
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(seenQueries, ['123456']);
        expect(jmLookups, isEmpty);
        expect(find.byKey(jmBridgeDialogKey), findsNothing);
        expect(find.byKey(searchJmHintBannerKey), findsOneWidget);
        expect(find.text('解析标题并重试'), findsOneWidget);

        await tester.tap(find.byKey(searchJmHintButtonKey));
        await tester.pumpAndSettle();
        expect(find.byKey(jmBridgeDialogKey), findsOneWidget);
        final input = tester.widget<TextField>(find.byKey(jmBridgeIdInputKey));
        expect(input.controller?.text, '123456');
        expect(jmLookups, isEmpty);

        await tester.tap(find.byKey(jmBridgeLookupButtonKey));
        await tester.pumpAndSettle();
        expect(jmLookups, ['123456']);

        await tester.tap(find.byKey(jmBridgeSearchWnacgButtonKey));
        await tester.pumpAndSettle();
        expect(seenQueries, ['123456', 'JM Resolved Title']);
        expect(find.text('WNACG Result for JM Resolved Title'), findsOneWidget);

        // Drain the unawaited sqflite lock-warning timer from creator observation.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 11));
      },
    );

    testWidgets(
      'explicit JM input searches WNACG first, shows retry banner only on empty, and hides invalid numeric',
      (tester) async {
        final seenQueries = <String?>[];
        final jmLookups = <String>[];
        site.setSiteHttpClient(
          MockClient((request) async {
            final q = request.url.queryParameters['q'];
            seenQueries.add(q);
            if (q == 'JM123456' && seenQueries.length == 1) {
              return _htmlResponse(fakeSearchHtml(777, 'Result $q'));
            }
            if (q == 'JM123456' || q == '00123') {
              return _htmlResponse(fakeEmptySearchHtml());
            }
            return _htmlResponse(fakeSearchHtml(888, 'WNACG Result for $q'));
          }),
        );

        // 1. Explicit JM query with non-empty WNACG result: no JM lookup, no banner.
        await tester.pumpWidget(
          MaterialApp(
            home: SearchScreen(
              keyword: 'JM123456',
              jmMetadataFetcher: (id) async {
                jmLookups.add(id);
                return JmAlbumMetadata(
                  jmId: id,
                  title: 'Parsed Explicit Title',
                  sourceUri: Uri.https(_hostA, '/album/$id/'),
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(seenQueries, ['JM123456']);
        expect(jmLookups, isEmpty);
        expect(find.byKey(searchJmHintBannerKey), findsNothing);
        expect(find.byKey(searchJmBridgeActionKey), findsOneWidget);

        // 2. Explicit JM query with empty WNACG result: banner appears, no auto-lookup.
        await tester.pumpWidget(
          MaterialApp(
            key: const ValueKey('explicit-empty'),
            home: SearchScreen(
              keyword: 'JM123456',
              jmMetadataFetcher: (id) async {
                jmLookups.add(id);
                return JmAlbumMetadata(
                  jmId: id,
                  title: 'Parsed Explicit Title',
                  sourceUri: Uri.https(_hostA, '/album/$id/'),
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(seenQueries, ['JM123456', 'JM123456']);
        expect(jmLookups, isEmpty);
        expect(find.byKey(searchJmHintBannerKey), findsOneWidget);
        expect(
          find.text('WNACG 暂无结果；检测到禁漫号 JM 123456（与 WNACG 漫画 ID 无关）'),
          findsOneWidget,
        );
        expect(find.text('解析标题并搜索'), findsOneWidget);

        await tester.tap(find.byKey(searchJmHintButtonKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(jmBridgeLookupButtonKey));
        await tester.pumpAndSettle();
        expect(jmLookups, ['123456']);

        await tester.tap(find.byKey(jmBridgeSearchWnacgButtonKey));
        await tester.pumpAndSettle();
        expect(seenQueries, ['JM123456', 'JM123456', 'Parsed Explicit Title']);
        expect(
          find.text('WNACG Result for Parsed Explicit Title'),
          findsOneWidget,
        );

        // 3. Invalid numeric with empty result hides banner.
        await tester.pumpWidget(
          const MaterialApp(
            key: ValueKey('invalid-numeric'),
            home: SearchScreen(keyword: '00123'),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(searchJmHintBannerKey), findsNothing);

        // Drain the unawaited sqflite lock-warning timer from creator observation.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 11));
      },
    );

    testWidgets(
      'wnacgOnly hides JM fallback on empty bare numeric while keeping manual action and explicit JM behavior',
      (tester) async {
        await tester.runAsync(
          () => setNumericSearchSource(NumericSearchSource.wnacgOnly),
        );
        final seenQueries = <String?>[];
        final jmLookups = <String>[];
        site.setSiteHttpClient(
          MockClient((request) async {
            final q = request.url.queryParameters['q'];
            seenQueries.add(q);
            return _htmlResponse(fakeEmptySearchHtml());
          }),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: SearchScreen(
              keyword: '123456',
              jmMetadataFetcher: (id) async {
                jmLookups.add(id);
                return JmAlbumMetadata(
                  jmId: id,
                  title: 'Should Not Fetch',
                  sourceUri: Uri.https(_hostA, '/album/$id/'),
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(seenQueries, ['123456']);
        expect(jmLookups, isEmpty);
        expect(find.byKey(searchJmHintBannerKey), findsNothing);
        expect(find.byKey(searchJmBridgeActionKey), findsOneWidget);

        // Explicit JM-prefixed query remains JM-specific even in wnacgOnly mode.
        await tester.pumpWidget(
          MaterialApp(
            key: const ValueKey('explicit-in-wnacg-only'),
            home: SearchScreen(
              keyword: 'JM123456',
              jmMetadataFetcher: (id) async {
                jmLookups.add(id);
                return JmAlbumMetadata(
                  jmId: id,
                  title: 'Explicit Title',
                  sourceUri: Uri.https(_hostA, '/album/$id/'),
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(seenQueries, ['123456', 'JM123456']);
        expect(jmLookups, isEmpty);
        expect(find.byKey(searchJmHintBannerKey), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 11));
      },
    );

    testWidgets(
      'jmOnly skips WNACG for bare numeric, resolves JM title once, and searches WNACG by title',
      (tester) async {
        await tester.runAsync(
          () => setNumericSearchSource(NumericSearchSource.jmOnly),
        );
        final seenQueries = <String?>[];
        final jmLookups = <String>[];
        site.setSiteHttpClient(
          MockClient((request) async {
            final q = request.url.queryParameters['q'];
            seenQueries.add(q);
            return _htmlResponse(fakeSearchHtml(901, 'WNACG Result for $q'));
          }),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: SearchScreen(
              keyword: '123456',
              jmMetadataFetcher: (id) async {
                jmLookups.add(id);
                return JmAlbumMetadata(
                  jmId: id,
                  title: 'JM Only Title',
                  sourceUri: Uri.https(_hostA, '/album/$id/'),
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(jmLookups, ['123456']);
        expect(seenQueries, ['JM Only Title']);
        expect(find.byKey(searchJmResolvedBannerKey), findsOneWidget);
        expect(find.byKey(searchJmHintBannerKey), findsNothing);
        expect(find.text('WNACG Result for JM Only Title'), findsOneWidget);
        expect(find.byKey(searchJmBridgeActionKey), findsOneWidget);

        // Ordinary text remains normal WNACG search even in jmOnly mode.
        await tester.pumpWidget(
          MaterialApp(
            key: const ValueKey('ordinary-in-jm-only'),
            home: SearchScreen(
              keyword: 'ordinary text',
              jmMetadataFetcher: (id) async {
                jmLookups.add(id);
                return JmAlbumMetadata(
                  jmId: id,
                  title: 'Unused',
                  sourceUri: Uri.https(_hostA, '/album/$id/'),
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(jmLookups, ['123456']);
        expect(seenQueries, ['JM Only Title', 'ordinary text']);
        expect(find.text('WNACG Result for ordinary text'), findsOneWidget);
        expect(find.byKey(searchJmResolvedBannerKey), findsNothing);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 11));
      },
    );

    testWidgets(
      'jmOnly shows clear error on JM lookup failure without calling WNACG, and retries cleanly',
      (tester) async {
        await tester.runAsync(
          () => setNumericSearchSource(NumericSearchSource.jmOnly),
        );
        final seenQueries = <String?>[];
        var attempts = 0;
        site.setSiteHttpClient(
          MockClient((request) async {
            final q = request.url.queryParameters['q'];
            seenQueries.add(q);
            return _htmlResponse(fakeSearchHtml(902, 'WNACG Result for $q'));
          }),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: SearchScreen(
              keyword: '654321',
              jmMetadataFetcher: (id) async {
                attempts++;
                if (attempts == 1) {
                  throw const JmBridgeException('模拟 JM 查询失败');
                }
                return JmAlbumMetadata(
                  jmId: id,
                  title: 'Recovered Title',
                  sourceUri: Uri.https(_hostA, '/album/$id/'),
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(attempts, 1);
        expect(seenQueries, isEmpty);
        expect(find.byKey(searchJmLookupErrorKey), findsOneWidget);
        expect(find.textContaining('禁漫号 JM 654321 解析失败'), findsOneWidget);

        await tester.tap(find.byKey(searchJmLookupRetryKey));
        await tester.pumpAndSettle();

        expect(attempts, 2);
        expect(seenQueries, ['Recovered Title']);
        expect(find.byKey(searchJmLookupErrorKey), findsNothing);
        expect(find.text('WNACG Result for Recovered Title'), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 11));
      },
    );
  });
}
