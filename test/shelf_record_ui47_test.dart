import 'dart:async';
import 'dart:convert' show utf8;
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/downloads.dart' as downloads;
import 'package:wnacg/backend/favorite_membership.dart' as fm;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/commons.dart' show routeObserver;
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/download_thread_count.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/configs/login_state.dart' as login_state;
import 'package:wnacg/configs/pager_column_number.dart';
import 'package:wnacg/configs/pager_controller_mode.dart';
import 'package:wnacg/configs/pager_view_mode.dart';
import 'package:wnacg/configs/show_viewed_mark.dart';
import 'package:wnacg/configs/themes.dart';
import 'package:wnacg/configs/versions.dart';
import 'package:wnacg/screens/components/comic_list.dart';
import 'package:wnacg/screens/components/images.dart';
import 'package:wnacg/screens/favourite_screen.dart';

const String _shelfOrigin = 'https://www.wnacg.buzz';
const String _recordTitle = '记录标识书架作品';
const int _recordComicId = 4801;
const int _recordId = 7001;
const String _shelfCookie = 'MPIC_AUTH=fixture_record47_tok';

class _RejectHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw const SocketException('Offline test forbids real network access');
  }
}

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

http.Response _utf8Html(String body, {int statusCode = 200}) {
  return http.Response.bytes(
    utf8.encode(body),
    statusCode,
    headers: const <String, String>{'content-type': 'text/html; charset=utf-8'},
  );
}

const String _userCenterHtml = '''
<!doctype html>
<html>
  <body>
    <p class="nikename_p">ShelfRecordTester</p>
    <a href="/users-users_fav.html">我的收藏</a>
    <a href="/?ctl=users&amp;act=logout">退出登錄</a>
  </body>
</html>
''';

String _recordFavoritesHtml({required bool present}) {
  if (!present) {
    return '''
<!doctype html>
<html>
  <body>
    <div class="user_name">ShelfRecordTester</div>
    <a href="/users-logout.html">退出登錄</a>
    <ul class="fav_list"></ul>
    <div class="paginator"><span class="thispage">1</span></div>
  </body>
</html>
''';
  }
  return '''
<!doctype html>
<html>
  <body>
    <div class="user_name">ShelfRecordTester</div>
    <a href="/users-logout.html">退出登錄</a>
    <div class="UpdateList mt0">
      <div>
        <div class="itemBox">
          <div class="itemImg">
            <a href="/photos-index-aid-$_recordComicId.html">封面</a>
          </div>
          <div class="itemTxt">
            <div class="title">
              <p class="subname"><a href="/photos-index-aid-$_recordComicId.html" title="$_recordTitle">$_recordTitle</a></p>
            </div>
            <a href="/users-fav_del-id-$_recordId.html">删除</a>
          </div>
        </div>
      </div>
    </div>
  </body>
</html>
''';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final tempDirs = <Directory>[];
  HttpOverrides? previousHttpOverrides;
  late Zone testZone;

  Future<T> runRealAsync<T>(
    WidgetTester tester,
    Future<T> Function() action,
  ) async {
    var done = false;
    T? result;
    Object? error;
    StackTrace? stackTrace;

    testZone.run(() {
      Future<T>.sync(action).then(
        (value) {
          result = value;
          done = true;
        },
        onError: (Object e, StackTrace st) {
          error = e;
          stackTrace = st;
          done = true;
        },
      );
    });

    final sw = Stopwatch()..start();
    while (!done) {
      if (sw.elapsed > const Duration(seconds: 15)) {
        throw TimeoutException('runRealAsync timed out');
      }
      await tester.pump();
      if (done) break;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    if (error != null) {
      Error.throwWithStackTrace(error!, stackTrace ?? StackTrace.current);
    }
    return result as T;
  }

  Future<void> pumpUntil(
    WidgetTester tester,
    bool Function() predicate, {
    String? reason,
    Duration timeout = const Duration(seconds: 10),
  }) async {
    final sw = Stopwatch()..start();
    while (sw.elapsed < timeout) {
      await tester.pump();
      if (predicate()) return;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      await tester.pump(const Duration(milliseconds: 30));
      if (predicate()) return;
    }
    final texts = tester
        .widgetList<Text>(find.byType(Text))
        .map((t) => t.data)
        .whereType<String>()
        .take(20)
        .join(' | ');
    fail(
      '${reason ?? 'Condition not satisfied'} within '
      '${timeout.inMilliseconds}ms. texts=[$texts]',
    );
  }

  Future<void> settleRouteTransition(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  Future<void> initEnv(WidgetTester tester, String suffix) async {
    tester.view.physicalSize = const Size(410, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final dir = await runRealAsync<Directory>(
      tester,
      () => Directory.systemTemp.createTemp('wnacg_shelf_record47_$suffix'),
    );
    tempDirs.add(dir);
    await runRealAsync<void>(tester, () async {
      await initStorage(root: dir.path);
      await writeProperty('host', _shelfOrigin);
      await writeProperty(
        'pager_controller_mode',
        PagerControllerMode.stream.toString(),
      );
      await writeProperty(
        'pager_view_mode',
        PagerViewMode.info.toString(),
      );
      await writeProperty('pager_column_number', '2');
      await writeProperty('showViewedMark', 'false');
      await host_config.initHost();
      await initTheme();
      await initVersion();
      await initPagerControllerMode();
      await initPagerViewMode();
      await initPagerColumnCount();
      await initShowViewedMark();
      await initDownloadThreadCount();
      await initContentConvert();
    });
    clearResolvedImageMemoryCache();
    PaintingBinding.instance.imageCache.clear();
  }

  ComicList renderedList(WidgetTester tester) =>
      tester.widget<ComicList>(find.byType(ComicList));

  Future<void> unmountAndDrain(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    for (var i = 0; i < 6; i++) {
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pump(const Duration(seconds: 6));
    await tester.pump();
  }

  setUp(() {
    testZone = Zone.current;
    previousHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = _RejectHttpOverrides();
    cache.resetImageCacheForTest();
    cache.configureImageCacheForTest(
      httpClientFactory: () =>
          throw const SocketException('Offline image cache in widget test'),
    );
    downloads.resetDownloadManagerConfig();
    login_state.resetLoginStateForTest();
    fm.resetFavoriteMembershipForTest();
    resetContentConvertForTest();
    clearResolvedImageMemoryCache();
    PaintingBinding.instance.imageCache.clear();
  });

  tearDown(() async {
    await downloads.stopDownloads();
    downloads.resetDownloadManagerConfig();
    cache.resetImageCacheForTest();
    login_state.resetLoginStateForTest();
    account.resetAccountServiceForTest();
    fm.resetFavoriteMembershipForTest();
    site.setSiteHttpClient(null);
    site.closeSiteHttpClient();
    resetContentConvertForTest();
    clearResolvedImageMemoryCache();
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

  testWidgets(
    'record-id shelf long-press requires explicit confirm, cancel keeps legacy favouriteId=0, and confirm deletes exact modern id only',
    (tester) async {
      await initEnv(tester, 'record_');
      var itemPresent = true;
      final deleteRequests = <http.Request>[];

      final store = _MemorySessionStore();
      await store.writeCookie(_shelfOrigin, _shelfCookie);
      site.setSiteHttpClient(
        MockClient((request) async => _utf8Html('<html></html>')),
      );
      final service = account.AccountService(
        store: store,
        client: MockClient((request) async {
          final path = request.url.path;
          if (path == '/users-login.html' || path == '/users.html') {
            return _utf8Html(_userCenterHtml);
          }
          if (path.contains('fav_del')) {
            deleteRequests.add(request);
            if (path == '/users-fav_del-id-$_recordId.html') {
              itemPresent = false;
              return _utf8Html('{"ret": true}');
            }
            return _utf8Html('unexpected delete target', statusCode: 500);
          }
          if (path.startsWith('/users-users_fav')) {
            return _utf8Html(_recordFavoritesHtml(present: itemPresent));
          }
          return _utf8Html('not found', statusCode: 404);
        }),
      );
      account.configureAccountServiceForTest(service);
      await runRealAsync<void>(tester, () => login_state.initLogin());
      expect(login_state.loginState, login_state.LoginState.success);

      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [routeObserver],
          home: const FavouriteScreen(inMainTab: true),
        ),
      );
      await pumpUntil(
        tester,
        () => find.text(_recordTitle).evaluate().isNotEmpty,
        reason: 'record-id shelf item did not render',
      );

      final loaded = renderedList(tester).data;
      expect(loaded, hasLength(1));
      final parsed = loaded.single;
      expect(parsed.id, _recordComicId);
      expect(parsed.title, _recordTitle);
      expect(parsed.favouriteRecordId, _recordId);
      expect(parsed.favouriteId, 0);
      expect(find.text('移除收藏'), findsNothing);
      expect(deleteRequests, isEmpty);

      await tester.longPress(find.text(_recordTitle));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byType(SimpleDialog), findsNothing);
      expect(find.text('已选 1'), findsOneWidget);
      expect(find.text('移除收藏'), findsOneWidget);
      expect(find.text('取消'), findsOneWidget);
      expect(
        renderedList(tester).selected?.map((item) => item.id).toList(),
        equals(<int>[_recordComicId]),
      );
      expect(deleteRequests, isEmpty);

      await tester.tap(find.text('移除收藏'));
      await settleRouteTransition(tester);
      final dialog = find.byType(AlertDialog);
      expect(dialog, findsOneWidget);
      expect(find.text('确认移除收藏'), findsOneWidget);
      expect(
        find.descendant(of: dialog, matching: find.textContaining(_recordTitle)),
        findsOneWidget,
      );
      expect(deleteRequests, isEmpty);

      final cancel = find.descendant(of: dialog, matching: find.text('取消'));
      expect(cancel, findsOneWidget);
      await tester.tap(cancel);
      await settleRouteTransition(tester);
      expect(find.byType(AlertDialog), findsNothing);
      expect(deleteRequests, isEmpty);
      expect(find.text(_recordTitle), findsOneWidget);
      expect(find.text('移除收藏'), findsOneWidget);
      final afterCancel = renderedList(tester).data.single;
      expect(afterCancel.id, _recordComicId);
      expect(afterCancel.favouriteId, 0);
      expect(afterCancel.favouriteRecordId, _recordId);

      await tester.tap(find.text('移除收藏'));
      await settleRouteTransition(tester);
      expect(dialog, findsOneWidget);
      final confirm = find.descendant(of: dialog, matching: find.text('确定'));
      expect(confirm, findsOneWidget);
      await tester.tap(confirm);
      await pumpUntil(
        tester,
        () => deleteRequests.isNotEmpty,
        reason: 'Confirmed record-id removal did not issue a request',
      );
      await pumpUntil(
        tester,
        () => find.text(_recordTitle).evaluate().isEmpty,
        reason: 'Removed record-id shelf item did not disappear',
      );
      expect(deleteRequests, hasLength(1));
      expect(
        deleteRequests
            .map((request) => '${request.method} ${request.url.path}')
            .toList(),
        equals(<String>['GET /users-fav_del-id-$_recordId.html']),
      );
      expect(deleteRequests.single.url.query, isEmpty);
      expect(
        deleteRequests.where(
          (request) => request.url.path.toLowerCase().contains('aid'),
        ),
        isEmpty,
        reason: 'Record-id removal must not fall back to an alternate AID route',
      );
      expect(find.byType(ComicList), findsNothing);
      expect(find.text('暂无收藏'), findsOneWidget);
      expect(find.text('已选 1'), findsNothing);
      expect(find.text('移除收藏'), findsNothing);
      expect(tester.takeException(), isNull);
      await unmountAndDrain(tester);
    },
  );
}
