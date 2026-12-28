import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/downloads.dart' as downloads;
import 'package:wnacg/backend/mirror_discovery.dart';
import 'package:wnacg/backend/mirror_probe.dart';
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/configs/login_state.dart' as login_state;
import 'package:wnacg/configs/themes.dart';
import 'package:wnacg/screens/components/content_error.dart';
import 'package:wnacg/screens/components/error_types.dart';
import 'package:wnacg/screens/components/mirror_picker_sheet.dart';
import 'package:wnacg/screens/favourite_screen.dart';
import 'package:wnacg/screens/home_screen.dart';

class _RejectNetworkOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw const SocketException('Offline test must not access real network');
  }
}

class _CountingStreamClient extends http.BaseClient {
  _CountingStreamClient(this._handler);

  final Future<http.StreamedResponse> Function(http.BaseRequest request)
      _handler;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    return _handler(request);
  }
}

http.Response _utf8Html(String body, {int statusCode = 200}) {
  return http.Response.bytes(
    utf8.encode(body),
    statusCode,
    headers: const <String, String>{'content-type': 'text/html; charset=utf-8'},
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  HttpOverrides? previousHttpOverrides;
  final tempDirs = <Directory>[];

  Future<void> initTestStorage(WidgetTester tester, String suffix) async {
    final dir = await tester.runAsync(
      () => Directory.systemTemp.createTemp('wnacg_mirror_probe_$suffix'),
    );
    tempDirs.add(dir!);
    await tester.runAsync(() async {
      await initStorage(root: dir.path);
      await host_config.initHost();
      await initTheme();
      await initContentConvert();
    });
  }

  Future<void> pumpUntil(
    WidgetTester tester,
    bool Function() predicate, {
    Duration timeout = const Duration(seconds: 5),
  }) async {
    final sw = Stopwatch()..start();
    while (!predicate()) {
      if (sw.elapsed > timeout) {
        fail('Condition not met within ${timeout.inMilliseconds}ms');
      }
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pump(const Duration(milliseconds: 100));
  }

  setUp(() {
    previousHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = _RejectNetworkOverrides();
    cache.resetImageCacheForTest();
    cache.configureImageCacheForTest(
      httpClientFactory: () =>
          throw const SocketException('Offline image cache in widget test'),
    );
    downloads.resetDownloadManagerConfig();
    login_state.resetLoginStateForTest();
    resetContentConvertForTest();
  });

  tearDown(() async {
    mirrorDiscoveryService = MirrorDiscoveryService();
    mirrorProbeService = MirrorProbeService();
    login_state.resetLoginStateForTest();
    account.resetAccountServiceForTest();
    site.setSiteHttpClient(null);
    site.closeSiteHttpClient();
    cache.resetImageCacheForTest();
    await closeStorage();
    HttpOverrides.global = previousHttpOverrides;
    for (final dir in List<Directory>.from(tempDirs)) {
      if (await dir.exists()) {
        try {
          await dir.delete(recursive: true);
        } catch (_) {}
      }
    }
    tempDirs.clear();
  });

  group('MirrorProbeService', () {
    test('probes candidate origins in parallel without cookies or redirects',
        () async {
      final started = <String>[];
      final gate = Completer<void>();
      final capturedRequests = <http.BaseRequest>[];

      final client = _CountingStreamClient((http.BaseRequest request) async {
        capturedRequests.add(request);
        started.add(request.url.host);
        if (started.length == 2 && !gate.isCompleted) {
          gate.complete();
        }
        await gate.future.timeout(const Duration(seconds: 1));
        return http.StreamedResponse(
          const Stream<List<int>>.empty(),
          200,
        );
      });

      final service = MirrorProbeService(
        clientFactory: () => client,
        timeout: const Duration(seconds: 2),
      );

      final results = await service.probeAll(const <String>[
        'https://www.wnacg.buzz',
        'https://www.wnacg.site',
      ]);

      expect(results, hasLength(2));
      expect(results.every((r) => r.reachable), isTrue);
      expect(results.every((r) => r.latencyMs != null), isTrue);
      expect(started, hasLength(2));
      expect(capturedRequests, hasLength(2));
      for (final req in capturedRequests) {
        expect(req.method, 'HEAD');
        expect(req.followRedirects, isFalse);
        expect(
          req.headers.keys.map((k) => k.toLowerCase()),
          isNot(contains('cookie')),
        );
        expect(
          req.headers.keys.map((k) => k.toLowerCase()),
          isNot(contains('authorization')),
        );
      }
    });

    test('falls back from HEAD 405 to cookieless GET and cancels body stream',
        () async {
      final methods = <String>[];
      var streamCancelled = false;

      final client = _CountingStreamClient((http.BaseRequest request) async {
        methods.add(request.method);
        expect(request.followRedirects, isFalse);
        expect(
          request.headers.keys.map((k) => k.toLowerCase()),
          isNot(contains('cookie')),
        );
        if (request.method == 'HEAD') {
          return http.StreamedResponse(const Stream<List<int>>.empty(), 405);
        }
        final controller = StreamController<List<int>>(
          onCancel: () {
            streamCancelled = true;
          },
        );
        return http.StreamedResponse(controller.stream, 200);
      });

      final service = MirrorProbeService(
        clientFactory: () => client,
        timeout: const Duration(seconds: 2),
      );

      final result = await service.probeOrigin('https://www.wnacg.buzz');
      expect(result.reachable, isTrue);
      expect(result.statusCode, 200);
      expect(methods, equals(<String>['HEAD', 'GET']));
      expect(streamCancelled, isTrue);
    });

    test('distinguishes same-origin vs cross-origin redirects', () async {
      final client = _CountingStreamClient((http.BaseRequest request) async {
        if (request.url.host == 'same.example') {
          return http.StreamedResponse(
            const Stream<List<int>>.empty(),
            302,
            headers: const <String, String>{'location': '/albums.html'},
          );
        }
        return http.StreamedResponse(
          const Stream<List<int>>.empty(),
          302,
          headers: const <String, String>{
            'location': 'https://evil-redirect.example/login',
          },
        );
      });

      final service = MirrorProbeService(clientFactory: () => client);

      final sameOrigin = await service.probeOrigin('https://same.example');
      expect(sameOrigin.reachable, isTrue);
      expect(sameOrigin.statusLabel, startsWith('可用'));

      final crossOrigin = await service.probeOrigin('https://other.example');
      expect(crossOrigin.reachable, isFalse);
      expect(
        crossOrigin.failureReason,
        MirrorProbeFailureReason.crossOriginRedirect,
      );
      expect(crossOrigin.statusLabel, '发生跨站跳转');
      expect(crossOrigin.statusLabel, isNot(contains('evil-redirect.example')));
    });

    test('enforces timeout and sanitizes failure labels', () async {
      final neverCompletes = Completer<http.StreamedResponse>();
      final client = _CountingStreamClient((http.BaseRequest request) async {
        if (request.url.host == 'slow.example') {
          return neverCompletes.future;
        }
        if (request.url.host == 'tls.example') {
          throw const HandshakeException(
            'CERTIFICATE_VERIFY_FAILED: secret.internal.local',
          );
        }
        if (request.url.host == 'err503.example') {
          return http.StreamedResponse(const Stream<List<int>>.empty(), 503);
        }
        throw const SocketException(
          "Failed host lookup: 'secret-host.internal'",
        );
      });

      final service = MirrorProbeService(
        clientFactory: () => client,
        timeout: const Duration(milliseconds: 60),
      );

      final slow = await service.probeOrigin('https://slow.example');
      expect(slow.reachable, isFalse);
      expect(slow.failureReason, MirrorProbeFailureReason.timeout);
      expect(slow.statusLabel, '连接超时');

      final tls = await service.probeOrigin('https://tls.example');
      expect(tls.reachable, isFalse);
      expect(tls.failureReason, MirrorProbeFailureReason.tlsError);
      expect(tls.statusLabel, '证书校验失败');
      expect(tls.statusLabel, isNot(contains('secret.internal.local')));

      final http503 = await service.probeOrigin('https://err503.example');
      expect(http503.reachable, isFalse);
      expect(http503.failureReason, MirrorProbeFailureReason.httpError);
      expect(http503.statusLabel, '服务异常 (503)');

      final netErr = await service.probeOrigin('https://down.example');
      expect(netErr.reachable, isFalse);
      expect(netErr.failureReason, MirrorProbeFailureReason.networkError);
      expect(netErr.statusLabel, '无法连接');
      expect(netErr.statusLabel, isNot(contains('secret-host.internal')));
    });

    test('rejects invalid origins via normalizeValidHttpsHost with zero network',
        () async {
      var requests = 0;
      final client = _CountingStreamClient((_) async {
        requests++;
        return http.StreamedResponse(const Stream<List<int>>.empty(), 200);
      });
      final service = MirrorProbeService(clientFactory: () => client);

      for (final bad in const <String>[
        'http://www.wnacg.buzz',
        'https://www.wnacg.buzz:8443',
        'https://127.0.0.1',
        'https://localhost',
        'https://www.wnacg.buzz/path',
        '',
      ]) {
        final result = await service.probeOrigin(bad);
        expect(result.reachable, isFalse);
        expect(result.failureReason, MirrorProbeFailureReason.invalidOrigin);
        expect(result.statusLabel, '地址无效');
      }
      expect(requests, 0);
    });

    test('initHost cold startup performs zero network calls', () async {
      final dir = await Directory.systemTemp.createTemp('wnacg_init_host_cold');
      tempDirs.add(dir);
      await initStorage(root: dir.path);
      // HttpOverrides.global is _RejectNetworkOverrides, so any real HTTP call
      // would throw SocketException.
      await host_config.initHost();
      expect(host_config.host, host_config.defaultSiteHost);
    });
  });

  group('Unified MirrorPickerSheet', () {
    test('buildMirrorCandidates includes presets, discovered, and active custom',
        () {
      final candidates = buildMirrorCandidates(
        discoveredMirrors: const <String>[
          'https://www.wnacg.buzz',
          'https://mirror-a.example',
          'http://invalid.example',
        ],
        activeHost: 'https://my-custom.example:443',
      );
      expect(
        candidates.map((c) => c.origin).toList(),
        equals(<String>[
          ...host_config.presetHostMap.keys,
          'https://mirror-a.example',
          'https://my-custom.example',
        ]),
      );
      expect(candidates.last.source, MirrorCandidateSource.custom);
      expect(candidates.last.label, '自定义 (my-custom.example)');
    });

    testWidgets(
      'probes in parallel on demand, shows latency/errors, and selects fastest mirror',
      (WidgetTester tester) async {
        await initTestStorage(tester, 'sheet_probe');

        final props = <String, String>{
          mirrorCachePropertyKey: jsonEncode(<String, Object>{
            'fetchedAtMs': DateTime.now().millisecondsSinceEpoch,
            'mirrors': const <String>['https://fast-mirror.example'],
          }),
        };
        var discoveryNetworkCalls = 0;
        mirrorDiscoveryService = MirrorDiscoveryService(
          clientFactory: () => MockClient((_) async {
            discoveryNetworkCalls++;
            return _utf8Html('error', statusCode: 503);
          }),
          propertyReader: (k) async => props[k] ?? '',
          propertyWriter: (k, v) async => props[k] = v,
        );

        var probeCalls = 0;
        final fakeClockTimes = <String, List<DateTime>>{
          'www.wnacg.buzz': <DateTime>[
            DateTime(2026, 1, 1, 0, 0, 0, 0),
            DateTime(2026, 1, 1, 0, 0, 0, 260),
          ],
          'www.wnacg.site': <DateTime>[
            DateTime(2026, 1, 1, 0, 0, 0, 0),
            DateTime(2026, 1, 1, 0, 0, 0, 120),
          ],
          'fast-mirror.example': <DateTime>[
            DateTime(2026, 1, 1, 0, 0, 0, 0),
            DateTime(2026, 1, 1, 0, 0, 0, 45),
          ],
        };
        mirrorProbeService = MirrorProbeService(
          clientFactory: () => _CountingStreamClient((request) async {
            probeCalls++;
            if (request.url.host == 'www.wnacg.site') {
              throw const SocketException('unreachable');
            }
            return http.StreamedResponse(const Stream<List<int>>.empty(), 200);
          }),
        );
        // Use a deterministic probe service wrapper for latency verification.
        mirrorProbeService = _DeterministicMirrorProbeService(<String, MirrorProbeResult>{
          'https://www.wnacg.buzz': const MirrorProbeResult(
            origin: 'https://www.wnacg.buzz',
            reachable: true,
            latencyMs: 260,
            statusCode: 200,
          ),
          'https://www.wnacg.site': const MirrorProbeResult(
            origin: 'https://www.wnacg.site',
            reachable: false,
            failureReason: MirrorProbeFailureReason.networkError,
          ),
          'https://fast-mirror.example': const MirrorProbeResult(
            origin: 'https://fast-mirror.example',
            reachable: true,
            latencyMs: 45,
            statusCode: 200,
          ),
        }, onProbe: () => probeCalls++);
        expect(fakeClockTimes, isNotEmpty);

        var hostEvents = 0;
        void onHostChanged() => hostEvents++;
        host_config.hostEvent.addListener(onHostChanged);
        addTearDown(() => host_config.hostEvent.removeListener(onHostChanged));

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => ElevatedButton(
                  onPressed: () => host_config.chooseHost(context),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();

        // Opening the sheet must not trigger automatic network requests.
        expect(probeCalls, 0);
        expect(discoveryNetworkCalls, 0);
        expect(find.byKey(mirrorPickerSheetKey), findsOneWidget);
        expect(find.text('当前'), findsOneWidget);
        expect(find.byKey(mirrorSheetSelectFastestButtonKey), findsNothing);

        // Tap speed test.
        await tester.tap(find.byKey(mirrorSheetProbeButtonKey));
        await tester.pumpAndSettle();

        expect(probeCalls, 3);
        expect(find.text('可用 · 260 ms'), findsOneWidget);
        expect(find.text('无法连接'), findsOneWidget);
        expect(find.text('可用 · 45 ms'), findsOneWidget);
        expect(find.byKey(mirrorSheetSelectFastestButtonKey), findsOneWidget);

        // Select fastest mirror.
        await tester.tap(find.byKey(mirrorSheetSelectFastestButtonKey));
        await pumpUntil(
          tester,
          () => find.byKey(mirrorPickerSheetKey).evaluate().isEmpty,
        );

        expect(find.byKey(mirrorPickerSheetKey), findsNothing);
        expect(host_config.host, 'https://fast-mirror.example');
        expect(hostEvents, 1);
      },
    );

    testWidgets(
      'refresh mirrors action fetches release page on demand and appends results',
      (WidgetTester tester) async {
        await initTestStorage(tester, 'sheet_refresh');

        final props = <String, String>{};
        var refreshCalls = 0;
        mirrorDiscoveryService = MirrorDiscoveryService(
          clientFactory: () => MockClient((_) async {
            refreshCalls++;
            return _utf8Html('''
              <html><body>
                <h2>最新可用网址</h2>
                <a href="https://newly-discovered.example/">新线路</a>
              </body></html>
            ''');
          }),
          propertyReader: (k) async => props[k] ?? '',
          propertyWriter: (k, v) async => props[k] = v,
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => ElevatedButton(
                  onPressed: () => host_config.chooseHost(context),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        expect(refreshCalls, 0);
        expect(find.text('发现 (newly-discovered.example)'), findsNothing);

        await tester.tap(find.byKey(mirrorSheetRefreshButtonKey));
        await pumpUntil(
          tester,
          () => find.text('发现 (newly-discovered.example)').evaluate().isNotEmpty,
        );
        // Drain styled toast animation timers cleanly.
        await tester.pump(const Duration(seconds: 6));

        expect(refreshCalls, 1);
        expect(find.text('发现 (newly-discovered.example)'), findsOneWidget);
        expect(find.byKey(mirrorSheetStatusKey), findsOneWidget);
        expect(find.text('已更新 1 条发现线路'), findsOneWidget);
      },
    );

    testWidgets(
      'refresh failure shows inline error status and chooseHost returns bool for host changes',
      (WidgetTester tester) async {
        await initTestStorage(tester, 'sheet_refresh_fail_and_bool');

        final props = <String, String>{};
        mirrorDiscoveryService = MirrorDiscoveryService(
          clientFactory: () =>
              MockClient((_) async => throw const SocketException('offline')),
          propertyReader: (k) async => props[k] ?? '',
          propertyWriter: (k, v) async => props[k] = v,
        );

        bool? lastResult;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => ElevatedButton(
                  onPressed: () async {
                    lastResult = await host_config.chooseHost(context);
                  },
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        );

        // Refresh fails -> inline error status inside sheet; selecting same host -> false.
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(mirrorSheetRefreshButtonKey));
        await pumpUntil(
          tester,
          () => find.byKey(mirrorSheetStatusKey).evaluate().isNotEmpty,
        );
        expect(find.text('刷新失败，暂无可用缓存'), findsOneWidget);
        await tester.tap(find.byKey(mirrorRowKey(host_config.defaultSiteHost)));
        await pumpUntil(
          tester,
          () => find.byKey(mirrorPickerSheetKey).evaluate().isEmpty,
        );
        expect(lastResult, isFalse);

        // Selecting a different host -> true.
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(mirrorRowKey('https://www.wnacg.site')));
        await pumpUntil(
          tester,
          () => find.byKey(mirrorPickerSheetKey).evaluate().isEmpty,
        );
        expect(lastResult, isTrue);
        expect(host_config.host, 'https://www.wnacg.site');
      },
    );

    testWidgets(
      'manual custom host validates via normalizeValidHttpsHost and applies valid HTTPS origin',
      (WidgetTester tester) async {
        await initTestStorage(tester, 'sheet_custom');

        final props = <String, String>{};
        mirrorDiscoveryService = MirrorDiscoveryService(
          propertyReader: (k) async => props[k] ?? '',
          propertyWriter: (k, v) async => props[k] = v,
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => ElevatedButton(
                  onPressed: () => host_config.chooseHost(context),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();

        // Try invalid host first -> rejected, host unchanged.
        await tester.tap(find.byKey(mirrorSheetCustomHostButtonKey));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextFormField), 'http://bad.example');
        await tester.tap(find.text('确定'));
        await tester.pumpAndSettle();
        await tester.pump(const Duration(seconds: 6));
        expect(host_config.host, host_config.defaultSiteHost);
        expect(find.byKey(mirrorPickerSheetKey), findsOneWidget);

        // Enter valid custom HTTPS host -> accepted & sheet closes.
        await tester.tap(find.byKey(mirrorSheetCustomHostButtonKey));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byType(TextFormField),
          'https://custom-mirror.example:443/',
        );
        await tester.tap(find.text('确定'));
        await pumpUntil(
          tester,
          () => find.byKey(mirrorPickerSheetKey).evaluate().isEmpty,
        );
        expect(host_config.host, 'https://custom-mirror.example');
        expect(find.byKey(mirrorPickerSheetKey), findsNothing);
      },
    );
  });

  group('Inline Switch Mirror on Error Views', () {
    testWidgets(
      'ContentError shows Switch Mirror for network, crossOriginBlocked, and invalidHost only',
      (WidgetTester tester) async {
        var refreshes = 0;
        var switches = 0;

        Future<void> pumpError(
          Object error, {
          bool allowSwitchMirror = true,
        }) async {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: ContentError(
                  error: error,
                  stackTrace: null,
                  allowSwitchMirror: allowSwitchMirror,
                  onRefresh: () async {
                    refreshes++;
                  },
                  onSwitchMirror: (_) async {
                    switches++;
                  },
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
        }

        // 1. Network error -> button shown; tapping button does not fire onRefresh.
        await pumpError(const SocketException('Failed host lookup'));
        expect(find.byKey(contentErrorSwitchMirrorButtonKey), findsOneWidget);
        await tester.tap(find.byKey(contentErrorSwitchMirrorButtonKey));
        await tester.pump();
        expect(switches, 1);
        expect(refreshes, 0);

        // 2. AccountErrorKind.crossOriginBlocked -> button shown.
        await pumpError(
          const account.AccountException(
            account.AccountErrorKind.crossOriginBlocked,
            'CROSS_ORIGIN',
          ),
        );
        expect(find.byKey(contentErrorSwitchMirrorButtonKey), findsOneWidget);

        // 3. AccountErrorKind.invalidHost -> button shown.
        await pumpError(
          const account.AccountException(
            account.AccountErrorKind.invalidHost,
            'INVALID_HOST',
          ),
        );
        expect(find.byKey(contentErrorSwitchMirrorButtonKey), findsOneWidget);

        // 4. Local-only / non-mirror errors -> button hidden.
        for (final localError in <Object>[
          Exception('permission denied'),
          const account.AccountStorageException(),
          StateError('local parse error'),
          const account.AccountException(
            account.AccountErrorKind.noLogin,
            'NO_LOGIN',
          ),
        ]) {
          await pumpError(localError);
          expect(
            find.byKey(contentErrorSwitchMirrorButtonKey),
            findsNothing,
            reason: 'Must hide Switch Mirror for $localError',
          );
        }

        // 5. allowSwitchMirror: false (used by downloads/exports) -> always hidden.
        await pumpError(
          const SocketException('connection timed out'),
          allowSwitchMirror: false,
        );
        expect(find.byKey(contentErrorSwitchMirrorButtonKey), findsNothing);
      },
    );

    testWidgets(
      'ContentError respects refreshOnHostChange after inline mirror switch',
      (WidgetTester tester) async {
        await initTestStorage(tester, 'content_error_refresh_on_host_change');

        Future<void> pumpWithFlag(
          bool refreshOnHostChange,
          VoidCallback onRefreshed,
        ) async {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: ContentError(
                  error: const SocketException('Failed host lookup'),
                  stackTrace: null,
                  refreshOnHostChange: refreshOnHostChange,
                  onRefresh: () async {
                    onRefreshed();
                  },
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
        }

        // refreshOnHostChange: false -> does not call onRefresh when host changes.
        var refreshes = 0;
        await pumpWithFlag(false, () => refreshes++);
        await tester.tap(find.byKey(contentErrorSwitchMirrorButtonKey));
        await pumpUntil(
          tester,
          () => find.byKey(mirrorPickerSheetKey).evaluate().isNotEmpty,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(mirrorRowKey('https://www.wnacg.site')));
        await pumpUntil(
          tester,
          () => find.byKey(mirrorPickerSheetKey).evaluate().isEmpty,
        );
        await tester.pumpAndSettle();
        expect(host_config.host, 'https://www.wnacg.site');
        expect(refreshes, 0);

        // refreshOnHostChange: true -> calls onRefresh once when host changes.
        await pumpWithFlag(true, () => refreshes++);
        await tester.tap(find.byKey(contentErrorSwitchMirrorButtonKey));
        await pumpUntil(
          tester,
          () => find.byKey(mirrorPickerSheetKey).evaluate().isNotEmpty,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(mirrorRowKey('https://www.wnacg.buzz')));
        await pumpUntil(
          tester,
          () => find.byKey(mirrorPickerSheetKey).evaluate().isEmpty,
        );
        await tester.pumpAndSettle();
        expect(host_config.host, 'https://www.wnacg.buzz');
        expect(refreshes, 1);
      },
    );

    testWidgets(
      'ContentError with Switch Mirror button fits narrow/large-font screens without overflow',
      (WidgetTester tester) async {
        final errors = <FlutterErrorDetails>[];
        final previousOnError = FlutterError.onError;
        FlutterError.onError = errors.add;
        addTearDown(() => FlutterError.onError = previousOnError);
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.binding.setSurfaceSize(const Size(320, 240));
        await tester.pumpWidget(
          MaterialApp(
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: const TextScaler.linear(2.0)),
              child: child!,
            ),
            home: Scaffold(
              body: ContentError(
                error: const SocketException('Failed host lookup'),
                stackTrace: null,
                onRefresh: () async {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(errors, isEmpty);
        expect(find.byKey(contentErrorSwitchMirrorButtonKey), findsOneWidget);
      },
    );

    testWidgets(
      'HomeScreen error view shows Switch Mirror and reloads after switching host',
      (WidgetTester tester) async {
        await initTestStorage(tester, 'home_switch');

        final requestedHosts = <String>[];
        site.setSiteHttpClient(
          MockClient((http.Request request) async {
            requestedHosts.add(request.url.origin);
            if (request.url.origin == 'https://www.wnacg.buzz') {
              throw const SocketException('blocked mirror');
            }
            return _utf8Html('''
              <html><body>
                <div class="title_sort">
                  <div class="title_h2">最新更新</div>
                  <div class="r"><a href="/albums.html">更多&gt;&gt;</a></div>
                </div>
                <div class="bodywrap">
                  <div class="grid">
                    <div class="gallary_wrap">
                      <ul class="cc">
                        <li class="li gallary_item">
                          <div class="pic_box">
                            <a href="/photos-index-aid-123.html" title="测试漫画">
                              <img alt="测试漫画" src="//t4.wnimg2.cfd/data/t/4131/1/cover_123.webp" />
                            </a>
                          </div>
                          <div class="info">
                            <div class="title"><a href="/photos-index-aid-123.html">测试漫画</a></div>
                            <div class="info_col">2026-12-13, 20張圖片</div>
                          </div>
                        </li>
                      </ul>
                    </div>
                  </div>
                </div>
              </body></html>
            ''');
          }),
        );

        await tester.pumpWidget(const MaterialApp(home: HomeScreen()));
        await tester.pumpAndSettle();

        expect(find.byKey(homeRetryAreaKey), findsOneWidget);
        expect(find.byKey(homeSwitchMirrorButtonKey), findsOneWidget);
        expect(requestedHosts, contains('https://www.wnacg.buzz'));

        // Tap Switch Mirror and select ACGSITE.
        await tester.tap(find.byKey(homeSwitchMirrorButtonKey));
        await pumpUntil(
          tester,
          () => find.byKey(mirrorPickerSheetKey).evaluate().isNotEmpty,
        );
        await tester.pumpAndSettle();
        expect(find.byKey(mirrorPickerSheetKey), findsOneWidget);

        await tester.tap(find.byKey(mirrorRowKey('https://www.wnacg.site')));
        await pumpUntil(
          tester,
          () =>
              find.byKey(mirrorPickerSheetKey).evaluate().isEmpty &&
              find.byKey(homeRetryAreaKey).evaluate().isEmpty,
        );

        expect(host_config.host, 'https://www.wnacg.site');
        expect(requestedHosts, contains('https://www.wnacg.site'));
        expect(find.byKey(homeRetryAreaKey), findsNothing);
      },
    );

    testWidgets(
      'HomeScreen hides Switch Mirror button for non-network parse errors',
      (WidgetTester tester) async {
        await initTestStorage(tester, 'home_non_network');

        site.setSiteHttpClient(
          MockClient((http.Request request) async {
            return _utf8Html('<html><body>unexpected markup</body></html>');
          }),
        );

        await tester.pumpWidget(const MaterialApp(home: HomeScreen()));
        await tester.pumpAndSettle();

        expect(find.byKey(homeRetryAreaKey), findsOneWidget);
        expect(find.byKey(homeSwitchMirrorButtonKey), findsNothing);
      },
    );

    testWidgets(
      'FavouriteScreen shows Switch Mirror on crossOriginBlocked/networkError and re-verifies login',
      (WidgetTester tester) async {
        await initTestStorage(tester, 'fav_switch');

        final checkedOrigins = <String>[];
        login_state.resetLoginStateForTest(
          loginUserLoader: () async {
            checkedOrigins.add(host_config.host);
            if (host_config.host == 'https://www.wnacg.buzz') {
              throw const account.AccountException(
                account.AccountErrorKind.crossOriginBlocked,
                'CROSS_ORIGIN',
                stage: account.AccountFailureStage.crossOriginBlocked,
              );
            }
            throw const account.AccountException(
              account.AccountErrorKind.noLogin,
              'NO_LOGIN',
            );
          },
        );

        await tester.runAsync(() => login_state.initLogin());
        expect(login_state.loginState, login_state.LoginState.fail);
        expect(
          login_state.lastLoginFailureStage,
          account.AccountFailureStage.crossOriginBlocked,
        );

        await tester.pumpWidget(const MaterialApp(home: FavouriteScreen()));
        await tester.pumpAndSettle();

        expect(find.byKey(favouriteSwitchMirrorButtonKey), findsOneWidget);

        // Switch mirror via inline button -> triggers hostEvent + reloadLogin.
        await tester.tap(find.byKey(favouriteSwitchMirrorButtonKey));
        await pumpUntil(
          tester,
          () => find.byKey(mirrorRowKey('https://www.wnacg.site')).evaluate().isNotEmpty,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(mirrorRowKey('https://www.wnacg.site')));
        await pumpUntil(
          tester,
          () =>
              find.byKey(mirrorPickerSheetKey).evaluate().isEmpty &&
              login_state.loginState == login_state.LoginState.noLogin &&
              !hasPendingStorageWriteForTest,
        );
        await tester.pumpAndSettle();

        expect(host_config.host, 'https://www.wnacg.site');
        expect(
          checkedOrigins,
          equals(<String>[
            'https://www.wnacg.buzz',
            'https://www.wnacg.site',
          ]),
        );
        expect(login_state.loginState, login_state.LoginState.noLogin);
        expect(find.byKey(favouriteSwitchMirrorButtonKey), findsNothing);

        // Verify hidden on non-mirror failure stage (e.g. challengeOrBlocked).
        login_state.resetLoginStateForTest(
          loginUserLoader: () async {
            throw const account.AccountException(
              account.AccountErrorKind.invalidResponse,
              'CHALLENGE',
              stage: account.AccountFailureStage.challengeOrBlocked,
            );
          },
        );
        await tester.runAsync(() => login_state.initLogin());
        await tester.pumpAndSettle();
        expect(login_state.loginState, login_state.LoginState.fail);
        expect(find.byKey(favouriteSwitchMirrorButtonKey), findsNothing);

        // Verify shown on networkError failure stage.
        login_state.resetLoginStateForTest(
          loginUserLoader: () async {
            throw const account.AccountException(
              account.AccountErrorKind.network,
              'NETWORK',
              stage: account.AccountFailureStage.networkError,
            );
          },
        );
        await tester.runAsync(() => login_state.initLogin());
        await tester.pumpAndSettle();
        expect(login_state.loginState, login_state.LoginState.fail);
        expect(find.byKey(favouriteSwitchMirrorButtonKey), findsOneWidget);
      },
    );
  });

  group('HTTP 429 and 5xx Error Classification', () {
    test(
      'errorType, firstLoadFailureCopy, isMirrorSwitchableError, isChallengeOrBlockError, and isDohRecoverableError classify 429 and 500/502/504',
      () {
        const http429 = site.SiteHttpException(
          'Too Many Requests secret_cookie=abc123',
          statusCode: 429,
        );
        const http500 = site.SiteHttpException(
          'Internal Server Error secret_cookie=abc123',
          statusCode: 500,
        );
        const http502 = site.SiteHttpException(
          'Bad Gateway secret_cookie=abc123',
          statusCode: 502,
        );
        const http504 = site.SiteHttpException(
          'Gateway Timeout secret_cookie=abc123',
          statusCode: 504,
        );
        const http404 = site.SiteHttpException('Not Found', statusCode: 404);

        expect(errorType('$http429'), errorTypeRateLimit);
        expect(errorType('$http500'), errorTypeServer);
        expect(errorType('$http502'), errorTypeServer);
        expect(errorType('$http504'), errorTypeServer);
        expect(errorType('$http404'), isEmpty);

        // Typed and stringified HTTP 429.
        for (final err in <Object>[http429, '$http429']) {
          final copy = firstLoadFailureCopy(err);
          expect(copy, isNotNull);
          expect(copy!.isNetwork, isFalse);
          expect(copy.message, '请求过于频繁，请稍后重试、完成验证或切换分流');
          expect(copy.message, isNot(contains('secret_cookie')));
          expect(isMirrorSwitchableError(err), isTrue);
          expect(isChallengeOrBlockError(err), isTrue);
          expect(isDohRecoverableError(err), isFalse);
        }

        // Typed and stringified HTTP 500, 502, 504.
        for (final err in <Object>[
          http500,
          '$http500',
          http502,
          '$http502',
          http504,
          '$http504',
        ]) {
          final copy = firstLoadFailureCopy(err);
          expect(copy, isNotNull, reason: 'Expected copy for $err');
          expect(copy!.isNetwork, isFalse);
          expect(copy.message, '当前分流服务器异常，请稍后重试或切换分流');
          expect(copy.message, isNot(contains('secret_cookie')));
          expect(isMirrorSwitchableError(err), isTrue);
          expect(isChallengeOrBlockError(err), isFalse);
          expect(isDohRecoverableError(err), isFalse);
        }

        // HTTP 404 remains unclassified and non-recoverable.
        expect(firstLoadFailureCopy(http404), isNull);
        expect(isMirrorSwitchableError(http404), isFalse);
        expect(isChallengeOrBlockError(http404), isFalse);
        expect(isDohRecoverableError(http404), isFalse);

        // Network errors remain DoH-recoverable.
        expect(
          isDohRecoverableError(const SocketException('Failed host lookup')),
          isTrue,
        );
      },
    );

    testWidgets(
      'ContentError renders targeted copy, icons, and recovery buttons for HTTP 429 and 500/502/504',
      (WidgetTester tester) async {
        Future<void> pumpError(
          Object error, {
          String operatingSystem = 'android',
        }) async {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: ContentError(
                  error: error,
                  stackTrace: null,
                  operatingSystemOverride: operatingSystem,
                  onRefresh: () async {},
                  onSwitchMirror: (_) async {},
                  onVerifyChallenge: (_) async => false,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
        }

        // HTTP 429 on WebView-supported platform -> verify + switch mirror, no DoH.
        const http429 = site.SiteHttpException(
          'Too Many Requests',
          statusCode: 429,
        );
        await pumpError(http429, operatingSystem: 'android');
        expect(find.byIcon(Icons.gpp_maybe_outlined), findsOneWidget);
        expect(find.text('请求过于频繁，请稍后重试、完成验证或切换分流'), findsOneWidget);
        expect(find.byKey(contentErrorVerifyWebViewButtonKey), findsOneWidget);
        expect(find.byKey(contentErrorSwitchMirrorButtonKey), findsOneWidget);
        expect(find.byKey(contentErrorDohButtonKey), findsNothing);

        // HTTP 429 on unsupported WebView platform -> switch mirror only.
        await pumpError(http429, operatingSystem: 'linux');
        expect(find.text('请求过于频繁，请稍后重试、完成验证或切换分流'), findsOneWidget);
        expect(find.byKey(contentErrorVerifyWebViewButtonKey), findsNothing);
        expect(find.byKey(contentErrorSwitchMirrorButtonKey), findsOneWidget);
        expect(find.byKey(contentErrorDohButtonKey), findsNothing);

        // HTTP 500, 502, 504 -> server copy, cloud_off icon, switch mirror only.
        for (final code in const <int>[500, 502, 504]) {
          await pumpError(
            site.SiteHttpException('Server error $code', statusCode: code),
            operatingSystem: 'android',
          );
          expect(
            find.byIcon(Icons.cloud_off_rounded),
            findsOneWidget,
            reason: 'Expected server icon for HTTP $code',
          );
          expect(
            find.text('当前分流服务器异常，请稍后重试或切换分流'),
            findsOneWidget,
            reason: 'Expected server copy for HTTP $code',
          );
          expect(
            find.byKey(contentErrorSwitchMirrorButtonKey),
            findsOneWidget,
            reason: 'Expected switch mirror button for HTTP $code',
          );
          expect(
            find.byKey(contentErrorVerifyWebViewButtonKey),
            findsNothing,
            reason: 'Must hide verify button for HTTP $code',
          );
          expect(
            find.byKey(contentErrorDohButtonKey),
            findsNothing,
            reason: 'Must hide DoH button for HTTP $code',
          );
        }
      },
    );
  });
}

class _DeterministicMirrorProbeService extends MirrorProbeService {
  _DeterministicMirrorProbeService(
    this._results, {
    required this.onProbe,
  }) : super(
          clientFactory: () => MockClient((_) async => http.Response('', 200)),
        );

  final Map<String, MirrorProbeResult> _results;
  final VoidCallback onProbe;

  @override
  Future<MirrorProbeResult> probeOrigin(
    String rawOrigin, {
    http.Client? client,
  }) async {
    onProbe();
    return _results[rawOrigin] ??
        MirrorProbeResult(
          origin: rawOrigin,
          reachable: false,
          failureReason: MirrorProbeFailureReason.networkError,
        );
  }
}
