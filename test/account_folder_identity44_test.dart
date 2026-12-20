// Offline synthetic regressions for +44 favorites folder identity, pagination
// binding, select-only numeric folders, membership false positives, and
// bounded folder readback past page one. No live network or real data.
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
  await store.writeCookie(_origin, 'MPIC_AUTH=synth_tok_44');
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

String _folderPage({
  required int partitionId,
  required int comicId,
  required int favId,
  String? page2Link,
  String? selectedOptionValue,
}) {
  final pager = page2Link == null
      ? ''
      : '<div class="paginator"><a href="$page2Link">2</a></div>';
  final select = selectedOptionValue == null
      ? ''
      : '<select name="favc_id"><option value="$selectedOptionValue" selected>1</option></select>';
  return '''
<html><body>
  <a href="/users-logout.html">退出</a>
  <div class="fav_sidebar">
    <a href="/users-users_fav-c-$partitionId.html" class="active">文件夹</a>
    $select
  </div>
  <ul class="fav_list">
    <li class="gallary_item">
      <a href="/photos-index-aid-$comicId.html" title="Work $comicId">Work $comicId</a>
      <a href="/users-fav_del-aid-$favId.html">删除</a>
    </li>
  </ul>
  $pager
</body></html>
''';
}

void main() {
  tearDown(() {
    account.resetAccountServiceForTest();
  });

  group('Select-only numeric folder (+44)', () {
    test(
      'numeric "1" resolves via authoritative same-folder URL template and is read back',
      () async {
        final requestedPaths = <String>[];
        final service = await _authedService((request) async {
          requestedPaths.add(request.url.toString());
          if (request.url.path == '/users-users_fav.html') {
            return _resp('''
            <html><body>
              <a href="/users-logout.html">退出</a>
              <div class="fav_sidebar">
                <a href="/users-users_fav-c-10.html">普通夹</a>
                <select name="favc_id"><option value="42">1</option></select>
              </div>
              <ul class="fav_list"></ul>
            </body></html>
            ''');
          }
          if (request.url.path == '/users-users_fav-c-42.html') {
            return _resp(
              _folderPage(
                partitionId: 42,
                comicId: 5442,
                favId: 9442,
                selectedOptionValue: '42',
              ),
            );
          }
          return _resp('not found', statusCode: 404);
        });

        final cold = await service.favoriteList(
          host: _origin,
          partitionId: 42,
          page: 1,
        );
        expect(cold.comics.single.id, 5442);
        expect(cold.comics.single.favouriteId, 9442);

        account.configureAccountServiceForTest(service);
        final parts = await account.favoritesPartitions(host: _origin);
        expect(
          parts.partitionList.map((p) => (p.id, p.name)).toList(),
          containsAll(<(int, String)>[(10, '普通夹'), (42, '1')]),
        );
        final readback = await account.favoriteFolderReadback(
          host: _origin,
          partitionId: 42,
        );
        expect(readback.comics.single.id, 5442);
        expect(
          requestedPaths.any(
            (url) => url.contains('/users-users_fav-c-42.html'),
          ),
          isTrue,
        );
      },
    );

    test(
      'numeric "1" resolves via authoritative GET form template without guessing',
      () async {
        final service = await _authedService((request) async {
          if (request.url.path == '/users-users_fav.html' &&
              !request.url.hasQuery) {
            return _resp('''
            <html><body>
              <a href="/users-logout.html">退出</a>
              <form action="/users-users_fav.html" method="get">
                <select name="favc_id"><option value="42">1</option></select>
              </form>
              <ul class="fav_list"></ul>
            </body></html>
            ''');
          }
          if (request.url.path == '/users-users_fav.html' &&
              request.url.queryParameters['favc_id'] == '42') {
            return _resp(
              _folderPage(
                partitionId: 42,
                comicId: 5443,
                favId: 9443,
                selectedOptionValue: '42',
              ),
            );
          }
          return _resp('not found', statusCode: 404);
        });

        final readback = await service.favoriteList(
          host: _origin,
          partitionId: 42,
          page: 1,
          verifySelectedFolder: true,
        );
        expect(readback.comics.single.id, 5443);
        expect(readback.comics.single.favouriteId, 9443);
      },
    );

    test(
      'numeric selector without any template stays visible but readback is unsupported with no guessed request',
      () async {
        final requestedPaths = <String>[];
        final service = await _authedService((request) async {
          requestedPaths.add(request.url.path);
          if (request.url.path == '/users-users_fav.html') {
            return _resp('''
            <html><body>
              <a href="/users-logout.html">退出</a>
              <select name="favc_id"><option value="42">1</option></select>
              <ul class="fav_list"></ul>
            </body></html>
            ''');
          }
          return _resp('not found', statusCode: 404);
        });

        final parts = await service.favoritesPartitions(host: _origin);
        expect(
          parts.partitionList.map((p) => (p.id, p.name)).toList(),
          equals(<(int, String)>[(42, '1')]),
        );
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
              account.AccountErrorKind.unsupportedRoute,
            ),
          ),
        );
        expect(requestedPaths, isNot(contains('/users-users_fav-c-42.html')));
      },
    );

    test(
      'credentialed option URL is rejected and never cached or requested',
      () async {
        final requestedUris = <Uri>[];
        final service = await _authedService((request) async {
          requestedUris.add(request.url);
          if (request.url.path == '/users-users_fav.html') {
            return _resp('''
            <html><body>
              <a href="/users-logout.html">退出</a>
              <div class="fav_sidebar">
                <a href="https://user:pass@www.wnacg.example/users-users_fav-c-10.html">普通夹</a>
                <select name="favc_id">
                  <option value="https://user:pass@www.wnacg.example/users-users_fav-c-42.html">1</option>
                </select>
              </div>
              <ul class="fav_list"></ul>
            </body></html>
            ''');
          }
          return _resp('not found', statusCode: 404);
        });

        final parts = await service.favoritesPartitions(host: _origin);
        expect(parts.partitionList, isEmpty);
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
              account.AccountErrorKind.unsupportedRoute,
            ),
          ),
        );
        expect(
          requestedUris.any((uri) => uri.userInfo.isNotEmpty),
          isFalse,
        );
        expect(
          requestedUris.any(
            (uri) => uri.path.contains('users-users_fav-c-42.html'),
          ),
          isFalse,
        );
      },
    );

    test(
      'malformed numeric option with unrelated folder form template derives no route',
      () async {
        final requestedUrls = <String>[];
        final service = await _authedService((request) async {
          requestedUrls.add(request.url.toString());
          if (request.url.path == '/users-users_fav.html') {
            return _resp('''
            <html><body>
              <a href="/users-logout.html">退出</a>
              <form action="/users-users_fav-c-99.html" method="get">
                <select name="favc_id"><option value="42">1</option></select>
              </form>
              <ul class="fav_list"></ul>
            </body></html>
            ''');
          }
          return _resp('not found', statusCode: 404);
        });

        final parts = await service.favoritesPartitions(host: _origin);
        expect(
          parts.partitionList.map((p) => (p.id, p.name)).toList(),
          equals(<(int, String)>[(42, '1')]),
        );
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
              account.AccountErrorKind.unsupportedRoute,
            ),
          ),
        );
        expect(
          requestedUrls.any((url) => url.contains('users-users_fav-c-42')),
          isFalse,
        );
        expect(
          requestedUrls.any((url) => url.contains('users-users_fav-c-99')),
          isFalse,
        );
      },
    );
  });

  group('Pagination binding and Page case (+44)', () {
    test(
      'foreign folder and filtered page links are ignored for maxPage and page two',
      () async {
        final requestedPaths = <String>[];
        final service = await _authedService((request) async {
          requestedPaths.add(request.url.path);
          if (request.url.path == '/users-users_fav.html') {
            return _resp('''
            <html><body>
              <a href="/users-logout.html">退出</a>
              <ul class="fav_list">
                <li class="gallary_item">
                  <a href="/photos-index-aid-6001.html" title="Page1">Page1</a>
                  <a href="/users-fav_del-aid-9601.html">删除</a>
                </li>
              </ul>
              <div class="paginator">
                <a href="/users-users_fav-c-99-page-2.html">2</a>
                <a href="/users-users_fav.html?filter=x&amp;page=2">2</a>
              </div>
            </body></html>
            ''');
          }
          return _resp('not found', statusCode: 404);
        });

        final page1 = await service.favoriteList(
          host: _origin,
          partitionId: 0,
          page: 1,
        );
        expect(page1.maxPage, 1);

        final page2 = await service.favoriteList(
          host: _origin,
          partitionId: 0,
          page: 2,
        );
        expect(page2.comics, isEmpty);
        expect(page2.currentPage, 2);
        expect(page2.maxPage, 1);
        expect(requestedPaths, isNot(contains('/users-users_fav-c-99-page-2.html')));
      },
    );

    test('uppercase Page=2 is parsed consistently for maxPage and page fetch', () async {
      final service = await _authedService((request) async {
        if (request.url.path == '/users-users_fav.html') {
          if (request.url.query.toLowerCase().contains('page=2')) {
            return _resp('''
            <html><body>
              <a href="/users-logout.html">退出</a>
              <ul class="fav_list">
                <li class="gallary_item">
                  <a href="/photos-index-aid-6002.html" title="Page2">Page2</a>
                  <a href="/users-fav_del-aid-9602.html">删除</a>
                </li>
              </ul>
              <div class="paginator">
                <a href="/users-users_fav.html?Page=2">2</a>
              </div>
            </body></html>
            ''');
          }
          return _resp('''
          <html><body>
            <a href="/users-logout.html">退出</a>
            <ul class="fav_list">
              <li class="gallary_item">
                <a href="/photos-index-aid-6001.html" title="Page1">Page1</a>
                <a href="/users-fav_del-aid-9601.html">删除</a>
              </li>
            </ul>
            <div class="paginator">
              <a href="/users-users_fav.html?Page=2">2</a>
            </div>
          </body></html>
          ''');
        }
        return _resp('not found', statusCode: 404);
      });

      final page1 = await service.favoriteList(
        host: _origin,
        partitionId: 0,
        page: 1,
      );
      expect(page1.maxPage, 2);

      final page2 = await service.favoriteList(
        host: _origin,
        partitionId: 0,
        page: 2,
      );
      expect(page2.currentPage, 2);
      expect(page2.comics.single.id, 6002);
    });

    test('conflicting same-folder page-two links are rejected as ambiguous', () async {
      final service = await _authedService((request) async {
        if (request.url.path == '/users-users_fav.html') {
          return _resp('''
          <html><body>
            <a href="/users-logout.html">退出</a>
            <ul class="fav_list"></ul>
            <div class="paginator">
              <a href="/users-users_fav-page-2.html">2</a>
              <a href="/users-users_fav.html?page=2">2</a>
            </div>
          </body></html>
          ''');
        }
        return _resp('not found', statusCode: 404);
      });

      await expectLater(
        service.favoriteList(host: _origin, partitionId: 0, page: 2),
        throwsA(
          isA<account.AccountException>().having(
            (e) => e.kind,
            'kind',
            account.AccountErrorKind.invalidResponse,
          ),
        ),
      );
    });

    test('page-two redirect to a foreign folder is rejected', () async {
      final service = await _authedService((request) async {
        if (request.url.path == '/users-users_fav.html') {
          return _resp('''
          <html><body>
            <a href="/users-logout.html">退出</a>
            <ul class="fav_list"></ul>
            <div class="paginator">
              <a href="/users-users_fav-page-2.html">2</a>
            </div>
          </body></html>
          ''');
        }
        if (request.url.path == '/users-users_fav-page-2.html') {
          return _resp(
            '',
            statusCode: 302,
            headers: const <String, String>{
              'location': '/users-users_fav-c-99-page-2.html',
            },
          );
        }
        if (request.url.path == '/users-users_fav-c-99-page-2.html') {
          return _resp('''
          <html><body>
            <a href="/users-logout.html">退出</a>
            <ul class="fav_list">
              <li class="gallary_item">
                <a href="/photos-index-aid-6999.html" title="Wrong Folder">Wrong Folder</a>
                <a href="/users-fav_del-aid-9999.html">删除</a>
              </li>
            </ul>
          </body></html>
          ''');
        }
        return _resp('not found', statusCode: 404);
      });

      await expectLater(
        service.favoriteList(host: _origin, partitionId: 0, page: 2),
        throwsA(
          isA<account.AccountException>().having(
            (e) => e.kind,
            'kind',
            account.AccountErrorKind.invalidResponse,
          ),
        ),
      );
    });
  });

  group('Folder membership and bounded readback page two (+44)', () {
    test('without .fav_list loose comic links are not treated as favorites', () async {
      final service = await _authedService((request) async {
        if (request.url.path == '/users-users_fav.html') {
          return _resp('''
          <html><body>
            <a href="/users-logout.html">退出</a>
            <div class="recent_tip">
              <a href="/photos-index-aid-7001.html">Loose Nav</a>
            </div>
            <div class="asTB">
              <a href="/photos-index-aid-7002.html" title="Real Card">Real Card</a>
              <a href="/users-fav_del-aid-9702.html">删除</a>
            </div>
            <a href="/photos-index-aid-7003.html">Another Loose</a>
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
        equals(<(int, int)>[(7002, 9702)]),
      );
    });

    test(
      'detail folder readback can read verified page two past the first page',
      () async {
        final service = await _authedService((request) async {
          if (request.url.path == '/users-users_fav.html') {
            return _resp('''
            <html><body>
              <a href="/users-logout.html">退出</a>
              <div class="fav_sidebar">
                <a href="/users-users_fav-c-42.html">普通夹</a>
              </div>
              <ul class="fav_list"></ul>
            </body></html>
            ''');
          }
          if (request.url.path == '/users-users_fav-c-42.html') {
            return _resp(
              _folderPage(
                partitionId: 42,
                comicId: 5101,
                favId: 9501,
                page2Link: '/users-users_fav-c-42-page-2.html',
              ),
            );
          }
          if (request.url.path == '/users-users_fav-c-42-page-2.html') {
            return _resp(
              _folderPage(
                partitionId: 42,
                comicId: 5102,
                favId: 9502,
              ),
            );
          }
          return _resp('not found', statusCode: 404);
        });

        account.configureAccountServiceForTest(service);
        final first = await account.favoriteFolderReadback(
          host: _origin,
          partitionId: 42,
        );
        expect(first.currentPage, 1);
        expect(first.maxPage, 2);
        expect(first.comics.single.id, 5101);

        final second = await account.favoriteFolderReadback(
          host: _origin,
          partitionId: 42,
          page: 2,
        );
        expect(second.currentPage, 2);
        expect(second.maxPage, 2);
        expect(second.comics.single.id, 5102);
        expect(second.comics.single.favouriteId, 9502);
      },
    );
  });

  group('Explicit save POST redirect confirmation (+44)', () {
    test(
      'confirmed POST 302 to a structured favorites page succeeds once without retry; unrelated or unmarked redirects still fail',
      () async {
        var postCount = 0;
        var getSaveCount = 0;
        var mode = 'structured';
        final service = await _authedService((request) async {
          if (request.url.path == '/users-save_fav-id-8001.html') {
            if (request.method == 'GET') {
              getSaveCount++;
              return _resp('{"ret":false}');
            }
            postCount++;
            expect(request.bodyFields, equals(<String, String>{'favc_id': '43'}));
            if (mode == 'unstructured') {
              return _resp(
                '',
                statusCode: 302,
                headers: const <String, String>{
                  'location': '/users-users_fav.html',
                },
              );
            }
            if (mode == 'other') {
              return _resp(
                '',
                statusCode: 302,
                headers: const <String, String>{'location': '/other-page.html'},
              );
            }
            return _resp(
              '',
              statusCode: 302,
              headers: const <String, String>{
                'location': '/users-users_fav.html',
              },
            );
          }
          if (request.url.path == '/users-users_fav.html') {
            if (mode == 'unstructured') {
              return _resp('<html><body><div>maintenance</div></body></html>');
            }
            return _resp('''
            <html><body>
              <a href="/users-logout.html">退出</a>
              <ul class="fav_list"></ul>
            </body></html>
            ''');
          }
          if (request.url.path == '/other-page.html') {
            return _resp('<html><body><div>hello</div></body></html>');
          }
          return _resp('not found', statusCode: 404);
        });

        await service.favoriteComic(
          host: _origin,
          comicId: 8001,
          partitionId: 43,
        );
        expect(postCount, 1);
        expect(getSaveCount, 1);

        postCount = 0;
        getSaveCount = 0;
        mode = 'other';
        await expectLater(
          service.favoriteComic(
            host: _origin,
            comicId: 8001,
            partitionId: 43,
          ),
          throwsA(
            isA<account.AccountException>().having(
              (e) => e.kind,
              'kind',
              account.AccountErrorKind.invalidResponse,
            ),
          ),
        );
        expect(postCount, 1);

        postCount = 0;
        getSaveCount = 0;
        mode = 'unstructured';
        await expectLater(
          service.favoriteComic(
            host: _origin,
            comicId: 8001,
            partitionId: 43,
          ),
          throwsA(
            isA<account.AccountException>().having(
              (e) => e.kind,
              'kind',
              account.AccountErrorKind.invalidResponse,
            ),
          ),
        );
        expect(postCount, 1);
      },
    );
  });

  group('Unidentifiable favorites responses (+44)', () {
    test(
      'cached maintenance, navigation-only shells, and bare links fail as invalidResponse while confirmed empty and unwrapped cards parse',
      () async {
        var mode = 'populated';
        var favRequests = 0;
        final store = _MemSessionStore();
        await store.writeCookie(_origin, 'MPIC_AUTH=synth_tok_44');
        final service = account.AccountService(
          store: store,
          client: MockClient((request) async {
            expect(request.url.origin, _origin);
            expect(request.followRedirects, isFalse);
            if (request.url.path == '/users-login.html') {
              return _resp(
                '',
                statusCode: 302,
                headers: const <String, String>{
                  'location': '/users-users_fav.html',
                },
              );
            }
            if (request.url.path == '/users-users_fav.html') {
              favRequests++;
              switch (mode) {
                case 'populated':
                  return _resp('''
                  <html><body>
                    <a href="/users-logout.html">退出</a>
                    <ul class="fav_list">
                      <li class="gallary_item">
                        <a href="/photos-index-aid-4101.html" title="Listed Work">Listed Work</a>
                        <a href="/users-fav_del-aid-9411.html">删除</a>
                      </li>
                    </ul>
                  </body></html>
                  ''');
                case 'empty':
                  return _resp('''
                  <html><body>
                    <a href="/users-logout.html">退出</a>
                    <div class="fav_sidebar">
                      <a href="/users-users_fav.html">全部</a>
                    </div>
                    <ul class="fav_list"></ul>
                  </body></html>
                  ''');
                case 'unwrapped':
                  return _resp('''
                  <html><body>
                    <a href="/users-logout.html">退出</a>
                    <div class="asTB">
                      <a href="/photos-index-aid-4102.html" title="Unwrapped Work">Unwrapped Work</a>
                      <a href="/users-fav_del-aid-9412.html">删除</a>
                    </div>
                  </body></html>
                  ''');
                case 'maintenance':
                  return _resp(
                    '<html><body>Site maintenance notice</body></html>',
                  );
                case 'navigationShell':
                  return _resp(
                    '<html><body><div class="fav_sidebar">'
                    '<a href="/users-users_fav.html">全部</a>'
                    '<a href="/users-users_fav-c-10.html">分类</a>'
                    '<a href="/users-fav_class.html">管理</a>'
                    '</div></body></html>',
                  );
                case 'bareLink':
                  return _resp(
                    '<html><body><a href="/photos-index-aid-4103.html">'
                    'Bare Link</a></body></html>',
                  );
              }
            }
            return _resp('not found', statusCode: 404);
          }),
        );

        final populated = await service.favoriteList(
          host: _origin,
          partitionId: 0,
          page: 1,
        );
        expect(populated.comics.single.id, 4101);
        expect(await service.hasSession(host: _origin), isTrue);

        mode = 'empty';
        final empty = await service.favoriteList(
          host: _origin,
          partitionId: 0,
          page: 1,
        );
        expect(empty.comics, isEmpty);
        expect(empty.currentPage, 1);
        expect(empty.maxPage, 1);

        mode = 'unwrapped';
        final unwrapped = await service.favoriteList(
          host: _origin,
          partitionId: 0,
          page: 1,
        );
        expect(
          unwrapped.comics.map((c) => (c.id, c.favouriteId)).toList(),
          equals(<(int, int)>[(4102, 9412)]),
        );

        final invalid = isA<account.AccountException>().having(
          (e) => e.kind,
          'kind',
          account.AccountErrorKind.invalidResponse,
        );
        for (final invalidMode in const <String>[
          'maintenance',
          'navigationShell',
          'bareLink',
        ]) {
          mode = invalidMode;
          final before = favRequests;
          await expectLater(
            service.favoriteList(host: _origin, partitionId: 0, page: 1),
            throwsA(invalid),
            reason: 'mode=$invalidMode must not be a false empty shelf',
          );
          expect(
            favRequests - before,
            1,
            reason: 'no retries for $invalidMode',
          );
          expect(await service.hasSession(host: _origin), isTrue);
        }
      },
    );
  });
}
