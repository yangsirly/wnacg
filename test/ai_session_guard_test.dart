// Offline synthetic regression tests for AI write-freshness guards.
// No real AI, HTTP, accounts, or credentials.
import 'dart:async';
import 'dart:convert' show jsonEncode, utf8;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/backend/ai.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/configs/login_state.dart' as login_state;
import 'package:wnacg/screens/components/ai_reader.dart';

const String _mirrorA = 'https://mirror-a.example';
const String _mirrorB = 'https://mirror-b.example';

const String _sameNameUserHtml = '''
<html><body>
<div class="user_name">SameUser</div>
<a href="/users-users_fav.html">我的收藏</a>
<a href="/users-logout.html">退出</a>
</body></html>''';

class _SyntheticSessionStore implements account.SessionStore {
  final Map<String, String> entries = <String, String>{};
  int readCount = 0;
  Future<void> Function(String origin)? onBeforeRead;

  @override
  Future<String?> readCookie(String origin) async {
    final canonical = account.normalizeHttpsOrigin(origin);
    readCount++;
    await onBeforeRead?.call(canonical);
    return entries[canonical];
  }

  @override
  Future<void> writeCookie(String origin, String cookieHeader) async {
    entries[account.normalizeHttpsOrigin(origin)] = account
        .sanitizeCookieHeader(cookieHeader);
  }

  @override
  Future<void> deleteCookie(String origin) async {
    entries.remove(account.normalizeHttpsOrigin(origin));
  }
}

http.Response _htmlResp(String body, [int status = 200, String? location]) {
  return http.Response.bytes(
    utf8.encode(body),
    status,
    headers: location == null
        ? const <String, String>{}
        : {'location': location},
  );
}

http.Response _jsonResp(
  Object payload, {
  int status = 200,
  Map<String, String> headers = const <String, String>{},
}) {
  return http.Response.bytes(
    utf8.encode(jsonEncode(payload)),
    status,
    headers: <String, String>{
      'content-type': 'application/json; charset=utf-8',
      ...headers,
    },
  );
}

account.AccountService _configureSyntheticAccount(
  _SyntheticSessionStore store,
) {
  final service = account.AccountService(
    store: store,
    client: MockClient((http.Request request) async {
      if (request.url.path == '/users-login.html') {
        return _htmlResp('', 302, '/users.html');
      }
      if (request.url.path == '/users.html') {
        return _htmlResp(_sameNameUserHtml);
      }
      return _htmlResp('not found', 404);
    }),
  );
  account.configureAccountServiceForTest(service);
  return service;
}

class _BridgedAiClient implements AiSessionAwareReaderClient {
  final AiApi _api;
  final Future<void> Function(AiKind kind)? beforeStatus;
  final List<account.AccountSessionToken?> seenTokens =
      <account.AccountSessionToken?>[];

  _BridgedAiClient(this._api, {this.beforeStatus});

  @override
  Future<Map<String, dynamic>> status(AiKind kind) async {
    await beforeStatus?.call(kind);
    return _api.status(kind);
  }

  @override
  Future<Map<String, dynamic>> request(
    AiKind kind, {
    String? style = 'default',
    bool pool = false,
  }) => _api.request(kind, style: style, pool: pool);

  @override
  Future<Map<String, dynamic>> requestForSession(
    AiKind kind, {
    String? style = 'default',
    bool pool = false,
    account.AccountSessionToken? expectedSession,
  }) {
    seenTokens.add(expectedSession);
    return _api.request(
      kind,
      style: style,
      pool: pool,
      expectedSession: expectedSession,
    );
  }

  @override
  Future<Map<String, dynamic>> result(AiKind kind) => _api.result(kind);

  @override
  void close() => _api.close();
}

void main() {
  setUp(() {
    host_config.host = _mirrorA;
  });

  tearDown(() {
    login_state.resetLoginStateForTest();
    account.resetAccountServiceForTest();
    host_config.host = host_config.defaultSiteHost;
  });

  group('AiApi write session freshness', () {
    test(
      'rejects stale token after relogin/logout with zero HTTP or cookie read and zero credential leaks',
      () async {
        final store = _SyntheticSessionStore();
        _configureSyntheticAccount(store);
        await account.setCookies(host: _mirrorA, cookie: 'sid=SYNTH_OLD_111');
        final oldToken = account.currentSessionToken(host: _mirrorA);

        var httpCalls = 0;
        final logs = <String>[];
        final api = AiApi(
          host: _mirrorA,
          aid: 9001,
          sessionStore: store,
          log: logs.add,
          client: MockClient((http.Request request) async {
            httpCalls++;
            return _jsonResp(<String, dynamic>{'ok': true, 'state': 'queued'});
          }),
        );
        addTearDown(api.close);

        // Same-cookie relogin invalidates oldToken.
        await account.setCookies(host: _mirrorA, cookie: 'sid=SYNTH_OLD_111');
        final readsBefore = store.readCount;

        final trRes = await api.request(
          AiKind.translation,
          expectedSession: oldToken,
        );
        final poolRes = await api.request(
          AiKind.color,
          style: null,
          pool: true,
          expectedSession: oldToken,
        );

        expect(trRes, const <String, dynamic>{
          'ok': false,
          'state': 'login',
          'err': 'NO_LOGIN',
        });
        expect(poolRes, const <String, dynamic>{
          'ok': false,
          'state': 'login',
          'err': 'NO_LOGIN',
        });
        expect(httpCalls, 0);
        expect(store.readCount, readsBefore);

        // Logout also invalidates the newer token.
        final secondToken = account.currentSessionToken(host: _mirrorA);
        await account.clearSession(host: _mirrorA);
        final afterLogout = await api.request(
          AiKind.color,
          expectedSession: secondToken,
        );
        expect(afterLogout['state'], 'login');
        expect(afterLogout['err'], 'NO_LOGIN');
        expect(httpCalls, 0);

        final combinedLogs = logs.join('\n');
        expect(combinedLogs, contains('blocked=session_changed'));
        expect(combinedLogs, isNot(contains('SYNTH_OLD_111')));
        expect(combinedLogs, isNot(contains('SameUser')));
        expect(combinedLogs, isNot(contains('https://')));
      },
    );

    test(
      'rejects token bound to another origin with zero HTTP or cookie read',
      () async {
        final store = _SyntheticSessionStore();
        _configureSyntheticAccount(store);
        await account.setCookies(host: _mirrorA, cookie: 'sid=SYNTH_A');
        await account.setCookies(host: _mirrorB, cookie: 'sid=SYNTH_B');
        final mirrorBToken = account.currentSessionToken(host: _mirrorB);

        var httpCalls = 0;
        final apiA = AiApi(
          host: _mirrorA,
          aid: 9002,
          sessionStore: store,
          client: MockClient((http.Request request) async {
            httpCalls++;
            return _jsonResp(<String, dynamic>{'ok': true, 'state': 'queued'});
          }),
        );
        addTearDown(apiA.close);

        final readsBefore = store.readCount;
        final res = await apiA.request(
          AiKind.color,
          pool: true,
          expectedSession: mirrorBToken,
        );
        expect(res, const <String, dynamic>{
          'ok': false,
          'state': 'login',
          'err': 'NO_LOGIN',
        });
        expect(httpCalls, 0);
        expect(store.readCount, readsBefore);
      },
    );

    test(
      'blocks write when session changes mid cookie-read (with or without expectedSession)',
      () async {
        final store = _SyntheticSessionStore();
        _configureSyntheticAccount(store);
        await account.setCookies(host: _mirrorA, cookie: 'sid=SYNTH_USER_A');
        final tokenA = account.currentSessionToken(host: _mirrorA);

        var httpCalls = 0;
        final api = AiApi(
          host: _mirrorA,
          aid: 9003,
          sessionStore: store,
          client: MockClient((http.Request request) async {
            httpCalls++;
            return _jsonResp(<String, dynamic>{'ok': true, 'state': 'queued'});
          }),
        );
        addTearDown(api.close);

        // 1) Explicit expectedSession invalidated while readCookie is in flight.
        final gate1 = Completer<void>();
        final readStarted1 = Completer<void>();
        store.onBeforeRead = (_) async {
          if (!readStarted1.isCompleted) readStarted1.complete();
          await gate1.future;
        };

        final req1 = api.request(
          AiKind.color,
          pool: true,
          expectedSession: tokenA,
        );
        await readStarted1.future;
        await account.setCookies(host: _mirrorA, cookie: 'sid=SYNTH_USER_B');
        gate1.complete();

        expect(await req1, const <String, dynamic>{
          'ok': false,
          'state': 'login',
          'err': 'NO_LOGIN',
        });
        expect(httpCalls, 0);

        // 2) Implicit pinned session (expectedSession omitted) invalidated mid-read.
        final gate2 = Completer<void>();
        final readStarted2 = Completer<void>();
        store.onBeforeRead = (_) async {
          if (!readStarted2.isCompleted) readStarted2.complete();
          await gate2.future;
        };

        final req2 = api.request(AiKind.translation);
        await readStarted2.future;
        await account.setCookies(host: _mirrorA, cookie: 'sid=SYNTH_USER_C');
        gate2.complete();

        expect(await req2, const <String, dynamic>{
          'ok': false,
          'state': 'login',
          'err': 'NO_LOGIN',
        });
        expect(httpCalls, 0);
      },
    );

    test(
      'preserves read-only existing results and host/CDN restrictions after session change',
      () async {
        final store = _SyntheticSessionStore();
        _configureSyntheticAccount(store);
        await account.setCookies(host: _mirrorA, cookie: 'sid=SYNTH_USER_A');
        await account.clearSession(host: _mirrorA);

        final api = AiApi(
          host: _mirrorA,
          aid: 9004,
          sessionStore: store,
          client: MockClient((http.Request request) async {
            final act = request.url.queryParameters['act'];
            if (act == 'mtr_status') {
              return _jsonResp(<String, dynamic>{
                'ok': 1,
                'state': 'done',
                'pages': 1,
              });
            }
            if (act == 'mtr_result') {
              return _jsonResp(<String, dynamic>{
                'ok': 1,
                'pages': <String, dynamic>{
                  'data/9004/01.jpg': <Map<String, dynamic>>[
                    <String, dynamic>{
                      'x': 0.1,
                      'y': 0.1,
                      'w': 0.2,
                      'h': 0.1,
                      'zs': '译文',
                    },
                  ],
                },
              });
            }
            if (act == 'mcolor_status') {
              return _jsonResp(
                <String, dynamic>{},
                status: 302,
                headers: const <String, String>{
                  'location': 'https://evil-cdn.example/index.php',
                },
              );
            }
            return _jsonResp(<String, dynamic>{'ok': false}, status: 404);
          }),
        );
        addTearDown(api.close);

        final st = await api.status(AiKind.translation);
        final res = await api.result(AiKind.translation);
        expect(st['state'], 'done');
        expect(
          (res['pages'] as Map<String, dynamic>)['data/9004/01.jpg'],
          isNotEmpty,
        );

        await expectLater(
          api.status(AiKind.color),
          throwsA(
            isA<AiApiException>().having(
              (AiApiException e) => e.kind,
              'kind',
              AiErrorKind.crossOriginBlocked,
            ),
          ),
        );

        final allowedCdn = validateAiColorImageUrl(
          'https://img4.wnimg2.cfd/data/color/9004/01.webp',
          siteHost: _mirrorA,
        );
        final newPublicCdn = validateAiColorImageUrl(
          'https://untrusted.example/data/color/9004/01.webp?sig=SIGNED_VALUE',
          siteHost: _mirrorA,
        );
        final blockedLocal = validateAiColorImageUrl(
          'https://127.0.0.1/data/color/9004/01.webp',
          siteHost: _mirrorA,
        );
        expect(allowedCdn.allowed, isTrue);
        expect(newPublicCdn.allowed, isTrue);
        expect(newPublicCdn.normalizedUrl, contains('sig=SIGNED_VALUE'));
        expect(blockedLocal.allowed, isFalse);
        expect(
          blockedLocal.blockReason,
          AiColorImageBlockReason.invalidOrNonHttpsUrl,
        );
      },
    );
  });

  group('AI panel confirmation-to-submit freshness', () {
    Future<void> signInSynthetic(
      _SyntheticSessionStore store,
      String cookie, {
      String origin = _mirrorA,
    }) async {
      await account.setCookies(host: origin, cookie: cookie);
      login_state.resetLoginStateForTest(
        loginUserLoader: () => account.loginUser(host: host_config.host),
      );
      await login_state.reloadLogin();
      expect(login_state.loginState, login_state.LoginState.success);
    }

    testWidgets(
      'blocks paid AI generation POST when cookie changes without loginEvent, on same-name relogin, or on host switch',
      (WidgetTester tester) async {
        final store = _SyntheticSessionStore();
        _configureSyntheticAccount(store);
        await signInSynthetic(store, 'sid=SYNTH_USER_A');

        final postRequests = <http.Request>[];

        await tester.pumpWidget(
          MaterialApp(
            home: AiReaderScope(
              aid: 9101,
              pollInterval: const Duration(milliseconds: 50),
              clientFactory: (int aid) => _BridgedAiClient(
                AiApi(
                  host: host_config.host,
                  aid: aid,
                  sessionStore: store,
                  client: MockClient((http.Request request) async {
                    final act = request.url.queryParameters['act'];
                    if (request.method == 'POST') {
                      postRequests.add(request);
                      return _jsonResp(<String, dynamic>{
                        'ok': 1,
                        'state': 'queued',
                        'pages': 12,
                        'quota': 40,
                      });
                    }
                    if (act == 'mtr_status') {
                      return _jsonResp(<String, dynamic>{
                        'ok': 1,
                        'state': 'none',
                        'pages': 12,
                        'quota': 50,
                        'cost': 12,
                      });
                    }
                    return _jsonResp(<String, dynamic>{
                      'ok': 1,
                      'state': 'none',
                      'pages': 12,
                      'total': 50,
                      'free': 50,
                      'paid': 0,
                      'cost': 12,
                      'eligible': 1,
                    });
                  }),
                ),
              ),
              child: Scaffold(
                appBar: AppBar(actions: const <Widget>[AiReaderButton()]),
                body: const SizedBox.shrink(),
              ),
            ),
          ),
        );

        await tester.tap(find.byType(AiReaderButton));
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const ValueKey<String>('ai_switch_translation')),
        );
        await tester.pumpAndSettle();

        // 1) Cookie replaced silently (before loginEvent fires) while confirm dialog is open.
        final reqTrBtn = find.byKey(
          const ValueKey<String>('ai_request_translation'),
        );
        await tester.ensureVisible(reqTrBtn);
        await tester.tap(reqTrBtn);
        await tester.pumpAndSettle();
        expect(find.text('确认发起AI 翻译'), findsOneWidget);

        await account.setCookies(host: _mirrorA, cookie: 'sid=SYNTH_USER_B');
        await tester.tap(find.text('确认发起'));
        await tester.pumpAndSettle();
        expect(postRequests, isEmpty);

        // 2) Re-verify under User B, reopen dialog, then complete same-name relogin -> zero POST.
        await login_state.reloadLogin();
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey<String>('ai_switch_translation')),
        );
        await tester.pumpAndSettle();
        await tester.ensureVisible(reqTrBtn);
        await tester.tap(reqTrBtn);
        await tester.pumpAndSettle();

        await account.setCookies(host: _mirrorA, cookie: 'sid=SYNTH_USER_B');
        await login_state.reloadLogin();
        await tester.pump();
        await tester.tap(find.text('确认发起'));
        await tester.pumpAndSettle();
        expect(postRequests, isEmpty);

        // 3) Reopen dialog, switch global host without hostEvent -> zero POST.
        await tester.tap(
          find.byKey(const ValueKey<String>('ai_switch_translation')),
        );
        await tester.pumpAndSettle();
        await tester.ensureVisible(reqTrBtn);
        await tester.tap(reqTrBtn);
        await tester.pumpAndSettle();

        host_config.host = _mirrorB;
        await tester.tap(find.text('确认发起'));
        await tester.pumpAndSettle();
        expect(postRequests, isEmpty);
      },
    );

    testWidgets(
      'blocks color crowdfunding POST on silent cookie switch or late token invalidation during pre-verify, and submits only with matching session token',
      (WidgetTester tester) async {
        final store = _SyntheticSessionStore();
        _configureSyntheticAccount(store);
        await signInSynthetic(store, 'sid=SYNTH_USER_A');

        final postRequests = <http.Request>[];
        var colorStatusCalls = 0;
        Completer<void>? pauseNextStatus;
        Completer<void>? statusPaused;
        _BridgedAiClient? activeClient;

        const poolStatus = <String, dynamic>{
          'ok': 1,
          'state': 'pool',
          'style': 'lighting',
          'need': 20,
          'got': 10,
          'mine': 0,
          'days': 3,
          'free': 4,
          'paid': 0,
          'total': 4,
          'eligible': 1,
        };

        await tester.pumpWidget(
          MaterialApp(
            home: AiReaderScope(
              aid: 9102,
              pollInterval: const Duration(milliseconds: 50),
              clientFactory: (int aid) {
                final created = _BridgedAiClient(
                  AiApi(
                    host: host_config.host,
                    aid: aid,
                    sessionStore: store,
                    client: MockClient((http.Request request) async {
                      final act = request.url.queryParameters['act'];
                      if (request.method == 'POST') {
                        postRequests.add(request);
                        return _jsonResp(<String, dynamic>{
                          'ok': 1,
                          'state': 'pool',
                          'style': 'lighting',
                          'need': 20,
                          'got': 14,
                          'mine': 4,
                          'contributed': 4,
                          'days': 3,
                          'free': 0,
                          'paid': 0,
                          'total': 0,
                          'eligible': 1,
                        });
                      }
                      if (act == 'mcolor_status') {
                        colorStatusCalls++;
                        return _jsonResp(poolStatus);
                      }
                      return _jsonResp(<String, dynamic>{
                        'ok': 1,
                        'state': 'none',
                      });
                    }),
                  ),
                  beforeStatus: (AiKind kind) async {
                    if (kind == AiKind.color && pauseNextStatus != null) {
                      final gate = pauseNextStatus!;
                      pauseNextStatus = null;
                      statusPaused?.complete();
                      await gate.future;
                    }
                  },
                );
                activeClient = created;
                return created;
              },
              child: Scaffold(
                appBar: AppBar(actions: const <Widget>[AiReaderButton()]),
                body: const SizedBox.shrink(),
              ),
            ),
          ),
        );

        await tester.tap(find.byType(AiReaderButton));
        await tester.pumpAndSettle();

        final contributeBtn = find.byKey(
          const ValueKey<String>('ai_pool_contribute_color'),
        );

        // 1) Silent cookie replacement while crowdfunding confirm dialog is open -> 0 re-verify, 0 POST.
        await tester.ensureVisible(contributeBtn);
        await tester.tap(contributeBtn);
        await tester.pumpAndSettle();
        expect(find.text('确认投入上色众筹'), findsOneWidget);

        final statusBeforeConfirm = colorStatusCalls;
        await account.setCookies(host: _mirrorA, cookie: 'sid=SYNTH_USER_B');
        await tester.tap(find.text('确认投入'));
        await tester.pumpAndSettle();
        expect(colorStatusCalls, statusBeforeConfirm);
        expect(postRequests, isEmpty);

        // 2) Reload under User B, reopen panel to fetch fresh status, confirm, and invalidate token DURING pre-verify status -> 0 POST.
        await login_state.reloadLogin();
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('关闭'));
        await tester.pumpAndSettle();
        await tester.tap(find.byType(AiReaderButton));
        await tester.pumpAndSettle();

        await tester.ensureVisible(contributeBtn);
        await tester.tap(contributeBtn);
        await tester.pumpAndSettle();

        final gate = Completer<void>();
        final paused = Completer<void>();
        pauseNextStatus = gate;
        statusPaused = paused;
        await tester.tap(find.text('确认投入'));
        await tester.pump();
        await paused.future;

        await account.setCookies(host: _mirrorA, cookie: 'sid=SYNTH_USER_C');
        gate.complete();
        await tester.pumpAndSettle();
        expect(postRequests, isEmpty);

        // 3) Reload under User C, reopen panel, confirm with fresh token -> exactly 1 POST under User C's cookie.
        await login_state.reloadLogin();
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('关闭'));
        await tester.pumpAndSettle();
        await tester.tap(find.byType(AiReaderButton));
        await tester.pumpAndSettle();

        final expectedToken = login_state.loginSessionToken;
        expect(expectedToken, isNotNull);

        await tester.ensureVisible(contributeBtn);
        await tester.tap(contributeBtn);
        await tester.pumpAndSettle();
        await tester.tap(find.text('确认投入'));
        await tester.pumpAndSettle();

        expect(postRequests, hasLength(1));
        expect(postRequests.single.headers['Cookie'], 'sid=SYNTH_USER_C');
        expect(postRequests.single.bodyFields['pool'], '1');
        expect(activeClient!.seenTokens, <account.AccountSessionToken?>[
          expectedToken,
        ]);
      },
    );

    testWidgets(
      'preserves read-only existing AI results when guest login check updates loginSessionVersion',
      (WidgetTester tester) async {
        final store = _SyntheticSessionStore();
        _configureSyntheticAccount(store);
        login_state.resetLoginStateForTest(
          loginUserLoader: () => account.loginUser(host: host_config.host),
        );

        AiReaderState? latest;
        await tester.pumpWidget(
          MaterialApp(
            home: AiReaderScope(
              aid: 9103,
              clientFactory: (int aid) => _BridgedAiClient(
                AiApi(
                  host: host_config.host,
                  aid: aid,
                  sessionStore: store,
                  client: MockClient((http.Request request) async {
                    final act = request.url.queryParameters['act'];
                    if (act == 'mtr_status') {
                      return _jsonResp(<String, dynamic>{
                        'ok': 1,
                        'state': 'done',
                        'pages': 1,
                      });
                    }
                    if (act == 'mtr_result') {
                      return _jsonResp(<String, dynamic>{
                        'ok': 1,
                        'pages': <String, dynamic>{
                          'data/9103/01.jpg': <Map<String, dynamic>>[
                            <String, dynamic>{
                              'x': 0.1,
                              'y': 0.1,
                              'w': 0.2,
                              'h': 0.1,
                              'zs': '已缓存译文',
                            },
                          ],
                        },
                      });
                    }
                    return _jsonResp(<String, dynamic>{
                      'ok': 0,
                      'login': 1,
                      'err': 'NO_LOGIN',
                    });
                  }),
                ),
              ),
              child: Scaffold(
                appBar: AppBar(actions: const <Widget>[AiReaderButton()]),
                body: Builder(
                  builder: (BuildContext context) {
                    latest = AiReaderScope.of(context);
                    return const SizedBox.shrink();
                  },
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.byType(AiReaderButton));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey<String>('ai_switch_translation')),
        );
        await tester.pumpAndSettle();

        expect(latest!.translationEnabled, isTrue);
        expect(
          latest!.translationBoxesFor(
            'https://img4.wnimg2.cfd/data/9103/01.jpg',
          ),
          isNotNull,
        );

        // Guest login recheck fails/stays noLogin -> must keep read-only existing result.
        await login_state.reloadLogin();
        await tester.pumpAndSettle();
        expect(login_state.loginState, login_state.LoginState.noLogin);
        expect(latest!.translationEnabled, isTrue);
        expect(
          latest!.translationBoxesFor(
            'https://img4.wnimg2.cfd/data/9103/01.jpg',
          ),
          isNotNull,
        );
      },
    );
  });
}
