// Offline regression tests for +43 account favorites delete-ID binding,
// folder discovery/readback consistency, and explicit save_fav form guards.
// Synthetic cookies and pages only; no live network, real account, or device.
import 'dart:convert' show utf8;

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/account.dart' as account;

const String _origin = 'https://www.wnacg.example';

class _MemSessionStore implements account.SessionStore {
  final Map<String, String> entries = <String, String>{};

  @override
  Future<String?> readCookie(String origin) async =>
      entries[account.normalizeHttpsOrigin(origin)];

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

http.Response _resp(
  String body, {
  int statusCode = 200,
  Map<String, String> headers = const <String, String>{},
}) {
  return http.Response.bytes(
    utf8.encode(body),
    statusCode,
    headers: <String, String>{
      'content-type': 'text/html; charset=utf-8',
      ...headers,
    },
  );
}

Future<account.AccountService> _authedService(
  Future<http.Response> Function(http.Request request) handler,
) async {
  final store = _MemSessionStore();
  await store.writeCookie(_origin, 'MPIC_AUTH=synth_tok_43');
  return account.AccountService(
    store: store,
    client: MockClient((request) async {
      expect(request.url.origin, _origin);
      expect(request.followRedirects, isFalse);
      if (request.url.path == '/users-login.html') {
        return _resp(
          '',
          statusCode: 302,
          headers: const <String, String>{'location': '/users-users_fav.html'},
        );
      }
      return handler(request);
    }),
  );
}

void main() {
  tearDown(() {
    account.resetAccountServiceForTest();
  });

  group('Per-card favouriteId extraction & trusted card binding (+43)', () {
    test(
      'extracts verified delete IDs from onclick, javascript: href, query-style fav_del, data-href/data-url, form[action], and div.asTB cards',
      () async {
        final service = await _authedService((request) async {
          if (request.url.path == '/users-users_fav.html') {
            return _resp('''
            <html><body>
              <a href="/users-logout.html">退出登錄</a>
              <div class="asTB">
                <div class="pic"><a href="/photos-index-aid-1001.html" title="Onclick Card">Onclick Card</a></div>
                <div class="ops">
                  <a href="javascript:void(0)" onclick="Mui.box.show('/users-fav_del-aid-9101.html')">刪除</a>
                </div>
              </div>
              <div class="asTB">
                <a href="/photos-index-aid-1002.html" title="JsHref Card">JsHref Card</a>
                <a href="javascript:location.href='/users-fav_del-aid-9102.html'">刪除</a>
              </div>
              <div class="fav_item">
                <a href="/photos-index-aid-1003.html" title="QueryDel Card">QueryDel Card</a>
                <a href="/?ctl=users&amp;act=fav_del&amp;aid=9103">刪除</a>
              </div>
              <div class="fav_item">
                <a href="/photos-index-aid-1004.html" title="DataUrl Card">DataUrl Card</a>
                <button type="button" data-url="/users-fav_del-aid-9104.html">刪除</button>
              </div>
              <div class="fav_item">
                <a href="/photos-index-aid-1005.html" title="FormDel Card">FormDel Card</a>
                <form action="/users-fav_del-aid-9105.html" method="post">
                  <button type="submit">刪除</button>
                </form>
              </div>
            </body></html>
            ''');
          }
          return _resp('not found', statusCode: 404);
        });

        final res = await service.favoriteList(
          host: _origin,
          partitionId: 0,
          page: 1,
        );
        expect(
          res.comics.map((c) => (c.id, c.favouriteId)).toList(),
          equals(<(int, int)>[
            (1001, 9101),
            (1002, 9102),
            (1003, 9103),
            (1004, 9104),
            (1005, 9105),
          ]),
        );
      },
    );

    test(
      'preceding sidebar, recommendation (.ar_wrap), header, or loose mention never masks trusted card delete ID',
      () async {
        // Case 1: .fav_list present with preceding aside, header, .ar_wrap, and loose banner.
        final serviceWithList = await _authedService((request) async {
          if (request.url.path == '/users-users_fav.html') {
            return _resp('''
            <html><body>
              <header><a href="/photos-index-aid-2001.html">Header Link</a></header>
              <a href="/users-logout.html">退出登錄</a>
              <aside class="recommendation_sidebar">
                <a href="/photos-index-aid-2002.html">Sidebar Rec</a>
                <a href="/photos-index-aid-2099.html">Sidebar Only</a>
              </aside>
              <div class="ar_wrap">
                <div class="gallary_wrap">
                  <li class="gallary_item">
                    <a href="/photos-index-aid-2003.html">Related Rec</a>
                  </li>
                </div>
              </div>
              <div class="top_banner">
                <a href="/photos-index-aid-2004.html">Loose Banner</a>
              </div>
              <ul class="fav_list">
                <li class="gallary_item">
                  <a href="/photos-index-aid-2001.html" title="Shelf 1">Shelf 1</a>
                  <a href="/users-fav_del-aid-9201.html">刪除</a>
                </li>
                <li class="gallary_item">
                  <a href="/photos-index-aid-2002.html" title="Shelf 2">Shelf 2</a>
                  <a href="/users-fav_del-aid-9202.html">刪除</a>
                </li>
                <li class="gallary_item">
                  <a href="/photos-index-aid-2003.html" title="Shelf 3">Shelf 3</a>
                  <a href="/users-fav_del-aid-9203.html">刪除</a>
                </li>
                <li class="gallary_item">
                  <a href="/photos-index-aid-2004.html" title="Shelf 4">Shelf 4</a>
                  <a href="/users-fav_del-aid-9204.html">刪除</a>
                </li>
              </ul>
            </body></html>
            ''');
          }
          return _resp('not found', statusCode: 404);
        });

        final list1 = await serviceWithList.favoriteList(
          host: _origin,
          partitionId: 0,
          page: 1,
        );
        expect(
          list1.comics.map((c) => (c.id, c.title, c.favouriteId)).toList(),
          equals(<(int, String, int)>[
            (2001, 'Shelf 1', 9201),
            (2002, 'Shelf 2', 9202),
            (2003, 'Shelf 3', 9203),
            (2004, 'Shelf 4', 9204),
          ]),
        );

        // Case 2: No .fav_list wrapper; earlier unclassed mention upgraded by later .asTB card.
        final serviceNoList = await _authedService((request) async {
          if (request.url.path == '/users-users_fav.html') {
            return _resp('''
            <html><body>
              <a href="/users-logout.html">退出登錄</a>
              <div class="recent_tip">
                <a href="/photos-index-aid-2101.html">Recent Mention</a>
              </div>
              <div class="asTB">
                <a href="/photos-index-aid-2101.html" title="True Shelf Work">True Shelf Work</a>
                <a href="javascript:void(0)" onclick="Mui.box.show('/users-fav_del-aid-9301.html')">刪除</a>
              </div>
            </body></html>
            ''');
          }
          return _resp('not found', statusCode: 404);
        });

        final list2 = await serviceNoList.favoriteList(
          host: _origin,
          partitionId: 0,
          page: 1,
        );
        expect(list2.comics.length, 1);
        expect(list2.comics.single.id, 2101);
        expect(list2.comics.single.title, 'True Shelf Work');
        expect(list2.comics.single.favouriteId, 9301);
      },
    );

    test(
      'prevents cross-card capture, ambiguous multi-ID containers, #fragments, cross-origin/HTTP javascript: URLs, and never fabricates comicId',
      () async {
        final service = await _authedService((request) async {
          if (request.url.path == '/users-users_fav.html') {
            return _resp('''
            <html><body>
              <a href="/users-logout.html">退出登錄</a>
              <div class="fav_list">
                <div class="fav_item">
                  <a href="/photos-index-aid-3001.html" title="No Delete Control">No Delete Control</a>
                </div>
                <div class="fav_item">
                  <a href="/users-fav_del-aid-9991.html">Orphan Sibling Delete</a>
                </div>
                <div class="fav_item">
                  <a href="/photos-index-aid-3002.html" title="Two Conflicting IDs">Two Conflicting IDs</a>
                  <a href="/users-fav_del-aid-9302.html">刪除1</a>
                  <a href="/users-fav_del-aid-9303.html">刪除2</a>
                </div>
                <div class="fav_item">
                  <a href="/photos-index-aid-3003.html" title="Fragment Trap">Fragment Trap</a>
                  <a href="#users-fav_del-aid-9304.html">假刪除</a>
                </div>
                <div class="fav_item">
                  <a href="/photos-index-aid-3004.html" title="Js Foreign Trap">Js Foreign Trap</a>
                  <a href="javascript:location.href='https://evil.example/users-fav_del-aid-9305.html'">外站刪除</a>
                </div>
                <div class="fav_item">
                  <a href="/photos-index-aid-3005.html" title="Http Downgrade Trap">Http Downgrade Trap</a>
                  <a href="javascript:void(0)" onclick="location.href='http://www.wnacg.example/users-fav_del-aid-9306.html'">降級刪除</a>
                </div>
                <div class="fav_item">
                  <a href="/photos-index-aid-3006.html" title="Unverified Js Fn">Unverified Js Fn</a>
                  <a href="javascript:void(0)" onclick="del_fav(9307)">猜測腳本</a>
                </div>
              </div>
            </body></html>
            ''');
          }
          return _resp('not found', statusCode: 404);
        });

        final res = await service.favoriteList(
          host: _origin,
          partitionId: 0,
          page: 1,
        );
        expect(
          res.comics.map((c) => (c.id, c.favouriteId)).toList(),
          equals(<(int, int)>[
            (3001, 0),
            (3002, 0),
            (3003, 0),
            (3004, 0),
            (3005, 0),
            (3006, 0),
          ]),
        );
      },
    );
  });

  group('deleteFavourite target binding & confirmation handling (+43)', () {
    test(
      'submits only target-bound confirm form and rejects mismatched, unbound, conflicting-hidden, and cross-origin confirm forms',
      () async {
        // 1. Valid target-bound confirm form submits once with hidden CSRF fields.
        {
          final calls = <String>[];
          Map<String, String>? posted;
          final service = await _authedService((request) async {
            calls.add('${request.method} ${request.url.path}');
            if (request.url.path == '/users-fav_del-aid-4100.html' &&
                request.method == 'GET') {
              return _resp('''
              <html><body>
                <a href="/users-logout.html">退出登錄</a>
                <form action="/users-fav_del-aid-4100.html" method="post">
                  <input type="hidden" name="csrf" value="del_tok" />
                  <button type="submit">確認刪除</button>
                </form>
              </body></html>
              ''');
            }
            if (request.url.path == '/users-fav_del-aid-4100.html' &&
                request.method == 'POST') {
              posted = request.bodyFields;
              return _resp('刪除收藏成功');
            }
            return _resp('not found', statusCode: 404);
          });

          await service.deleteFavourite(host: _origin, favouriteId: 4100);
          expect(
            calls,
            equals(<String>[
              'GET /users-fav_del-aid-4100.html',
              'POST /users-fav_del-aid-4100.html',
            ]),
          );
          expect(posted, equals(<String, String>{'csrf': 'del_tok'}));
        }

        // 2. Wrong target ID, unbound form, or conflicting hidden aid -> unsupportedRoute, 0 POSTs.
        for (final badConfirmHtml in const <String>[
          '<html><body><a href="/users-logout.html">退出</a><form action="/users-fav_del-aid-9999.html" method="post"><button type="submit">確認</button></form></body></html>',
          '<html><body><a href="/users-logout.html">退出</a><form action="/users-fav_del.html" method="post"><input type="hidden" name="csrf" value="c1" /><button type="submit">確認</button></form></body></html>',
          '<html><body><a href="/users-logout.html">退出</a><form action="/users-fav_del-aid-4101.html" method="post"><input type="hidden" name="aid" value="9999" /><button type="submit">確認</button></form></body></html>',
        ]) {
          var postCount = 0;
          final service = await _authedService((request) async {
            if (request.method == 'POST') postCount++;
            return _resp(badConfirmHtml);
          });
          await expectLater(
            service.deleteFavourite(host: _origin, favouriteId: 4101),
            throwsA(
              isA<account.AccountException>().having(
                (e) => e.kind,
                'kind',
                account.AccountErrorKind.unsupportedRoute,
              ),
            ),
            reason:
                'Must refuse mismatched/unbound confirm form: $badConfirmHtml',
          );
          expect(postCount, 0);
        }

        // 3. Cross-origin confirm form -> crossOriginBlocked, 0 POSTs.
        {
          var postCount = 0;
          final service = await _authedService((request) async {
            if (request.method == 'POST') postCount++;
            return _resp('''
            <html><body>
              <a href="/users-logout.html">退出</a>
              <form action="https://evil.example/users-fav_del-aid-4102.html" method="post">
                <button type="submit">確認</button>
              </form>
            </body></html>
            ''');
          });
          await expectLater(
            service.deleteFavourite(host: _origin, favouriteId: 4102),
            throwsA(
              isA<account.AccountException>().having(
                (e) => e.kind,
                'kind',
                account.AccountErrorKind.crossOriginBlocked,
              ),
            ),
          );
          expect(postCount, 0);
        }
      },
    );

    test(
      '302 redirect to favorites list never submits another item fav_del form and rejects silent no-op redirect when target remains',
      () async {
        // 1. Redirected list contains another item's fav_del form -> must NOT submit it.
        {
          final calls = <String>[];
          final service = await _authedService((request) async {
            calls.add('${request.method} ${request.url.path}');
            if (request.url.path == '/users-fav_del-aid-4201.html') {
              return _resp(
                '',
                statusCode: 302,
                headers: const <String, String>{
                  'location': '/users-users_fav.html',
                },
              );
            }
            if (request.url.path == '/users-users_fav.html') {
              return _resp('''
              <html><body>
                <a href="/users-logout.html">退出</a>
                <ul class="fav_list">
                  <li class="gallary_item">
                    <a href="/photos-index-aid-8002.html" title="Other Item">Other Item</a>
                    <form action="/users-fav_del-aid-4202.html" method="post">
                      <button type="submit">刪除</button>
                    </form>
                  </li>
                </ul>
              </body></html>
              ''');
            }
            return _resp('not found', statusCode: 404);
          });

          await service.deleteFavourite(host: _origin, favouriteId: 4201);
          expect(
            calls,
            equals(<String>[
              'GET /users-fav_del-aid-4201.html',
              'GET /users-users_fav.html',
            ]),
          );
        }

        // 2. Redirected list STILL contains target fav_del-aid-4203 -> reject as unconfirmed.
        {
          final service = await _authedService((request) async {
            if (request.url.path == '/users-fav_del-aid-4203.html') {
              return _resp(
                '',
                statusCode: 302,
                headers: const <String, String>{
                  'location': '/users-users_fav.html',
                },
              );
            }
            if (request.url.path == '/users-users_fav.html') {
              return _resp('''
              <html><body>
                <a href="/users-logout.html">退出</a>
                <ul class="fav_list">
                  <li class="gallary_item">
                    <a href="/photos-index-aid-8003.html" title="Still There">Still There</a>
                    <a href="/users-fav_del-aid-4203.html">刪除</a>
                  </li>
                </ul>
              </body></html>
              ''');
            }
            return _resp('not found', statusCode: 404);
          });

          await expectLater(
            service.deleteFavourite(host: _origin, favouriteId: 4203),
            throwsA(
              isA<account.AccountException>().having(
                (e) => e.kind,
                'kind',
                account.AccountErrorKind.invalidResponse,
              ),
            ),
          );
        }
      },
    );
  });

  group('Folder discovery, numeric-name consistency & destination readback (+43)', () {
    test(
      'favoritesPartitions, favoriteFoldersForSelection, cold favoriteList, and favoriteFolderReadback stay consistent for numeric names, -page-1, -favc_id-, and query-style folders while blocking pagination traps',
      () async {
        const rootFavHtml = '''
        <html><body>
          <a href="/users-logout.html">退出登錄</a>
          <div class="fav_sidebar">
            <a href="/users-users_fav.html">全部</a>
            <a href="/users-users_fav-c-42.html">1</a>
            <a href="/users-users_fav-page-1-c-43.html">2026</a>
            <a href="/users-users_fav-favc_id-44.html">書架四四</a>
            <a href="/?ctl=users&amp;act=users_fav&amp;c=45">查詢夾</a>
          </div>
          <div class="bare_pager">
            <a href="/users-users_fav-c-98-page-1.html">1</a>
          </div>
          <div class="paginator">
            <a href="/users-users_fav-c-97-page-1.html">1</a>
            <a href="/users-users_fav-c-99-page-2.html">2</a>
            <a href="/users-users_fav-c-96.html?Page=2">2</a>
          </div>
          <ul class="fav_list"></ul>
        </body></html>
        ''';

        final service = await _authedService((request) async {
          if (request.url.path == '/users-users_fav.html') {
            return _resp(rootFavHtml);
          }
          if (request.url.path == '/users-users_fav-c-42.html') {
            return _resp('''
            <html><body>
              <a href="/users-logout.html">退出登錄</a>
              <div class="fav_sidebar">
                <a href="/users-users_fav-c-42.html" class="active">1</a>
              </div>
              <ul class="fav_list">
                <li class="gallary_item">
                  <a href="/photos-index-aid-5042.html" title="Numeric Folder Work">Numeric Folder Work</a>
                  <a href="/users-fav_del-aid-9542.html">刪除</a>
                </li>
              </ul>
            </body></html>
            ''');
          }
          if (request.url.path == '/users-users_fav-page-1-c-43.html') {
            return _resp('''
            <html><body>
              <a href="/users-logout.html">退出登錄</a>
              <div class="asTB">
                <a href="/photos-index-aid-5043.html" title="Page1 Folder Work">Page1 Folder Work</a>
                <a href="javascript:void(0)" onclick="Mui.box.show('/users-fav_del-aid-9543.html')">刪除</a>
              </div>
            </body></html>
            ''');
          }
          if (request.url.path == '/users-users_fav-favc_id-44.html') {
            return _resp('''
            <html><body>
              <a href="/users-logout.html">退出登錄</a>
              <ul class="fav_list">
                <li class="gallary_item">
                  <a href="/photos-index-aid-5044.html" title="FavcId Path Work">FavcId Path Work</a>
                  <a href="/?ctl=users&amp;act=fav_del&amp;aid=9544">刪除</a>
                </li>
              </ul>
            </body></html>
            ''');
          }
          if (request.url.path == '/' &&
              request.url.queryParameters['ctl'] == 'users' &&
              request.url.queryParameters['act'] == 'users_fav' &&
              request.url.queryParameters['c'] == '45') {
            return _resp('''
            <html><body>
              <a href="/users-logout.html">退出登錄</a>
              <ul class="fav_list">
                <li class="gallary_item">
                  <a href="/photos-index-aid-5045.html" title="Query Folder Work">Query Folder Work</a>
                  <a href="/users-fav_del-aid-9545.html">刪除</a>
                </li>
              </ul>
            </body></html>
            ''');
          }
          return _resp('not found', statusCode: 404);
        });

        // Cold favoriteList for numeric folder "1" (id: 42) succeeds without prior discovery.
        final coldNumeric = await service.favoriteList(
          host: _origin,
          partitionId: 42,
          page: 1,
        );
        expect(coldNumeric.comics.single.id, 5042);
        expect(coldNumeric.comics.single.favouriteId, 9542);

        // favoritesPartitions() matches favoriteFoldersForSelection() and excludes pagination traps.
        account.configureAccountServiceForTest(service);
        final viaDefault = await account.favoritesPartitions(host: _origin);
        final viaSelection = await account.favoriteFoldersForSelection(
          host: _origin,
        );
        final expectedFolders = <(int, String)>[
          (42, '1'),
          (43, '2026'),
          (44, '書架四四'),
          (45, '查詢夾'),
        ];
        expect(
          viaDefault.partitionList.map((p) => (p.id, p.name)).toList(),
          equals(expectedFolders),
        );
        expect(
          viaSelection.partitionList.map((p) => (p.id, p.name)).toList(),
          equals(expectedFolders),
        );

        // Strict destination readback works across -page-1 + .asTB/onclick, -favc_id-, and query folders.
        final rb43 = await account.favoriteFolderReadback(
          host: _origin,
          partitionId: 43,
        );
        expect(rb43.comics.single.id, 5043);
        expect(rb43.comics.single.favouriteId, 9543);

        final rb44 = await account.favoriteFolderReadback(
          host: _origin,
          partitionId: 44,
        );
        expect(rb44.comics.single.id, 5044);
        expect(rb44.comics.single.favouriteId, 9544);

        final rb45 = await account.favoriteFolderReadback(
          host: _origin,
          partitionId: 45,
        );
        expect(rb45.comics.single.id, 5045);
        expect(rb45.comics.single.favouriteId, 9545);
      },
    );

    test(
      'favoriteFolderReadback rejects contradictory data-favcid active markers',
      () async {
        final service = await _authedService((request) async {
          if (request.url.path == '/users-users_fav.html') {
            return _resp('''
            <html><body>
              <a href="/users-logout.html">退出</a>
              <div class="fav_sidebar">
                <a href="/users-users_fav-c-42.html">1</a>
                <a href="/users-users_fav-c-21.html">其他夾</a>
              </div>
              <ul class="fav_list"></ul>
            </body></html>
            ''');
          }
          if (request.url.path == '/users-users_fav-c-42.html') {
            return _resp('''
            <html><body>
              <a href="/users-logout.html">退出</a>
              <div class="fav_sidebar">
                <span class="active" data-favcid="21">其他夾</span>
              </div>
              <ul class="fav_list">
                <li class="gallary_item">
                  <a href="/photos-index-aid-5501.html" title="Work">Work</a>
                  <a href="/users-fav_del-aid-9551.html">刪除</a>
                </li>
              </ul>
            </body></html>
            ''');
          }
          return _resp('not found', statusCode: 404);
        });

        await expectLater(
          service.favoriteList(
            host: _origin,
            partitionId: 42,
            page: 1,
            verifySelectedFolder: true,
          ),
          throwsA(
            isA<account.AccountException>().having(
              (e) => e.kind,
              'kind',
              account.AccountErrorKind.invalidResponse,
            ),
          ),
        );
      },
    );
  });

  group('Explicit favoriteComic save_fav legacy form & POST guards (+43)', () {
    test(
      'rejects GET-method save_fav forms, non-partition fav_* hidden fields, conflicting hidden/query folder IDs, and conflicting hidden aid with zero writes',
      () async {
        // 1. GET-method or omitted-method save_fav form -> unsupportedRoute, 0 follow-up requests.
        for (final getFormHtml in const <String>[
          '<html><body><form action="/users-save_fav-id-6100.html" method="get"><select name="favc_id"><option value="20">A</option></select></form></body></html>',
          '<html><body><form action="/users-save_fav-id-6100.html"><select name="favc_id"><option value="20">A</option></select></form></body></html>',
        ]) {
          var reqCount = 0;
          final service = await _authedService((request) async {
            reqCount++;
            return _resp(getFormHtml);
          });
          await expectLater(
            service.favoriteComic(
              host: _origin,
              comicId: 6100,
              partitionId: 20,
            ),
            throwsA(
              isA<account.AccountException>().having(
                (e) => e.kind,
                'kind',
                account.AccountErrorKind.unsupportedRoute,
              ),
            ),
          );
          expect(reqCount, 1);
        }

        // 2. Non-partition fav_csrf hidden field, conflicting hidden favc_id,
        //    conflicting action query ?favc_id=10, conflicting hidden cid alongside select,
        //    and conflicting hidden aid -> invalidResponse, 0 POSTs.
        for (final badBindHtml in const <String>[
          '<html><body><form action="/users-save_fav-id-6101.html" method="post"><input type="hidden" name="fav_csrf" value="tok1" /></form></body></html>',
          '<html><body><form action="/users-save_fav-id-6101.html" method="post"><input type="hidden" name="favc_id" value="10" /></form></body></html>',
          '<html><body><form action="/users-save_fav-id-6101.html?favc_id=10" method="post"><select name="favc_id"><option value="20">B</option></select></form></body></html>',
          '<html><body><form action="/users-save_fav-id-6101.html" method="post"><input type="hidden" name="cid" value="10" /><select name="favc_id"><option value="20">B</option></select></form></body></html>',
          '<html><body><form action="/users-save_fav-id-6101.html" method="post"><input type="hidden" name="aid" value="9999" /><select name="favc_id"><option value="20">B</option></select></form></body></html>',
        ]) {
          var postCount = 0;
          final service = await _authedService((request) async {
            if (request.method == 'POST') postCount++;
            return _resp(badBindHtml);
          });
          await expectLater(
            service.favoriteComic(
              host: _origin,
              comicId: 6101,
              partitionId: 20,
            ),
            throwsA(
              isA<account.AccountException>().having(
                (e) => e.kind,
                'kind',
                account.AccountErrorKind.invalidResponse,
              ),
            ),
            reason: 'Must reject unsafe/conflicting form binding: $badBindHtml',
          );
          expect(postCount, 0);
        }
      },
    );

    test(
      'binds matching radio field name and empty/matching hidden favc_id cleanly via POST',
      () async {
        // 1. Two partition radio groups: binds the matched radio's own field name.
        {
          Map<String, String>? posted;
          final service = await _authedService((request) async {
            if (request.method == 'GET') {
              return _resp('''
              <html><body>
                <form action="/users-save_fav-id-6201.html" method="post">
                  <input type="hidden" name="fav_csrf" value="keep_csrf" />
                  <input type="radio" name="cid" value="10" />
                  <input type="radio" name="favc_id" value="20" />
                </form>
              </body></html>
              ''');
            }
            posted = request.bodyFields;
            return _resp('{"ret": true}');
          });

          await service.favoriteComic(
            host: _origin,
            comicId: 6201,
            partitionId: 20,
          );
          expect(
            posted,
            equals(<String, String>{'fav_csrf': 'keep_csrf', 'favc_id': '20'}),
          );
        }

        // 2. Empty hidden favc_id preserves CSRF token and binds explicit partitionId.
        {
          Map<String, String>? posted;
          final service = await _authedService((request) async {
            if (request.method == 'GET') {
              return _resp('''
              <html><body>
                <form action="/users-save_fav-id-6202.html" method="post">
                  <input type="hidden" name="fav_token" value="keep_tok" />
                  <input type="hidden" name="favc_id" value="" />
                </form>
              </body></html>
              ''');
            }
            posted = request.bodyFields;
            return _resp('{"ret": true}');
          });

          await service.favoriteComic(
            host: _origin,
            comicId: 6202,
            partitionId: 33,
          );
          expect(
            posted,
            equals(<String, String>{'fav_token': 'keep_tok', 'favc_id': '33'}),
          );
        }
      },
    );
  });
}
