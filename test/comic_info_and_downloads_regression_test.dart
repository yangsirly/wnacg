import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/backend/downloads.dart' as downloads;
import 'package:wnacg/backend/favorite_membership.dart';
import 'package:wnacg/backend/jm_id_lookup.dart';
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/commons.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/download_thread_count.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/configs/login_state.dart' as login_state;
import 'package:wnacg/configs/themes.dart' as app_themes;
import 'package:wnacg/screens/comic_info_screen.dart';
import 'package:wnacg/screens/comic_reader_screen.dart';
import 'package:wnacg/screens/components/comic_detail_overview.dart';
import 'package:wnacg/screens/components/favorite_folder_picker.dart';
import 'package:wnacg/screens/downloads_screen.dart';

http.Response _utf8Html(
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

const String _validDetailHtml = '''
<html><body>
  <div class="uwconn">
    <label>分類：同人誌</label>
    <a class="tagshow" href="/albums-index-tag-test.html">測試標籤</a>
    <p>簡介：測試漫畫簡介</p>
  </div>
  <div class="uwuinfo"><p>測試上傳者</p></div>
</body></html>
''';

const String _desktopGuestDeniedHtml = '''
<!doctype html>
<html>
  <body>
    <div id="center_box">
      <div class="title title_c">您沒有權限，需要登錄！</div>
      <div class="admin_field mt15 gray">
        你可以 <a href="/users-login.html">點擊這裡登錄</a>
      </div>
    </div>
  </body>
</html>
''';

const String _authedEmptyFavPageHtml = '''
<!doctype html>
<html>
  <body>
    <div class="user_info">
      <span class="user_name">AuthedReader</span>
      <a href="/users-users_fav.html">我的收藏</a>
      <a href="/users-favclass.html">書架管理</a>
      <a href="/users-logout.html">退出登錄</a>
    </div>
    <div class="fav_list">
      <p>暫無收藏內容</p>
    </div>
  </body>
</html>
''';

class _RejectFavoriteFixtureNetwork extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      throw const SocketException('Favorite fixture rejects real network');
}

enum _FavoriteReadback {
  matchingComic,
  differentComic,
  aggregateRedirect,
  aggregateCurrent,
  differentSelectedFolder,
  sidebarOnlyComic,
}

String _frontendFavoriteList({
  int? comicId,
  int? sidebarComicId,
  bool aggregateCurrent = false,
  bool differentSelectedFolder = false,
}) {
  final item = comicId == null
      ? ''
      : '''
<li class="gallary_item">
  <a href="/photos-index-aid-$comicId.html" title="合成作品">合成作品</a>
  <a href="/users-fav_del-aid-52.html">删除</a>
</li>''';
  final sidebar = sidebarComicId == null
      ? ''
      : '''
<aside class="recommendation_sidebar">
  <a href="/photos-index-aid-$sidebarComicId.html">你可能喜欢</a>
</aside>''';
  final select = !differentSelectedFolder
      ? ''
      : '''
<select name="favc_id">
  <option value="21" selected>非数字书架</option>
  <option value="42">1</option>
</select>''';
  return '''
<html><body>
  <a href="/users-logout.html">退出</a>
  <div class="fav_sidebar">
    <a href="/users-users_fav.html"${aggregateCurrent ? ' aria-current="page"' : ''}>全部</a>
    <a href="/users-users_fav-c-21.html">非数字书架</a>
    <a href="/users-users_fav-c-42.html">1</a>
    $select
  </div>
  <ul class="fav_list">$item</ul>
  $sidebar
  <div class="paginator">
    <a href="/users-users_fav-c-99-page-2.html">2</a>
  </div>
</body></html>
''';
}

class _MemSessionStore implements account.SessionStore {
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

double _contrastRatio(Color a, Color b) {
  final l1 = a.computeLuminance();
  final l2 = b.computeLuminance();
  final lighter = math.max(l1, l2);
  final darker = math.min(l1, l2);
  return (lighter + 0.05) / (darker + 0.05);
}

Future<void> _settleAsync(WidgetTester tester, {int rounds = 4}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
  }
}

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = Directory.systemTemp.createTempSync('wnacg_followup1_');
    await initStorage(root: tempDir.path);
    await host_config.initHost();
    await initDownloadThreadCount();
    await app_themes.initTheme();
  });

  tearDown(() async {
    site.setSiteHttpClient(null);
    site.closeSiteHttpClient();
    await downloads.stopDownloads();
    downloads.resetDownloadManagerConfig();
    login_state.resetLoginStateForTest();
    account.resetAccountServiceForTest();
    await closeStorage();
    if (tempDir.existsSync()) {
      try {
        tempDir.deleteSync(recursive: true);
      } catch (_) {}
    }
  });

  group('Item 2: ComicInfoScreen offline/exception handling, retry, and exit safety', () {
    testWidgets(
      'handles offline SocketException, retry network failure, and retry recovery without uncaught async exceptions',
      (WidgetTester tester) async {
        var attempt = 0;
        site.setSiteHttpClient(
          MockClient((request) async {
            attempt++;
            if (attempt == 1) {
              throw const SocketException('Offline network failure');
            }
            if (attempt == 2) {
              throw http.ClientException(
                'Connection reset by peer',
                request.url,
              );
            }
            return _utf8Html(_validDetailHtml);
          }),
        );

        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [routeObserver],
            home: const ComicInfoScreen(
              ComicSimple(
                id: 80001,
                cover: '',
                title: 'Offline Detail Recovery',
                favouriteId: 0,
              ),
            ),
          ),
        );

        await _settleAsync(tester);
        expect(attempt, 1);
        expect(find.text('(点击刷新)'), findsOneWidget);
        expect(tester.takeException(), isNull);

        // Retry #1 still fails with a network exception -> stays safe with zero uncaught errors.
        await tester.tap(find.text('(点击刷新)'));
        await _settleAsync(tester);
        expect(attempt, 2);
        expect(find.text('(点击刷新)'), findsOneWidget);
        expect(tester.takeException(), isNull);

        // Retry #2 succeeds -> renders comic detail and action buttons cleanly.
        await tester.tap(find.text('(点击刷新)'));
        await _settleAsync(tester);
        expect(attempt, 3);
        expect(find.text('(点击刷新)'), findsNothing);
        expect(find.byKey(const Key('READ_BUTTON')), findsOneWidget);
        expect(find.byKey(const Key('FAVOURITE_BUTTON')), findsOneWidget);
        expect(find.byKey(const Key('DOWNLOAD_BUTTON')), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'handles non-network exception and safe immediate exit while initial or retried request fails',
      (WidgetTester tester) async {
        var attempt = 0;
        final pendingRetryCompleter = Completer<http.Response>();

        site.setSiteHttpClient(
          MockClient((request) async {
            attempt++;
            if (attempt == 1) {
              throw const FormatException('Malformed upstream payload');
            }
            return pendingRetryCompleter.future;
          }),
        );

        final navKey = GlobalKey<NavigatorState>();
        await tester.pumpWidget(
          MaterialApp(
            navigatorKey: navKey,
            navigatorObservers: [routeObserver],
            home: Scaffold(
              body: Builder(
                builder: (context) => ElevatedButton(
                  onPressed: () {
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => const ComicInfoScreen(
                          ComicSimple(
                            id: 80002,
                            cover: '',
                            title: 'Exit Safety Comic',
                            favouriteId: 0,
                          ),
                        ),
                      ),
                    );
                  },
                  child: const Text('Open Detail'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Open Detail'));
        await _settleAsync(tester);
        expect(attempt, 1);
        expect(find.text('(点击刷新)'), findsOneWidget);
        expect(tester.takeException(), isNull);

        // Trigger didPopNext() while _detailFuture is already failed.
        unawaited(
          navKey.currentState!.push(
            MaterialPageRoute<void>(
              builder: (_) => const Scaffold(body: Text('Overlay Route')),
            ),
          ),
        );
        await tester.pump();
        navKey.currentState!.pop();
        await _settleAsync(tester);
        expect(tester.takeException(), isNull);

        // Trigger retry, then immediately pop/unmount BEFORE the next frame renders,
        // and fail the in-flight retry with SocketException afterwards.
        await tester.tap(find.text('(点击刷新)'));
        navKey.currentState!.pop();
        await tester.pumpAndSettle();

        pendingRetryCompleter.completeError(
          const SocketException('Failed after exiting detail screen'),
        );
        await _settleAsync(tester);

        expect(attempt, 2);
        expect(find.text('Open Detail'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'handles immediate unmount while initial detail request is pending and later throws SocketException',
      (WidgetTester tester) async {
        final pendingInitial = Completer<http.Response>();
        site.setSiteHttpClient(MockClient((_) => pendingInitial.future));

        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [routeObserver],
            home: const ComicInfoScreen(
              ComicSimple(
                id: 80003,
                cover: '',
                title: 'Immediate Unmount Comic',
                favouriteId: 0,
              ),
            ),
          ),
        );
        await tester.pump();

        // Unmount before the initial detail load resolves.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();

        pendingInitial.completeError(
          const SocketException('Offline after unmount'),
        );
        await _settleAsync(tester);

        expect(tester.takeException(), isNull);
      },
    );
  });

  group('Item 8: ComicInfoScreen favorite login guidance and no auto-create/write', () {
    testWidgets(
      'guest user tapping favorite sees login guidance without any network/create/write calls',
      (WidgetTester tester) async {
        final store = _MemSessionStore();
        final accountCalls = <String>[];
        account.configureAccountServiceForTest(
          account.AccountService(
            store: store,
            client: MockClient((request) async {
              accountCalls.add('${request.method} ${request.url.path}');
              return _utf8Html('unexpected', statusCode: 500);
            }),
          ),
        );
        site.setSiteHttpClient(
          MockClient((_) async => _utf8Html(_validDetailHtml)),
        );

        var openLoginCount = 0;
        await tester.pumpWidget(
          MaterialApp(
            home: ComicInfoScreen(
              const ComicSimple(
                id: 80010,
                cover: '',
                title: 'Guest Favorite Comic',
                favouriteId: 0,
              ),
              openLoginForTest: (context) async {
                openLoginCount++;
                return true;
              },
            ),
          ),
        );
        await _settleAsync(tester);

        // Tap favorite as guest -> login prompt dialog appears, zero network writes.
        await tester.tap(find.byKey(const Key('FAVOURITE_BUTTON')));
        await tester.pumpAndSettle();

        expect(find.text('请先登录'), findsOneWidget);
        expect(find.text('去登录'), findsOneWidget);
        expect(accountCalls, isEmpty);
        expect(openLoginCount, 0);

        // Cancel dismisses cleanly without opening login or writing.
        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();
        expect(find.text('请先登录'), findsNothing);
        expect(openLoginCount, 0);
        expect(accountCalls, isEmpty);

        // Tap favorite again and choose "去登录" -> triggers login opener, still no auto-create/write.
        await tester.tap(find.byKey(const Key('FAVOURITE_BUTTON')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('去登录'));
        await tester.pumpAndSettle();

        expect(openLoginCount, 1);
        expect(accountCalls, isEmpty);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'expired cookie rejected with NO_LOGIN guides to login without any create/write calls',
      (WidgetTester tester) async {
        final store = _MemSessionStore();
        await store.writeCookie(host_config.host, 'MPIC_AUTH=expired_tok');

        final accountCalls = <String>[];
        account.configureAccountServiceForTest(
          account.AccountService(
            store: store,
            client: MockClient((request) async {
              accountCalls.add('${request.method} ${request.url.path}');
              return _utf8Html(_desktopGuestDeniedHtml);
            }),
          ),
        );
        site.setSiteHttpClient(
          MockClient((_) async => _utf8Html(_validDetailHtml)),
        );

        var openLoginCount = 0;
        await tester.pumpWidget(
          MaterialApp(
            home: ComicInfoScreen(
              const ComicSimple(
                id: 80011,
                cover: '',
                title: 'Expired Session Comic',
                favouriteId: 0,
              ),
              openLoginForTest: (_) async {
                openLoginCount++;
                return false;
              },
            ),
          ),
        );
        await _settleAsync(tester);

        await tester.tap(find.byKey(const Key('FAVOURITE_BUTTON')));
        await tester.pumpAndSettle();

        expect(find.text('请先登录'), findsOneWidget);
        expect(accountCalls.where((call) => call.startsWith('POST ')), isEmpty);
        expect(
          accountCalls.where(
            (call) => call.contains('favclass') || call.contains('save_fav'),
          ),
          isEmpty,
        );

        await tester.tap(find.text('去登录'));
        await tester.pumpAndSettle();
        expect(openLoginCount, 1);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'logged-in user with empty bookshelves does NOT auto-create partition or write favorite',
      (WidgetTester tester) async {
        final store = _MemSessionStore();
        await store.writeCookie(host_config.host, 'MPIC_AUTH=valid_empty_fav');

        final accountCalls = <String>[];
        account.configureAccountServiceForTest(
          account.AccountService(
            store: store,
            client: MockClient((request) async {
              accountCalls.add('${request.method} ${request.url.path}');
              if (request.url.path == '/users-login.html') {
                return _utf8Html(
                  '',
                  statusCode: 302,
                  headers: const <String, String>{'location': '/users.html'},
                );
              }
              if (request.url.path == '/users.html' ||
                  request.url.path == '/users-users_fav.html') {
                return _utf8Html(_authedEmptyFavPageHtml);
              }
              return _utf8Html('unexpected write route', statusCode: 500);
            }),
          ),
        );
        site.setSiteHttpClient(
          MockClient((_) async => _utf8Html(_validDetailHtml)),
        );

        await tester.pumpWidget(
          const MaterialApp(
            home: ComicInfoScreen(
              ComicSimple(
                id: 80012,
                cover: '',
                title: 'Empty Bookshelf Comic',
                favouriteId: 0,
              ),
            ),
          ),
        );
        await _settleAsync(tester);

        await tester.tap(find.byKey(const Key('FAVOURITE_BUTTON')));
        await tester.pumpAndSettle();

        expect(find.text('没有可用收藏夹'), findsOneWidget);
        expect(accountCalls.where((call) => call.startsWith('POST ')), isEmpty);
        expect(
          accountCalls.where(
            (call) => call.contains('favclass') || call.contains('save_fav'),
          ),
          isEmpty,
        );
        expect(accountCalls, isNotEmpty);

        await tester.tap(find.text('知道了'));
        await tester.pumpAndSettle();
        expect(find.text('没有可用收藏夹'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('frontend favorite feedback requires selected-folder confirmation', () {
    setUp(resetFavoriteMembershipForTest);
    tearDown(resetFavoriteMembershipForTest);
    for (final scenario in _FavoriteReadback.values) {
      testWidgets(
        switch (scenario) {
          _FavoriteReadback.matchingComic =>
            'numeric folder submits once and shows timed success only after matching readback',
          _FavoriteReadback.differentComic =>
            'numeric folder submits once but never shows success for a different comic',
          _FavoriteReadback.aggregateRedirect =>
            'same-origin redirect to all favorites cannot confirm the selected folder',
          _FavoriteReadback.aggregateCurrent =>
            'explicit all-favorites navigation cannot confirm even on the selected URL',
          _FavoriteReadback.differentSelectedFolder =>
            'a selected different folder cannot confirm even on the requested URL',
          _FavoriteReadback.sidebarOnlyComic =>
            'a matching sidebar recommendation is not actual folder membership',
        },
        (tester) async {
          const aid = 81701;
          const origin = 'https://favorites.example.com';
          const selectedPath = '/users-users_fav-c-42.html';
          const savePath = '/users-save_fav-id-$aid.html';
          host_config.host = origin;
          final priorHttp = HttpOverrides.current;
          HttpOverrides.global = _RejectFavoriteFixtureNetwork();
          addTearDown(() => HttpOverrides.global = priorHttp);

          final store = _MemSessionStore();
          await store.writeCookie(origin, 'MPIC_AUTH=fixture_only');
          final readback = Completer<http.Response>();
          var writes = 0;
          var selectedReads = 0;
          final calls = <String>[];
          final client = MockClient((request) async {
            expect(request.url.origin, origin);
            final path = request.url.path;
            calls.add('${request.method} $path');
            if (path == '/users-login.html') {
              return _utf8Html(
                '',
                statusCode: 302,
                headers: const {'location': '/users.html'},
              );
            }
            if (path == '/users.html') {
              return _utf8Html('''
<html><body>
  <p class="nikename_p">合成书架</p>
  <a href="/users-users_fav.html">我的收藏</a>
  <a href="/users-logout.html">退出</a>
</body></html>''');
            }
            if (path == '/users-users_fav.html') {
              // Initial folder discovery is empty. A followed readback redirect
              // would see the same comic in the aggregate, not in folder 42.
              final redirectedReadback =
                  scenario == _FavoriteReadback.aggregateRedirect &&
                  selectedReads > 0;
              return _utf8Html(
                _frontendFavoriteList(
                  comicId: redirectedReadback ? aid : null,
                  aggregateCurrent: redirectedReadback,
                ),
              );
            }
            if (path == savePath && request.method == 'GET') {
              return _utf8Html('{"ret":false}');
            }
            if (path == savePath && request.method == 'POST') {
              writes++;
              expect(request.bodyFields['favc_id'], '42');
              return _utf8Html('{"ret":true}');
            }
            if (path == selectedPath) {
              expect(request.method, 'GET');
              selectedReads++;
              return readback.future;
            }
            throw StateError(
              'Unexpected fixture request: ${request.method} $path',
            );
          });
          addTearDown(client.close);
          account.configureAccountServiceForTest(
            account.AccountService(store: store, client: client),
          );
          site.setSiteHttpClient(
            MockClient((request) async {
              expect(request.method, 'GET');
              expect(request.url.origin, origin);
              expect(request.url.path, '/photos-index-aid-$aid.html');
              return _utf8Html(_validDetailHtml);
            }),
          );

          await tester.pumpWidget(
            const MaterialApp(
              navigatorObservers: [],
              home: ComicInfoScreen(
                ComicSimple(
                  id: aid,
                  cover: '',
                  title: '收藏回查夹具',
                  favouriteId: 0,
                ),
              ),
            ),
          );
          await _settleAsync(tester, rounds: 8);
          final favorite = find.byKey(const Key('FAVOURITE_BUTTON'));
          final success = find.byKey(comicInfoFavoriteSuccessSnackBarKey);
          expect(calls, isEmpty);
          await tester.tap(favorite);
          final chooser = find.byKey(favoriteFolderPickerDialogKey);
          for (var i = 0; i < 10 && chooser.evaluate().isEmpty; i++) {
            await _settleAsync(tester, rounds: 2);
          }
          await tester.pumpAndSettle();
          expect(chooser, findsOneWidget, reason: 'Mock account calls: $calls');
          expect(
            find.descendant(of: chooser, matching: find.text('选择收藏夹')),
            findsOneWidget,
          );
          expect(
            find.descendant(
              of: chooser,
              matching: find.byType(SimpleDialogOption),
            ),
            findsNothing,
          );
          final nonNumericFolder = find.descendant(
            of: chooser,
            matching: find.byKey(favoriteFolderOptionKey(21)),
          );
          final numericFolder = find.descendant(
            of: chooser,
            matching: find.byKey(favoriteFolderOptionKey(42)),
          );
          expect(nonNumericFolder, findsOneWidget);
          expect(numericFolder, findsOneWidget);
          expect(
            find.descendant(of: chooser, matching: find.text('非数字书架')),
            findsOneWidget,
          );
          expect(
            find.descendant(of: chooser, matching: find.text('2')),
            findsNothing,
          );
          final confirmButton = find.byKey(favoriteFolderConfirmButtonKey);
          expect(confirmButton, findsOneWidget);
          expect(tester.widget<FilledButton>(confirmButton).onPressed, isNull);
          expect(
            find.descendant(of: confirmButton, matching: find.text('确认收藏')),
            findsOneWidget,
          );
          expect(writes, 0);
          expect(selectedReads, 0);
          await tester.tap(numericFolder);
          await _settleAsync(tester, rounds: 2);
          expect(
            writes,
            0,
            reason: 'Selecting a folder must not submit the favorite',
          );
          expect(selectedReads, 0);
          expect(chooser, findsOneWidget);
          expect(
            tester.widget<FilledButton>(confirmButton).onPressed,
            isNotNull,
          );
          expect(
            find.descendant(of: confirmButton, matching: find.text('确认收藏到「1」')),
            findsOneWidget,
          );
          await tester.tap(confirmButton);
          for (var i = 0; i < 10 && selectedReads == 0; i++) {
            await _settleAsync(tester, rounds: 2);
          }
          expect(writes, 1);
          expect(selectedReads, 1);
          expect(success, findsNothing);
          expect(find.text('收藏成功'), findsNothing);
          expect(find.text('已提交，尚未确认是否加入该收藏夹'), findsNothing);

          await tester.pump(const Duration(milliseconds: 350));
          await tester.tap(favorite);
          await _settleAsync(tester);
          expect(writes, 1);
          expect(selectedReads, 1);
          readback.complete(switch (scenario) {
            _FavoriteReadback.matchingComic => _utf8Html(
              _frontendFavoriteList(comicId: aid),
            ),
            _FavoriteReadback.differentComic => _utf8Html(
              _frontendFavoriteList(comicId: aid + 1),
            ),
            _FavoriteReadback.aggregateRedirect => _utf8Html(
              '',
              statusCode: 302,
              headers: const {'location': '/users-users_fav.html'},
            ),
            _FavoriteReadback.aggregateCurrent => _utf8Html(
              _frontendFavoriteList(comicId: aid, aggregateCurrent: true),
            ),
            _FavoriteReadback.differentSelectedFolder => _utf8Html(
              _frontendFavoriteList(
                comicId: aid,
                differentSelectedFolder: true,
              ),
            ),
            _FavoriteReadback.sidebarOnlyComic => _utf8Html(
              _frontendFavoriteList(sidebarComicId: aid),
            ),
          });
          await tester.pumpAndSettle();

          if (scenario == _FavoriteReadback.matchingComic) {
            expect(success, findsOneWidget);
            expect(find.text('收藏成功'), findsOneWidget);
            await tester.pump(const Duration(milliseconds: 700));
            expect(success, findsOneWidget);
            await tester.pump(const Duration(seconds: 2));
            await tester.pumpAndSettle();
            expect(success, findsNothing);
          } else {
            expect(success, findsNothing);
            expect(find.text('收藏成功'), findsNothing);
            expect(find.text('已提交，尚未确认是否加入该收藏夹'), findsOneWidget);
          }
          expect(writes, 1);
          expect(selectedReads, 1);
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox.shrink());
        },
      );
    }
  });

  group('Item 9: DownloadsScreen real retry and theme-readable thread count button', () {
    testWidgets(
      'ContentBuilder onRefresh retries downloads loading and recovers from error',
      (WidgetTester tester) async {
        var loadAttempts = 0;
        final sampleDownload = ComicDownloadDto(
          host: host_config.host,
          id: 90001,
          cover: '',
          title: '离线测试本',
          status: downloads.downloadStatusSuccess,
          coverDownload: false,
          fetchedInfo: true,
          fetchPage: true,
          pageCount: 12,
          pageDown: 12,
          deleting: false,
          coverPath: '',
        );

        await tester.pumpWidget(
          MaterialApp(
            home: DownloadsScreen(
              loadDownloadsForTest: () async {
                loadAttempts++;
                if (loadAttempts == 1) {
                  throw StateError('Simulated downloads load failure');
                }
                return ComicDownloadsRes(
                  downloads: <ComicDownloadDto>[sampleDownload],
                );
              },
            ),
          ),
        );

        await _settleAsync(tester);
        expect(loadAttempts, 1);
        expect(find.text('(点击刷新)'), findsOneWidget);
        expect(find.text('离线测试本'), findsNothing);
        expect(tester.takeException(), isNull);

        // Tap ContentError to retry -> must execute a real reload and render results.
        await tester.tap(find.text('(点击刷新)'));
        await _settleAsync(tester);

        expect(loadAttempts, 2);
        expect(find.text('(点击刷新)'), findsNothing);
        expect(find.text('离线测试本'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'unmounting DownloadsScreen while retry is pending and fails does not leak uncaught async exception',
      (WidgetTester tester) async {
        var loadAttempts = 0;
        final pendingRetry = Completer<ComicDownloadsRes>();

        await tester.pumpWidget(
          MaterialApp(
            home: DownloadsScreen(
              loadDownloadsForTest: () {
                loadAttempts++;
                if (loadAttempts == 1) {
                  return Future<ComicDownloadsRes>.error(
                    const SocketException('Initial failure'),
                  );
                }
                return pendingRetry.future;
              },
            ),
          ),
        );
        await _settleAsync(tester);
        expect(find.text('(点击刷新)'), findsOneWidget);

        await tester.tap(find.text('(点击刷新)'));
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();

        pendingRetry.completeError(
          const SocketException('Retry failed after unmount'),
        );
        await _settleAsync(tester);

        expect(loadAttempts, 2);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'threadCountButton keeps readable foreground across M3, neutral, and explicit pink/dark themes',
      (WidgetTester tester) async {
        final neutralLight = app_themes.lightTheme!;
        final neutralDark = app_themes.darkTheme!;
        await tester.runAsync(() async {
          await writeProperty('theme.light', 'pink');
          await writeProperty('theme.dark', 'dark');
          await app_themes.initTheme();
        });
        final themes = <String, ThemeData>{
          'origin_m3_light': ThemeData(),
          'm3_light': ThemeData.light(useMaterial3: true),
          'm3_dark': ThemeData.dark(useMaterial3: true),
          'app_neutral_light': neutralLight,
          'app_neutral_dark': neutralDark,
          'app_pink': app_themes.lightTheme!,
          'app_dark': app_themes.darkTheme!,
        };

        for (final entry in themes.entries) {
          await tester.pumpWidget(
            MaterialApp(
              key: ValueKey<String>(entry.key),
              theme: entry.value,
              home: const DownloadsScreen(),
            ),
          );
          await _settleAsync(tester);

          final textFinder = find.text('$downloadThreadCount线程');
          expect(textFinder, findsOneWidget, reason: 'Theme ${entry.key}');

          final textWidget = tester.widget<Text>(textFinder);
          final textElement = tester.element(textFinder);
          final effectiveColor =
              textWidget.style?.color ??
              DefaultTextStyle.of(textElement).style.color!;

          final appBarMaterial = tester.widget<Material>(
            find
                .descendant(
                  of: find.byType(AppBar),
                  matching: find.byType(Material),
                )
                .first,
          );
          final appBarBg =
              appBarMaterial.color ?? entry.value.colorScheme.surface;

          if (const {
            'origin_m3_light',
            'm3_light',
            'app_neutral_light',
          }.contains(entry.key)) {
            expect(
              effectiveColor,
              isNot(equals(Colors.white)),
              reason:
                  '${entry.key} must not hardcode white text on light AppBar',
            );
            expect(
              _contrastRatio(effectiveColor, appBarBg),
              greaterThanOrEqualTo(4.5),
              reason:
                  '${entry.key} thread button contrast should be >= 4.5 (fg=$effectiveColor, bg=$appBarBg)',
            );
          } else if (const {
            'm3_dark',
            'app_dark',
            'app_neutral_dark',
          }.contains(entry.key)) {
            expect(
              _contrastRatio(effectiveColor, appBarBg),
              greaterThanOrEqualTo(4.5),
              reason:
                  '${entry.key} thread button contrast should be >= 4.5 (fg=$effectiveColor, bg=$appBarBg)',
            );
          } else if (entry.key == 'app_pink') {
            expect(
              effectiveColor,
              equals(Colors.white),
              reason: 'app_pink AppBar foreground/actions color is white',
            );
          }
          expect(tester.takeException(), isNull);
        }
      },
    );
  });

  group('Comic detail canonical link copy and comic ID chip', () {
    test(
      'buildCanonicalWnacgComicUrl formats clean mirror URLs and rejects invalid IDs or origins',
      () {
        expect(
          buildCanonicalWnacgComicUrl(
            318492,
            preferredHost: 'https://www.wnacg.site',
          ),
          'https://www.wnacg.site/photos-index-aid-318492.html',
        );
        expect(
          buildCanonicalWnacgComicUrl(
            318492,
            preferredHost: 'https://user:pass@www.wnacg.site/extra?a=1#frag',
          ),
          '${host_config.activeHostOrNull() ?? host_config.defaultSiteHost}/photos-index-aid-318492.html',
        );
        expect(buildCanonicalWnacgComicUrl(0), isNull);
        expect(buildCanonicalWnacgComicUrl(-5), isNull);
      },
    );

    testWidgets(
      'AppBar copy-link button works, wnacg #<id> is hidden, and start reading triggers non-blocking async JM lookup',
      (tester) async {
        final copied = <String>[];
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async {
            if (call.method == 'Clipboard.setData') {
              copied.add(
                (call.arguments as Map<Object?, Object?>)['text'] as String,
              );
              return null;
            }
            return null;
          },
        );
        final jmStorage = <String, String>{};
        final jmCompleter = Completer<String?>();
        var jmLookupCalls = 0;
        configureJmIdLookupForTest(
          loadProperty: (key) async => jmStorage[key] ?? '',
          saveProperty: (key, value) async => jmStorage[key] = value,
          resolver: ({required title, author}) {
            jmLookupCalls++;
            return jmCompleter.future;
          },
        );
        addTearDown(() {
          resetJmIdLookupForTest();
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            SystemChannels.platform,
            null,
          );
        });

        site.setSiteHttpClient(
          MockClient((request) async => _utf8Html(_validDetailHtml)),
        );

        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [routeObserver],
            home: const ComicInfoScreen(
              ComicSimple(
                id: 318492,
                cover: '',
                title: '复制链接测试作品',
                favouriteId: 0,
              ),
            ),
          ),
        );
        await _settleAsync(tester);

        // wnacg #<id> chip must NOT be displayed.
        expect(find.text('#318492'), findsNothing);
        expect(find.byKey(comicDetailOverviewJmIdChipKey), findsNothing);

        // Tap AppBar copy-link button.
        final linkBtn = find.byKey(comicInfoCopyLinkButtonKey);
        expect(linkBtn, findsOneWidget);
        await tester.tap(linkBtn);
        await tester.pumpAndSettle();
        expect(copied.last, '${host_config.host}/photos-index-aid-318492.html');
        expect(find.text('已复制链接'), findsOneWidget);

        // Start reading must open reader immediately without waiting for JM lookup.
        final startBtn = find.text('开始阅读');
        expect(startBtn, findsOneWidget);
        await tester.tap(startBtn);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(jmLookupCalls, 1);
        expect(find.byType(ComicReaderScreen), findsOneWidget);

        // Resolve JM lookup while reader is open, then return to detail page.
        jmCompleter.complete('654321');
        await _settleAsync(tester);
        Navigator.of(tester.element(find.byType(Scaffold).last)).pop();
        await _settleAsync(tester);
        await tester.pump(const Duration(milliseconds: 500));

        final jmChip = find.byKey(comicDetailOverviewJmIdChipKey);
        expect(jmChip, findsOneWidget);
        expect(find.text('JM654321'), findsOneWidget);
        await tester.tap(jmChip);
        await tester.pumpAndSettle();
        expect(copied.last, 'JM654321');
        expect(find.text('已复制 JM654321'), findsOneWidget);

        // Non-positive ID disables copy-link button and hides JM chip.
        await tester.pumpWidget(
          const MaterialApp(
            key: ValueKey('invalid-id-detail'),
            home: ComicInfoScreen(
              ComicSimple(id: 0, cover: '', title: '无效编号作品', favouriteId: 0),
            ),
          ),
        );
        await _settleAsync(tester);
        final disabledBtn = tester.widget<IconButton>(
          find.byKey(comicInfoCopyLinkButtonKey),
        );
        expect(disabledBtn.onPressed, isNull);
        expect(find.byKey(comicDetailOverviewJmIdChipKey), findsNothing);
      },
    );

    testWidgets(
      'failed background JM lookup stays silently hidden without error SnackBar',
      (tester) async {
        final jmStorage = <String, String>{};
        configureJmIdLookupForTest(
          loadProperty: (key) async => jmStorage[key] ?? '',
          saveProperty: (key, value) async => jmStorage[key] = value,
          resolver: ({required title, author}) async {
            throw Exception('JM unavailable');
          },
        );
        addTearDown(resetJmIdLookupForTest);

        site.setSiteHttpClient(
          MockClient((request) async => _utf8Html(_validDetailHtml)),
        );

        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [routeObserver],
            home: const ComicInfoScreen(
              ComicSimple(
                id: 318493,
                cover: '',
                title: 'JM 失败静默测试',
                favouriteId: 0,
              ),
            ),
          ),
        );
        await _settleAsync(tester);

        await tester.tap(find.text('开始阅读'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        await _settleAsync(tester);
        Navigator.of(tester.element(find.byType(Scaffold).last)).pop();
        await _settleAsync(tester);

        expect(find.byKey(comicDetailOverviewJmIdChipKey), findsNothing);
        expect(find.textContaining(RegExp(r'^JM\d+$')), findsNothing);
        expect(find.byType(SnackBar), findsNothing);
      },
    );
  });

  group('ComicInfoScreen pull-to-refresh and AppBar refresh', () {
    String buildSeriesDetailHtml({
      required int seriesId,
      required List<String> tags,
      required String description,
      required List<({int id, String title})> chapters,
      String uploader = '測試上傳者',
    }) {
      final tagHtml = tags
          .map(
            (t) =>
                '<a class="tagshow" href="/albums-index-tag-${Uri.encodeComponent(t)}.html">$t</a>',
          )
          .join();
      final links = chapters
          .map(
            (c) =>
                '<a class="sr_item" href="/photos-index-aid-${c.id}.html">${c.title}</a>',
          )
          .join();
      return '''
<!doctype html>
<html><body>
  <div class="asTB">
    <div class="asTBcell uwconn">
      <label>分類：同人誌</label>
      <div class="addtags">$tagHtml</div>
      <p>簡介：$description</p>
    </div>
    <div class="asTBcell uwuinfo"><p>$uploader</p></div>
  </div>
  <div class="cc filter sr_filter" id="sr_pub" data-order="asc" data-mode="list" data-aid="$seriesId" data-page="1" data-total="${chapters.length}" data-per="12" data-pageurl="/photos-index-aid-$seriesId-page-%5B%23page%23%5D.html"></div>
  <div class="sr_compact">$links</div>
</body></html>
''';
    }

    testWidgets(
      'pull-to-refresh updates chapters, tags, and description in place while keeping chapter sheet collapsed',
      (WidgetTester tester) async {
        const seriesId = 91001;
        var detailRequests = 0;
        site.setSiteHttpClient(
          MockClient((request) async {
            if (request.url.path == '/photos-index-aid-$seriesId.html') {
              detailRequests++;
              if (detailRequests == 1) {
                return _utf8Html(
                  buildSeriesDetailHtml(
                    seriesId: seriesId,
                    tags: const ['初始標籤'],
                    description: '初始作品簡介',
                    chapters: const [
                      (id: 91011, title: '第 1 话'),
                      (id: 91012, title: '第 2 话'),
                    ],
                  ),
                );
              }
              return _utf8Html(
                buildSeriesDetailHtml(
                  seriesId: seriesId,
                  tags: const ['更新標籤'],
                  description: '更新後作品簡介',
                  chapters: const [
                    (id: 91011, title: '第 1 话'),
                    (id: 91012, title: '第 2 话'),
                    (id: 91013, title: '第 3 话'),
                  ],
                ),
              );
            }
            return _utf8Html(_validDetailHtml);
          }),
        );

        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [routeObserver],
            home: const ComicInfoScreen(
              ComicSimple(
                id: seriesId,
                cover: '',
                title: '下拉刷新测试作品',
                favouriteId: 0,
              ),
            ),
          ),
        );
        await _settleAsync(tester);

        expect(detailRequests, 1);
        expect(find.byType(RefreshIndicator), findsOneWidget);
        expect(find.text('初始標籤'), findsOneWidget);
        expect(find.text('初始作品簡介'), findsOneWidget);
        expect(find.text('2 话'), findsOneWidget);
        expect(find.byKey(comicInfoChapterSheetKey), findsNothing);

        final scrollView = tester.widget<CustomScrollView>(
          find.byType(CustomScrollView),
        );
        expect(scrollView.physics, isA<AlwaysScrollableScrollPhysics>());

        await tester.fling(
          find.byType(CustomScrollView),
          const Offset(0, 320),
          1000,
        );
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        await _settleAsync(tester);
        await tester.pumpAndSettle();

        expect(detailRequests, 2);
        expect(find.text('更新標籤'), findsOneWidget);
        expect(find.text('更新後作品簡介'), findsOneWidget);
        expect(find.text('3 话'), findsOneWidget);
        expect(find.byKey(comicInfoChapterSheetKey), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'AppBar refresh shows busy spinner, coalesces overlapping pull-to-refresh, updates in place, and keeps chapter sheet collapsed',
      (WidgetTester tester) async {
        const seriesId = 91002;
        var detailRequests = 0;
        final refreshCompleter = Completer<http.Response>();

        site.setSiteHttpClient(
          MockClient((request) async {
            if (request.url.path == '/photos-index-aid-$seriesId.html') {
              detailRequests++;
              if (detailRequests == 1) {
                return _utf8Html(
                  buildSeriesDetailHtml(
                    seriesId: seriesId,
                    tags: const ['舊標籤'],
                    description: '舊簡介內容',
                    chapters: const [(id: 91021, title: '第 1 话')],
                  ),
                );
              }
              return refreshCompleter.future;
            }
            return _utf8Html(_validDetailHtml);
          }),
        );

        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [routeObserver],
            home: const ComicInfoScreen(
              ComicSimple(
                id: seriesId,
                cover: '',
                title: 'AppBar 刷新测试作品',
                favouriteId: 0,
              ),
            ),
          ),
        );
        await _settleAsync(tester);

        expect(detailRequests, 1);
        final refreshBtnFinder = find.byKey(comicInfoRefreshButtonKey);
        expect(refreshBtnFinder, findsOneWidget);
        expect(find.byTooltip('刷新'), findsOneWidget);
        expect(
          find.descendant(
            of: refreshBtnFinder,
            matching: find.byIcon(Icons.refresh_rounded),
          ),
          findsOneWidget,
        );

        // Tap AppBar refresh button -> enters busy state while preserving loaded content.
        await tester.tap(refreshBtnFinder);
        await tester.pump();

        expect(detailRequests, 2);
        expect(find.byKey(comicInfoRefreshBusyKey), findsOneWidget);
        expect(tester.widget<IconButton>(refreshBtnFinder).onPressed, isNull);
        // Loaded metadata stays visible (not replaced with full-screen loading view).
        expect(find.text('舊標籤'), findsOneWidget);
        expect(find.text('舊簡介內容'), findsOneWidget);

        // Overlapping pull-to-refresh while busy must coalesce and NOT fire a 3rd request.
        await tester.fling(
          find.byType(CustomScrollView),
          const Offset(0, 320),
          1000,
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(detailRequests, 2);

        // Complete the single in-flight refresh.
        refreshCompleter.complete(
          _utf8Html(
            buildSeriesDetailHtml(
              seriesId: seriesId,
              tags: const ['新標籤'],
              description: '新簡介內容',
              chapters: const [
                (id: 91021, title: '第 1 话'),
                (id: 91022, title: '第 2 话'),
              ],
            ),
          ),
        );
        await _settleAsync(tester);
        await tester.pumpAndSettle();

        expect(detailRequests, 2);
        expect(find.byKey(comicInfoRefreshBusyKey), findsNothing);
        expect(
          tester.widget<IconButton>(refreshBtnFinder).onPressed,
          isNotNull,
        );
        expect(find.text('新標籤'), findsOneWidget);
        expect(find.text('新簡介內容'), findsOneWidget);
        expect(find.text('2 话'), findsOneWidget);
        expect(find.byKey(comicInfoChapterSheetKey), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'offline refresh failure preserves loaded metadata and shows error snackbar',
      (WidgetTester tester) async {
        const comicId = 91003;
        var detailRequests = 0;

        site.setSiteHttpClient(
          MockClient((request) async {
            if (request.url.path == '/photos-index-aid-$comicId.html') {
              detailRequests++;
              if (detailRequests == 1) {
                return _utf8Html(_validDetailHtml);
              }
              throw const SocketException('Offline during refresh');
            }
            return _utf8Html(_validDetailHtml);
          }),
        );

        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [routeObserver],
            home: const ComicInfoScreen(
              ComicSimple(
                id: comicId,
                cover: '',
                title: '离线刷新失败测试',
                favouriteId: 0,
              ),
            ),
          ),
        );
        await _settleAsync(tester);

        expect(detailRequests, 1);
        expect(find.text('測試標籤'), findsOneWidget);
        expect(find.text('測試漫畫簡介'), findsOneWidget);

        await tester.tap(find.byKey(comicInfoRefreshButtonKey));
        await _settleAsync(tester);

        expect(detailRequests, 2);
        // Loaded metadata remains intact.
        expect(find.text('測試標籤'), findsOneWidget);
        expect(find.text('測試漫畫簡介'), findsOneWidget);
        expect(find.text('(点击刷新)'), findsNothing);
        // Concise error snackbar feedback is shown.
        expect(find.byKey(comicInfoRefreshErrorSnackBarKey), findsOneWidget);
        expect(find.text('刷新失败，请检查网络'), findsOneWidget);
        // Refresh button is re-enabled after failure.
        expect(find.byKey(comicInfoRefreshBusyKey), findsNothing);
        expect(
          tester
              .widget<IconButton>(find.byKey(comicInfoRefreshButtonKey))
              .onPressed,
          isNotNull,
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'disposing screen while in-flight refresh completes or fails does not throw uncaught exceptions',
      (WidgetTester tester) async {
        const comicId = 91004;
        var detailRequests = 0;
        final refreshCompleter = Completer<http.Response>();

        site.setSiteHttpClient(
          MockClient((request) async {
            if (request.url.path == '/photos-index-aid-$comicId.html') {
              detailRequests++;
              if (detailRequests == 1) {
                return _utf8Html(_validDetailHtml);
              }
              return refreshCompleter.future;
            }
            return _utf8Html(_validDetailHtml);
          }),
        );

        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [routeObserver],
            home: const ComicInfoScreen(
              ComicSimple(
                id: comicId,
                cover: '',
                title: '退出安全刷新测试',
                favouriteId: 0,
              ),
            ),
          ),
        );
        await _settleAsync(tester);

        await tester.tap(find.byKey(comicInfoRefreshButtonKey));
        await tester.pump();
        expect(detailRequests, 2);
        expect(find.byKey(comicInfoRefreshBusyKey), findsOneWidget);

        // Unmount screen while refresh is still pending.
        await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
        await tester.pump();

        // Fail the orphaned refresh after dispose.
        refreshCompleter.completeError(
          const SocketException('Late failure after dispose'),
        );
        await _settleAsync(tester);
        expect(tester.takeException(), isNull);
      },
    );
  });
}
