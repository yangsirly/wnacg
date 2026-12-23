import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/jm_bridge.dart';
import 'package:wnacg/backend/jm_title_query.dart';
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/configs/numeric_search_source.dart';
import 'package:wnacg/configs/pager_column_number.dart';
import 'package:wnacg/configs/pager_controller_mode.dart';
import 'package:wnacg/configs/pager_view_mode.dart';
import 'package:wnacg/configs/show_viewed_mark.dart';
import 'package:wnacg/lab/discover/creator_watch.dart' show creatorWatchController;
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

Future<JmAlbumMetadata> _rateLimitedLookup(String id) =>
    throw const JmBridgeFailureException(JmBridgeFailure.rateLimited);
Future<JmAlbumMetadata> _timeoutLookup(String id) =>
    throw const JmBridgeFailureException(JmBridgeFailure.timeout);

Color? _paintedColor(Widget widget) {
  if (widget is Material) return widget.color;
  if (widget is ColoredBox) return widget.color;
  if (widget is DecoratedBox) {
    final decoration = widget.decoration;
    if (decoration is BoxDecoration) return decoration.color;
  }
  return null;
}

void _expectHeaderMatchesPage(
  WidgetTester tester, {
  required Color page,
  required Color secondaryContainer,
}) {
  final start = tester.element(find.byKey(searchJmTitleSubmitKey));
  var sawPage = false;
  var sawSecondary = false;
  start.visitAncestorElements((element) {
    final color = _paintedColor(element.widget);
    if (color == page) sawPage = true;
    if (color == secondaryContainer) sawSecondary = true;
    return element.widget is! Scaffold;
  });
  expect(sawSecondary, isFalse);
  expect(sawPage, isTrue);
}

void main() {
  group('JM title search query', () {
    test('removes translation and author tags without changing displayed metadata', () {
      expect(jmTitleQuery('作品名 [作者・個人漢化] 中文翻訳'), '作品名');
      expect(jmTitleQuery('Ｔｅｓｔ　Work [Digital]'), 'Test Work');
      expect(jmRelatedQuery('作品名 第2巻 [漢化]', '作者甲 / 作者乙'), '作者甲 作品名');
      expect(jmRelatedQuery('作品名 第2巻', null), isNull);
    });
  });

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

  group('JM safe failure categories', () {
    test('classifies HTTP status and typed failures without exposing details', () {
      final cases = <Object, JmBridgeFailure>{
        JmBridgeHttpException('secret host and response', statusCode: 429):
            JmBridgeFailure.rateLimited,
        JmBridgeHttpException('private', statusCode: 404): JmBridgeFailure.notFound,
        JmBridgeHttpException('private', statusCode: 403): JmBridgeFailure.denied,
        const JmBridgeChallengeException('private challenge detail'):
            JmBridgeFailure.challenge,
        TimeoutException('private URL'): JmBridgeFailure.timeout,
        const JmBridgeFailureException(JmBridgeFailure.invalidData):
            JmBridgeFailure.invalidData,
        const JmBridgeException('private exception text'):
            JmBridgeFailure.unknown,
      };
      for (final entry in cases.entries) {
        final failure = jmBridgeFailure(entry.key);
        expect(failure, entry.value);
        expect(failure.label, isNot(contains('private')));
        expect(failure.label, isNot(contains('secret')));
      }
      expect(jmBridgeFailure(const JmBridgeHttpException('x', statusCode: 429)).canRetry, isFalse);
      expect(jmBridgeFailure(TimeoutException('x')).canRetry, isTrue);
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

    test('stops after HTTP 429 without trying another mirror', () async {
      final hosts = <String>[];
      final client = MockClient((request) async {
        hosts.add(request.url.host);
        return _htmlResponse('private response', statusCode: 429);
      });
      await expectLater(fetchJmAlbumMetadata(
        '123', client: client, allowedHosts: const [_hostA, _hostB],
      ), throwsA(isA<JmBridgeHttpException>().having(
        (error) => jmBridgeFailure(error), 'safe category',
        JmBridgeFailure.rateLimited,
      )));
      expect(hosts, [_hostA]);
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

    test('falls back across allowlisted hosts on HTTP 500 and challenge without bypassing', () async {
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

      final challengeHosts = <String>[];
      final challengeClient = MockClient((request) async {
        challengeHosts.add(request.url.host);
        expect(request.headers.containsKey('cookie'), isFalse);
        expect(request.headers.containsKey('authorization'), isFalse);
        expect(request.headers.containsKey('referer'), isFalse);
        return _htmlResponse('<html><body>cf-turnstile</body></html>');
      });
      await expectLater(
        fetchJmAlbumMetadata(
          '42',
          client: challengeClient,
          allowedHosts: const [_hostA, _hostB],
        ),
        throwsA(
          isA<JmBridgeChallengeException>().having(
            (e) => e.message,
            'message',
            contains('2 个允许的 JM 域名'),
          ),
        ),
      );
      // Each allowlisted host is tried once; no retry or challenge bypass.
      expect(challengeHosts, const [_hostA, _hostB]);
    });

    test('falls back after HTTP 403 challenge header or body and never treats 403 as parse success', () async {
      final seenRequests = <http.BaseRequest>[];
      final client = MockClient((request) async {
        seenRequests.add(request);
        if (request.url.host == _hostA) {
          return http.Response.bytes(
            utf8.encode(
              '<html><head><title>Attention Required! | Cloudflare</title></head></html>',
            ),
            403,
            headers: const {'content-type': 'text/html; charset=utf-8'},
          );
        }
        return _htmlResponse(
          '<h1 id="book-name">Recovered From Mirror</h1>',
        );
      });

      final metadata = await fetchJmAlbumMetadata(
        '427413',
        client: client,
        allowedHosts: const [_hostA, _hostB],
      );
      expect(metadata.title, 'Recovered From Mirror');
      expect(metadata.sourceUri?.host, _hostB);
      expect(seenRequests.map((r) => r.url.host).toList(), const [_hostA, _hostB]);
      for (final req in seenRequests) {
        expect(req.headers.containsKey('cookie'), isFalse);
        expect(req.headers.containsKey('authorization'), isFalse);
        expect(req.headers.containsKey('referer'), isFalse);
      }

      final mixedHosts = <String>[];
      final allFailedClient = MockClient((request) async {
        mixedHosts.add(request.url.host);
        if (request.url.host == _hostA) {
          return http.Response.bytes(
            utf8.encode('<html><head><title>Just a moment...</title></head></html>'),
            403,
            headers: const {
              'content-type': 'text/html; charset=utf-8',
              'cf-mitigated': 'challenge',
            },
          );
        }
        return _htmlResponse('gateway error', statusCode: 502);
      });

      await expectLater(
        fetchJmAlbumMetadata(
          '427413',
          client: allFailedClient,
          allowedHosts: const [_hostA, _hostB],
        ),
        throwsA(
          isA<JmBridgeChallengeException>()
              .having((e) => e.statusCode, 'statusCode', 403)
              .having((e) => e.message, 'message', contains('其中 1 个返回了人机验证')),
        ),
      );
      expect(mixedHosts, const [_hostA, _hostB]);
    });

    test('hostProvider orders allowlisted hosts, drops untrusted hosts, and falls back safely', () async {
      final seenHosts = <String>[];
      final client = MockClient((request) async {
        seenHosts.add(request.url.host);
        if (request.url.host == _hostB) {
          return _htmlResponse('<h1 id="book-name">Provider Title</h1>');
        }
        return _htmlResponse('error', statusCode: 500);
      });

      final fromProvider = await fetchJmAlbumMetadata(
        '123',
        client: client,
        allowedHosts: const [_hostA, _hostB],
        hostProvider: () async => const [
          'evil.example.test',
          'bad host/path',
          _hostB,
        ],
      );
      expect(fromProvider.title, 'Provider Title');
      expect(seenHosts, const [_hostB]);

      final fallbackHosts = <String>[];
      final fallbackClient = MockClient((request) async {
        fallbackHosts.add(request.url.host);
        return _htmlResponse('<h1 id="book-name">Static Fallback</h1>');
      });

      final fromFallback = await fetchJmAlbumMetadata(
        '123',
        client: fallbackClient,
        allowedHosts: const [_hostA, _hostB],
        hostProvider: () async => throw StateError('release page unreachable'),
      );
      expect(fromFallback.title, 'Static Fallback');
      expect(fallbackHosts, const [_hostA]);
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
      final titleField = find.byKey(const Key('JM_BRIDGE_TITLE_INPUT'));
      expect(tester.widget<TextField>(titleField).controller?.text, 'Parsed Comic Title');
      expect(titleField, findsOneWidget);
      await tester.enterText(titleField, '');
      await tester.pump();
      expect(
        tester.widget<FilledButton>(find.byKey(jmBridgeSearchWnacgButtonKey)).onPressed,
        isNull,
      );

      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pump();
      expect(find.text('请输入搜索标题。'), findsOneWidget);

      await tester.enterText(find.byKey(jmBridgeIdInputKey), 'JM654322');
      await tester.pump();
      expect(find.text('请输入搜索标题。'), findsNothing);
      await tester.tap(find.byKey(jmBridgeLookupButtonKey));
      await tester.pumpAndSettle();
      expect(find.byKey(jmBridgeResultCardKey), findsOneWidget);

      await tester.enterText(titleField, '');
      await tester.pump();
      expect(
        tester.widget<FilledButton>(find.byKey(jmBridgeSearchWnacgButtonKey)).onPressed,
        isNull,
      );
      await tester.enterText(titleField, 'Edited Search Title');
      await tester.pump();
      expect(
        tester.widget<FilledButton>(find.byKey(jmBridgeSearchWnacgButtonKey)).onPressed,
        isNotNull,
      );
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(returnedTitle, 'Edited Search Title');
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('dialog shows safe non-retryable category and keeps manual title search', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: JmBridgeDialog(
      key: ValueKey('rate-limited-dialog'),
      initialId: '123',
      fetchMetadata: _rateLimitedLookup,
    )));
    await tester.tap(find.byKey(jmBridgeLookupButtonKey));
    await tester.pumpAndSettle();
    expect(find.text(JmBridgeFailure.rateLimited.label), findsOneWidget);
    expect(find.textContaining('private response'), findsNothing);
    expect(find.byKey(jmBridgeLookupButtonKey), findsNothing);
    final titleInput = find.byKey(const Key('JM_BRIDGE_MANUAL_TITLE_INPUT'));
    expect(titleInput, findsOneWidget);
    await tester.enterText(titleInput, 'Manual title');
    await tester.pump();
    expect(tester.widget<FilledButton>(
      find.byKey(jmBridgeSearchWnacgButtonKey)).onPressed, isNotNull);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const MaterialApp(home: JmBridgeDialog(
      key: ValueKey('timeout-dialog'),
      initialId: '123',
      fetchMetadata: _timeoutLookup,
    )));
    await tester.tap(find.byKey(jmBridgeLookupButtonKey));
    await tester.pumpAndSettle();
    expect(find.text(JmBridgeFailure.timeout.label), findsOneWidget);
    expect(find.byKey(jmBridgeLookupButtonKey), findsOneWidget);
    expect(find.textContaining('private'), findsNothing);
  });

  group('SearchScreen JM numeric bridge UX', () {
    late Directory tempDir;

    setUp(() async {
      await Directory('build').create(recursive: true);
      tempDir = await Directory('build').createTemp('wnacg_jm_search_test_');
      await initStorage(root: tempDir.path);
      // Page observation must initialize outside the widget fake clock.
      await creatorWatchController.load();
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
      'both mode searches digits and automatically resolves and searches JM title',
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

        expect(seenQueries, containsAll(['123456', 'JM Resolved Title']));
        expect(find.text('WNACG Result for 123456'), findsOneWidget);
        expect(jmLookups, ['123456']);
        expect(find.byKey(searchDigitSourceKey), findsOneWidget);
        expect(find.byKey(searchTitleSourceKey), findsOneWidget);
        expect(find.byKey(searchJmHintBannerKey), findsNothing);
        expect(find.byKey(jmBridgeDialogKey), findsNothing);

        // Manual AppBar action remains available and pre-fills the ID.
        expect(find.byKey(searchJmBridgeActionKey), findsOneWidget);
        await tester.tap(find.byKey(searchJmBridgeActionKey));
        await tester.pumpAndSettle();
        expect(find.byKey(jmBridgeDialogKey), findsOneWidget);
        final input = tester.widget<TextField>(find.byKey(jmBridgeIdInputKey));
        expect(input.controller?.text, '123456');
        expect(jmLookups, ['123456']);

        // Drain the unawaited sqflite lock-warning timer from creator observation.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 11));
      },
    );

    testWidgets(
      'both automatically shows resolved title results when numeric search is empty',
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

        expect(seenQueries, ['123456', 'JM Resolved Title']);
        expect(jmLookups, ['123456']);
        expect(find.byKey(jmBridgeDialogKey), findsNothing);
        expect(find.byKey(searchJmHintBannerKey), findsNothing);
        expect(find.byKey(searchJmResolvedBannerKey), findsOneWidget);
        expect(find.text('WNACG Result for JM Resolved Title'), findsOneWidget);
        expect(find.byKey(searchJmTitleInputKey), findsNothing);
        await tester.tap(find.byKey(searchJmBannerToggleKey));
        await tester.pumpAndSettle();
        expect(find.byKey(searchJmTitleInputKey), findsOneWidget);
        await tester.enterText(find.byKey(searchJmTitleInputKey), 'Manual Recovery');
        await tester.tap(find.byKey(searchJmTitleSubmitKey));
        await tester.pumpAndSettle();
        expect(seenQueries, ['123456', 'JM Resolved Title', 'Manual Recovery']);
        expect(find.text('WNACG Result for Manual Recovery'), findsOneWidget);

        // Drain the unawaited sqflite lock-warning timer from creator observation.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 11));
      },
    );

    testWidgets('explicit JM and Chinese prefixes resolve directly in every mode', (tester) async {
      final queries = <String?>[];
      final lookups = <String>[];
      site.setSiteHttpClient(MockClient((request) async {
        final q = request.url.queryParameters['q'];
        queries.add(q);
        return _htmlResponse(fakeSearchHtml(888, 'Result $q'));
      }));
      for (final mode in NumericSearchSource.values) {
        await tester.runAsync(() => setNumericSearchSource(mode));
        for (final keyword in ['JM123456', '禁漫123456']) {
          await tester.pumpWidget(MaterialApp(
            key: ValueKey('$mode:$keyword'),
            home: SearchScreen(
              keyword: keyword,
              jmMetadataFetcher: (id) async {
                lookups.add(id);
                return JmAlbumMetadata(jmId: id, title: 'Parsed Explicit Title');
              },
            ),
          ));
          await tester.pumpAndSettle();
          expect(queries.last, 'Parsed Explicit Title');
          expect(find.text('Result Parsed Explicit Title'), findsOneWidget);
          expect(find.byKey(searchJmBridgeActionKey), findsOneWidget);
          expect(find.byKey(searchDigitSourceKey), findsNothing);
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(seconds: 11));
        }
      }
      expect(queries, List.filled(6, 'Parsed Explicit Title'));
      expect(lookups, List.filled(6, '123456'));
    });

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

        expect(seenQueries, ['123456', 'Explicit Title']);
        expect(jmLookups, ['123456']);
        expect(find.byKey(searchJmEmptyWnacgKey), findsOneWidget);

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
        expect(find.byKey(searchJmEmptyWnacgKey), findsNothing);
        expect(find.byKey(searchJmHintBannerKey), findsNothing);
        expect(find.byKey(searchJmTitleInputKey), findsNothing);
        await tester.tap(find.byKey(searchJmBannerToggleKey));
        await tester.pumpAndSettle();
        final titleInput = find.byKey(searchJmTitleInputKey);
        expect(titleInput, findsOneWidget);
        expect(tester.widget<TextField>(titleInput).controller?.text, 'JM Only Title');
        expect(find.text('JM 标题：JM Only Title'), findsNothing);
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
        expect(find.text('JM 标题暂时解析失败，可重试或手动输入标题。'), findsOneWidget);
        expect(find.textContaining('模拟 JM 查询失败'), findsNothing);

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

    testWidgets(
      'jmOnly distinguishes empty WNACG title-match from JM metadata resolution',
      (tester) async {
        await tester.runAsync(
          () => setNumericSearchSource(NumericSearchSource.jmOnly),
        );
        final seenQueries = <String?>[];
        final jmLookups = <String>[];
        site.setSiteHttpClient(
          MockClient((request) async {
            seenQueries.add(request.url.queryParameters['q']);
            return _htmlResponse(fakeEmptySearchHtml());
          }),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: SearchScreen(
              keyword: '246810',
              jmMetadataFetcher: (id) async {
                jmLookups.add(id);
                return JmAlbumMetadata(
                  jmId: id,
                  title: 'Unmatched JM Title',
                  author: 'Meta Author',
                  sourceUri: Uri.https(_hostA, '/album/$id/'),
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(jmLookups, ['246810']);
        expect(seenQueries, ['Unmatched JM Title']);
        expect(find.byKey(searchJmEmptyWnacgKey), findsOneWidget);
        expect(find.byKey(searchJmResolvedBannerKey), findsNothing);
        expect(find.textContaining('作者：Meta Author'), findsOneWidget);
        expect(find.textContaining('来源：$_hostA'), findsNothing);
        expect(find.textContaining('WNACG 暂无标题匹配结果'), findsOneWidget);
        expect(find.byKey(searchJmTitleInputKey), findsOneWidget);
        expect(
          find.text('WNACG 暂无匹配「Unmatched JM Title」的结果'),
          findsOneWidget,
        );

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 11));
      },
    );

    testWidgets(
      'jmOnly resets stale empty-match state when keyword or source mode changes',
      (tester) async {
        await tester.runAsync(
          () => setNumericSearchSource(NumericSearchSource.jmOnly),
        );
        final seenQueries = <String?>[];
        site.setSiteHttpClient(
          MockClient((request) async {
            final q = request.url.queryParameters['q'];
            seenQueries.add(q);
            if (q == 'Empty Title') {
              return _htmlResponse(fakeEmptySearchHtml());
            }
            return _htmlResponse(fakeSearchHtml(903, 'Matched $q'));
          }),
        );

        Future<JmAlbumMetadata> fetcher(String id) async => JmAlbumMetadata(
          jmId: id,
          title: id == '111111' ? 'Empty Title' : 'Found Title',
          sourceUri: Uri.https(_hostA, '/album/$id/'),
        );

        // 1. First numeric search resolves JM metadata but WNACG returns empty.
        await tester.pumpWidget(
          MaterialApp(
            home: SearchScreen(
              keyword: '111111',
              jmMetadataFetcher: fetcher,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(searchJmEmptyWnacgKey), findsOneWidget);

        // 2. Updating keyword resets stale empty-match state and resolves fresh results.
        await tester.pumpWidget(
          MaterialApp(
            home: SearchScreen(
              keyword: '222222',
              jmMetadataFetcher: fetcher,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(searchJmEmptyWnacgKey), findsNothing);
        expect(find.byKey(searchJmResolvedBannerKey), findsOneWidget);
        expect(find.text('Matched Found Title'), findsOneWidget);

        // 3. Both starts both sources afresh; digit matches stay selected.
        await tester.runAsync(
          () => setNumericSearchSource(NumericSearchSource.both),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(searchJmResolvedBannerKey), findsOneWidget);
        expect(find.byKey(searchJmEmptyWnacgKey), findsNothing);
        expect(seenQueries.sublist(seenQueries.length - 2), ['222222', 'Found Title']);
        expect(find.text('Matched 222222'), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 11));
      },
    );

    testWidgets('related series search is a one-tap explicit alternative after exact zero hits', (tester) async {
      await tester.runAsync(() => setNumericSearchSource(NumericSearchSource.jmOnly));
      final queries = <String?>[];
      site.setSiteHttpClient(MockClient((request) async {
        final query = request.url.queryParameters['q'];
        queries.add(query);
        return _htmlResponse(query == 'Series Name'
            ? fakeEmptySearchHtml()
            : fakeSearchHtml(943, 'Related $query'));
      }));
      await tester.pumpWidget(MaterialApp(home: SearchScreen(
        keyword: '123456',
        jmMetadataFetcher: (id) async => JmAlbumMetadata(
          jmId: id,
          title: 'Series Name [作者タグ・個人漢化] 中文翻訳',
          author: 'Author Q / Other Author',
        ),
      )));
      await tester.pumpAndSettle();
      expect(queries, ['Series Name']);
      final exactTitleInput = find.byKey(searchJmTitleInputKey);
      expect(tester.widget<TextField>(exactTitleInput).controller?.text,
          'Series Name [作者タグ・個人漢化] 中文翻訳');
      expect(find.textContaining('Series Name [作者タグ・個人漢化] 中文翻訳'), findsOneWidget);
      expect(find.byKey(searchJmRelatedKey), findsOneWidget);
      await tester.tap(find.byKey(searchJmRelatedKey));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('JM 原标题：Series Name [作者タグ・個人漢化] 中文翻訳'),
        findsOneWidget,
      );
      expect(tester.widget<TextField>(exactTitleInput).controller?.text,
          'Author Q Series');
      expect(queries, ['Series Name', 'Author Q Series']);
      expect(find.textContaining('其他卷'), findsOneWidget);
      expect(find.text('Related Author Q Series'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 11));
    });

    testWidgets('same normalized JM title skips duplicate WNACG request', (tester) async {
      await tester.runAsync(() => setNumericSearchSource(NumericSearchSource.both));
      final queries = <String?>[];
      site.setSiteHttpClient(MockClient((request) async {
        final query = request.url.queryParameters['q'];
        queries.add(query);
        return _htmlResponse(fakeSearchHtml(944, 'Result $query'));
      }));
      await tester.pumpWidget(MaterialApp(home: SearchScreen(
        keyword: '123456',
        jmMetadataFetcher: (id) async => JmAlbumMetadata(jmId: id, title: ' 123456 '),
      )));
      await tester.pumpAndSettle();
      expect(queries, ['123456']);
      expect(find.text('Result 123456'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 11));
    });

    testWidgets('submitting unchanged raw JM title keeps clean query; edits are honored', (tester) async {
      await tester.runAsync(() => setNumericSearchSource(NumericSearchSource.both));
      final queries = <String?>[];
      site.setSiteHttpClient(MockClient((request) async {
        final query = request.url.queryParameters['q'];
        queries.add(query);
        return _htmlResponse(fakeSearchHtml(946, 'Result $query'));
      }));
      await tester.pumpWidget(MaterialApp(home: SearchScreen(
        keyword: '123456',
        jmMetadataFetcher: (id) async => JmAlbumMetadata(
          jmId: id,
          title: 'Clean Work [作者タグ・個人漢化]',
        ),
      )));
      await tester.pumpAndSettle();
      expect(queries, ['123456', 'Clean Work']);

      await tester.tap(find.byKey(searchJmBannerToggleKey));
      await tester.pumpAndSettle();
      final titleInput = find.byKey(searchJmTitleInputKey);
      expect(tester.widget<TextField>(titleInput).controller?.text,
          'Clean Work [作者タグ・個人漢化]');
      await tester.tap(titleInput);
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(queries, ['123456', 'Clean Work']);

      await tester.enterText(titleInput, 'Edited Work');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(queries, ['123456', 'Clean Work', 'Edited Work']);
      expect(find.text('Result Edited Work'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 11));
    });

    testWidgets('author-matched parenthesis is stripped but subtitle and clean search persist', (tester) async {
      await tester.runAsync(() => setNumericSearchSource(NumericSearchSource.jmOnly));
      final queries = <String?>[];
      site.setSiteHttpClient(MockClient((request) async {
        final query = request.url.queryParameters['q'];
        queries.add(query);
        return _htmlResponse(fakeSearchHtml(947, 'Result $query'));
      }));
      const rawTitle = '(Artist Name) Series Name (Side Story)';
      const cleanTitle = 'Series Name Side Story';
      await tester.pumpWidget(MaterialApp(home: SearchScreen(
        keyword: '123456',
        jmMetadataFetcher: (id) async => JmAlbumMetadata(
          jmId: id,
          title: rawTitle,
          author: 'Artist Name',
        ),
      )));
      await tester.pumpAndSettle();

      expect(queries, [cleanTitle]);
      await tester.tap(find.byKey(searchJmBannerToggleKey));
      await tester.pumpAndSettle();
      final titleInput = find.byKey(searchJmTitleInputKey);
      expect(tester.widget<TextField>(titleInput).controller?.text, rawTitle);
      expect(find.text(rawTitle), findsOneWidget);
      await tester.tap(titleInput);
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(queries, [cleanTitle]);
      expect(find.text('Result $cleanTitle'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 11));
    });

    testWidgets('stale JM completion after changing keyword does not replace current results', (tester) async {
      await tester.runAsync(() => setNumericSearchSource(NumericSearchSource.jmOnly));
      final pending = Completer<JmAlbumMetadata>();
      final queries = <String?>[];
      site.setSiteHttpClient(MockClient((request) async {
        final query = request.url.queryParameters['q'];
        queries.add(query);
        return _htmlResponse(fakeSearchHtml(945, 'Current $query'));
      }));
      Future<JmAlbumMetadata> fetcher(String id) => pending.future;
      await tester.pumpWidget(MaterialApp(home: SearchScreen(
        keyword: '111111', jmMetadataFetcher: fetcher,
      )));
      await tester.pump();
      await tester.pumpWidget(MaterialApp(home: SearchScreen(
        keyword: 'ordinary query', jmMetadataFetcher: fetcher,
      )));
      await tester.pumpAndSettle();
      pending.complete(const JmAlbumMetadata(
        jmId: '111111',
        title: 'Stale Title',
        author: 'Stale Author',
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
      expect(queries, ['ordinary query']);
      expect(find.text('Current ordinary query'), findsOneWidget);
      expect(find.text('Stale Title'), findsNothing);
      expect(find.textContaining('Stale Author'), findsNothing);
      expect(find.text('按作者搜索'), findsNothing);
      expect(find.byKey(searchJmAuthorSubmitKey), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 11));
    });

    testWidgets(
      'author search keeps the edited title and uses the exact author on pure black',
      (tester) async {
        await tester.runAsync(
          () => setNumericSearchSource(NumericSearchSource.both),
        );
        const rawTitle = 'Series Name [作者タグ・個人漢化] 中文翻訳';
        const cleanTitle = 'Series Name';
        const paddedAuthor = '  作者甲 / 作者乙 [漢化]  ';
        const trimmedAuthor = '作者甲 / 作者乙 [漢化]';
        const draft = 'User Draft Title';
        const page = Colors.black;
        const secondaryContainer = Color(0xFFE91E63);
        final pending = Completer<JmAlbumMetadata>();
        final queries = <String?>[];
        final sorts = <String?>[];
        site.setSiteHttpClient(MockClient((request) async {
          final params = request.url.queryParameters;
          queries.add(params['q']);
          sorts.add(params['s']);
          return _htmlResponse(fakeSearchHtml(948, 'WNACG Result for ${params['q']}'));
        }));
        final scheme = ColorScheme.fromSeed(
          seedColor: const Color(0xFF777777),
          brightness: Brightness.dark,
          dynamicSchemeVariant: DynamicSchemeVariant.monochrome,
        ).copyWith(surface: page, secondaryContainer: secondaryContainer);
        expect(scheme.secondaryContainer, isNot(page));
        expect(jmTitleQuery(trimmedAuthor), isNot(trimmedAuthor));
        expect(jmRelatedQuery(rawTitle, trimmedAuthor), isNotNull);

        await tester.pumpWidget(MaterialApp(
          theme: ThemeData(
            useMaterial3: false,
            brightness: Brightness.dark,
            colorScheme: scheme,
            scaffoldBackgroundColor: page,
            canvasColor: page,
            appBarTheme: const AppBarTheme(backgroundColor: page),
          ),
          home: SearchScreen(
            keyword: '123456',
            jmMetadataFetcher: (_) => pending.future,
          ),
        ));
        await tester.pumpAndSettle();
        expect(queries, ['123456']);
        expect(find.byKey(searchJmAuthorSubmitKey), findsNothing);

        await tester.tap(find.byKey(searchJmBannerToggleKey));
        await tester.pumpAndSettle();
        final titleInput = find.byKey(searchJmTitleInputKey);
        await tester.ensureVisible(titleInput);
        await tester.enterText(titleInput, draft);
        pending.complete(const JmAlbumMetadata(
          jmId: '123456',
          title: rawTitle,
          author: paddedAuthor,
        ));
        await tester.pumpAndSettle();

        expect(queries, ['123456', cleanTitle]);
        expect(tester.widget<TextField>(titleInput).controller?.text, draft);
        expect(find.textContaining('JM 原标题：$rawTitle'), findsOneWidget);
        expect(find.textContaining('作者：$trimmedAuthor'), findsOneWidget);
        expect(find.text('按标题搜索'), findsOneWidget);
        expect(find.text('按作者搜索'), findsOneWidget);
        _expectHeaderMatchesPage(
          tester,
          page: page,
          secondaryContainer: secondaryContainer,
        );

        await tester.tap(find.byKey(searchDigitSourceKey));
        await tester.pumpAndSettle();
        expect(find.text('WNACG Result for 123456'), findsOneWidget);
        await tester.tap(find.byKey(searchTitleSourceKey));
        await tester.pumpAndSettle();
        expect(find.text('WNACG Result for $cleanTitle'), findsOneWidget);
        expect(tester.widget<TextField>(titleInput).controller?.text, draft);
        final selectedSource = tester.widget<ChoiceChip>(find.byKey(searchTitleSourceKey));
        final unselectedSource = tester.widget<ChoiceChip>(find.byKey(searchDigitSourceKey));
        expect(selectedSource.selected, isTrue);
        expect(selectedSource.selectedColor, isNotNull);
        expect(selectedSource.selectedColor, isNot(secondaryContainer));
        expect(unselectedSource.backgroundColor, page);

        final beforeAuthor = List<String?>.of(queries);
        await tester.ensureVisible(find.byKey(searchJmAuthorSubmitKey));
        await tester.tap(find.byKey(searchJmAuthorSubmitKey));
        await tester.pumpAndSettle();
        expect(queries, [...beforeAuthor, trimmedAuthor]);
        expect(tester.widget<TextField>(titleInput).controller?.text, draft);
        expect(find.textContaining('作者匹配'), findsOneWidget);
        expect(find.text('WNACG Result for $trimmedAuthor'), findsOneWidget);

        await tester.tap(find.byKey(searchDigitSourceKey));
        await tester.pumpAndSettle();
        expect(find.text('WNACG Result for 123456'), findsOneWidget);
        await tester.tap(find.byKey(searchTitleSourceKey));
        await tester.pumpAndSettle();
        expect(queries, [...beforeAuthor, trimmedAuthor]);
        expect(find.text('WNACG Result for $trimmedAuthor'), findsOneWidget);
        expect(tester.widget<TextField>(titleInput).controller?.text, draft);

        final sortFrom = queries.length;
        await tester.tap(find.byKey(const Key('SEARCH_SORT_BUTTON')));
        await tester.pumpAndSettle();
        await tester.tap(find.ancestor(
          of: find.text('今日热度'),
          matching: find.byType(CheckedPopupMenuItem<String>),
        ));
        await tester.pumpAndSettle();
        final resorted = queries.sublist(sortFrom);
        expect(resorted, contains(trimmedAuthor));
        expect(resorted, everyElement(isIn([trimmedAuthor, '123456'])));
        expect(sorts.sublist(sortFrom), everyElement(site.searchSortHeatDayDesc));
        expect(tester.widget<ChoiceChip>(find.byKey(searchTitleSourceKey)).selected, isTrue);
        expect(find.textContaining('作者匹配'), findsOneWidget);
        expect(find.text('WNACG Result for $trimmedAuthor'), findsOneWidget);
        expect(tester.widget<TextField>(titleInput).controller?.text, draft);

        await tester.tap(find.byKey(searchJmTitleSubmitKey));
        await tester.pumpAndSettle();
        expect(queries, [...beforeAuthor, trimmedAuthor, ...resorted, draft]);
        expect(tester.widget<TextField>(titleInput).controller?.text, draft);
        expect(find.text('WNACG Result for $draft'), findsOneWidget);
        expect(find.textContaining('作者匹配'), findsNothing);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 11));
      },
    );

    testWidgets(
      'author zero hits omit related search; blank author and keyword change clear it',
      (tester) async {
        await tester.runAsync(
          () => setNumericSearchSource(NumericSearchSource.both),
        );
        const rawTitle = 'Series Name [作者タグ・個人漢化] 中文翻訳';
        const cleanTitle = 'Series Name';
        const trimmedAuthor = '作者甲 / 作者乙 [漢化]';
        final queries = <String?>[];
        site.setSiteHttpClient(MockClient((request) async {
          final query = request.url.queryParameters['q'];
          queries.add(query);
          if (query == cleanTitle || query == trimmedAuthor) {
            return _htmlResponse(fakeEmptySearchHtml());
          }
          return _htmlResponse(fakeSearchHtml(949, 'WNACG Result for $query'));
        }));
        Future<JmAlbumMetadata> fetcher(String id) async {
          switch (id) {
            case '111111':
              return const JmAlbumMetadata(jmId: '111111', title: 'Solo Work');
            case '222222':
              return const JmAlbumMetadata(
                jmId: '222222',
                title: rawTitle,
                author: '  $trimmedAuthor  ',
              );
            default:
              return const JmAlbumMetadata(
                jmId: '333333',
                title: 'Later Work',
                author: '   ',
              );
          }
        }

        await tester.pumpWidget(MaterialApp(
          home: SearchScreen(keyword: '111111', jmMetadataFetcher: fetcher),
        ));
        await tester.pumpAndSettle();
        expect(queries, ['111111', 'Solo Work']);
        await tester.tap(find.byKey(searchTitleSourceKey));
        await tester.pumpAndSettle();
        expect(find.text('WNACG Result for Solo Work'), findsOneWidget);
        expect(find.byKey(searchJmAuthorSubmitKey), findsNothing);
        expect(find.textContaining('作者：'), findsNothing);

        await tester.pumpWidget(MaterialApp(
          home: SearchScreen(keyword: '222222', jmMetadataFetcher: fetcher),
        ));
        await tester.pumpAndSettle();
        expect(queries, ['111111', 'Solo Work', '222222', cleanTitle]);
        expect(queries, isNot(contains(rawTitle)));
        expect(jmRelatedQuery(rawTitle, trimmedAuthor), isNotNull);
        expect(find.byKey(searchJmRelatedKey), findsOneWidget);
        expect(find.byKey(searchJmAuthorSubmitKey), findsOneWidget);
        expect(find.textContaining('JM 原标题'), findsNothing);
        expect(find.textContaining('作者：$trimmedAuthor'), findsOneWidget);
        expect(find.textContaining('WNACG 暂无标题匹配结果'), findsOneWidget);
        expect(
          tester.widget<TextField>(find.byKey(searchJmTitleInputKey)).controller?.text,
          rawTitle,
        );

        await tester.tap(find.byKey(searchJmAuthorSubmitKey));
        await tester.pumpAndSettle();
        expect(queries, [
          '111111',
          'Solo Work',
          '222222',
          cleanTitle,
          trimmedAuthor,
        ]);
        expect(queries, isNot(contains(jmRelatedQuery(rawTitle, trimmedAuthor))));
        expect(find.textContaining('WNACG 暂无作者匹配结果'), findsAtLeastNWidgets(1));
        expect(find.byKey(searchJmRelatedKey), findsNothing);
        expect(
          find.descendant(
            of: find.byKey(searchTitleSourceKey),
            matching: find.textContaining('作者匹配'),
          ),
          findsOneWidget,
        );
        expect(
          tester.widget<TextField>(find.byKey(searchJmTitleInputKey)).controller?.text,
          rawTitle,
        );

        await tester.tap(find.byKey(searchDigitSourceKey));
        await tester.pumpAndSettle();
        expect(find.text('WNACG Result for 222222'), findsOneWidget);
        await tester.tap(find.byKey(searchTitleSourceKey));
        await tester.pumpAndSettle();
        expect(find.textContaining('WNACG 暂无作者匹配结果'), findsAtLeastNWidgets(1));
        expect(find.byKey(searchJmRelatedKey), findsNothing);

        await tester.pumpWidget(MaterialApp(
          home: SearchScreen(keyword: '333333', jmMetadataFetcher: fetcher),
        ));
        await tester.pumpAndSettle();
        expect(find.textContaining('WNACG 暂无作者匹配结果'), findsNothing);
        expect(find.byKey(searchJmAuthorSubmitKey), findsNothing);
        expect(find.textContaining('作者：'), findsNothing);
        expect(find.byKey(searchJmRelatedKey), findsNothing);
        expect(queries, containsAll(['333333', 'Later Work']));
        expect(find.text('WNACG Result for 333333'), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 11));
      },
    );
  });
}
