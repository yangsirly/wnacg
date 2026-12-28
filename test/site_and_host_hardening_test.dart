import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/configs/pager_column_number.dart';
import 'package:wnacg/configs/pager_controller_mode.dart';
import 'package:wnacg/configs/pager_view_mode.dart';
import 'package:wnacg/configs/show_viewed_mark.dart';
import 'package:wnacg/screens/search_screen.dart';

const String _originA = 'https://www.wnacg.buzz';
const String _originB = 'https://www.wnacg.site';

class _RejectAllNetworkOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw const SocketException('Offline test must not access network');
  }
}

http.Response _utf8Html(String body, {int statusCode = 200}) {
  return http.Response.bytes(
    utf8.encode(body),
    statusCode,
    headers: const <String, String>{'content-type': 'text/html; charset=utf-8'},
  );
}

String _searchPageHtml({
  required int id,
  required String title,
  required String sort,
  required int currentPage,
  Map<int, String> nextCursors = const <int, String>{},
}) {
  final links = nextCursors.entries
      .map(
        (entry) =>
            '<a href="/search/index.php?q=%E6%B5%8B%E8%AF%95&amp;f=_all'
            '&amp;s=$sort&amp;syn=yes&amp;p=${entry.key}&amp;c=${entry.value}">'
            '${entry.key}</a>',
      )
      .join();
  return '''
<!doctype html><html><body>
<div class="gallary_wrap"><ul class="cc">
  <li class="li gallary_item"><div class="pic_box">
    <a href="/photos-index-aid-$id.html" title="$title">
      <img src="https://t4.cdn.example.test/data/t/$id/cover.webp" />
    </a>
  </div></li>
</ul></div>
<div class="f_left paginator">
  <span class="thispage">$currentPage</span>
  $links
</div>
</body></html>
''';
}

void main() {
  HttpOverrides? previousOverrides;

  setUpAll(() {
    previousOverrides = HttpOverrides.current;
    HttpOverrides.global = _RejectAllNetworkOverrides();
  });

  tearDownAll(() {
    HttpOverrides.global = previousOverrides;
  });

  tearDown(() {
    site.setSiteHttpClient(null);
    site.closeSiteHttpClient();
    cache.resetImageCacheForTest();
  });

  group('I08 siteGet status, redirect, cancellation, and size limits', () {
    test(
      'non-2xx status cancels response stream immediately without reading body',
      () async {
        var streamCancelled = false;
        final controller = StreamController<List<int>>(
          onCancel: () {
            streamCancelled = true;
          },
        );
        addTearDown(() async {
          if (!controller.isClosed) {
            await controller.close();
          }
        });

        final client = MockClient.streaming((request, _) async {
          return http.StreamedResponse(
            controller.stream,
            503,
            headers: const <String, String>{'content-type': 'text/html'},
          );
        });

        await expectLater(
          site.siteGet(
            host: _originA,
            path: '/albums.html',
            timeout: const Duration(seconds: 2),
            client: client,
          ),
          throwsA(
            isA<site.SiteHttpException>().having(
              (e) => e.statusCode,
              'statusCode',
              503,
            ),
          ),
        );
        expect(streamCancelled, isTrue);
      },
    );

    test(
      'redirect cancels redirect body stream before following same-origin target or blocking cross-origin',
      () async {
        var sameOriginRedirectCancelled = false;
        final redirectController = StreamController<List<int>>(
          onCancel: () {
            sameOriginRedirectCancelled = true;
          },
        );
        addTearDown(() async {
          if (!redirectController.isClosed) {
            await redirectController.close();
          }
        });

        final client = MockClient.streaming((request, _) async {
          if (request.url.path == '/albums.html') {
            return http.StreamedResponse(
              redirectController.stream,
              302,
              headers: const <String, String>{'location': '/albums-index.html'},
            );
          }
          return http.StreamedResponse(
            Stream<List<int>>.value(utf8.encode('ok')),
            200,
          );
        });

        final response = await site.siteGet(
          host: _originA,
          path: '/albums.html',
          timeout: const Duration(seconds: 2),
          client: client,
        );
        expect(sameOriginRedirectCancelled, isTrue);
        expect(response.uri.toString(), '$_originA/albums-index.html');
        expect(response.body, 'ok');

        var crossOriginRedirectCancelled = false;
        final crossController = StreamController<List<int>>(
          onCancel: () {
            crossOriginRedirectCancelled = true;
          },
        );
        addTearDown(() async {
          if (!crossController.isClosed) {
            await crossController.close();
          }
        });

        final crossClient = MockClient.streaming((request, _) async {
          return http.StreamedResponse(
            crossController.stream,
            302,
            headers: const <String, String>{
              'location': 'https://evil.example.net/landing',
            },
          );
        });

        await expectLater(
          site.siteGet(
            host: _originA,
            path: '/albums.html',
            client: crossClient,
          ),
          throwsA(isA<site.SiteCrossOriginException>()),
        );
        expect(crossOriginRedirectCancelled, isTrue);
      },
    );

    test(
      'body timeout cancels stream subscription, triggers request abort, and keeps shared client usable',
      () async {
        var streamCancelled = false;
        var abortTriggered = false;
        final slowController = StreamController<List<int>>(
          onCancel: () {
            streamCancelled = true;
          },
        );
        addTearDown(() async {
          if (!slowController.isClosed) {
            await slowController.close();
          }
        });

        final sharedClient = MockClient.streaming((request, _) async {
          if (request.url.path == '/slow.html') {
            if (request is http.Abortable) {
              request.abortTrigger?.whenComplete(() {
                abortTriggered = true;
              });
            }
            slowController.add(utf8.encode('partial-chunk'));
            return http.StreamedResponse(slowController.stream, 200);
          }
          return http.StreamedResponse(
            Stream<List<int>>.value(utf8.encode('recovered')),
            200,
          );
        });

        await expectLater(
          site.siteGet(
            host: _originA,
            path: '/slow.html',
            timeout: const Duration(milliseconds: 40),
            client: sharedClient,
          ),
          throwsA(
            allOf(isA<site.SiteTimeoutException>(), isA<TimeoutException>()),
          ),
        );
        await Future<void>.delayed(Duration.zero);
        expect(streamCancelled, isTrue);
        expect(abortTriggered, isTrue);

        final followUp = await site.siteGet(
          host: _originA,
          path: '/ok.html',
          client: sharedClient,
        );
        expect(followUp.statusCode, 200);
        expect(followUp.body, 'recovered');
      },
    );

    test(
      'enforces maxResponseBytes on Content-Length and chunked streams while allowing exact boundary',
      () async {
        expect(
          () => site.siteGet(
            host: _originA,
            path: '/albums.html',
            maxResponseBytes: 0,
            client: MockClient((_) async => _utf8Html('ok')),
          ),
          throwsA(isA<ArgumentError>()),
        );

        var declaredCancelled = false;
        var declaredAborted = false;
        final declaredController = StreamController<List<int>>(
          onCancel: () {
            declaredCancelled = true;
          },
        );
        addTearDown(() async {
          if (!declaredController.isClosed) {
            await declaredController.close();
          }
        });

        final declaredClient = MockClient.streaming((request, _) async {
          if (request is http.Abortable) {
            request.abortTrigger?.whenComplete(() {
              declaredAborted = true;
            });
          }
          return http.StreamedResponse(
            declaredController.stream,
            200,
            contentLength: 1024,
          );
        });

        await expectLater(
          site.siteGet(
            host: _originA,
            path: '/huge-declared.html',
            maxResponseBytes: 64,
            client: declaredClient,
          ),
          throwsA(isA<site.SiteException>()),
        );
        await Future<void>.delayed(Duration.zero);
        expect(declaredCancelled, isTrue);
        expect(declaredAborted, isTrue);

        var chunkedCancelled = false;
        var chunkedAborted = false;
        final chunkedController = StreamController<List<int>>(
          onCancel: () {
            chunkedCancelled = true;
          },
        );
        addTearDown(() async {
          if (!chunkedController.isClosed) {
            await chunkedController.close();
          }
        });

        final chunkedClient = MockClient.streaming((request, _) async {
          if (request is http.Abortable) {
            request.abortTrigger?.whenComplete(() {
              chunkedAborted = true;
            });
          }
          scheduleMicrotask(() {
            if (!chunkedController.isClosed) {
              chunkedController.add(List<int>.filled(30, 0x61));
            }
            if (!chunkedController.isClosed) {
              chunkedController.add(List<int>.filled(30, 0x62));
            }
            if (!chunkedController.isClosed) {
              chunkedController.add(List<int>.filled(30, 0x63));
            }
          });
          return http.StreamedResponse(chunkedController.stream, 200);
        });

        await expectLater(
          site.siteGet(
            host: _originA,
            path: '/huge-chunked.html',
            maxResponseBytes: 64,
            client: chunkedClient,
          ),
          throwsA(isA<site.SiteException>()),
        );
        await Future<void>.delayed(Duration.zero);
        expect(chunkedCancelled, isTrue);
        expect(chunkedAborted, isTrue);

        final exactBody = 'x' * 64;
        final exactResponse = await site.siteGet(
          host: _originA,
          path: '/exact.html',
          maxResponseBytes: 64,
          client: MockClient((_) async => _utf8Html(exactBody)),
        );
        expect(exactResponse.body, exactBody);
      },
    );

    test(
      'non-2xx, redirect, and oversized cancellation do not block on stuck onCancel',
      () async {
        final stuck503Cancel = Completer<void>();
        var cancel503Invoked = false;
        var abort503Invoked = false;
        final controller503 = StreamController<List<int>>(
          onCancel: () {
            cancel503Invoked = true;
            return stuck503Cancel.future;
          },
        );
        addTearDown(() async {
          if (!stuck503Cancel.isCompleted) {
            stuck503Cancel.complete();
          }
          if (!controller503.isClosed) {
            await controller503.close();
          }
        });

        final client503 = MockClient.streaming((request, _) async {
          if (request is http.Abortable) {
            request.abortTrigger?.whenComplete(() {
              abort503Invoked = true;
            });
          }
          return http.StreamedResponse(controller503.stream, 503);
        });

        await expectLater(
          site
              .siteGet(
                host: _originA,
                path: '/stuck-503.html',
                timeout: const Duration(seconds: 5),
                client: client503,
              )
              .timeout(const Duration(milliseconds: 500)),
          throwsA(
            isA<site.SiteHttpException>().having(
              (e) => e.statusCode,
              'statusCode',
              503,
            ),
          ),
        );
        await Future<void>.delayed(Duration.zero);
        expect(cancel503Invoked, isTrue);
        expect(abort503Invoked, isTrue);

        final stuckRedirectCancel = Completer<void>();
        var redirectCancelInvoked = false;
        final redirectController = StreamController<List<int>>(
          onCancel: () {
            redirectCancelInvoked = true;
            return stuckRedirectCancel.future;
          },
        );
        addTearDown(() async {
          if (!stuckRedirectCancel.isCompleted) {
            stuckRedirectCancel.complete();
          }
          if (!redirectController.isClosed) {
            await redirectController.close();
          }
        });

        final redirectClient = MockClient.streaming((request, _) async {
          if (request.url.path == '/stuck-redirect.html') {
            return http.StreamedResponse(
              redirectController.stream,
              302,
              headers: const <String, String>{'location': '/target.html'},
            );
          }
          return http.StreamedResponse(
            Stream<List<int>>.value(utf8.encode('ok')),
            200,
          );
        });

        final redirected = await site
            .siteGet(
              host: _originA,
              path: '/stuck-redirect.html',
              timeout: const Duration(seconds: 5),
              client: redirectClient,
            )
            .timeout(const Duration(milliseconds: 500));
        expect(redirectCancelInvoked, isTrue);
        expect(redirected.uri.toString(), '$_originA/target.html');
        expect(redirected.body, 'ok');
      },
    );
  });

  group('I09 single-pass search HTML parsing', () {
    test(
      'preserves listing items, empty results, deep-pagination cursors, and validation errors',
      () {
        final baseUri = Uri.parse(_originA);
        final html = _searchPageHtml(
          id: 510001,
          title: '单次解析作品',
          sort: site.searchSortHeatWeekDesc,
          currentPage: 1,
          nextCursors: const <int, String>{
            2: 'a~0~cursor_2~0',
            11: 'a~0~cursor_11~0',
          },
        );
        final parsed = site.parseSearchComicListHtml(
          html,
          baseUri: baseUri,
          pageNumber: 1,
          sort: site.searchSortHeatWeekDesc,
        );
        expect(parsed.page.comics, hasLength(1));
        expect(parsed.page.comics.single.id, 510001);
        expect(parsed.page.comics.single.title, '单次解析作品');
        expect(parsed.page.maxPage, 11);
        expect(
          parsed.pageCursors,
          equals(const <int, String>{
            2: 'a~0~cursor_2~0',
            11: 'a~0~cursor_11~0',
          }),
        );
        expect(parsed.sort, site.searchSortHeatWeekDesc);

        final empty = site.parseSearchComicListHtml(
          '<!doctype html><html><body><div class="search_box"></div>'
          '<div class="result_msg">0 results</div></body></html>',
          baseUri: baseUri,
          pageNumber: 1,
        );
        expect(empty.page.comics, isEmpty);
        expect(empty.page.maxPage, 1);
        expect(empty.pageCursors, isEmpty);

        expect(
          () => site.parseSearchComicListHtml(
            html,
            baseUri: baseUri,
            pageNumber: 0,
          ),
          throwsA(isA<ArgumentError>()),
        );
        expect(
          () => site.parseSearchComicListHtml(
            '   ',
            baseUri: baseUri,
            pageNumber: 1,
          ),
          throwsA(isA<site.SiteParseException>()),
        );
        expect(
          () => site.parseSearchComicListHtml(
            '<html><body>Just a moment... cf-turnstile</body></html>',
            baseUri: baseUri,
            pageNumber: 1,
          ),
          throwsA(isA<site.SiteChallengeException>()),
        );
      },
    );
  });

  group('F06 SearchScreen host switch and F07 host/cache parity', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('wnacg_q4_hardening_');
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

    testWidgets(
      'F06 switching host rebuilds pager, clears cursors, and discards late response from old host',
      (WidgetTester tester) async {
        await tester.runAsync(
          () => host_config.applyHostSelection(_originA, isCustom: false),
        );

        final requestedUris = <Uri>[];
        final aPage2Started = Completer<void>();
        final aPage2Response = Completer<http.Response>();

        site.setSiteHttpClient(
          MockClient((request) async {
            requestedUris.add(request.url);
            final p = request.url.queryParameters['p'] ?? '1';
            final s =
                request.url.queryParameters['s'] ??
                site.searchSortCreateTimeDesc;

            if (request.url.host == 'www.wnacg.buzz') {
              if (p == '1') {
                return _utf8Html(
                  _searchPageHtml(
                    id: 610001,
                    title: '站点A第1页',
                    sort: s,
                    currentPage: 1,
                    nextCursors: const <int, String>{2: 'cursor_a_p2'},
                  ),
                );
              }
              if (!aPage2Started.isCompleted) {
                aPage2Started.complete();
              }
              return aPage2Response.future;
            }

            if (request.url.host == 'www.wnacg.site') {
              if (p == '1') {
                return _utf8Html(
                  _searchPageHtml(
                    id: 620001,
                    title: '站点B第1页',
                    sort: s,
                    currentPage: 1,
                    nextCursors: const <int, String>{
                      2: 'cursor_b_p2',
                      3: 'cursor_b_p3',
                    },
                  ),
                );
              }
              if (p == '2') {
                return _utf8Html(
                  _searchPageHtml(
                    id: 620002,
                    title: '站点B第2页',
                    sort: s,
                    currentPage: 2,
                    nextCursors: const <int, String>{
                      1: 'cursor_b_p1',
                      3: 'cursor_b_p3',
                    },
                  ),
                );
              }
              return _utf8Html(
                _searchPageHtml(
                  id: 620003,
                  title: '站点B第3页',
                  sort: s,
                  currentPage: 3,
                ),
              );
            }

            return _utf8Html('unexpected host', statusCode: 404);
          }),
        );

        await tester.pumpWidget(
          const MaterialApp(home: SearchScreen(keyword: '测试')),
        );
        await tester.pumpAndSettle();
        expect(find.text('站点A第1页'), findsOneWidget);

        if (!aPage2Started.isCompleted) {
          await tester.tap(find.text('下一页'));
          await tester.pump();
        }
        await tester.runAsync(
          () => aPage2Started.future.timeout(const Duration(seconds: 2)),
        );
        final aPage2Req = requestedUris.firstWhere(
          (u) => u.host == 'www.wnacg.buzz' && u.queryParameters['p'] == '2',
        );
        expect(aPage2Req.queryParameters['c'], 'cursor_a_p2');

        final switched = await tester.runAsync(
          () => host_config.applyHostSelection(_originB, isCustom: false),
        );
        expect(switched, isTrue);
        await tester.pumpAndSettle();

        expect(find.text('站点B第1页'), findsOneWidget);
        expect(find.text('站点A第1页'), findsNothing);
        final bPage1Req = requestedUris.firstWhere(
          (u) =>
              u.host == 'www.wnacg.site' && !u.queryParameters.containsKey('p'),
        );
        expect(bPage1Req.queryParameters.containsKey('c'), isFalse);

        // Complete host A's stale page 2 response after host B is active.
        aPage2Response.complete(
          _utf8Html(
            _searchPageHtml(
              id: 610002,
              title: '站点A迟到第2页',
              sort: site.searchSortCreateTimeDesc,
              currentPage: 2,
              nextCursors: const <int, String>{
                2: 'stale_a_p2',
                3: 'stale_a_p3',
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('站点B第1页'), findsOneWidget);
        expect(find.text('站点A迟到第2页'), findsNothing);

        await tester.tap(find.text('下一页'));
        await tester.pumpAndSettle();
        expect(find.text('站点B第2页'), findsOneWidget);
        final bPage2Req = requestedUris.firstWhere(
          (u) => u.host == 'www.wnacg.site' && u.queryParameters['p'] == '2',
        );
        expect(bPage2Req.queryParameters['c'], 'cursor_b_p2');

        await tester.tap(find.text('下一页'));
        await tester.pumpAndSettle();
        expect(find.text('站点B第3页'), findsOneWidget);
        final bPage3Req = requestedUris.firstWhere(
          (u) => u.host == 'www.wnacg.site' && u.queryParameters['p'] == '3',
        );
        expect(bPage3Req.queryParameters['c'], 'cursor_b_p3');

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 11));
      },
    );

    test(
      'F07 host validation aligns with image cache standard-port and public-domain rules',
      () async {
        expect(
          host_config.normalizeValidHttpsHost('https://www.wnacg.buzz'),
          'https://www.wnacg.buzz',
        );
        expect(
          host_config.normalizeValidHttpsHost(
            'https://Custom.Mirror.Example:443/',
          ),
          'https://custom.mirror.example',
        );
        expect(
          host_config.normalizeValidHttpsHost('https://www.wn07.ru'),
          'https://www.wn07.ru',
        );

        const rejectedHosts = <String>[
          'https://custom.mirror.example:8443',
          'https://www.wnacg.buzz:80',
          'https://www.wnacg.buzz:0',
          'http://www.wnacg.buzz',
          'https://127.0.0.1',
          'https://[::1]',
          'https://localhost',
          'https://mirror.localhost',
          'https://mirror.local',
          'https://mirror.internal',
          'https://intranet',
          'https://user:pass@www.wnacg.buzz',
          'https://www.wnacg.buzz/extra',
          'https://www.wnacg.buzz?q=1',
        ];
        for (final invalid in rejectedHosts) {
          expect(
            host_config.normalizeValidHttpsHost(invalid),
            isNull,
            reason: 'Expected host to be rejected: $invalid',
          );
        }

        var hostBroadcasts = 0;
        void onHostChanged() => hostBroadcasts++;
        host_config.hostEvent.addListener(onHostChanged);
        addTearDown(() => host_config.hostEvent.removeListener(onHostChanged));

        // Explicit :443 custom domain saves cleanly as canonical origin.
        final saved443 = await host_config.applyHostSelection(
          'https://Custom.Mirror.Example:443/',
          isCustom: true,
        );
        expect(saved443, isTrue);
        expect(host_config.host, 'https://custom.mirror.example');
        expect(await readProperty('host'), 'https://custom.mirror.example');
        expect(hostBroadcasts, 1);

        // Non-443 port is rejected without changing active host or broadcasting.
        final saved8443 = await host_config.applyHostSelection(
          'https://custom.mirror.example:8443',
          isCustom: true,
        );
        expect(saved8443, isFalse);
        expect(host_config.host, 'https://custom.mirror.example');
        expect(await readProperty('host'), 'https://custom.mirror.example');
        expect(hostBroadcasts, 1);

        // Restart with saved explicit :443 preserves normalized custom domain.
        await writeProperty('host', 'https://Custom.Mirror.Example:443/');
        await writeProperty('host_source', 'custom');
        await host_config.initHost();
        expect(host_config.host, 'https://custom.mirror.example');

        // Restart with legacy non-443, insecure, or non-public saved hosts falls
        // back to defaultSiteHost in memory without overwriting stored values.
        for (final entry in <(String, String)>[
          ('https://custom.mirror.example:8443/', 'custom'),
          ('http://www.wnacg.buzz', 'custom'),
          ('https://mirror.local', ''),
          ('https://192.168.1.10', 'custom'),
        ]) {
          final (historicHost, historicSource) = entry;
          await writeProperty('host', historicHost);
          await writeProperty('host_source', historicSource);
          await host_config.initHost();
          expect(host_config.host, host_config.defaultSiteHost);
          expect(
            await readProperty('host'),
            historicHost,
            reason: 'initHost must preserve historic host $historicHost',
          );
          expect(
            await readProperty('host_source'),
            historicSource,
            reason:
                'initHost must preserve historic host_source for $historicHost',
          );
        }

        // Invalid explicit selection after fallback still leaves storage untouched.
        final rejectedAfterFallback = await host_config.applyHostSelection(
          'https://mirror.internal',
          isCustom: true,
        );
        expect(rejectedAfterFallback, isFalse);
        expect(host_config.host, host_config.defaultSiteHost);
        expect(await readProperty('host'), 'https://192.168.1.10');
        expect(await readProperty('host_source'), 'custom');

        // Image cache accepts saved default-port and explicit-443 hosts for both
        // site covers and independent CDN images, while rejecting non-443 hosts.
        var reachedHttpFactory = false;
        cache.configureImageCacheForTest(
          httpClientFactory: () {
            reachedHttpFactory = true;
            throw const SocketException('blocked offline test client');
          },
        );

        final savedAfterFallback = await host_config.applyHostSelection(
          'https://Custom.Mirror.Example:443/',
          isCustom: true,
        );
        expect(savedAfterFallback, isTrue);
        expect(host_config.host, 'https://custom.mirror.example');
        expect(await readProperty('host'), 'https://custom.mirror.example');
        expect(await readProperty('host_source'), 'custom');
        for (final imageUrl in <String>[
          'https://img4.wnimg2.cfd/data/t/01.webp',
          'https://custom.mirror.example/data/t/02.webp',
        ]) {
          reachedHttpFactory = false;
          await expectLater(
            cache.cacheImage(host: host_config.host, url: imageUrl),
            // The cache wraps transport errors; the original socket failure
            // must survive as the cause, proving the host passed validation.
            throwsA(
              isA<cache.ImageCacheException>().having(
                (e) => e.cause,
                'cause',
                isA<SocketException>(),
              ),
            ),
          );
          expect(
            reachedHttpFactory,
            isTrue,
            reason: 'Image cache should accept saved host for $imageUrl',
          );
        }

        reachedHttpFactory = false;
        await expectLater(
          cache.cacheImage(
            host: 'https://custom.mirror.example:8443',
            url: 'https://img4.wnimg2.cfd/data/t/01.webp',
          ),
          throwsA(isA<cache.ImageCacheException>()),
        );
        expect(reachedHttpFactory, isFalse);
      },
    );
  });
}
