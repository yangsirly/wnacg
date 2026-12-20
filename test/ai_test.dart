import 'dart:async';
import 'dart:convert' show jsonEncode, utf8;
import 'dart:io' show SocketException;

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/backend/ai.dart';

class _InMemorySessionStore implements account.SessionStore {
  final Map<String, String> entries = <String, String>{};
  final List<String> readOrigins = <String>[];

  @override
  Future<String?> readCookie(String origin) async {
    final canonical = account.normalizeHttpsOrigin(origin);
    readOrigins.add(canonical);
    return entries[canonical];
  }

  @override
  Future<void> writeCookie(String origin, String cookieHeader) async {
    final canonical = account.normalizeHttpsOrigin(origin);
    entries[canonical] = account.sanitizeCookieHeader(cookieHeader);
  }

  @override
  Future<void> deleteCookie(String origin) async {
    final canonical = account.normalizeHttpsOrigin(origin);
    entries.remove(canonical);
  }
}

class _SpyHttpClient extends http.BaseClient {
  final Future<http.StreamedResponse> Function(http.BaseRequest request)
      _handler;
  int sendCount = 0;
  int closeCount = 0;

  _SpyHttpClient(this._handler);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    sendCount++;
    return _handler(request);
  }

  @override
  void close() {
    closeCount++;
    super.close();
  }
}

const String _mirrorA = 'https://mirror-a.example';
const String _mirrorB = 'https://mirror-b.example';

http.Response _jsonResponse(
  Object payload, {
  int statusCode = 200,
  Map<String, String> headers = const <String, String>{},
}) {
  return http.Response.bytes(
    utf8.encode(jsonEncode(payload)),
    statusCode,
    headers: <String, String>{
      'content-type': 'application/json; charset=utf-8',
      ...headers,
    },
  );
}

http.Response _textResponse(
  String body, {
  int statusCode = 200,
  Map<String, String> headers = const <String, String>{},
}) {
  return http.Response.bytes(
    utf8.encode(body),
    statusCode,
    headers: headers,
  );
}

void main() {
  group('aiPageKey', () {
    test('extracts pathname from data/ and strips .w<digits>.webp and query',
        () {
      expect(
        aiPageKey(
          'https://img4.wnimg2.cfd/data/2588/65/001.jpg.w1200.webp?sign=secret&t=1700000000',
        ),
        'data/2588/65/001.jpg',
      );
      expect(
        aiPageKey(
          '//img4.wnimg2.cfd/data/2588/65/002.png.w800.webp#fragment',
        ),
        'data/2588/65/002.png',
      );
      expect(
        aiPageKey(
          'https://cdn.example/t/data/2588/65/003.jpg.W1600.WEBP?sig=abc',
        ),
        'data/2588/65/003.jpg',
      );
      expect(
        aiPageKey(
          'https://cdn.example/metadata/99/data/2588/65/004.jpg.w600.webp',
        ),
        'data/2588/65/004.jpg',
      );
    });

    test('preserves non-resize .webp and already-normalized paths', () {
      expect(
        aiPageKey('https://img4.wnimg2.cfd/data/2588/65/001.webp?sign=abc'),
        'data/2588/65/001.webp',
      );
      expect(
        aiPageKey('https://img4.wnimg2.cfd/data/2588/65/001.jpg.w1200.webp.bak'),
        'data/2588/65/001.jpg.w1200.webp.bak',
      );
      expect(
        aiPageKey('https://img4.wnimg2.cfd/data/2588/65/001.jpg.w.webp'),
        'data/2588/65/001.jpg.w.webp',
      );
      expect(
        aiPageKey('/data/2588/65/005.jpg'),
        'data/2588/65/005.jpg',
      );
      expect(
        aiPageKey('///data/2588/65/005.jpg'),
        'data/2588/65/005.jpg',
      );
      expect(
        aiPageKey('data/2588/65/005.jpg.w1080.webp'),
        'data/2588/65/005.jpg',
      );
    });

    test('handles paths without data/, empty inputs, and unescaped URLs', () {
      expect(
        aiPageKey('https://img.example/custom/001.jpg.w900.webp?s=1'),
        'custom/001.jpg',
      );
      expect(
        aiPageKey(
          'https://img.example/data/2588/65/page [1].jpg.w1200.webp?sign=1',
        ),
        'data/2588/65/page%20[1].jpg',
      );
      expect(aiPageKey(''), '');
      expect(aiPageKey('   '), '');
      expect(aiPageKey('https://img.example/'), '');
    });

    test(
        'matches new URL(src, location.href).pathname encoding and aligns '
        'result paths with original image URLs', () {
      const expected = 'data/2588/65/page%20[1].jpg';
      expect(
        aiPageKey(
          'https://img.example/data/2588/65/page [1].jpg.w1200.webp?sign=1',
        ),
        expected,
      );
      expect(
        aiPageKey(
          'https://img.example/data/2588/65/page%20[1].jpg.w800.webp?t=99',
        ),
        expected,
      );
      expect(aiPageKey('data/2588/65/page [1].jpg'), expected);
      expect(aiPageKey('/data/2588/65/page [1].jpg'), expected);
      expect(aiPageKey('data/2588/65/page%20[1].jpg'), expected);
      expect(
        aiPageKey(
          'https://img.example/a/../data/2588/./65/page [1].jpg.w1200.webp',
        ),
        expected,
      );

      const expectedCjk = 'data/2588/65/%E5%B0%81%E9%9D%A2%20[1].jpg';
      expect(
        aiPageKey(
          'https://img.example/data/2588/65/封面 [1].jpg.w1200.webp?sign=1',
        ),
        expectedCjk,
      );
      expect(aiPageKey('data/2588/65/封面 [1].jpg'), expectedCjk);

      expect(
        aiPageKey('https://img.example/data/2588/65/a [1] {2}.jpg'),
        'data/2588/65/a%20[1]%20%7B2%7D.jpg',
      );
    });

    test(
        'preserves %2F and existing percent-escapes without decoding or '
        'double-encoding', () {
      expect(
        aiPageKey(
          'https://img.example/data/2588/65/a%2Fb [1].jpg.w1200.webp?sign=1',
        ),
        'data/2588/65/a%2Fb%20[1].jpg',
      );
      expect(
        aiPageKey('data/2588/65/a%2fb [1].jpg'),
        'data/2588/65/a%2fb%20[1].jpg',
      );
      expect(
        aiPageKey('https://img.example/custom/a%2Fdata/001.jpg'),
        'custom/a%2Fdata/001.jpg',
      );
      expect(
        aiPageKey('https://img.example/data/2588/65/page%20%5B1%5D.jpg'),
        'data/2588/65/page%20%5B1%5D.jpg',
      );
      expect(
        aiPageKey('https://img.example/data/2588/65/100%25 [1].jpg'),
        'data/2588/65/100%25%20[1].jpg',
      );
    });
  });

  group('Constructor validation & zero automatic network calls', () {
    test('normalizes HTTPS origins and rejects unsafe hosts', () {
      var factoryCalls = 0;
      final api = AiApi(
        host: 'https://Mirror-A.Example:443/',
        aid: 12345,
        clientFactory: () {
          factoryCalls++;
          return MockClient((_) async => _jsonResponse(<String, dynamic>{}));
        },
        sessionStore: _InMemorySessionStore(),
      );
      expect(api.origin, 'https://mirror-a.example');
      expect(api.host, 'https://mirror-a.example');
      expect(api.aid, 12345);
      expect(factoryCalls, 0);
      api.close();

      final customPortApi = AiApi(
        host: 'https://mirror-a.example:8443',
        aid: 99,
        sessionStore: _InMemorySessionStore(),
      );
      expect(customPortApi.origin, 'https://mirror-a.example:8443');
      customPortApi.close();

      for (final badHost in const <String>[
        '',
        'http://mirror-a.example',
        'https://user:pass@mirror-a.example',
        'https://mirror-a.example/index.php',
        'https://mirror-a.example?ctl=photos',
        'https://mirror-a.example#top',
        'ftp://mirror-a.example',
      ]) {
        expect(
          () => AiApi(host: badHost, aid: 123),
          throwsA(
            isA<account.AccountException>().having(
              (e) => e.kind,
              'kind',
              account.AccountErrorKind.invalidHost,
            ),
          ),
        );
      }
    });

    test('validates aid, timeout, maxRedirects, and maxResponseBytes', () {
      expect(() => AiApi(host: _mirrorA, aid: 0), throwsArgumentError);
      expect(() => AiApi(host: _mirrorA, aid: -5), throwsArgumentError);
      expect(
        () => AiApi(host: _mirrorA, aid: 1, timeout: Duration.zero),
        throwsArgumentError,
      );
      expect(
        () => AiApi(host: _mirrorA, aid: 1, maxRedirects: -1),
        throwsArgumentError,
      );
      expect(
        () => AiApi(host: _mirrorA, aid: 1, maxResponseBytes: 0),
        throwsArgumentError,
      );
    });
  });

  group('status() and result() public & authenticated queries', () {
    test('queries public mtr_status and mcolor_status without session cookie',
        () async {
      final observed = <http.Request>[];
      final store = _InMemorySessionStore();
      final api = AiApi(
        host: _mirrorA,
        aid: 258865,
        sessionStore: store,
        client: MockClient((request) async {
          observed.add(request);
          final act = request.url.queryParameters['act'];
          if (act == 'mtr_status') {
            return _jsonResponse(<String, dynamic>{
              'ok': true,
              'state': 'done',
              'err': '',
            });
          }
          if (act == 'mcolor_status') {
            return _jsonResponse(<String, dynamic>{
              'ok': true,
              'state': 'none',
            });
          }
          return _textResponse('unexpected', statusCode: 404);
        }),
      );

      final trStatus = await api.status(AiKind.translation);
      final colorStatus = await api.status(AiKind.color);

      expect(trStatus, <String, dynamic>{
        'ok': true,
        'state': 'done',
        'err': '',
      });
      expect(colorStatus, <String, dynamic>{
        'ok': true,
        'state': 'none',
      });

      expect(observed, hasLength(2));
      expect(observed[0].method, 'GET');
      expect(observed[0].followRedirects, isFalse);
      expect(
        observed[0].url.toString(),
        'https://mirror-a.example/index.php?ctl=photos&act=mtr_status&aid=258865',
      );
      expect(observed[0].headers.containsKey('Cookie'), isFalse);

      expect(observed[1].method, 'GET');
      expect(
        observed[1].url.toString(),
        'https://mirror-a.example/index.php?ctl=photos&act=mcolor_status&aid=258865',
      );
      expect(observed[1].headers.containsKey('Cookie'), isFalse);
      expect(store.readOrigins, <String>[_mirrorA, _mirrorA]);
    });

    test(
        'normalizes real guest HTTP 200 status and result payloads '
        '{"ok":0,"login":1,"err":...} without state to state=login', () async {
      final logs = <String>[];
      final api = AiApi(
        host: _mirrorA,
        aid: 258865,
        sessionStore: _InMemorySessionStore(),
        log: logs.add,
        client: MockClient((request) async {
          final act = request.url.queryParameters['act'];
          if (act == 'mtr_status') {
            return _jsonResponse(<String, dynamic>{
              'ok': 0,
              'login': 1,
              'err': '请先登录',
            });
          }
          if (act == 'mcolor_status') {
            return _jsonResponse(<String, dynamic>{
              'ok': 0,
              'login': 1,
              'err': '请先登录后使用AI上色',
            });
          }
          if (act == 'mtr_result' || act == 'mcolor_result') {
            return _jsonResponse(<String, dynamic>{
              'ok': 0,
              'login': 1,
              'err': '需要登录后查看',
            });
          }
          return _textResponse('unexpected', statusCode: 404);
        }),
      );

      final trStatus = await api.status(AiKind.translation);
      final colorStatus = await api.status(AiKind.color);
      final trResult = await api.result(AiKind.translation);
      final colorResult = await api.result(AiKind.color);

      expect(trStatus['ok'], isFalse);
      expect(trStatus['state'], 'login');
      expect(trStatus['err'], '请先登录');
      expect(trStatus['login'], 1);

      expect(colorStatus['ok'], isFalse);
      expect(colorStatus['state'], 'login');
      expect(colorStatus['err'], '请先登录后使用AI上色');
      expect(colorStatus['login'], 1);

      expect(trResult['ok'], isFalse);
      expect(trResult['state'], 'login');
      expect(trResult['err'], '需要登录后查看');

      expect(colorResult['ok'], isFalse);
      expect(colorResult['state'], 'login');
      expect(colorResult['err'], '需要登录后查看');

      final joinedLogs = logs.join('\n');
      expect(joinedLogs, contains('ok=false state=login hasErr=true'));
      expect(joinedLogs, isNot(contains('请先登录')));
      expect(joinedLogs, isNot(contains('需要登录后查看')));
    });

    test(
        'supports ok 0/1 and bool compatibility and preserves non-login '
        'states', () async {
      final payloads = <Map<String, dynamic>>[
        <String, dynamic>{'ok': 1, 'state': 'done', 'err': ''},
        <String, dynamic>{'ok': 0, 'state': 'pool', 'err': 'quota_exhausted'},
        <String, dynamic>{
          'ok': false,
          'login': true,
          'err': 'login_bool_shape',
        },
        <String, dynamic>{
          'ok': 0,
          'login': 1,
          'state': '',
          'err': 'empty_state_login',
        },
        <String, dynamic>{'ok': 1, 'login': 1, 'state': 'done'},
        <String, dynamic>{
          'ok': 0,
          'login': 0,
          'state': 'failed',
          'err': 'worker_failed',
        },
      ];

      var index = 0;
      final api = AiApi(
        host: _mirrorA,
        aid: 99,
        sessionStore: _InMemorySessionStore(),
        client: MockClient((_) async => _jsonResponse(payloads[index++])),
      );

      final doneNumericOk = await api.status(AiKind.translation);
      expect(doneNumericOk['ok'], isTrue);
      expect(doneNumericOk['state'], 'done');
      expect(doneNumericOk['err'], '');

      final poolNumericOk = await api.status(AiKind.color);
      expect(poolNumericOk['ok'], isFalse);
      expect(poolNumericOk['state'], 'pool');
      expect(poolNumericOk['err'], 'quota_exhausted');

      final boolLogin = await api.status(AiKind.translation);
      expect(boolLogin['ok'], isFalse);
      expect(boolLogin['state'], 'login');
      expect(boolLogin['err'], 'login_bool_shape');

      final emptyStateLogin = await api.status(AiKind.color);
      expect(emptyStateLogin['ok'], isFalse);
      expect(emptyStateLogin['state'], 'login');
      expect(emptyStateLogin['err'], 'empty_state_login');

      final loggedInDone = await api.status(AiKind.translation);
      expect(loggedInDone['ok'], isTrue);
      expect(loggedInDone['state'], 'done');

      final failedLoginZero = await api.status(AiKind.color);
      expect(failedLoginZero['ok'], isFalse);
      expect(failedLoginZero['state'], 'failed');
      expect(failedLoginZero['err'], 'worker_failed');
    });

    test('preserves all known status states, ok flag, and err message',
        () async {
      for (final state in knownAiStates) {
        final api = AiApi(
          host: _mirrorA,
          aid: 42,
          sessionStore: _InMemorySessionStore(),
          client: MockClient((request) async {
            return _jsonResponse(<String, dynamic>{
              'ok': state == 'done' || state == 'queued' || state == 'running',
              'state': state,
              'err': state == 'failed' ? 'worker_error' : '',
            });
          }),
        );

        final res = await api.status(AiKind.translation);
        expect(res['state'], state);
        expect(res['ok'], isA<bool>());
        expect(res['err'], isA<String>());
      }
    });

    test('fetches mtr_result and mcolor_result preserving page payload shapes',
        () async {
      final observedUris = <Uri>[];
      final api = AiApi(
        host: _mirrorA,
        aid: 777,
        sessionStore: _InMemorySessionStore(),
        client: MockClient((request) async {
          observedUris.add(request.url);
          final act = request.url.queryParameters['act'];
          if (act == 'mtr_result') {
            return _jsonResponse(<String, dynamic>{
              'ok': true,
              'state': 'done',
              'pages': <Map<String, dynamic>>[
                <String, dynamic>{
                  'path': 'data/2588/65/001.jpg',
                  'boxes': <Map<String, dynamic>>[
                    <String, dynamic>{
                      'x': 0.1,
                      'y': 0.2,
                      'w': 0.3,
                      'h': 0.15,
                      'v': true,
                      'skip': false,
                      'zh': '繁體測試',
                      'zs': '简体测试',
                      'c': '#112233',
                    },
                  ],
                },
              ],
            });
          }
          if (act == 'mcolor_result') {
            return _jsonResponse(<String, dynamic>{
              'ok': true,
              'state': 'done',
              'pages': <String, dynamic>{
                'data/2588/65/001.jpg': <String, dynamic>{
                  'url': 'https://img4.wnimg2.cfd/data/color/2588/65/001.jpg',
                },
              },
            });
          }
          return _textResponse('not found', statusCode: 404);
        }),
      );

      final trResult = await api.result(AiKind.translation);
      final colorResult = await api.result(AiKind.color);

      expect(
        observedUris.map((u) => u.toString()).toList(),
        <String>[
          'https://mirror-a.example/index.php?ctl=photos&act=mtr_result&aid=777',
          'https://mirror-a.example/index.php?ctl=photos&act=mcolor_result&aid=777',
        ],
      );

      final trPages = trResult['pages'] as List<dynamic>;
      expect(trPages, hasLength(1));
      final firstPage = trPages.first as Map<String, dynamic>;
      expect(
        firstPage['path'],
        aiPageKey(
          'https://img4.wnimg2.cfd/data/2588/65/001.jpg.w1200.webp?sign=abc',
        ),
      );
      final boxes = firstPage['boxes'] as List<dynamic>;
      final box = boxes.first as Map<String, dynamic>;
      expect(box['x'], 0.1);
      expect(box['y'], 0.2);
      expect(box['w'], 0.3);
      expect(box['h'], 0.15);
      expect(box['v'], isTrue);
      expect(box['skip'], isFalse);
      expect(box['zh'], '繁體測試');
      expect(box['zs'], '简体测试');
      expect(box['c'], '#112233');

      final colorPages = colorResult['pages'] as Map<String, dynamic>;
      final pageKey = aiPageKey(
        'https://img4.wnimg2.cfd/data/2588/65/001.jpg.w800.webp?t=999',
      );
      final colorEntry = colorPages[pageKey] as Map<String, dynamic>;
      expect(
        colorEntry['url'],
        'https://img4.wnimg2.cfd/data/color/2588/65/001.jpg',
      );
    });

    test(
        'aligns space/bracket result paths with original image URLs in '
        'mtr_result and mcolor_result', () async {
      final api = AiApi(
        host: _mirrorA,
        aid: 778,
        sessionStore: _InMemorySessionStore(),
        client: MockClient((request) async {
          final act = request.url.queryParameters['act'];
          if (act == 'mtr_result') {
            return _jsonResponse(<String, dynamic>{
              'ok': 1,
              'state': 'done',
              'pages': <Map<String, dynamic>>[
                <String, dynamic>{
                  'path': 'data/2588/65/page [1].jpg',
                  'boxes': <Map<String, dynamic>>[],
                },
              ],
            });
          }
          if (act == 'mcolor_result') {
            return _jsonResponse(<String, dynamic>{
              'ok': 1,
              'state': 'done',
              'pages': <String, dynamic>{
                'data/2588/65/page%20[1].jpg': <String, dynamic>{
                  'url':
                      'https://img4.wnimg2.cfd/data/color/2588/65/page%20[1].jpg',
                },
              },
            });
          }
          return _textResponse('not found', statusCode: 404);
        }),
      );

      const originalImgUrl =
          'https://img4.wnimg2.cfd/data/2588/65/page [1].jpg.w1200.webp?sign=abc';
      final imgKey = aiPageKey(originalImgUrl);
      expect(imgKey, 'data/2588/65/page%20[1].jpg');

      final trResult = await api.result(AiKind.translation);
      expect(trResult['ok'], isTrue);
      final trPages = trResult['pages'] as List<dynamic>;
      final firstPage = trPages.first as Map<String, dynamic>;
      expect(aiPageKey(firstPage['path'] as String), imgKey);

      final colorResult = await api.result(AiKind.color);
      expect(colorResult['ok'], isTrue);
      final colorPages = colorResult['pages'] as Map<String, dynamic>;
      final colorEntry = colorPages[imgKey] as Map<String, dynamic>?;
      expect(colorEntry, isNotNull);
      expect(
        colorEntry!['url'],
        'https://img4.wnimg2.cfd/data/color/2588/65/page%20[1].jpg',
      );
    });

    test('isolates cookies strictly per HTTPS origin', () async {
      final store = _InMemorySessionStore();
      await store.writeCookie(_mirrorA, 'sid=cookie_for_a');
      await store.writeCookie(_mirrorB, 'sid=cookie_for_b');

      String? cookieSeenByA;
      String? cookieSeenByB;

      final apiA = AiApi(
        host: _mirrorA,
        aid: 101,
        sessionStore: store,
        client: MockClient((request) async {
          cookieSeenByA = request.headers['Cookie'];
          return _jsonResponse(<String, dynamic>{'ok': true, 'state': 'none'});
        }),
      );
      final apiB = AiApi(
        host: _mirrorB,
        aid: 101,
        sessionStore: store,
        client: MockClient((request) async {
          cookieSeenByB = request.headers['Cookie'];
          return _jsonResponse(<String, dynamic>{'ok': true, 'state': 'none'});
        }),
      );

      await apiA.status(AiKind.translation);
      await apiB.status(AiKind.translation);

      expect(cookieSeenByA, 'sid=cookie_for_a');
      expect(cookieSeenByB, 'sid=cookie_for_b');
    });
  });

  group('request() explicit generation & login enforcement', () {
    test('returns state=login and sends zero HTTP requests when logged out',
        () async {
      var requestCount = 0;
      final store = _InMemorySessionStore();
      // Storing a session for mirror B must NOT authorize mirror A.
      await store.writeCookie(_mirrorB, 'sid=only_mirror_b');

      final api = AiApi(
        host: _mirrorA,
        aid: 333,
        sessionStore: store,
        client: MockClient((request) async {
          requestCount++;
          return _jsonResponse(<String, dynamic>{'ok': true, 'state': 'queued'});
        }),
      );

      final trRes = await api.request(AiKind.translation);
      final colorRes = await api.request(AiKind.color, style: 'anime');

      expect(requestCount, 0);
      expect(trRes['ok'], isFalse);
      expect(trRes['state'], 'login');
      expect(trRes['err'], 'NO_LOGIN');
      expect(colorRes['ok'], isFalse);
      expect(colorRes['state'], 'login');
      expect(colorRes['err'], 'NO_LOGIN');
    });

    test('POSTs mtr_request with aid only and mcolor_request with aid + style',
        () async {
      final store = _InMemorySessionStore();
      await store.writeCookie(_mirrorA, 'sid=valid_session_a');

      final captured = <http.Request>[];
      final api = AiApi(
        host: _mirrorA,
        aid: 555,
        sessionStore: store,
        client: MockClient((request) async {
          captured.add(request);
          return _jsonResponse(<String, dynamic>{
            'ok': true,
            'state': 'queued',
          });
        }),
      );

      final trRes = await api.request(
        AiKind.translation,
        style: 'should_be_ignored_for_translation',
      );
      final colorDefaultRes = await api.request(AiKind.color);
      final colorCustomRes = await api.request(AiKind.color, style: 'manga');
      final colorBlankRes = await api.request(AiKind.color, style: '   ');

      expect(trRes['state'], 'queued');
      expect(colorDefaultRes['state'], 'queued');
      expect(colorCustomRes['state'], 'queued');
      expect(colorBlankRes['state'], 'queued');

      expect(captured, hasLength(4));

      // 1. Translation request: only aid in form body, no style.
      expect(captured[0].method, 'POST');
      expect(
        captured[0].url.toString(),
        'https://mirror-a.example/index.php?ctl=photos&act=mtr_request',
      );
      expect(captured[0].bodyFields, <String, String>{'aid': '555'});
      expect(captured[0].headers['Cookie'], 'sid=valid_session_a');
      expect(captured[0].headers['Origin'], _mirrorA);
      expect(captured[0].followRedirects, isFalse);

      // 2. Color request with default style.
      expect(captured[1].method, 'POST');
      expect(
        captured[1].url.toString(),
        'https://mirror-a.example/index.php?ctl=photos&act=mcolor_request',
      );
      expect(
        captured[1].bodyFields,
        <String, String>{'aid': '555', 'style': 'default'},
      );

      // 3. Color request with custom style.
      expect(
        captured[2].bodyFields,
        <String, String>{'aid': '555', 'style': 'manga'},
      );

      // 4. Color request with blank style falls back to "default".
      expect(
        captured[3].bodyFields,
        <String, String>{'aid': '555', 'style': 'default'},
      );
    });

    test('omits style field on mcolor_request when style is null (locked style)',
        () async {
      final store = _InMemorySessionStore();
      await store.writeCookie(_mirrorA, 'sid=valid_session_a');

      final captured = <http.Request>[];
      final api = AiApi(
        host: _mirrorA,
        aid: 556,
        sessionStore: store,
        client: MockClient((request) async {
          captured.add(request);
          return _jsonResponse(<String, dynamic>{
            'ok': 1,
            'state': 'queued',
            'style': 'lighting',
          });
        }),
      );

      final lockedRes = await api.request(AiKind.color, style: null);
      expect(lockedRes['ok'], isTrue);
      expect(lockedRes['state'], 'queued');
      expect(captured, hasLength(1));
      expect(captured.single.method, 'POST');
      expect(
        captured.single.url.toString(),
        'https://mirror-a.example/index.php?ctl=photos&act=mcolor_request',
      );
      expect(captured.single.bodyFields, <String, String>{'aid': '556'});
      expect(captured.single.bodyFields.containsKey('style'), isFalse);
      expect(captured.single.bodyFields.containsKey('pool'), isFalse);
    });

    test(
        'POSTs pool=1 on mcolor_request only when explicitly requested and rejects pool on translation',
        () async {
      final store = _InMemorySessionStore();
      await store.writeCookie(_mirrorA, 'sid=valid_session_a');

      final captured = <http.Request>[];
      final logs = <String>[];
      final api = AiApi(
        host: _mirrorA,
        aid: 558,
        sessionStore: store,
        log: logs.add,
        client: MockClient((request) async {
          captured.add(request);
          return _jsonResponse(<String, dynamic>{
            'ok': 1,
            'state': 'pool',
            'need': 20,
            'got': 12,
            'contributed': 4,
            'total': 0,
          });
        }),
      );

      // Existing pool (locked style) -> pool=1 without style.
      final lockedPoolRes = await api.request(
        AiKind.color,
        style: null,
        pool: true,
      );
      expect(lockedPoolRes['ok'], isTrue);
      expect(lockedPoolRes['state'], 'pool');
      expect(lockedPoolRes['contributed'], 4);

      // New pool initiation (unlocked style) -> pool=1 with chosen style.
      final initPoolRes = await api.request(
        AiKind.color,
        style: 'lighting',
        pool: true,
      );
      expect(initPoolRes['ok'], isTrue);

      // Translation strictly rejects pool=true without sending any HTTP request.
      await expectLater(
        api.request(AiKind.translation, pool: true),
        throwsArgumentError,
      );

      expect(captured, hasLength(2));
      expect(captured[0].method, 'POST');
      expect(
        captured[0].url.toString(),
        'https://mirror-a.example/index.php?ctl=photos&act=mcolor_request',
      );
      expect(captured[0].bodyFields, <String, String>{
        'aid': '558',
        'pool': '1',
      });
      expect(captured[0].headers['Cookie'], 'sid=valid_session_a');
      expect(captured[0].headers['Origin'], _mirrorA);

      expect(captured[1].bodyFields, <String, String>{
        'aid': '558',
        'pool': '1',
        'style': 'lighting',
      });

      final joinedLogs = logs.join('\n');
      expect(joinedLogs, contains('pool=true'));
      expect(joinedLogs, isNot(contains('valid_session_a')));
    });

    test('normalizes top-level maint flag and parses HTTP 503 maint JSON',
        () async {
      final logs = <String>[];
      var step = 0;
      final api = AiApi(
        host: _mirrorA,
        aid: 557,
        sessionStore: _InMemorySessionStore(),
        log: logs.add,
        client: MockClient((request) async {
          step++;
          if (step == 1) {
            return _jsonResponse(<String, dynamic>{
              'ok': 1,
              'state': 'done',
              'maint': 1,
              'maint_msg': 'GPU 维护中',
            });
          }
          return _jsonResponse(
            <String, dynamic>{
              'maint': '1',
              'maint_msg': '临时维护',
            },
            statusCode: 503,
          );
        }),
      );

      final doneUnderMaint = await api.status(AiKind.color);
      expect(doneUnderMaint['ok'], isTrue);
      expect(doneUnderMaint['state'], 'done');
      expect(doneUnderMaint['maint'], isTrue);
      expect(doneUnderMaint['maint_msg'], 'GPU 维护中');

      final http503Maint = await api.status(AiKind.translation);
      expect(http503Maint['maint'], isTrue);
      expect(http503Maint['maint_msg'], '临时维护');

      final joinedLogs = logs.join('\n');
      expect(joinedLogs, contains('maint=true'));
      expect(joinedLogs, isNot(contains('GPU 维护中')));
      expect(joinedLogs, isNot(contains('临时维护')));
    });

    test('rejects control characters in color style', () async {
      final store = _InMemorySessionStore();
      await store.writeCookie(_mirrorA, 'sid=valid_session_a');
      final api = AiApi(
        host: _mirrorA,
        aid: 555,
        sessionStore: store,
        client: MockClient((_) async => _jsonResponse(<String, dynamic>{})),
      );

      await expectLater(
        api.request(AiKind.color, style: 'default\r\nX-Injected: 1'),
        throwsArgumentError,
      );
    });

    test('does not automatically retry on failure, pool, maint, or HTTP 500',
        () async {
      final store = _InMemorySessionStore();
      await store.writeCookie(_mirrorA, 'sid=valid_session_a');

      var requestCount = 0;
      final api = AiApi(
        host: _mirrorA,
        aid: 888,
        sessionStore: store,
        client: MockClient((request) async {
          requestCount++;
          if (requestCount == 1) {
            return _jsonResponse(<String, dynamic>{
              'ok': false,
              'state': 'pool',
              'err': 'pool_empty',
            });
          }
          if (requestCount == 2) {
            return _textResponse('server error', statusCode: 500);
          }
          throw const SocketException('offline');
        }),
      );

      final poolRes = await api.request(AiKind.color);
      expect(poolRes['state'], 'pool');
      expect(requestCount, 1);

      await expectLater(
        api.request(AiKind.translation),
        throwsA(
          isA<AiApiException>()
              .having((e) => e.kind, 'kind', AiErrorKind.httpError)
              .having((e) => e.statusCode, 'statusCode', 500),
        ),
      );
      expect(requestCount, 2);

      await expectLater(
        api.status(AiKind.translation),
        throwsA(
          isA<AiApiException>()
              .having((e) => e.kind, 'kind', AiErrorKind.network),
        ),
      );
      expect(requestCount, 3);
    });
  });

  group('Redirect protection', () {
    test('blocks cross-origin and non-HTTPS redirects on GET and POST',
        () async {
      final store = _InMemorySessionStore();
      await store.writeCookie(_mirrorA, 'sid=secret_cookie_do_not_leak');

      final unsafeLocations = <String>[
        'https://evil.example/steal',
        '//evil.example/steal',
        'http://mirror-a.example/index.php?ctl=photos&act=mtr_status&aid=1',
        'https://mirror-a.example:8443/index.php?ctl=photos&act=mtr_status&aid=1',
        'https://user@mirror-a.example/index.php',
        'javascript:alert(1)',
      ];

      for (final location in unsafeLocations) {
        var hits = 0;
        final api = AiApi(
          host: _mirrorA,
          aid: 1,
          sessionStore: store,
          client: MockClient((request) async {
            hits++;
            return _textResponse(
              '',
              statusCode: 302,
              headers: <String, String>{'location': location},
            );
          }),
        );

        await expectLater(
          api.status(AiKind.translation),
          throwsA(
            isA<AiApiException>().having(
              (e) => e.kind,
              'kind',
              AiErrorKind.crossOriginBlocked,
            ),
          ),
        );
        expect(hits, 1, reason: 'Must not follow unsafe redirect: $location');

        hits = 0;
        await expectLater(
          api.request(AiKind.translation),
          throwsA(
            isA<AiApiException>().having(
              (e) => e.kind,
              'kind',
              AiErrorKind.crossOriginBlocked,
            ),
          ),
        );
        expect(hits, 1, reason: 'Must not follow POST redirect: $location');
      }
    });

    test('follows bounded same-origin HTTPS redirect on GET and blocks loops',
        () async {
      final visited = <String>[];
      final api = AiApi(
        host: _mirrorA,
        aid: 10,
        sessionStore: _InMemorySessionStore(),
        client: MockClient((request) async {
          visited.add(request.url.toString());
          if (visited.length == 1) {
            return _textResponse(
              '',
              statusCode: 302,
              headers: const <String, String>{
                'location': '/index.php?ctl=photos&act=mtr_status&aid=10&r=1',
              },
            );
          }
          return _jsonResponse(<String, dynamic>{'ok': true, 'state': 'done'});
        }),
      );

      final res = await api.status(AiKind.translation);
      expect(res['state'], 'done');
      expect(visited, hasLength(2));

      final loopApi = AiApi(
        host: _mirrorA,
        aid: 10,
        sessionStore: _InMemorySessionStore(),
        client: MockClient((request) async {
          return _textResponse(
            '',
            statusCode: 302,
            headers: <String, String>{'location': request.url.toString()},
          );
        }),
      );
      await expectLater(
        loopApi.status(AiKind.translation),
        throwsA(
          isA<AiApiException>().having(
            (e) => e.kind,
            'kind',
            AiErrorKind.invalidResponse,
          ),
        ),
      );
    });

    test('handles same-origin POST redirect safely without re-POSTing',
        () async {
      final store = _InMemorySessionStore();
      await store.writeCookie(_mirrorA, 'sid=expired_cookie');

      var hits = 0;
      final loginRedirectApi = AiApi(
        host: _mirrorA,
        aid: 12,
        sessionStore: store,
        client: MockClient((request) async {
          hits++;
          return _textResponse(
            '',
            statusCode: 302,
            headers: const <String, String>{'location': '/users-login.html'},
          );
        }),
      );

      final loginRes = await loginRedirectApi.request(AiKind.translation);
      expect(hits, 1);
      expect(loginRes['ok'], isFalse);
      expect(loginRes['state'], 'login');

      hits = 0;
      final otherRedirectApi = AiApi(
        host: _mirrorA,
        aid: 12,
        sessionStore: store,
        client: MockClient((request) async {
          hits++;
          return _textResponse(
            '',
            statusCode: 307,
            headers: const <String, String>{
              'location': '/index.php?ctl=photos&act=mtr_request',
            },
          );
        }),
      );

      await expectLater(
        otherRedirectApi.request(AiKind.translation),
        throwsA(
          isA<AiApiException>().having(
            (e) => e.kind,
            'kind',
            AiErrorKind.invalidResponse,
          ),
        ),
      );
      expect(hits, 1);
    });
  });

  group('Timeouts, response validation, and error payloads', () {
    test('times out when server hangs before headers', () async {
      final hangingClient = _SpyHttpClient((request) {
        return Completer<http.StreamedResponse>().future;
      });
      final api = AiApi(
        host: _mirrorA,
        aid: 1,
        client: hangingClient,
        sessionStore: _InMemorySessionStore(),
        timeout: const Duration(milliseconds: 40),
      );

      await expectLater(
        api.status(AiKind.translation),
        throwsA(
          isA<AiApiException>().having(
            (e) => e.kind,
            'kind',
            AiErrorKind.timeout,
          ),
        ),
      );
      expect(hangingClient.sendCount, 1);
    });

    test('times out when response body stream stalls', () async {
      final controller = StreamController<List<int>>();
      addTearDown(controller.close);

      final slowBodyClient = _SpyHttpClient((request) async {
        controller.add(utf8.encode('{"ok":true'));
        return http.StreamedResponse(controller.stream, 200);
      });
      final api = AiApi(
        host: _mirrorA,
        aid: 2,
        client: slowBodyClient,
        sessionStore: _InMemorySessionStore(),
        timeout: const Duration(milliseconds: 40),
      );

      await expectLater(
        api.result(AiKind.color),
        throwsA(
          isA<AiApiException>().having(
            (e) => e.kind,
            'kind',
            AiErrorKind.timeout,
          ),
        ),
      );
    });

    test('rejects invalid JSON, non-object JSON, and oversized bodies',
        () async {
      final htmlApi = AiApi(
        host: _mirrorA,
        aid: 3,
        sessionStore: _InMemorySessionStore(),
        client: MockClient((_) async => _textResponse('<html>oops</html>')),
      );
      await expectLater(
        htmlApi.status(AiKind.translation),
        throwsA(
          isA<AiApiException>().having(
            (e) => e.kind,
            'kind',
            AiErrorKind.invalidResponse,
          ),
        ),
      );

      final listApi = AiApi(
        host: _mirrorA,
        aid: 3,
        sessionStore: _InMemorySessionStore(),
        client: MockClient((_) async => _jsonResponse(<int>[1, 2, 3])),
      );
      await expectLater(
        listApi.result(AiKind.translation),
        throwsA(
          isA<AiApiException>().having(
            (e) => e.kind,
            'kind',
            AiErrorKind.invalidResponse,
          ),
        ),
      );

      final largeApi = AiApi(
        host: _mirrorA,
        aid: 3,
        sessionStore: _InMemorySessionStore(),
        maxResponseBytes: 32,
        client: MockClient(
          (_) async => _jsonResponse(<String, dynamic>{
            'ok': true,
            'state': 'done',
            'padding': 'x' * 128,
          }),
        ),
      );
      await expectLater(
        largeApi.result(AiKind.translation),
        throwsA(
          isA<AiApiException>().having(
            (e) => e.kind,
            'kind',
            AiErrorKind.invalidResponse,
          ),
        ),
      );
    });

    test('preserves structured AI JSON on HTTP 401/503 and rejects plain 404',
        () async {
      final json401Api = AiApi(
        host: _mirrorA,
        aid: 4,
        sessionStore: _InMemorySessionStore(),
        client: MockClient(
          (_) async => _jsonResponse(
            <String, dynamic>{
              'ok': false,
              'state': 'login',
              'err': 'please_login',
            },
            statusCode: 401,
          ),
        ),
      );
      final res401 = await json401Api.status(AiKind.translation);
      expect(res401['state'], 'login');
      expect(res401['ok'], isFalse);

      final numericLogin401Api = AiApi(
        host: _mirrorA,
        aid: 4,
        sessionStore: _InMemorySessionStore(),
        client: MockClient(
          (_) async => _jsonResponse(
            <String, dynamic>{
              'ok': 0,
              'login': 1,
              'err': '请先登录',
            },
            statusCode: 401,
          ),
        ),
      );
      final numericRes401 = await numericLogin401Api.status(AiKind.color);
      expect(numericRes401['ok'], isFalse);
      expect(numericRes401['state'], 'login');
      expect(numericRes401['err'], '请先登录');

      final json503Api = AiApi(
        host: _mirrorA,
        aid: 4,
        sessionStore: _InMemorySessionStore(),
        client: MockClient(
          (_) async => _jsonResponse(
            <String, dynamic>{
              'ok': false,
              'state': 'maint',
              'err': 'maintenance',
            },
            statusCode: 503,
          ),
        ),
      );
      final res503 = await json503Api.status(AiKind.color);
      expect(res503['state'], 'maint');

      final plain404Api = AiApi(
        host: _mirrorA,
        aid: 4,
        sessionStore: _InMemorySessionStore(),
        client: MockClient((_) async => _textResponse('not found', statusCode: 404)),
      );
      await expectLater(
        plain404Api.status(AiKind.color),
        throwsA(
          isA<AiApiException>()
              .having((e) => e.kind, 'kind', AiErrorKind.httpError)
              .having((e) => e.statusCode, 'statusCode', 404),
        ),
      );
    });
  });

  group('Safe logging & lifecycle', () {
    test('never leaks cookies, Set-Cookie values, or redirect tokens in logs',
        () async {
      const secretCookie = 'sid=TOP_SECRET_COOKIE_VALUE_999';
      const secretSetCookie = 'sid=NEW_SECRET_SET_COOKIE_888';
      const secretRedirectToken = 'TOKEN_SECRET_777';
      const secretErrBody = 'PRIVATE_ERR_DETAIL_666';

      final store = _InMemorySessionStore();
      await store.writeCookie(_mirrorA, secretCookie);

      final logs = <String>[];
      var call = 0;
      final api = AiApi(
        host: _mirrorA,
        aid: 404,
        sessionStore: store,
        log: logs.add,
        client: MockClient((request) async {
          call++;
          if (call == 1) {
            return _jsonResponse(
              <String, dynamic>{
                'ok': false,
                'state': 'failed',
                'err': secretErrBody,
              },
              headers: const <String, String>{'set-cookie': secretSetCookie},
            );
          }
          return _textResponse(
            '',
            statusCode: 302,
            headers: const <String, String>{
              'location': 'https://evil.example/cb?token=$secretRedirectToken',
            },
          );
        }),
      );

      await api.request(AiKind.translation);
      Object? caughtError;
      try {
        await api.status(AiKind.translation);
      } catch (e) {
        caughtError = e;
      }

      expect(caughtError, isA<AiApiException>());
      expect(logs, isNotEmpty);

      final combined = '${logs.join('\n')}\n$caughtError';
      expect(combined, isNot(contains('TOP_SECRET_COOKIE_VALUE_999')));
      expect(combined, isNot(contains('NEW_SECRET_SET_COOKIE_888')));
      expect(combined, isNot(contains(secretRedirectToken)));
      expect(combined, isNot(contains(secretErrBody)));
      expect(combined, isNot(contains('evil.example')));
      expect(combined, isNot(contains('https://')));
    });

    test(
        'never leaks sensitive redirect URLs, signed result URLs, or '
        'transport error URLs in logs or exceptions', () async {
      const secretColorUrl =
          'https://img4.wnimg2.cfd/data/color/2588/65/001.jpg?sign=SECRET_COLOR_SIGN_555&t=1700000000';
      const secretErrUrl =
          'https://secret-login.example/auth?k=SECRET_ERR_URL_333';
      const secretClientUrl =
          'https://mirror-a.example/index.php?ctl=photos&token=SECRET_CLIENT_URL_444';
      const secretRedirectHost = 'sensitive-target.evil.example';
      const secretRedirectToken = 'SECRET_REDIRECT_TOKEN_777';

      final logs = <String>[];
      var call = 0;
      final api = AiApi(
        host: _mirrorA,
        aid: 405,
        sessionStore: _InMemorySessionStore(),
        log: logs.add,
        client: MockClient((request) async {
          call++;
          if (call == 1) {
            return _jsonResponse(<String, dynamic>{
              'ok': 1,
              'state': 'done',
              'pages': <String, dynamic>{
                'data/2588/65/001.jpg': <String, dynamic>{
                  'url': secretColorUrl,
                },
              },
            });
          }
          if (call == 2) {
            return _jsonResponse(<String, dynamic>{
              'ok': 0,
              'login': 1,
              'err': 'login via $secretErrUrl',
            });
          }
          if (call == 3) {
            throw http.ClientException(
              'Connection reset for $secretClientUrl',
              Uri.parse(secretClientUrl),
            );
          }
          return _textResponse(
            '',
            statusCode: 302,
            headers: const <String, String>{
              'location':
                  'https://$secretRedirectHost/cb?token=$secretRedirectToken',
            },
          );
        }),
      );

      final colorRes = await api.result(AiKind.color);
      expect(colorRes['ok'], isTrue);

      final loginRes = await api.status(AiKind.translation);
      expect(loginRes['ok'], isFalse);
      expect(loginRes['state'], 'login');
      expect(loginRes['err'], 'login via $secretErrUrl');

      Object? clientError;
      try {
        await api.status(AiKind.color);
      } catch (e) {
        clientError = e;
      }
      expect(
        clientError,
        isA<AiApiException>().having((e) => e.kind, 'kind', AiErrorKind.network),
      );

      Object? redirectError;
      try {
        await api.status(AiKind.translation);
      } catch (e) {
        redirectError = e;
      }
      expect(
        redirectError,
        isA<AiApiException>().having(
          (e) => e.kind,
          'kind',
          AiErrorKind.crossOriginBlocked,
        ),
      );

      final combined = '${logs.join('\n')}\n$clientError\n$redirectError';
      expect(combined, isNot(contains('SECRET_COLOR_SIGN_555')));
      expect(combined, isNot(contains('img4.wnimg2.cfd')));
      expect(combined, isNot(contains('SECRET_ERR_URL_333')));
      expect(combined, isNot(contains('secret-login.example')));
      expect(combined, isNot(contains('SECRET_CLIENT_URL_444')));
      expect(combined, isNot(contains(secretRedirectHost)));
      expect(combined, isNot(contains(secretRedirectToken)));
      expect(combined, isNot(contains('https://')));
    });

    test('close() closes owned client, keeps injected client, and blocks reuse',
        () async {
      final ownedSpy = _SpyHttpClient((request) async {
        return http.StreamedResponse(
          Stream<List<int>>.value(
            utf8.encode(jsonEncode(<String, dynamic>{'ok': true, 'state': 'none'})),
          ),
          200,
        );
      });
      final ownedApi = AiApi(
        host: _mirrorA,
        aid: 50,
        clientFactory: () => ownedSpy,
        sessionStore: _InMemorySessionStore(),
      );

      await ownedApi.status(AiKind.translation);
      expect(ownedSpy.sendCount, 1);
      expect(ownedSpy.closeCount, 0);

      ownedApi.close();
      ownedApi.close(); // idempotent
      expect(ownedApi.isClosed, isTrue);
      expect(ownedSpy.closeCount, 1);

      await expectLater(
        ownedApi.status(AiKind.translation),
        throwsStateError,
      );
      await expectLater(
        ownedApi.request(AiKind.color),
        throwsStateError,
      );
      await expectLater(
        ownedApi.result(AiKind.translation),
        throwsStateError,
      );
      expect(ownedSpy.sendCount, 1);

      final injectedSpy = _SpyHttpClient((request) async {
        return http.StreamedResponse(
          Stream<List<int>>.value(
            utf8.encode(jsonEncode(<String, dynamic>{'ok': true, 'state': 'none'})),
          ),
          200,
        );
      });
      final injectedApi = AiApi(
        host: _mirrorA,
        aid: 51,
        client: injectedSpy,
        sessionStore: _InMemorySessionStore(),
      );

      await injectedApi.status(AiKind.color);
      injectedApi.close();
      expect(injectedSpy.closeCount, 0);
      injectedSpy.close();
    });
  });
}
