import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart'
    show NavigationActionPolicy, WebResourceErrorType;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart' as storage;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/lab/shelf/later_controller.dart';
import 'package:wnacg/lab/shelf/shelf_store.dart';
import 'package:wnacg/screens/comic_info_screen.dart';
import 'package:wnacg/screens/components/official_webview_scaffold.dart';
import 'package:wnacg/screens/official_comic_webview_screen.dart';
import 'package:wnacg/screens/site_login_screen.dart'
    show WebViewRequestDecision;

const String _origin = 'https://mirror-a.example';

const String _minimalDetailHtml = '''
<html><body>
  <div class="uwconn">
    <label>分類：同人誌</label>
    <a class="tagshow" href="/albums-index-tag-test.html">测试标签</a>
    <p>簡介：测试简介</p>
  </div>
  <div class="uwuinfo"><p>测试作者</p></div>
</body></html>
''';

class _MemoryKvStore implements ShelfKvStore {
  final Map<String, String> data = <String, String>{};

  @override
  Future<String> read(String key) async => data[key] ?? '';

  @override
  Future<void> write(String key, String value) async {
    data[key] = value;
  }
}

Future<OfficialComicWebViewTestBridge> _pumpComicWebView(
  WidgetTester tester, {
  int comicId = 1001,
  String? title = '测试漫画',
  String host = _origin,
  String os = 'android',
  bool disableAnimations = false,
  Future<void> Function(Uri origin)? clearOriginCookiesForTest,
  Future<void> Function(String text)? copyTextForTest,
}) async {
  OfficialComicWebViewTestBridge? captured;
  await tester.pumpWidget(
    MaterialApp(
      builder: (context, child) {
        if (!disableAnimations) return child!;
        return MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: child!,
        );
      },
      home: OfficialComicWebViewScreen(
        comicId: comicId,
        title: title,
        hostOverride: host,
        operatingSystemOverride: os,
        clearOriginCookiesForTest: clearOriginCookiesForTest,
        copyTextForTest: copyTextForTest,
        webViewBuilderForTest: (_, bridge) {
          captured = bridge;
          return const ColoredBox(
            key: ValueKey('mock_comic_webview'),
            color: Colors.white,
          );
        },
      ),
    ),
  );
  await tester.pump();
  expect(captured, isNotNull);
  return captured!;
}

void main() {
  group('OfficialComicWebViewPolicy', () {
    test(
      'buildComicUri enforces valid public HTTPS origin and positive id',
      () {
        final origin = Uri.parse('https://Mirror-A.Example');
        expect(
          OfficialComicWebViewPolicy.buildComicUri(
            origin: origin,
            comicId: 42,
          )?.toString(),
          '$_origin/photos-index-aid-42.html',
        );
        expect(
          OfficialComicWebViewPolicy.buildComicUri(origin: origin, comicId: 0),
          isNull,
        );
        expect(
          OfficialComicWebViewPolicy.buildComicUri(origin: origin, comicId: -7),
          isNull,
        );
        for (final invalidOrigin in <String>[
          'http://mirror-a.example',
          'https://mirror-a.example:8443',
          'https://user@mirror-a.example',
          'https://127.0.0.1',
          'https://localhost',
        ]) {
          expect(
            OfficialComicWebViewPolicy.buildComicUri(
              origin: Uri.parse(invalidOrigin),
              comicId: 42,
            ),
            isNull,
            reason: invalidOrigin,
          );
        }
      },
    );

    test('evaluateTopLevelNavigation allows only same-origin HTTPS pages', () {
      final origin = Uri.parse(_origin);
      expect(
        OfficialComicWebViewPolicy.evaluateTopLevelNavigation(
          origin: origin,
          target: Uri.parse('$_origin/photos-index-aid-1001.html'),
        ),
        WebViewRequestDecision.allow,
      );
      expect(
        OfficialComicWebViewPolicy.evaluateTopLevelNavigation(
          origin: origin,
          target: Uri.parse('$_origin/users-login.html'),
        ),
        WebViewRequestDecision.allow,
      );
      for (final blocked in <String>[
        'https://evil.example/photos-index-aid-1001.html',
        'http://mirror-a.example/photos-index-aid-1001.html',
        'https://user:pass@mirror-a.example/photos-index-aid-1001.html',
        'intent://scan/#Intent;scheme=zxing;end',
        'javascript:alert(1)',
        'tel:10086',
        'mailto:a@b.example',
        'file:///etc/passwd',
        'https://doubleclick.net/ad',
      ]) {
        expect(
          OfficialComicWebViewPolicy.evaluateTopLevelNavigation(
            origin: origin,
            target: Uri.parse(blocked),
          ),
          isNot(WebViewRequestDecision.allow),
          reason: blocked,
        );
      }
    });
  });

  group('OfficialComicWebViewScreen security, site-data reset & recovery', () {
    testWidgets(
      'invalid comicId, invalid host, and unsupported OS show config message without mounting WebView',
      (tester) async {
        var mountedWebView = false;

        Future<void> pumpCase({
          required int comicId,
          required String host,
          required String os,
        }) async {
          mountedWebView = false;
          await tester.pumpWidget(
            MaterialApp(
              home: OfficialComicWebViewScreen(
                comicId: comicId,
                hostOverride: host,
                operatingSystemOverride: os,
                webViewBuilderForTest: (_, _) {
                  mountedWebView = true;
                  return const SizedBox.shrink();
                },
              ),
            ),
          );
          await tester.pump();
        }

        await pumpCase(comicId: 0, host: _origin, os: 'android');
        expect(mountedWebView, isFalse);
        expect(find.byType(OfficialWebViewConfigMessage), findsOneWidget);

        await pumpCase(
          comicId: 1001,
          host: 'http://mirror-a.example',
          os: 'android',
        );
        expect(mountedWebView, isFalse);
        expect(find.byType(OfficialWebViewConfigMessage), findsOneWidget);

        await pumpCase(comicId: 1001, host: 'https://127.0.0.1', os: 'android');
        expect(mountedWebView, isFalse);
        expect(find.byType(OfficialWebViewConfigMessage), findsOneWidget);

        await pumpCase(comicId: 1001, host: _origin, os: 'linux');
        expect(mountedWebView, isFalse);
        expect(find.byType(OfficialWebViewConfigMessage), findsOneWidget);
      },
    );

    testWidgets(
      'blocks cross-origin, popups, external schemes, and ad subresources',
      (tester) async {
        final bridge = await _pumpComicWebView(tester, comicId: 1001);
        expect(
          bridge.initialUri.toString(),
          '$_origin/photos-index-aid-1001.html',
        );
        expect(find.text('mirror-a.example'), findsOneWidget);
        expect(find.byKey(officialComicWebViewStatusBannerKey), findsOneWidget);

        // Same-origin HTTPS allowed.
        expect(
          await bridge.handleNavigationAction(
            Uri.parse('$_origin/photos-index-aid-1001.html'),
          ),
          NavigationActionPolicy.ALLOW,
        );

        // Cross-origin blocked.
        expect(
          await bridge.handleNavigationAction(
            Uri.parse('https://other-site.example/page'),
          ),
          NavigationActionPolicy.CANCEL,
        );
        await tester.pump();
        expect(find.textContaining('已拦截'), findsOneWidget);

        // External scheme blocked.
        expect(
          await bridge.handleNavigationAction(Uri.parse('intent://evil')),
          NavigationActionPolicy.CANCEL,
        );

        // Popup creation blocked fail-closed.
        expect(
          bridge.handleCreateWindow(Uri.parse('https://popup.example/ad')),
          isFalse,
        );
        expect(
          bridge.handleCreateWindow(
            Uri.parse('$_origin/photos-index-aid-2.html'),
          ),
          isFalse,
        );

        // Login-only verification hosts must not bypass comic origin checks.
        expect(
          bridge.handleInterceptRequest(
            Uri.parse('https://challenges.cloudflare.com/turnstile/v0/api.js'),
            isForMainFrame: false,
          ),
          isNotNull,
        );
        // Ad subresource blocked; same-origin subresource allowed.
        expect(
          bridge.handleInterceptRequest(
            Uri.parse('https://doubleclick.net/ads.js'),
            isForMainFrame: false,
          ),
          isNotNull,
        );
        expect(
          bridge.handleInterceptRequest(
            Uri.parse('$_origin/static/app.js'),
            isForMainFrame: false,
          ),
          isNull,
        );
      },
    );

    testWidgets(
      'clear-site-data clears only active origin cookies and reloads canonical URL; copy link copies canonical URL',
      (tester) async {
        final clearedOrigins = <Uri>[];
        final copiedTexts = <String>[];
        final reloadedTargets = <Uri?>[];

        final bridge = await _pumpComicWebView(
          tester,
          comicId: 2024,
          clearOriginCookiesForTest: (origin) async {
            clearedOrigins.add(origin);
          },
          copyTextForTest: (text) async {
            copiedTexts.add(text);
          },
        );
        bridge.registerReloadHandler(reloadedTargets.add);

        // Copy link action.
        await tester.tap(find.byKey(officialComicWebViewMenuButtonKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(officialComicWebViewCopyLinkItemKey));
        await tester.pumpAndSettle();
        expect(copiedTexts, <String>['$_origin/photos-index-aid-2024.html']);

        // Clear current site data action.
        await tester.tap(find.byKey(officialComicWebViewMenuButtonKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(officialComicWebViewClearSiteDataItemKey));
        await tester.pumpAndSettle();

        expect(clearedOrigins, <Uri>[Uri.parse(_origin)]);
        expect(reloadedTargets, <Uri?>[
          Uri.parse('$_origin/photos-index-aid-2024.html'),
        ]);
      },
    );

    testWidgets(
      'main-frame load error shows OfficialWebViewRecoveryBody panel and HTTP 403/503 keeps WebView visible',
      (tester) async {
        final bridge = await _pumpComicWebView(tester, comicId: 3003);

        // HTTP 403 challenge: show banner while keeping WebView mounted & visible.
        bridge.reportHttpError(
          isForMainFrame: true,
          statusCode: 403,
          reasonPhrase: 'Forbidden',
        );
        await tester.pump();
        expect(
          find.byKey(officialComicWebViewHttpErrorBannerKey),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('mock_comic_webview')),
          findsOneWidget,
        );
        expect(find.byKey(officialComicWebViewErrorPanelKey), findsNothing);

        // Main-frame network load error: show recovery error panel.
        bridge.reportLoadError(
          isForMainFrame: true,
          errorType: WebResourceErrorType.HOST_LOOKUP,
          description: 'net::ERR_NAME_NOT_RESOLVED',
        );
        await tester.pump();
        expect(find.byKey(officialComicWebViewErrorPanelKey), findsOneWidget);
        expect(
          find.byKey(officialComicWebViewErrorReloadButtonKey),
          findsOneWidget,
        );

        // Tapping reload clears error panel.
        await tester.tap(find.byKey(officialComicWebViewErrorReloadButtonKey));
        await tester.pump();
        expect(find.byKey(officialComicWebViewErrorPanelKey), findsNothing);
      },
    );
  });

  group('ComicInfoScreen Open in WebView entry point', () {
    late Directory tempRoot;

    setUp(() async {
      tempRoot = await Directory.systemTemp.createTemp('wnacg-webview-ui-');
      await storage.initStorage(root: tempRoot.path);
      await host_config.initHost();
      host_config.host = _origin;
      site.setSiteHttpClient(
        MockClient((request) async {
          return http.Response.bytes(
            utf8.encode(_minimalDetailHtml),
            200,
            headers: const <String, String>{
              'content-type': 'text/html; charset=utf-8',
            },
          );
        }),
      );
    });

    tearDown(() async {
      site.setSiteHttpClient(null);
      site.closeSiteHttpClient();
      await storage.closeStorage();
      if (tempRoot.existsSync()) await tempRoot.delete(recursive: true);
    });

    testWidgets(
      'creates no WebView before tap, opens canonical URL on tap, and preserves existing AppBar actions',
      (tester) async {
        var openedCount = 0;
        int? openedComicId;
        String? openedHost;

        final controller = ShelfLaterController(
          store: ShelfMarkerStore(kv: _MemoryKvStore()),
        );
        await tester.pumpWidget(
          MaterialApp(
            home: ComicInfoScreen(
              ComicSimple(id: 909, cover: '', title: '测试作品', favouriteId: 0),
              laterControllerForTest: controller,
              openInWebViewForTest: (context, comicId, preferredHost) async {
                openedCount += 1;
                openedComicId = comicId;
                openedHost = preferredHost;
              },
            ),
          ),
        );
        for (var i = 0; i < 4; i++) {
          await tester.pump();
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
        }
        await tester.pumpAndSettle();

        // Existing AppBar buttons remain intact; no WebView created before tap.
        expect(find.byKey(comicInfoRefreshButtonKey), findsOneWidget);
        expect(find.byKey(comicInfoCopyLinkButtonKey), findsOneWidget);
        expect(find.byKey(officialComicWebViewScreenKey), findsNothing);
        expect(openedCount, 0);

        // Open overflow menu and tap 在网页中查看.
        await tester.tap(find.byKey(comicInfoOverflowMenuButtonKey));
        await tester.pumpAndSettle();
        expect(find.byKey(comicInfoOpenInWebViewButtonKey), findsOneWidget);
        await tester.tap(find.byKey(comicInfoOpenInWebViewButtonKey));
        await tester.pumpAndSettle();

        expect(openedCount, 1);
        expect(openedComicId, 909);
        expect(openedHost, _origin);
        expect(
          buildCanonicalWnacgComicUrl(
            openedComicId!,
            preferredHost: openedHost,
          ),
          '$_origin/photos-index-aid-909.html',
        );
      },
    );

    testWidgets('disables Open in WebView when comicId <= 0', (tester) async {
      final controller = ShelfLaterController(
        store: ShelfMarkerStore(kv: _MemoryKvStore()),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: ComicInfoScreen(
            ComicSimple(id: 0, cover: '', title: '无效作品', favouriteId: 0),
            laterControllerForTest: controller,
          ),
        ),
      );
      await tester.pump();

      await tester.tap(find.byKey(comicInfoOverflowMenuButtonKey));
      await tester.pumpAndSettle();

      final menuItem = tester.widget<PopupMenuItem<dynamic>>(
        find.byKey(comicInfoOpenInWebViewButtonKey),
      );
      expect(menuItem.enabled, isFalse);
    });
  });
}
