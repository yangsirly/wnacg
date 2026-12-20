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
import 'package:wnacg/basic/commons.dart' show routeObserver;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/configs/pager_column_number.dart';
import 'package:wnacg/configs/pager_controller_mode.dart';
import 'package:wnacg/configs/pager_view_mode.dart';
import 'package:wnacg/configs/show_viewed_mark.dart';
import 'package:wnacg/screens/browser_screen.dart';
import 'package:wnacg/screens/components/content_error.dart';

const _host = 'https://uploader.example.com';
const _otherHost = 'https://other-uploader.example.com';
const _page1 = '/albums-user-uid-42.html';
const _page2 = '/albums-user-uid-42-cursor-alpha.html';
const _page3 = '/albums-user-uid-42-cursor-beta.html';

class _RejectNetwork extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      throw const SocketException('Uploader fixture rejects direct network');
}

http.Response _uploaderPage({
  required int id,
  required String title,
  required int page,
  String? nextPath,
  String? prevPath,
}) {
  final buffer = StringBuffer();
  if (prevPath != null) {
    buffer.write('<span class="prev"><a href="$prevPath">上一页</a></span>');
  }
  buffer.write('<span class="thispage">$page</span>');
  if (nextPath != null) {
    buffer.write('<span class="next"><a href="$nextPath">下一页</a></span>');
  }
  return http.Response.bytes(
    utf8.encode('''<html><body>
<div class="gallary_wrap"><ul class="cc">
  <li class="gallary_item">
    <div class="pic_box"><a href="/photos-index-aid-$id.html" title="$title">
      <img src="/cover/$id.webp" /></a></div>
    <div class="info"><div class="title"><a href="/photos-index-aid-$id.html">$title</a></div></div>
  </li>
</ul></div>
<div class="paginator">$buffer</div>
</body></html>'''),
    200,
    headers: const {'content-type': 'text/html; charset=utf-8'},
  );
}

void main() {
  Directory? root;
  HttpOverrides? originalOverrides;

  setUp(() {
    root = null;
    originalOverrides = HttpOverrides.current;
    HttpOverrides.global = _RejectNetwork();
    cache.configureImageCacheForTest(
      httpClientFactory: () =>
          throw const SocketException('Offline cover fixture'),
    );
  });

  tearDown(() async {
    site.setSiteHttpClient(null);
    site.closeSiteHttpClient();
    cache.resetImageCacheForTest();
    HttpOverrides.global = originalOverrides;
    await closeStorage();
    final dir = root;
    if (dir != null && await dir.exists()) {
      await dir.delete(recursive: true);
    }
  });

  Future<void> initPagerEnv(WidgetTester tester, String prefix) async {
    await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp(prefix);
      root = dir;
      await initStorage(root: dir.path);
      host_config.host = _host;
      await writeProperty(
        'pager_controller_mode',
        PagerControllerMode.pager.toString(),
      );
      await writeProperty(
        'pager_view_mode',
        PagerViewMode.info.toString(),
      );
      await writeProperty('show_viewed_mark', 'false');
      await initPagerControllerMode();
      await initPagerViewMode();
      await initPagerColumnCount();
      await initShowViewedMark();
      await initContentConvert();
    });
  }

  Future<void> waitFor(
    WidgetTester tester,
    Finder finder, {
    required List<String> requests,
  }) async {
    final timer = Stopwatch()..start();
    while (timer.elapsed < const Duration(seconds: 8)) {
      await tester.pump(const Duration(milliseconds: 30));
      if (finder.evaluate().isNotEmpty) return;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
    }
    fail('Uploader screen did not expose $finder. Requests: $requests');
  }

  MaterialButton pagerButton(WidgetTester tester, String label) =>
      tester.widget<MaterialButton>(
        find.widgetWithText(MaterialButton, label),
      );

  testWidgets(
    'uploader pager navigates forward and backward via verified paths without guessing URLs or enabling jump',
    (tester) async {
      await initPagerEnv(tester, 'uploader_back_nav_');
      final requests = <String>[];
      site.setSiteHttpClient(
        MockClient((request) async {
          expect(request.url.origin, _host);
          expect(request.method, 'GET');
          requests.add(request.url.path);
          return switch (request.url.path) {
            _page1 => _uploaderPage(
                id: 5001,
                title: 'up-p1',
                page: 1,
                nextPath: _page2,
              ),
            _page2 => _uploaderPage(
                id: 5002,
                title: 'up-p2',
                page: 2,
                nextPath: _page3,
              ),
            _page3 => _uploaderPage(
                id: 5003,
                title: 'up-p3',
                page: 3,
              ),
            _ => throw StateError(
                'Unexpected guessed uploader path: ${request.url.path}',
              ),
          };
        }),
      );

      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [routeObserver],
          home: const BrowserScreen(
            uploader: Uploader(name: '测试作者', uid: '42', listPath: _page1),
            uploaderOrigin: _host,
          ),
        ),
      );

      await waitFor(tester, find.text('up-p1'), requests: requests);
      expect(requests, [_page1]);
      expect(find.text('第 1 页'), findsOneWidget);
      expect(pagerButton(tester, '上一页').onPressed, isNull);
      expect(pagerButton(tester, '下一页').onPressed, isNotNull);

      // Arbitrary page-jump dialog must remain disabled for uploader routes.
      await tester.tap(find.text('第 1 页'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byType(AlertDialog), findsNothing);

      await tester.tap(find.text('下一页'));
      await waitFor(tester, find.text('up-p2'), requests: requests);
      expect(requests, [_page1, _page2]);
      expect(find.text('第 2 页'), findsOneWidget);
      expect(pagerButton(tester, '上一页').onPressed, isNotNull);
      expect(pagerButton(tester, '下一页').onPressed, isNotNull);

      await tester.tap(find.text('下一页'));
      await waitFor(tester, find.text('up-p3'), requests: requests);
      expect(requests, [_page1, _page2, _page3]);
      expect(find.text('第 3 页'), findsOneWidget);
      expect(pagerButton(tester, '上一页').onPressed, isNotNull);
      expect(pagerButton(tester, '下一页').onPressed, isNull);

      // Step back to page 2 without relying on a .prev anchor or guessed URL.
      await tester.tap(find.text('上一页'));
      await waitFor(tester, find.text('up-p2'), requests: requests);
      expect(requests, [_page1, _page2, _page3, _page2]);
      expect(find.text('第 2 页'), findsOneWidget);
      expect(pagerButton(tester, '上一页').onPressed, isNotNull);
      expect(
        pagerButton(tester, '下一页').onPressed,
        isNotNull,
        reason: 'Advancing back to page 3 must not be falsely blocked as a cycle',
      );

      await tester.tap(find.text('上一页'));
      await waitFor(tester, find.text('up-p1'), requests: requests);
      expect(requests, [_page1, _page2, _page3, _page2, _page1]);
      expect(find.text('第 1 页'), findsOneWidget);
      expect(pagerButton(tester, '上一页').onPressed, isNull);
      expect(pagerButton(tester, '下一页').onPressed, isNotNull);

      await tester.tap(find.text('下一页'));
      await waitFor(tester, find.text('up-p2'), requests: requests);
      expect(requests, [_page1, _page2, _page3, _page2, _page1, _page2]);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );

  testWidgets(
    'uploader backward retry preserves verified path, blocks cycles, and guards stale responses on host switch',
    (tester) async {
      await initPagerEnv(tester, 'uploader_back_guard_');
      final requests = <String>[];
      var page2Requests = 0;
      Completer<http.Response>? holdBackToPage1;

      site.setSiteHttpClient(
        MockClient((request) async {
          expect(request.url.origin, _host);
          expect(request.method, 'GET');
          requests.add(request.url.path);
          if (request.url.path == _page1) {
            final pending = holdBackToPage1;
            if (pending != null) {
              return pending.future;
            }
            return _uploaderPage(
              id: 6001,
              title: 'guard-p1',
              page: 1,
              nextPath: _page2,
            );
          }
          if (request.url.path == _page2) {
            page2Requests++;
            if (page2Requests == 2) {
              throw const SocketException('transient backward error');
            }
            return _uploaderPage(
              id: 6002,
              title: 'guard-p2',
              page: 2,
              nextPath: _page3,
            );
          }
          if (request.url.path == _page3) {
            // Next points back to page 2: must be rejected as a cycle.
            return _uploaderPage(
              id: 6003,
              title: 'guard-p3',
              page: 3,
              nextPath: _page2,
            );
          }
          throw StateError('Unexpected uploader path: ${request.url.path}');
        }),
      );

      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [routeObserver],
          home: const BrowserScreen(
            uploader: Uploader(name: '测试作者', uid: '42', listPath: _page1),
            uploaderOrigin: _host,
          ),
        ),
      );

      await waitFor(tester, find.text('guard-p1'), requests: requests);
      await tester.tap(find.text('下一页'));
      await waitFor(tester, find.text('guard-p2'), requests: requests);
      await tester.tap(find.text('下一页'));
      await waitFor(tester, find.text('guard-p3'), requests: requests);

      // Cycle back to page 2 must not enable Next, while Prev stays enabled.
      expect(pagerButton(tester, '下一页').onPressed, isNull);
      expect(pagerButton(tester, '上一页').onPressed, isNotNull);

      // First backward attempt fails; retry must reuse the verified page 2 path.
      await tester.tap(find.text('上一页'));
      await waitFor(tester, find.byType(ContentError), requests: requests);
      expect(requests, [_page1, _page2, _page3, _page2]);

      await tester.tap(find.text('(点击刷新)'));
      await waitFor(tester, find.text('guard-p2'), requests: requests);
      expect(requests, [_page1, _page2, _page3, _page2, _page2]);

      // Start backward navigation to page 1, then switch host before response arrives.
      holdBackToPage1 = Completer<http.Response>();
      await tester.tap(find.text('上一页'));
      await tester.pump(const Duration(milliseconds: 50));
      expect(requests.last, _page1);

      host_config.host = _otherHost;
      host_config.hostEvent.broadcast();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('作品列表属于原分流，请返回详情或切回原分流。'), findsOneWidget);

      holdBackToPage1.complete(
        _uploaderPage(
          id: 6001,
          title: 'guard-p1',
          page: 1,
          nextPath: _page2,
        ),
      );
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('作品列表属于原分流，请返回详情或切回原分流。'), findsOneWidget);
      expect(find.text('guard-p1'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );
}
