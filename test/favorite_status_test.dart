// Offline tests for bounded single-work favorite status lookup.
// Synthetic cookies/pages only; no real account, network, or device.
import 'dart:async';
import 'dart:convert' show utf8;

import 'package:flutter_test/flutter_test.dart';
import 'package:html/parser.dart' as html_parser;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/backend/favorite_membership.dart' as fm;
import 'package:wnacg/backend/favorite_status.dart';
import 'package:wnacg/basic/entities.dart';

const String _originA = 'https://status-a.example.test';

class _MemorySessionStore implements account.SessionStore {
  final Map<String, String> entries = <String, String>{};

  @override
  Future<String?> readCookie(String origin) async {
    return entries[account.normalizeHttpsOrigin(origin)];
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

http.Response _utf8Resp(
  String body, {
  int status = 200,
  String? location,
}) {
  return http.Response.bytes(
    utf8.encode(body),
    status,
    headers: location == null
        ? const <String, String>{'content-type': 'text/html; charset=utf-8'}
        : <String, String>{
            'content-type': 'text/html; charset=utf-8',
            'location': location,
          },
  );
}

String _jsLiteral(Object value) {
  if (value is String) {
    final escaped = value.replaceAll('\\', '\\\\').replaceAll("'", "\\'");
    return "'$escaped'";
  }
  return '$value';
}

String _slideHtml({
  required Object aid,
  Object? sid,
  required Object fav,
  required Object logged,
  String? saveFavUrl,
  String? favDelUrl,
}) {
  final entries = <String>[
    if (sid != null) 'sid: ${_jsLiteral(sid)}',
    'aid: ${_jsLiteral(aid)}',
    'fav: ${_jsLiteral(fav)}',
    'logged: ${_jsLiteral(logged)}',
    if (saveFavUrl != null) 'saveFavUrl: ${_jsLiteral(saveFavUrl)}',
    if (favDelUrl != null) 'favDelUrl: ${_jsLiteral(favDelUrl)}',
  ];
  return '<html><body><script>window.mReader.cfg = {'
      '${entries.join(', ')}'
      '};</script></body></html>';
}

String _validSlide(
  int id, {
  Object fav = 1,
  Object logged = 1,
  Object? sid = 0,
  String? saveFavUrl,
  String? favDelUrl,
}) {
  return _slideHtml(
    aid: id,
    sid: sid,
    fav: fav,
    logged: logged,
    saveFavUrl: saveFavUrl ?? '/users-save_fav-id-$id.html',
    favDelUrl: favDelUrl ?? '/users-fav_del-aid-$id.html',
  );
}

const String _userCenterHtml = '''
<html><body>
  <div class="user_name">SameName</div>
  <a href="/users-users_fav.html">我的收藏</a>
  <a href="/users-logout.html">退出</a>
</body></html>''';

String _favoritesPageHtml({int maxPage = 1}) {
  final pager = maxPage > 1
      ? '<div class="paginator">'
            '<a href="/users-users_fav-page-$maxPage.html">$maxPage</a>'
            '</div>'
      : '';
  return '''
<html><body>
  <div class="user_name">SameName</div>
  <a href="/users-logout.html">退出</a>
  <ul class="fav_list">
    <li class="gallary_item">
      <a href="/photos-index-aid-999.html" title="Work 999">Work 999</a>
    </li>
  </ul>
  $pager
</body></html>''';
}

void main() {
  tearDown(() {
    fm.resetFavoriteMembershipForTest();
    account.resetAccountServiceForTest();
  });

  group('verified slide mReader.cfg status parsing', () {
    test(
      'returns true/false only for explicit logged same-work standalone evidence',
      () async {
        final store = _MemorySessionStore();
        final log = <String>[];
        final service = account.AccountService(
          store: store,
          client: MockClient((request) async {
            log.add('${request.method} ${request.url}');
            final id = _slideId(request.url.path);
            if (id == 100) return _utf8Resp(_validSlide(100));
            if (id == 101) return _utf8Resp(_validSlide(101, fav: 0));
            if (id == 102) {
              return _utf8Resp(_validSlide(102, fav: true, logged: true));
            }
            if (id == 103) {
              return _utf8Resp(_validSlide(103, fav: false, logged: true));
            }
            return _utf8Resp('not found', status: 404);
          }),
        );
        store.entries[account.normalizeHttpsOrigin(_originA)] = 'sid=acct';
        final token = service.currentSessionToken(host: _originA);

        expect(
          await service.favoriteStatus(
            host: _originA,
            comicId: 100,
            expectedSession: token,
          ),
          isTrue,
        );
        expect(
          await service.favoriteStatus(
            host: _originA,
            comicId: 101,
            expectedSession: token,
          ),
          isFalse,
        );
        expect(
          await service.favoriteStatus(
            host: _originA,
            comicId: 102,
            expectedSession: token,
          ),
          isTrue,
        );
        expect(
          await service.favoriteStatus(
            host: _originA,
            comicId: 103,
            expectedSession: token,
          ),
          isFalse,
        );

        // Read-only: only the exact slide route is ever requested.
        expect(log, hasLength(4));
        for (final entry in log) {
          expect(entry, startsWith('GET $_originA/photos-slide-aid-'));
          expect(entry, isNot(contains('save_fav')));
          expect(entry, isNot(contains('fav_del')));
          expect(entry, isNot(contains('addfav')));
        }
      },
    );

    test(
      'guest, malformed, ambiguous, wrong item/series, challenge, and cross-origin remain unknown',
      () async {
        final store = _MemorySessionStore();
        final log = <String>[];
        final bodies = <int, String>{
          200: _validSlide(200, logged: 0, fav: 0),
          201: _validSlide(201, logged: false, fav: true),
          202: '<html><body><script>window.mReader.cfg = {'
              'aid: 202, fav: 1, logged: 1, '
              "saveFavUrl: '/users-save_fav-id-202.html'};"
              '</script></body></html>',
          203: '<html><body><script>window.mReader.cfg = {'
              'aid: 203, aid: 203, fav: 1, logged: 1, '
              "saveFavUrl: '/users-save_fav-id-203.html'};"
              '</script></body></html>',
          204: _slideHtml(
            aid: 204,
            fav: 1,
            logged: 1,
            saveFavUrl: '/users-save_fav-id-999.html',
            favDelUrl: '/users-fav_del-aid-204.html',
          ),
          205: _slideHtml(
            aid: 206,
            fav: 1,
            logged: 1,
            saveFavUrl: '/users-save_fav-id-205.html',
            favDelUrl: '/users-fav_del-aid-205.html',
          ),
          206: _validSlide(
            206,
            favDelUrl: '/users-fav_del-aid-999.html',
          ),
          207: _validSlide(207, sid: 500),
          208: _validSlide(
            208,
            saveFavUrl: 'https://evil.example.test/users-save_fav-id-208.html',
          ),
          209: '<html><body>cf-browser-verification ${
            _validSlide(209)
          }</body></html>',
          210: _validSlide(210, fav: 'yes'),
          211: _validSlide(211, logged: 2),
          212: _slideHtml(
            aid: '212',
            fav: 1,
            logged: 1,
            saveFavUrl: '/users-save_fav-id-212.html',
            favDelUrl: '/users-fav_del-aid-212.html',
          ),
        };
        final service = account.AccountService(
          store: store,
          client: MockClient((request) async {
            log.add('${request.method} ${request.url}');
            if (request.url.path == '/photos-slide-aid-214-sid-213.html') {
              // 200 chapter slide page with valid-looking cfg but wrong URI.
              return _utf8Resp(_validSlide(214));
            }
            if (request.url.path == '/photos-slide-aid-216-sid-999.html') {
              // 200 series page whose cfg aid matches the requested work but
              // the final URI is not the standalone slide route.
              return _utf8Resp(_validSlide(216));
            }
            final id = _slideId(request.url.path);
            if (id == 213) {
              // Series slide redirects to a chapter slide.
              return _utf8Resp(
                '',
                status: 302,
                location: '/photos-slide-aid-214-sid-213.html',
              );
            }
            if (id == 214) return _utf8Resp(_validSlide(214));
            if (id == 215) {
              return _utf8Resp(
                '',
                status: 302,
                location: 'https://evil.example.test/photos-slide-aid-215.html',
              );
            }
            if (id == 216) {
              return _utf8Resp(
                '',
                status: 302,
                location: '/photos-slide-aid-216-sid-999.html',
              );
            }
            final body = id == null ? null : bodies[id];
            if (body != null) return _utf8Resp(body);
            return _utf8Resp('not found', status: 404);
          }),
        );
        store.entries[account.normalizeHttpsOrigin(_originA)] = 'sid=acct';
        final token = service.currentSessionToken(host: _originA);

        for (final id in <int>[
          200,
          201,
          202,
          203,
          204,
          205,
          206,
          207,
          208,
          209,
          210,
          211,
          213,
          216,
        ]) {
          expect(
            await service.favoriteStatus(
              host: _originA,
              comicId: id,
              expectedSession: token,
            ),
            isNull,
            reason: 'expected unknown for slide $id',
          );
        }

        // Quoted numeric aid is still an explicit matching work identity.
        expect(
          await service.favoriteStatus(
            host: _originA,
            comicId: 212,
            expectedSession: token,
          ),
          isTrue,
        );

        // Cross-origin redirect is blocked before forwarding cookies.
        await expectLater(
          service.favoriteStatus(
            host: _originA,
            comicId: 215,
            expectedSession: token,
          ),
          throwsA(
            isA<account.AccountException>().having(
              (e) => e.kind,
              'kind',
              account.AccountErrorKind.crossOriginBlocked,
            ),
          ),
        );

        expect(log.where((e) => e.contains('evil.example.test')), isEmpty);
        for (final entry in log) {
          expect(entry, startsWith('GET '));
          expect(entry, isNot(contains('save_fav')));
          expect(entry, isNot(contains('fav_del')));
        }
      },
    );

    test(
      'guest/login redirect/challenge/401 map to unknown while stale sessions and invalid origins still reject',
      () async {
        final store = _MemorySessionStore();
        final log = <String>[];
        final service = account.AccountService(
          store: store,
          client: MockClient((request) async {
            log.add('${request.method} ${request.url}');
            if (request.url.path == '/photos-slide-aid-420.html') {
              return _utf8Resp(
                '<html><body>cf-browser-verification</body></html>',
                status: 403,
              );
            }
            if (request.url.path == '/photos-slide-aid-421.html') {
              return _utf8Resp(
                '',
                status: 302,
                location: '/users-login.html',
              );
            }
            if (request.url.path == '/photos-slide-aid-422.html') {
              return _utf8Resp('login required', status: 401);
            }
            if (request.url.path == '/photos-slide-aid-423.html') {
              return _utf8Resp('<html><body>请先登录</body></html>');
            }
            return _utf8Resp('not found', status: 404);
          }),
        );

        // No persisted session is guest/unknown, not false.
        expect(
          await service.favoriteStatus(host: _originA, comicId: 420),
          isNull,
        );
        expect(log, isEmpty);

        store.entries[account.normalizeHttpsOrigin(_originA)] = 'sid=acct';
        final token = service.currentSessionToken(host: _originA);
        for (final id in <int>[420, 421, 422, 423]) {
          expect(
            await service.favoriteStatus(
              host: _originA,
              comicId: id,
              expectedSession: token,
            ),
            isNull,
            reason: 'expected unknown for slide $id',
          );
        }
        expect(log, hasLength(4));

        // Invalid origins still throw explicitly.
        await expectLater(
          service.favoriteStatus(
            host: 'http://insecure.example.test',
            comicId: 100,
            expectedSession: token,
          ),
          throwsA(
            isA<account.AccountException>().having(
              (e) => e.kind,
              'kind',
              account.AccountErrorKind.invalidHost,
            ),
          ),
        );

        // Stale sessions still throw explicitly before any I/O.
        await service.clearSession(host: _originA);
        await expectLater(
          service.favoriteStatus(
            host: _originA,
            comicId: 100,
            expectedSession: token,
          ),
          throwsA(isA<account.AccountSessionChangedException>()),
        );
        expect(log, hasLength(4));
      },
    );
  });

  group('session-scoped caching, stale guards, and bounded requests', () {
    test(
      'caches per session, coalesces stale logout, and never re-fetches cached work',
      () async {
        final store = _MemorySessionStore();
        final slideLog = <String>[];
        final slideStarted = Completer<void>();
        final slideGate = Completer<void>();
        final service = account.AccountService(
          store: store,
          client: MockClient((request) async {
            slideLog.add('${request.method} ${request.url}');
            final id = _slideId(request.url.path);
            if (id == 555) return _utf8Resp(_validSlide(555));
            if (id == 556) return _utf8Resp(_validSlide(556, fav: 0));
            if (id == 557) return _utf8Resp(_validSlide(557, logged: 0));
            if (id == 558) {
              if (!slideStarted.isCompleted) slideStarted.complete();
              await slideGate.future;
              return _utf8Resp(_validSlide(558));
            }
            return _utf8Resp('not found', status: 404);
          }),
        );
        store.entries[account.normalizeHttpsOrigin(_originA)] = 'sid=acct';
        final token = service.currentSessionToken(host: _originA);

        var page1Fetches = 0;
        final membership = fm.FavoriteMembership(
          isCurrentSession: service.isCurrentSession,
          fetchFavoriteList:
              ({
                required String host,
                required int partitionId,
                required int page,
                account.AccountSessionToken? expectedSession,
              }) async {
                page1Fetches++;
                return const FetchComicResult(
                  comics: <ComicSimple>[
                    ComicSimple(
                      id: 999,
                      cover: '',
                      title: 'Work 999',
                      favouriteId: 0,
                    ),
                  ],
                  currentPage: 1,
                  maxPage: 2,
                );
              },
          itemProbe: (tok, comicId) async {
            try {
              return await service.favoriteStatus(
                host: tok.origin,
                comicId: comicId,
                expectedSession: tok,
              );
            } catch (_) {
              return null;
            }
          },
        );

        expect(await membership.probe(token, 555), isTrue);
        expect(await membership.probe(token, 555), isTrue);
        expect(page1Fetches, 1);
        expect(slideLog, hasLength(1));

        expect(await membership.probe(token, 556), isFalse);
        expect(await membership.probe(token, 556), isFalse);
        expect(page1Fetches, 1);
        expect(slideLog, hasLength(2));
        expect(membership.contains(token, 556), isFalse);

        expect(await membership.probe(token, 557), isNull);
        expect(membership.contains(token, 557), isNull);

        // Stale in-flight slide result is discarded after logout/relogin.
        final pending = membership.probe(token, 558);
        await slideStarted.future;
        await service.clearSession(host: _originA);
        slideGate.complete();
        expect(await pending, isNull);
        expect(membership.contains(token, 558), isNull);
        expect(membership.contains(token, 555), isNull);

        // Stale token issues zero further requests.
        final countAfterLogout = slideLog.length;
        expect(await membership.probe(token, 555), isNull);
        expect(slideLog, hasLength(countAfterLogout));
        expect(membership.revision, 0);
      },
    );

    test(
      'parseFavoriteStatusFromSlideDocument matches parseFavoriteStatusFromSlideHtml',
      () {
        final originUri = Uri.parse(_originA);
        final requestUri = originUri.resolve('/photos-slide-aid-888.html');
        final favTrueHtml = _validSlide(888, fav: 1);
        final favFalseHtml = _validSlide(888, fav: 0);
        final guestHtml = _validSlide(888, logged: 0, fav: 1);
        final challengeHtml =
            '<html><body>cf-browser-verification $favTrueHtml</body></html>';

        for (final (html, expected) in <(String, bool?)>[
          (favTrueHtml, true),
          (favFalseHtml, false),
          (guestHtml, null),
          (challengeHtml, null),
        ]) {
          expect(
            parseFavoriteStatusFromSlideHtml(
              html,
              requestUri: requestUri,
              originUri: originUri,
              comicId: 888,
            ),
            expected,
          );
          expect(
            parseFavoriteStatusFromSlideDocument(
              html_parser.parse(html),
              requestUri: requestUri,
              originUri: originUri,
              comicId: 888,
              rawHtml: html,
            ),
            expected,
          );
        }
      },
    );

    test(
      'top-level membership wires the read-only slide probe and clears on logout',
      () async {
        final store = _MemorySessionStore();
        final log = <String>[];
        final service = account.AccountService(
          store: store,
          client: MockClient((request) async {
            log.add('${request.method} ${request.url}');
            if (request.url.path == '/users-login.html') {
              return _utf8Resp('', status: 302, location: '/users.html');
            }
            if (request.url.path == '/users.html') {
              return _utf8Resp(_userCenterHtml);
            }
            if (request.url.path == '/users-users_fav.html') {
              return _utf8Resp(_favoritesPageHtml(maxPage: 2));
            }
            if (request.url.path == '/photos-slide-aid-777.html') {
              return _utf8Resp(_validSlide(777));
            }
            return _utf8Resp('not found', status: 404);
          }),
        );
        account.configureAccountServiceForTest(service);
        fm.resetFavoriteMembershipForTest();
        store.entries[account.normalizeHttpsOrigin(_originA)] = 'sid=acct';
        final token = account.currentSessionToken(host: _originA);

        expect(await fm.favorites.probe(token, 777), isTrue);
        expect(fm.favorites.contains(token, 777), isTrue);
        final slideRequests = log
            .where((e) => e.contains('/photos-slide-aid-777.html'))
            .toList();
        expect(slideRequests, hasLength(1));
        expect(
          log.where(
            (e) =>
                e.contains('save_fav') ||
                e.contains('fav_del') ||
                e.contains('addfav'),
          ),
          isEmpty,
        );

        // Cached result avoids another shelf or slide request.
        final countBeforeRepeat = log.length;
        expect(await fm.favorites.probe(token, 777), isTrue);
        expect(log, hasLength(countBeforeRepeat));

        await account.clearSession(host: _originA);
        expect(fm.favorites.contains(token, 777), isNull);
        expect(await fm.favorites.probe(token, 777), isNull);
        expect(log, hasLength(countBeforeRepeat));
      },
    );
  });
}

int? _slideId(String path) {
  final match = RegExp(
    r'^/photos-slide-aid-(\d+)\.html$',
  ).firstMatch(path);
  if (match == null) return null;
  return int.tryParse(match.group(1)!);
}
