import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:wnacg/screens/site_login_screen.dart';

const String _host = 'www.login.example.test';
const String _origin = 'https://$_host';
const String _loginUrl = '$_origin/users-login.html';
const String _usersUrl = '$_origin/users/home';

Future<T?> _pollUntil<T>(
  WidgetTester tester, {
  required Future<T?> Function() read,
  required Duration timeout,
  Duration step = const Duration(milliseconds: 100),
}) async {
  final watch = Stopwatch()..start();
  while (watch.elapsed < timeout) {
    final result = await read();
    if (result != null) {
      return result;
    }
    await tester.pump(step);
  }
  return read();
}

Future<void> _deleteDirectoryWithRetry(Directory directory) async {
  const maxAttempts = 10;
  for (var attempt = 0; attempt < maxAttempts; attempt++) {
    if (!await directory.exists()) {
      return;
    }
    try {
      await directory.delete(recursive: true);
      return;
    } on FileSystemException {
      if (attempt == maxAttempts - 1) {
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'Windows WebView2 isolated cookie manager & CDP Network.getCookies behavior',
    (WidgetTester tester) async {
      final tempUserDataDir = await Directory.systemTemp.createTemp(
        'wnacg_wv2_cookie_test_',
      );
      WebViewEnvironment? env;
      InAppWebViewController? controller;

      try {
        env = await WebViewEnvironment.create(
          settings: WebViewEnvironmentSettings(
            userDataFolder: tempUserDataDir.path,
          ),
        ).timeout(const Duration(seconds: 15));

        final cookieManager = CookieManager.instance(webViewEnvironment: env);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: InAppWebView(
                webViewEnvironment: env,
                initialUrlRequest: URLRequest(url: WebUri(_loginUrl)),
                initialSettings: InAppWebViewSettings(
                  javaScriptEnabled: true,
                  useShouldInterceptRequest: true,
                ),
                onWebViewCreated: (c) {
                  controller = c;
                },
                shouldInterceptRequest: (c, request) async {
                  final u = request.url.toString();
                  if (u == _loginUrl) {
                    return WebResourceResponse(
                      contentType: 'text/html',
                      contentEncoding: 'utf-8',
                      statusCode: 200,
                      reasonPhrase: 'OK',
                      headers: const <String, String>{
                        'Content-Type': 'text/html; charset=utf-8',
                        'Set-Cookie': 'hdr_sess=h1; Path=/; HttpOnly; Secure',
                      },
                      data: Uint8List.fromList(
                        utf8.encode(
                          '<!doctype html><html><body>'
                          '<script>window.__loaded = true; '
                          'document.cookie = "js_root=j1; path=/"; '
                          'document.cookie = "js_domain=j2; path=/; domain=.login.example.test";'
                          '</script>ok</body></html>',
                        ),
                      ),
                    );
                  }
                  return WebResourceResponse(
                    contentType: 'text/plain',
                    contentEncoding: 'utf-8',
                    statusCode: 200,
                    reasonPhrase: 'OK',
                    headers: const <String, String>{
                      'Content-Type': 'text/plain; charset=utf-8',
                    },
                    data: Uint8List.fromList(utf8.encode('ok')),
                  );
                },
              ),
            ),
          ),
        );

        final activeController = await _pollUntil<InAppWebViewController>(
          tester,
          read: () async => controller,
          timeout: const Duration(seconds: 20),
        );
        expect(activeController, isNotNull);

        final loaded = await _pollUntil<bool>(
          tester,
          read: () async {
            try {
              final r = await activeController!
                  .evaluateJavascript(source: 'window.__loaded === true');
              return r == true ? true : null;
            } catch (_) {
              return null;
            }
          },
          timeout: const Duration(seconds: 15),
        );
        expect(loaded, isTrue);

        // Also seed HttpOnly root, HttpOnly parent-domain, HttpOnly subpath, and unrelated-domain cookies via CookieManager
        await cookieManager.setCookie(
          url: WebUri('$_origin/'),
          name: 'cm_httponly',
          value: 'v_http',
          path: '/',
          isHttpOnly: true,
          isSecure: true,
        );
        await cookieManager.setCookie(
          url: WebUri('$_origin/'),
          name: 'cm_parent',
          value: 'v_parent',
          domain: '.login.example.test',
          path: '/',
          isHttpOnly: true,
          isSecure: true,
        );
        await cookieManager.setCookie(
          url: WebUri(_usersUrl),
          name: 'cm_subpath',
          value: 'v_sub',
          path: '/users',
          isHttpOnly: true,
          isSecure: true,
        );
        await cookieManager.setCookie(
          url: WebUri('https://other.example.test/'),
          name: 'other_site',
          value: 'v_other',
          path: '/',
        );

        final originUri = Uri.parse(_origin);
        final queryUrls = LoginWebViewPolicy.buildOriginCookieQueryUrls(
          origin: originUri,
          currentUrl: Uri.parse(_usersUrl),
        );
        final cmRootCookies = await cookieManager.getCookies(
          url: WebUri('$_origin/'),
        );
        final cmUsersCookies = await cookieManager.getCookies(
          url: WebUri(_usersUrl),
        );
        final cdpRes = await activeController!.callDevToolsProtocolMethod(
          methodName: 'Network.getCookies',
          parameters: <String, dynamic>{'urls': queryUrls},
        );
        final cdpCookies = LoginWebViewPolicy.parseDevToolsCookies(cdpRes);

        final rootNames = cmRootCookies.map((c) => c.name).toSet();
        final usersNames = cmUsersCookies.map((c) => c.name).toSet();
        final cdpNames = cdpCookies.map((c) => c.name).toSet();

        // Root-only CookieManager query misses subpath cookie `cm_subpath`.
        expect(
          rootNames,
          containsAll(<String>['js_root', 'js_domain', 'cm_httponly', 'cm_parent']),
        );
        expect(rootNames, isNot(contains('cm_subpath')));
        expect(rootNames, isNot(contains('other_site')));

        // Subpath query sees `cm_subpath`.
        expect(usersNames, contains('cm_subpath'));

        // Direct CDP Network.getCookies on activeController sees all same-origin
        // cookies (including HttpOnly, parent domain, and subpath) and excludes
        // unrelated origins.
        expect(
          cdpNames,
          containsAll(<String>[
            'js_root',
            'js_domain',
            'hdr_sess',
            'cm_httponly',
            'cm_parent',
            'cm_subpath',
          ]),
        );
        expect(cdpNames, isNot(contains('other_site')));

        // filterOriginCookies assembles valid same-origin cookies and drops others.
        final filtered = LoginWebViewPolicy.filterOriginCookies(
          cdpCookies,
          origin: originUri,
        );
        expect(filtered, contains('hdr_sess=h1'));
        expect(filtered, contains('cm_httponly=v_http'));
        expect(filtered, contains('cm_parent=v_parent'));
        expect(filtered, contains('cm_subpath=v_sub'));
        expect(filtered, isNot(contains('other_site')));
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 300));
        if (env != null) {
          try {
            await env.dispose();
          } catch (_) {}
        }
        await _deleteDirectoryWithRetry(tempUserDataDir);
      }
    },
  );
}
