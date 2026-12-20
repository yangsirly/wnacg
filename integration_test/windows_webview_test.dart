import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:wnacg/screens/site_login_screen.dart';

const String _testOriginString = 'https://login.example.test';
const String _testBaseUrl = '$_testOriginString/';
const String _allowedScriptPath = '/assets/allowed.js';
const String _sameOriginBlockedPath = '/analytics.js';
const String _subframePath = '/subframe.html';
const String _allowedScriptUrl = '$_testOriginString$_allowedScriptPath';
const String _sameOriginBlockedUrl =
    '$_testOriginString$_sameOriginBlockedPath';
const String _subframeUrl = '$_testOriginString$_subframePath';
const String _thirdPartyTrackerUrl = 'https://tracker.example.test/tracker.js';
const String _popupUrl = 'https://popup.example.test/ad';
const String _sameOriginPopupUrl = '$_testOriginString/popup-target';
const String _sameOriginLoginUrl = '$_testOriginString/users-login.html';
const String _nonHttpsUrl = 'http://login.example.test/insecure';

String _buildSubframeHtml() => '''
<!doctype html>
<html lang="en">
<head><meta charset="utf-8"></head>
<body>
<script>
  (function () {
    var popup = null;
    try {
      popup = window.open('$_popupUrl', '_blank');
    } catch (_) {
      popup = null;
    }
    var blocked = !popup || popup.closed === true;
    window.parent.postMessage({ type: 'subframePopup', blocked: blocked }, '*');
  })();
</script>
</body>
</html>
''';

String _buildInlineHtml() => '''
<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <base href="$_testBaseUrl">
  <link rel="icon" href="data:image/gif;base64,R0lGODlhAQABAAAAACw=">
  <title>Windows WebView2 Interception Test</title>
</head>
<body>
<script>
  window.__probe = {
    ready: false,
    pageToken: 'page-' + String(Date.now()) + '-' + String(Math.random()),
    baseUri: document.baseURI,
    allowedExecuted: false,
    blockedExecuted: [],
    scriptEvents: {},
    scriptsDone: false,
    popupChecked: false,
    popupBlocked: false,
    sameOriginPopupBlocked: false,
    linkPopupBlocked: false,
    formPopupBlocked: false,
    subframePopupChecked: false,
    subframePopupBlocked: false,
    navigationChecked: false,
    crossOriginLinkDispatchResult: null,
    crossOriginLinkDefaultPrevented: false,
    crossOriginFormDispatchResult: null,
    crossOriginFormDefaultPrevented: false,
    nonHttpsLinkDispatchResult: null,
    nonHttpsLinkDefaultPrevented: false,
    sameOriginLinkReachedTarget: false,
    sameOriginLinkDefaultPreventedByGuard: true,
    uncaughtErrors: []
  };

  window.addEventListener('error', function (event) {
    if (event && event.message) {
      window.__probe.uncaughtErrors.push(String(event.message));
    }
  });

  window.addEventListener('message', function (event) {
    if (event && event.data && event.data.type === 'subframePopup') {
      window.__probe.subframePopupChecked = true;
      window.__probe.subframePopupBlocked = event.data.blocked === true;
    }
  });

  function loadProbeScript(key, src) {
    return new Promise(function (resolve) {
      var script = document.createElement('script');
      script.async = false;
      script.onload = function () {
        window.__probe.scriptEvents[key] = 'load';
        resolve();
      };
      script.onerror = function () {
        window.__probe.scriptEvents[key] = 'error';
        resolve();
      };
      script.src = src;
      document.head.appendChild(script);
    });
  }

  window.runSubresourceProbe = function () {
    Promise.all([
      loadProbeScript('allowed', '$_allowedScriptPath'),
      loadProbeScript('sameOriginBlocked', '$_sameOriginBlockedPath'),
      loadProbeScript('thirdPartyTracker', '$_thirdPartyTrackerUrl')
    ]).then(function () {
      window.__probe.scriptsDone = true;
    });
  };

  window.runPopupProbe = function () {
    function tryOpen(url) {
      var popup = null;
      try {
        popup = window.open(url, '_blank');
      } catch (_) {
        popup = null;
      }
      var blocked = !popup || popup.closed === true;
      if (popup && !popup.closed) {
        try {
          popup.close();
        } catch (_) {}
      }
      return blocked;
    }

    var crossBlocked = tryOpen('$_popupUrl');
    var sameOriginBlocked = tryOpen('$_sameOriginPopupUrl');

    var link = document.createElement('a');
    link.href = '$_popupUrl';
    link.target = '_blank';
    document.body.appendChild(link);
    var linkClickCancelled = !link.dispatchEvent(
      new MouseEvent('click', { bubbles: true, cancelable: true })
    );
    link.click();
    link.remove();

    var detachedLink = document.createElement('a');
    detachedLink.href = '$_sameOriginPopupUrl';
    detachedLink.target = 'named_popup';
    detachedLink.click();

    var form = document.createElement('form');
    form.action = '$_popupUrl';
    form.method = 'get';
    form.target = '_blank';
    document.body.appendChild(form);
    var formSubmitCancelled = !form.dispatchEvent(
      new Event('submit', { bubbles: true, cancelable: true })
    );
    form.submit();
    form.remove();

    var btnForm = document.createElement('form');
    btnForm.action = '$_sameOriginPopupUrl';
    btnForm.method = 'get';
    var submitBtn = document.createElement('button');
    submitBtn.type = 'submit';
    submitBtn.setAttribute('formtarget', '_blank');
    btnForm.appendChild(submitBtn);
    document.body.appendChild(btnForm);
    if (typeof btnForm.requestSubmit === 'function') {
      btnForm.requestSubmit(submitBtn);
    }
    btnForm.remove();

    var iframe = document.createElement('iframe');
    iframe.src = '$_subframePath';
    document.body.appendChild(iframe);

    window.__probe.popupChecked = true;
    window.__probe.popupBlocked = crossBlocked;
    window.__probe.sameOriginPopupBlocked = sameOriginBlocked;
    window.__probe.linkPopupBlocked = linkClickCancelled;
    window.__probe.formPopupBlocked = formSubmitCancelled;
    return crossBlocked;
  };

  window.runCrossOriginNavigationProbe = function () {
    var link = document.createElement('a');
    link.href = '$_popupUrl';
    link.style.display = 'none';
    document.body.appendChild(link);
    var clickEvent = new MouseEvent('click', {
      bubbles: true,
      cancelable: true
    });
    var clickDispatchResult = link.dispatchEvent(clickEvent);
    var clickDefaultPrevented = clickEvent.defaultPrevented === true;
    link.click();
    link.remove();

    var form = document.createElement('form');
    form.action = '$_popupUrl';
    form.method = 'get';
    form.style.display = 'none';
    document.body.appendChild(form);
    var submitEvent = new Event('submit', {
      bubbles: true,
      cancelable: true
    });
    var formDispatchResult = form.dispatchEvent(submitEvent);
    var formDefaultPrevented = submitEvent.defaultPrevented === true;
    form.submit();
    form.remove();

    var nonHttpsLink = document.createElement('a');
    nonHttpsLink.href = '$_nonHttpsUrl';
    nonHttpsLink.style.display = 'none';
    document.body.appendChild(nonHttpsLink);
    var nonHttpsEvent = new MouseEvent('click', {
      bubbles: true,
      cancelable: true
    });
    var nonHttpsDispatchResult = nonHttpsLink.dispatchEvent(nonHttpsEvent);
    var nonHttpsDefaultPrevented = nonHttpsEvent.defaultPrevented === true;
    nonHttpsLink.click();
    nonHttpsLink.remove();

    var sameOriginLink = document.createElement('a');
    sameOriginLink.href = '$_sameOriginLoginUrl';
    sameOriginLink.style.display = 'none';
    var sameOriginReachedTarget = false;
    var sameOriginPreventedByGuard = true;
    sameOriginLink.addEventListener('click', function (ev) {
      sameOriginReachedTarget = true;
      sameOriginPreventedByGuard = ev.defaultPrevented === true;
      ev.preventDefault();
    });
    document.body.appendChild(sameOriginLink);
    sameOriginLink.dispatchEvent(
      new MouseEvent('click', { bubbles: true, cancelable: true })
    );
    sameOriginLink.remove();

    window.__probe.navigationChecked = true;
    window.__probe.crossOriginLinkDispatchResult = clickDispatchResult;
    window.__probe.crossOriginLinkDefaultPrevented = clickDefaultPrevented;
    window.__probe.crossOriginFormDispatchResult = formDispatchResult;
    window.__probe.crossOriginFormDefaultPrevented = formDefaultPrevented;
    window.__probe.nonHttpsLinkDispatchResult = nonHttpsDispatchResult;
    window.__probe.nonHttpsLinkDefaultPrevented = nonHttpsDefaultPrevented;
    window.__probe.sameOriginLinkReachedTarget = sameOriginReachedTarget;
    window.__probe.sameOriginLinkDefaultPreventedByGuard =
      sameOriginPreventedByGuard;
    return clickDefaultPrevented;
  };

  window.__probe.ready = true;
</script>
</body>
</html>
''';

Map<String, dynamic>? _decodeProbe(Object? raw) {
  if (raw == null) {
    return null;
  }
  if (raw is Map) {
    return Map<String, dynamic>.from(raw);
  }
  if (raw is String) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty || trimmed == 'null') {
      return null;
    }
    final decoded = jsonDecode(trimmed);
    if (decoded is Map) {
      return Map<String, dynamic>.from(decoded);
    }
  }
  return null;
}

Future<Map<String, dynamic>?> _readProbe(
  InAppWebViewController controller,
) async {
  try {
    final raw = await controller
        .evaluateJavascript(
          source: 'window.__probe ? JSON.stringify(window.__probe) : null',
        )
        .timeout(const Duration(seconds: 3));
    return _decodeProbe(raw);
  } catch (_) {
    return null;
  }
}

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
    'Windows WebView2 shouldInterceptRequest enforces LoginWebViewPolicy offline',
    (WidgetTester tester) async {
      final availableVersion = await WebViewEnvironment.getAvailableVersion()
          .timeout(const Duration(seconds: 10));
      expect(
        availableVersion,
        isNotNull,
        reason: 'Windows WebView2 Runtime must be installed on this machine.',
      );

      final testOrigin = Uri.parse(_testOriginString);
      final popupGuard = LoginWebViewPopupGuard(origin: testOrigin);
      final tempUserDataDir = await Directory.systemTemp.createTemp(
        'wnacg_webview2_test_',
      );
      WebViewEnvironment? webViewEnvironment;
      InAppWebViewController? webViewController;

      final interceptedDecisions = <String, WebViewRequestDecision>{};
      final blockedResponses = <String, WebResourceResponse>{};
      final popupDecisions = <({String url, WebViewRequestDecision decision})>[];
      final navigationLog = <String>[];
      final requestLog = <String>[];
      final cancelledNavigations = <String>[];
      final crossOriginNavigations = <String>[];

      try {
        webViewEnvironment = await WebViewEnvironment.create(
          settings: WebViewEnvironmentSettings(
            userDataFolder: tempUserDataDir.path,
          ),
        ).timeout(const Duration(seconds: 15));

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: InAppWebView(
                webViewEnvironment: webViewEnvironment,
                initialUrlRequest: URLRequest(url: WebUri(_testBaseUrl)),
                initialUserScripts:
                    LoginWebViewPopupGuard.buildInitialUserScripts(
                  origin: testOrigin,
                  operatingSystem: Platform.operatingSystem,
                ),
                initialSettings: InAppWebViewSettings(
                  javaScriptEnabled: true,
                  javaScriptCanOpenWindowsAutomatically: false,
                  supportMultipleWindows: false,
                  useShouldOverrideUrlLoading: true,
                  useShouldInterceptRequest: true,
                  allowFileAccess: false,
                  allowContentAccess: false,
                  allowFileAccessFromFileURLs: false,
                  allowUniversalAccessFromFileURLs: false,
                  geolocationEnabled: false,
                ),
                onWebViewCreated: (controller) {
                  webViewController = controller;
                },
                onCreateWindow: (controller, createWindowAction) async {
                  final target = createWindowAction.request.url;
                  final decision = LoginWebViewPolicy.evaluatePopupWindow(
                    origin: testOrigin,
                    target: target,
                  );
                  popupDecisions.add((
                    url: target?.toString() ?? '',
                    decision: decision,
                  ));
                  return popupGuard.handleCreateWindow(target);
                },
                shouldOverrideUrlLoading: (controller, navigationAction) async {
                  final target = navigationAction.request.url;
                  final isForMainFrame =
                      navigationAction.isForMainFrame != false;
                  final policy = popupGuard.evaluateNavigationAction(
                    target: target,
                    isForMainFrame: isForMainFrame,
                  );
                  navigationLog.add(
                    'url=$target mainFrame=${navigationAction.isForMainFrame} '
                    'policy=$policy',
                  );
                  if (isForMainFrame &&
                      target != null &&
                      !LoginWebViewPolicy.isSameHttpsOrigin(
                        testOrigin,
                        target,
                      )) {
                    crossOriginNavigations.add(target.toString());
                  }
                  if (policy == NavigationActionPolicy.CANCEL &&
                      target != null) {
                    cancelledNavigations.add(target.toString());
                  }
                  return policy;
                },
                shouldInterceptRequest: (controller, request) async {
                  final target = request.url;
                  final urlString = target.toString();
                  final scheme = target.scheme.toLowerCase();
                  if (urlString.toLowerCase() == 'about:blank' ||
                      scheme == 'data') {
                    requestLog.add('$urlString -> bypass');
                    return null;
                  }
                  final decision = LoginWebViewPolicy.evaluateSubresource(
                    origin: testOrigin,
                    target: target,
                  );
                  interceptedDecisions[urlString] = decision;
                  requestLog.add('$urlString -> $decision');

                  final blockedResponse =
                      LoginWebViewPolicy.interceptSubresourceRequest(
                    origin: testOrigin,
                    target: target,
                  );
                  if (blockedResponse != null) {
                    blockedResponses[urlString] = blockedResponse;
                    return blockedResponse;
                  }

                  if (urlString == _testBaseUrl ||
                      urlString == _testOriginString) {
                    return WebResourceResponse(
                      contentType: 'text/html',
                      contentEncoding: 'utf-8',
                      statusCode: 200,
                      reasonPhrase: 'OK',
                      headers: const <String, String>{
                        'Content-Type': 'text/html; charset=utf-8',
                        'Cache-Control': 'no-store',
                      },
                      data: Uint8List.fromList(utf8.encode(_buildInlineHtml())),
                    );
                  }

                  if (urlString == _subframeUrl) {
                    return WebResourceResponse(
                      contentType: 'text/html',
                      contentEncoding: 'utf-8',
                      statusCode: 200,
                      reasonPhrase: 'OK',
                      headers: const <String, String>{
                        'Content-Type': 'text/html; charset=utf-8',
                        'Cache-Control': 'no-store',
                      },
                      data: Uint8List.fromList(
                        utf8.encode(_buildSubframeHtml()),
                      ),
                    );
                  }

                  if (urlString == _allowedScriptUrl) {
                    return WebResourceResponse(
                      contentType: 'application/javascript',
                      contentEncoding: 'utf-8',
                      statusCode: 200,
                      reasonPhrase: 'OK',
                      headers: const <String, String>{
                        'Content-Type':
                            'application/javascript; charset=utf-8',
                        'Cache-Control': 'no-store',
                      },
                      data: Uint8List.fromList(
                        utf8.encode('window.__probe.allowedExecuted = true;'),
                      ),
                    );
                  }

                  // Synthesize a local response for any other allowed request
                  // so the test never contacts external networks.
                  return WebResourceResponse(
                    contentType: 'text/plain',
                    contentEncoding: 'utf-8',
                    statusCode: 200,
                    reasonPhrase: 'OK',
                    headers: const <String, String>{
                      'Content-Type': 'text/plain; charset=utf-8',
                      'Cache-Control': 'no-store',
                    },
                    data: Uint8List.fromList(utf8.encode('ok')),
                  );
                },
              ),
            ),
          ),
        );

        final controller = await _pollUntil<InAppWebViewController>(
          tester,
          read: () async => webViewController,
          timeout: const Duration(seconds: 20),
        );
        expect(
          controller,
          isNotNull,
          reason: 'InAppWebView did not invoke onWebViewCreated in time.',
        );
        final activeController = controller!;

        final readyProbe = await _pollUntil<Map<String, dynamic>>(
          tester,
          read: () async {
            final probe = await _readProbe(activeController);
            return probe != null && probe['ready'] == true ? probe : null;
          },
          timeout: const Duration(seconds: 15),
        );
        expect(
          readyProbe,
          isNotNull,
          reason:
              'Bootstrap page did not finish initializing. '
              'Navigations: $navigationLog, Requests: $requestLog',
        );
        expect(readyProbe!['baseUri'], _testBaseUrl);
        final initialPageToken = readyProbe['pageToken'] as String;
        expect(initialPageToken, isNotEmpty);
        final initialUrl = (await activeController.getUrl())?.toString();
        expect(initialUrl, _testBaseUrl);

        await activeController
            .evaluateJavascript(source: 'window.runSubresourceProbe(); true;')
            .timeout(const Duration(seconds: 5));

        final scriptProbe = await _pollUntil<Map<String, dynamic>>(
          tester,
          read: () async {
            final probe = await _readProbe(activeController);
            return probe != null && probe['scriptsDone'] == true ? probe : null;
          },
          timeout: const Duration(seconds: 15),
        );
        expect(
          scriptProbe,
          isNotNull,
          reason:
              'Timed out waiting for subresource scripts to settle. '
              'Intercepted: $interceptedDecisions',
        );

        expect(
          interceptedDecisions[_allowedScriptUrl],
          WebViewRequestDecision.allow,
          reason:
              'Expected shouldInterceptRequest to allow same-origin script. '
              'Intercepted: $interceptedDecisions',
        );
        expect(
          interceptedDecisions[_sameOriginBlockedUrl],
          WebViewRequestDecision.blockAdOrTracker,
          reason:
              'Expected shouldInterceptRequest to block same-origin analytics.js. '
              'Intercepted: $interceptedDecisions',
        );
        expect(
          interceptedDecisions[_thirdPartyTrackerUrl],
          WebViewRequestDecision.blockUnapprovedThirdParty,
          reason:
              'Expected shouldInterceptRequest to block third-party tracker. '
              'Intercepted: $interceptedDecisions',
        );
        for (final blockedUrl in const <String>[
          _sameOriginBlockedUrl,
          _thirdPartyTrackerUrl,
        ]) {
          final response = blockedResponses[blockedUrl];
          expect(response, isNotNull);
          expect(response!.statusCode, 403);
          expect(
            response.reasonPhrase,
            LoginWebViewPolicy.blockedSubresourceReasonPhrase,
          );
          expect(
            utf8.decode(response.data!),
            LoginWebViewPolicy.blockedSubresourceBodyText,
          );
        }

        final scriptEvents = Map<String, dynamic>.from(
          scriptProbe!['scriptEvents'] as Map,
        );
        final blockedExecuted = List<dynamic>.from(
          scriptProbe['blockedExecuted'] as List,
        );
        final uncaughtErrors = List<dynamic>.from(
          scriptProbe['uncaughtErrors'] as List,
        );

        expect(
          scriptProbe['allowedExecuted'],
          isTrue,
          reason: 'Allowed same-origin script did not execute: $scriptProbe',
        );
        expect(scriptEvents['allowed'], 'load');
        expect(scriptEvents['sameOriginBlocked'], 'error');
        expect(scriptEvents['thirdPartyTracker'], 'error');
        expect(
          blockedExecuted,
          isEmpty,
          reason: 'Blocked scripts must not execute: $blockedExecuted',
        );
        expect(
          uncaughtErrors,
          isEmpty,
          reason: 'Unexpected uncaught JS errors: $uncaughtErrors',
        );

        // Verify popup blocking (window.open, target link/form, subframe)
        // without leaving the original page or contacting external sites.
        await activeController
            .evaluateJavascript(source: 'window.runPopupProbe(); true;')
            .timeout(const Duration(seconds: 5));

        final settledPopupProbe = await _pollUntil<Map<String, dynamic>>(
          tester,
          read: () async {
            final probe = await _readProbe(activeController);
            return probe != null &&
                    probe['popupChecked'] == true &&
                    probe['subframePopupChecked'] == true
                ? probe
                : null;
          },
          timeout: const Duration(seconds: 10),
        );
        expect(settledPopupProbe, isNotNull);
        await tester.pump(const Duration(milliseconds: 300));

        final popupProbe = await _readProbe(activeController);
        expect(popupProbe, isNotNull);
        expect(popupProbe!['pageToken'], initialPageToken);
        expect(popupProbe['baseUri'], _testBaseUrl);
        expect(popupProbe['allowedExecuted'], isTrue);
        expect((await activeController.getUrl())?.toString(), initialUrl);
        expect(popupProbe['popupChecked'], isTrue);
        expect(
          popupProbe['popupBlocked'],
          isTrue,
          reason: 'Popup window.open was not blocked: $popupProbe',
        );
        expect(popupProbe['sameOriginPopupBlocked'], isTrue);
        expect(popupProbe['linkPopupBlocked'], isTrue);
        expect(popupProbe['formPopupBlocked'], isTrue);
        expect(popupProbe['subframePopupChecked'], isTrue);
        expect(popupProbe['subframePopupBlocked'], isTrue);
        expect(
          List<dynamic>.from(popupProbe['uncaughtErrors'] as List),
          isEmpty,
        );
        for (final entry in popupDecisions) {
          expect(entry.url, _popupUrl);
          expect(entry.decision, WebViewRequestDecision.blockPopup);
        }
        expect(popupDecisions, isEmpty);

        // Verify top-level navigation guard prevents cross-origin/non-HTTPS
        // links and form submissions while allowing same-origin login links,
        // without issuing subresource requests or leaving the original page.
        await activeController
            .evaluateJavascript(
              source: 'window.runCrossOriginNavigationProbe(); true;',
            )
            .timeout(const Duration(seconds: 5));
        final settledNavProbe = await _pollUntil<Map<String, dynamic>>(
          tester,
          read: () async {
            final probe = await _readProbe(activeController);
            return probe != null && probe['navigationChecked'] == true
                ? probe
                : null;
          },
          timeout: const Duration(seconds: 5),
        );
        expect(
          settledNavProbe,
          isNotNull,
          reason:
              'Cross-origin navigation probe did not settle. '
              'Navigations: $navigationLog, '
              'Cancelled: $cancelledNavigations, '
              'Requests: $requestLog',
        );
        await tester.pump(const Duration(milliseconds: 300));

        final afterNavProbe = await _readProbe(activeController);
        expect(afterNavProbe, isNotNull);
        expect(
          afterNavProbe!['crossOriginLinkDispatchResult'],
          isFalse,
          reason:
              'Expected cancelable click dispatchEvent on cross-origin link '
              'to return false: $afterNavProbe',
        );
        expect(
          afterNavProbe['crossOriginLinkDefaultPrevented'],
          isTrue,
          reason:
              'Expected cross-origin link click event to be defaultPrevented: '
              '$afterNavProbe',
        );
        expect(
          afterNavProbe['crossOriginFormDispatchResult'],
          isFalse,
          reason:
              'Expected cancelable submit dispatchEvent on cross-origin form '
              'to return false: $afterNavProbe',
        );
        expect(
          afterNavProbe['crossOriginFormDefaultPrevented'],
          isTrue,
          reason:
              'Expected cross-origin form submit event to be defaultPrevented: '
              '$afterNavProbe',
        );
        expect(
          afterNavProbe['nonHttpsLinkDispatchResult'],
          isFalse,
          reason:
              'Expected cancelable click dispatchEvent on non-HTTPS link '
              'to return false: $afterNavProbe',
        );
        expect(
          afterNavProbe['nonHttpsLinkDefaultPrevented'],
          isTrue,
          reason:
              'Expected non-HTTPS link click event to be defaultPrevented: '
              '$afterNavProbe',
        );
        expect(
          afterNavProbe['sameOriginLinkReachedTarget'],
          isTrue,
          reason:
              'Expected same-origin link click to reach target without being '
              'stopped by guard: $afterNavProbe',
        );
        expect(
          afterNavProbe['sameOriginLinkDefaultPreventedByGuard'],
          isFalse,
          reason:
              'Expected same-origin link click not to be defaultPrevented by '
              'guard: $afterNavProbe',
        );
        expect(
          List<dynamic>.from(afterNavProbe['uncaughtErrors'] as List),
          isEmpty,
        );
        for (final blockedTarget in const <String>[_popupUrl, _nonHttpsUrl]) {
          expect(
            interceptedDecisions.containsKey(blockedTarget),
            isFalse,
            reason:
                'Prevented navigation must not trigger subresource request '
                'for $blockedTarget. Requests: $requestLog',
          );
          expect(
            blockedResponses.containsKey(blockedTarget),
            isFalse,
            reason:
                'Prevented navigation must not produce 403 rejection page '
                'for $blockedTarget. Requests: $requestLog',
          );
        }
        // Keep native cancellation callback check for any actual callback path.
        for (final targetUrl in crossOriginNavigations) {
          expect(
            cancelledNavigations,
            contains(targetUrl),
            reason:
                'Observed cross-origin navigation callback for $targetUrl was '
                'not cancelled. Navigations: $navigationLog, '
                'Cancelled: $cancelledNavigations',
          );
        }
        expect(
          crossOriginNavigations,
          isEmpty,
          reason:
              'Expected no cross-origin navigation after document-start guard. '
              'Navigations: $navigationLog, Cancelled: $cancelledNavigations',
        );
        expect(afterNavProbe['pageToken'], initialPageToken);
        expect((await activeController.getUrl())?.toString(), initialUrl);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 200));

        if (webViewEnvironment != null) {
          try {
            await webViewEnvironment
                .dispose()
                .timeout(const Duration(seconds: 5));
          } catch (_) {}
        }

        await _deleteDirectoryWithRetry(tempUserDataDir);
      }
    },
    skip: !Platform.isWindows,
    timeout: const Timeout(Duration(seconds: 60)),
  );
}
