import 'dart:async';
import 'dart:convert' show utf8;
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/favorite_membership.dart' as fm;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/commons.dart' show routeObserver;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/feed_network.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/configs/login_state.dart' as login_state;
import 'package:wnacg/configs/pager_column_number.dart';
import 'package:wnacg/configs/pager_controller_mode.dart';
import 'package:wnacg/configs/pager_view_mode.dart';
import 'package:wnacg/configs/show_viewed_mark.dart';
import 'package:wnacg/lab/shelf/later_controller.dart';
import 'package:wnacg/lab/shelf/shelf_store.dart'
    show labShelfMarkersPropertyKey;
import 'package:wnacg/screens/components/comic_pager.dart';
import 'package:wnacg/screens/components/comic_quick_action_sheet.dart';
import 'package:wnacg/screens/components/favorite_folder_picker.dart';
import 'package:wnacg/screens/home_screen.dart';

const _hostA = 'https://qa-feed-a.example.com';
const _hostB = 'https://qa-feed-b.example.com';

class _RejectNetwork extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      throw const SocketException('Offline test forbids direct network');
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
    headers: const {'content-type': 'text/html; charset=utf-8'},
  );
}

String _homeHtml() => '''<!doctype html><html><body>
<div class="title_sort">
  <div class="title_h2">最新<em>更新</em></div>
  <div class="r"><a href="/albums.html" title="最新更新">更多&gt;&gt;</a></div>
</div>
<div class="bodywrap">
  <div class="grid">
    <div class="gallary_wrap">
      <ul class="cc">
        <li class="li gallary_item">
          <div class="pic_box"><a href="/photos-index-aid-101.html" title="首页测试作品A">
            <img alt="首页测试作品A" src="/cover/101.webp" /></a></div>
          <div class="info">
            <div class="title"><a href="/photos-index-aid-101.html" title="首页测试作品A">首页测试作品A</a></div>
            <div class="info_col">2026-12-13, 24張圖片</div>
          </div>
        </li>
      </ul>
    </div>
  </div>
</div>
</body></html>''';

String _foldersHtml(List<({int id, String name})> folders) {
  final links = folders
      .map((f) => '<a href="/users-users_fav-c-${f.id}.html">${f.name}</a>')
      .join('\n');
  return '''<!doctype html><html><body>
<p class="nikename_p">tester</p>
<div class="fav_folder">$links</div>
<div class="gallary_wrap"><ul class="cc"></ul></div>
</body></html>''';
}

ComicSimple _comic(int id, String title) =>
    ComicSimple(id: id, title: title, cover: '', favouriteId: 0);

void main() {
  Directory? root;
  HttpOverrides? originalOverrides;
  String? clipboardText;

  setUp(() {
    root = null;
    clipboardText = null;
    originalOverrides = HttpOverrides.current;
    HttpOverrides.global = _RejectNetwork();
    cache.configureImageCacheForTest(
      httpClientFactory: () =>
          throw const SocketException('Offline cover fixture'),
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') {
            final args = call.arguments as Map<dynamic, dynamic>?;
            clipboardText = args?['text'] as String?;
            return null;
          }
          if (call.method == 'Clipboard.getData') {
            return <String, dynamic>{'text': clipboardText};
          }
          return null;
        });
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
    site.setSiteHttpClient(null);
    site.closeSiteHttpClient();
    login_state.resetLoginStateForTest();
    account.resetAccountServiceForTest();
    cache.resetImageCacheForTest();
    HttpOverrides.global = originalOverrides;
    await closeStorage();
    final dir = root;
    if (dir != null && await dir.exists()) {
      await dir.delete(recursive: true);
    }
  });

  Future<void> initEnv(WidgetTester tester, String prefix) async {
    tester.view.physicalSize = const Size(410, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp(prefix);
      root = dir;
      await initStorage(root: dir.path);
      host_config.host = _hostA;
      await writeProperty(
        'pager_controller_mode',
        PagerControllerMode.stream.toString(),
      );
      await writeProperty('pager_view_mode', PagerViewMode.info.toString());
      await writeProperty('show_viewed_mark', 'false');
      await initPagerControllerMode();
      await initPagerViewMode();
      await initPagerColumnCount();
      await initShowViewedMark();
    });
  }

  Future<void> waitUntil(
    WidgetTester tester,
    bool Function() condition, {
    required String reason,
    Duration timeout = const Duration(seconds: 6),
  }) async {
    final sw = Stopwatch()..start();
    while (!condition()) {
      if (sw.elapsed > timeout) {
        fail('Timed out waiting for: $reason');
      }
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      await tester.pump(const Duration(milliseconds: 25));
    }
  }

  testWidgets(
    'HomeScreen: long-press opens ComicQuickActionSheet without Enter multi-select, supports Copy and Read Later',
    (WidgetTester tester) async {
      await initEnv(tester, 'qa_home_');
      site.setSiteHttpClient(
        MockClient((request) async => _utf8Html(_homeHtml())),
      );

      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [routeObserver],
          home: const HomeScreen(),
        ),
      );

      await waitUntil(
        tester,
        () => find.text('首页测试作品A').evaluate().isNotEmpty,
        reason: 'HomeScreen card rendered',
      );

      await tester.longPress(find.text('首页测试作品A'));
      await tester.pumpAndSettle();

      expect(find.byKey(comicQuickActionSheetKey), findsOneWidget);
      expect(find.byKey(comicQuickActionFavoriteKey), findsOneWidget);
      expect(find.byKey(comicQuickActionLaterKey), findsOneWidget);
      expect(find.byKey(comicQuickActionDownloadKey), findsOneWidget);
      expect(find.byKey(comicQuickActionCopyKey), findsOneWidget);
      expect(find.byKey(comicQuickActionSelectKey), findsNothing);
      expect(find.text('ID: 101'), findsOneWidget);

      // Copy link action copies canonical URL to clipboard.
      await tester.tap(find.byKey(comicQuickActionCopyKey));
      await tester.pumpAndSettle();
      expect(clipboardText, '$_hostA/photos-index-aid-101.html');
      await tester.pump(const Duration(seconds: 5));

      // Long-press again and toggle Read Later.
      await tester.longPress(find.text('首页测试作品A'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(comicQuickActionLaterKey));
      await waitUntil(
        tester,
        () => find.text('已加入稍后再看').evaluate().isNotEmpty,
        reason: 'Read Later SnackBar shown',
      );
      expect(labShelfLaterController.isLaterSync(101), isTrue);
      await tester.pump(const Duration(seconds: 5));
    },
  );

  testWidgets(
    'Discovery ComicPager: quick-action sheet Favorite requires login when logged out, uses manual folder picker when logged in, and supports Download + Enter multi-select + batch Favorite & Read Later',
    (WidgetTester tester) async {
      await initEnv(tester, 'qa_pager_');

      final enqueuedBatches = <List<ComicSimple>>[];
      final comics = <ComicSimple>[
        _comic(201, '发现作品-1'),
        _comic(202, '发现作品-2'),
      ];
      final deps = ComicPagerTestDependencies(
        enqueue: (list) async => enqueuedBatches.add(list),
        networkPolicy: FeedNetworkPolicy(monitorNetwork: false),
        coverBuilder: (_, _) => const SizedBox.shrink(),
      );

      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [routeObserver],
          home: Scaffold(
            body: ComicPager(
              enableDiscoveryQuickActions: true,
              testDependencies: deps,
              onPage: (page) async =>
                  FetchComicResult(comics: comics, currentPage: 1, maxPage: 1),
            ),
          ),
        ),
      );

      await waitUntil(
        tester,
        () => find.text('发现作品-1').evaluate().isNotEmpty,
        reason: 'Discovery pager loaded',
      );

      // 1. Logged-out Favorite prompts login cleanly.
      await tester.longPress(find.text('发现作品-1'));
      await tester.pumpAndSettle();
      expect(find.byKey(comicQuickActionSheetKey), findsOneWidget);
      expect(find.byKey(comicQuickActionSelectKey), findsOneWidget);
      await tester.tap(find.byKey(comicQuickActionFavoriteKey));
      await tester.pumpAndSettle();
      expect(find.text('需要登录'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();

      // 2. Quick Download enqueues single comic.
      await tester.longPress(find.text('发现作品-1'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(comicQuickActionDownloadKey));
      await tester.pumpAndSettle();
      expect(enqueuedBatches.length, 1);
      expect(enqueuedBatches.first.map((c) => c.id), [201]);
      await tester.pump(const Duration(seconds: 5));

      // 3. Configure logged-in session with a SINGLE favorite folder and verify
      // manual selection + explicit confirmation (never pre-selected).
      final sessionStore = _MemorySessionStore();
      await sessionStore.writeCookie(_hostA, 'uid=1; auth=ok');
      final favoriteWrites = <({int comicId, int folderId})>[];
      account.configureAccountServiceForTest(
        account.AccountService(
          store: sessionStore,
          client: MockClient((request) async {
            final path = request.url.path;
            if (path.contains('users-users_fav')) {
              return _utf8Html(_foldersHtml(const [(id: 77, name: '唯一收藏夹')]));
            }
            if (path.contains('users-save_fav')) {
              if (request.method == 'GET') {
                return http.Response('', 405);
              }
              final aid =
                  int.tryParse(
                    RegExp(r'id-(\d+)').firstMatch(path)?.group(1) ??
                        request.bodyFields['id'] ??
                        request.url.queryParameters['id'] ??
                        '',
                  ) ??
                  0;
              final cid =
                  int.tryParse(
                    request.bodyFields['favc_id'] ??
                        request.url.queryParameters['favc_id'] ??
                        '',
                  ) ??
                  0;
              favoriteWrites.add((comicId: aid, folderId: cid));
              return _utf8Html('{"ret":true}');
            }
            return _utf8Html('''<!doctype html><html><body>
<p class="nikename_p">tester</p>
<a href="/users-users_fav.html">我的收藏</a>
<a href="/?ctl=users&amp;act=logout">退出登錄</a>
</body></html>''');
          }),
        ),
      );
      await tester.runAsync(() async {
        await login_state.initLogin();
      });
      expect(login_state.loginState, login_state.LoginState.success);

      await tester.longPress(find.text('发现作品-1'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(comicQuickActionFavoriteKey));
      await waitUntil(
        tester,
        () => find.byKey(favoriteFolderPickerDialogKey).evaluate().isNotEmpty,
        reason: 'Favorite folder picker opened',
      );

      // Confirm button must be disabled until user manually picks the folder.
      final confirmBtn = tester.widget<FilledButton>(
        find.byKey(favoriteFolderConfirmButtonKey),
      );
      expect(confirmBtn.onPressed, isNull);
      expect(favoriteWrites, isEmpty);

      // Select folder and confirm.
      await tester.tap(find.byKey(favoriteFolderOptionKey(77)));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(favoriteFolderConfirmButtonKey));
      await waitUntil(
        tester,
        () => favoriteWrites.length == 1,
        reason: 'Single favorite write completed',
      );
      expect(favoriteWrites.first.comicId, 201);
      expect(favoriteWrites.first.folderId, 77);
      await tester.pump(const Duration(seconds: 5));

      // 4. Enter multi-select from quick-action sheet -> pre-selects pressed item
      // and exposes 全选, 下载, 收藏, 稍后再看, 取消.
      await tester.longPress(find.text('发现作品-1'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(comicQuickActionSelectKey));
      await tester.pumpAndSettle();

      expect(find.text('已选 1'), findsOneWidget);
      expect(find.text('全选'), findsOneWidget);
      expect(find.text('下载'), findsOneWidget);
      expect(find.byKey(comicPagerBatchFavoriteActionKey), findsOneWidget);
      expect(find.byKey(comicPagerBatchLaterActionKey), findsOneWidget);
      expect(find.text('取消'), findsOneWidget);

      // Select second item too -> batch Favorite.
      await tester.tap(find.text('发现作品-2'));
      await tester.pumpAndSettle();
      expect(find.text('已选 2'), findsOneWidget);

      await tester.tap(find.byKey(comicPagerBatchFavoriteActionKey));
      await waitUntil(
        tester,
        () => find.byKey(favoriteFolderPickerDialogKey).evaluate().isNotEmpty,
        reason: 'Batch favorite folder picker opened',
      );
      expect(
        tester
            .widget<FilledButton>(find.byKey(favoriteFolderConfirmButtonKey))
            .onPressed,
        isNull,
      );
      await tester.tap(find.byKey(favoriteFolderOptionKey(77)));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(favoriteFolderConfirmButtonKey));
      await waitUntil(
        tester,
        () => favoriteWrites.length == 3,
        reason: 'Batch favorite writes completed',
      );
      expect(favoriteWrites.skip(1).map((w) => w.comicId).toList(), [201, 202]);
      await tester.pumpAndSettle();
      expect(find.text('已选 2'), findsNothing);
      await tester.pump(const Duration(seconds: 5));

      // 5. Batch Read Later marks both selected comics with a single listener notification.
      await tester.runAsync(() => labShelfLaterController.ensureLoaded());
      var laterNotifications = 0;
      void onLaterChange() => laterNotifications++;
      labShelfLaterController.markersListenable.addListener(onLaterChange);
      addTearDown(
        () => labShelfLaterController.markersListenable.removeListener(
          onLaterChange,
        ),
      );

      await tester.longPress(find.text('发现作品-1'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(comicQuickActionSelectKey));
      await tester.pumpAndSettle();
      await tester.tap(find.text('发现作品-2'));
      await tester.pumpAndSettle();
      laterNotifications = 0;
      await tester.tap(find.byKey(comicPagerBatchLaterActionKey));
      await waitUntil(
        tester,
        () =>
            labShelfLaterController.isLaterSync(201) &&
            labShelfLaterController.isLaterSync(202),
        reason: 'Batch Read Later persisted both comics',
      );
      await tester.pumpAndSettle();
      expect(laterNotifications, equals(1));
      expect(find.text('已选 2'), findsNothing);
      await tester.pump(const Duration(seconds: 5));

      // Repeating batch Read Later when comics are already marked still clears selection
      // and emits only one listener notification.
      laterNotifications = 0;
      await tester.longPress(find.text('发现作品-1'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(comicQuickActionSelectKey));
      await tester.pumpAndSettle();
      await tester.tap(find.text('发现作品-2'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(comicPagerBatchLaterActionKey));
      await waitUntil(
        tester,
        () => find.text('已选 2').evaluate().isEmpty,
        reason: 'Selection cleared even when comics were already Read Later',
      );
      await tester.pumpAndSettle();
      expect(laterNotifications, equals(1));
      await tester.pump(const Duration(seconds: 5));

      // Corrupted shelf KV payload causes atomic batch error and retains selection for retry.
      await tester.runAsync(
        () => writeProperty(labShelfMarkersPropertyKey, '{corrupt-json'),
      );
      await tester.longPress(find.text('发现作品-1'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(comicQuickActionSelectKey));
      await tester.pumpAndSettle();
      await tester.tap(find.text('发现作品-2'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(comicPagerBatchLaterActionKey));
      await tester.pumpAndSettle();
      expect(find.text('已选 2'), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
    },
  );

  testWidgets(
    'Batch Favorite cancels cleanly when mirror host switches mid-flight',
    (WidgetTester tester) async {
      await initEnv(tester, 'qa_host_cancel_');
      final sessionStore = _MemorySessionStore();
      await sessionStore.writeCookie(_hostA, 'uid=1; auth=ok');
      final firstWriteCompleter = Completer<void>();
      final writes = <int>[];

      account.configureAccountServiceForTest(
        account.AccountService(
          store: sessionStore,
          client: MockClient((request) async {
            final path = request.url.path;
            if (path.contains('users-users_fav')) {
              return _utf8Html(_foldersHtml(const [(id: 88, name: '收藏夹A')]));
            }
            if (path.contains('users-save_fav')) {
              if (request.method == 'GET') {
                return http.Response('', 405);
              }
              final aid =
                  int.tryParse(
                    RegExp(r'id-(\d+)').firstMatch(path)?.group(1) ??
                        request.bodyFields['id'] ??
                        request.url.queryParameters['id'] ??
                        '',
                  ) ??
                  0;
              writes.add(aid);
              if (writes.length == 1) {
                await firstWriteCompleter.future;
              }
              return _utf8Html('{"ret":true}');
            }
            return _utf8Html('''<!doctype html><html><body>
<p class="nikename_p">tester</p>
<a href="/users-users_fav.html">我的收藏</a>
<a href="/?ctl=users&amp;act=logout">退出登錄</a>
</body></html>''');
          }),
        ),
      );
      await tester.runAsync(() async {
        await login_state.initLogin();
      });

      final comics = <ComicSimple>[
        _comic(301, '切换测试-1'),
        _comic(302, '切换测试-2'),
      ];
      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [routeObserver],
          home: Scaffold(
            body: ComicPager(
              enableDiscoveryQuickActions: true,
              refreshOnHostChange: false,
              onPage: (page) async =>
                  FetchComicResult(comics: comics, currentPage: 1, maxPage: 1),
            ),
          ),
        ),
      );

      await waitUntil(
        tester,
        () => find.text('切换测试-1').evaluate().isNotEmpty,
        reason: 'Host cancel pager loaded',
      );

      await tester.longPress(find.text('切换测试-1'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(comicQuickActionSelectKey));
      await tester.pumpAndSettle();
      await tester.tap(find.text('切换测试-2'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(comicPagerBatchFavoriteActionKey));
      await waitUntil(
        tester,
        () => find.byKey(favoriteFolderPickerDialogKey).evaluate().isNotEmpty,
        reason: 'Folder picker opened for host cancel test',
      );
      await tester.tap(find.byKey(favoriteFolderOptionKey(88)));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(favoriteFolderConfirmButtonKey));

      await waitUntil(
        tester,
        () => writes.length == 1,
        reason: 'First favorite write in flight',
      );

      // Switch host while first write is in flight -> second item must NOT be written.
      host_config.host = _hostB;
      firstWriteCompleter.complete();
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 5));

      expect(writes, [301]);
    },
  );

  testWidgets(
    'Batch Favorite runs with bounded concurrency <= 4, preserves input-ordered succeeded/failed lists, updates fm.favorites, and keeps failed items selected',
    (WidgetTester tester) async {
      await initEnv(tester, 'qa_batch_fav_pool_');
      final sessionStore = _MemorySessionStore();
      await sessionStore.writeCookie(_hostA, 'uid=1; auth=ok');

      var inFlight = 0;
      var peakInFlight = 0;
      final completers = <int, Completer<void>>{};
      const failIds = <int>{402, 405};

      account.configureAccountServiceForTest(
        account.AccountService(
          store: sessionStore,
          client: MockClient((request) async {
            final path = request.url.path;
            if (path.contains('users-users_fav')) {
              return _utf8Html(_foldersHtml(const [(id: 91, name: '并发收藏夹')]));
            }
            if (path.contains('users-save_fav')) {
              if (request.method == 'GET') {
                return http.Response('', 405);
              }
              final aid =
                  int.tryParse(
                    RegExp(r'id-(\d+)').firstMatch(path)?.group(1) ?? '',
                  ) ??
                  0;
              inFlight++;
              if (inFlight > peakInFlight) {
                peakInFlight = inFlight;
              }
              final c = completers.putIfAbsent(aid, Completer<void>.new);
              try {
                await c.future;
              } finally {
                inFlight--;
              }
              if (failIds.contains(aid)) {
                return _utf8Html('{"ret":false}', statusCode: 500);
              }
              return _utf8Html('{"ret":true}');
            }
            return _utf8Html('''<!doctype html><html><body>
<p class="nikename_p">tester</p>
<a href="/users-users_fav.html">我的收藏</a>
<a href="/?ctl=users&amp;act=logout">退出登錄</a>
</body></html>''');
          }),
        ),
      );
      await tester.runAsync(() async {
        await login_state.initLogin();
      });
      final sessionToken = login_state.loginSessionToken!;

      final comics = List<ComicSimple>.generate(
        6,
        (i) => _comic(401 + i, '并发收藏-${i + 1}'),
      );
      OfficialFavoriteBatchResult? batchResult;
      late BuildContext hostContext;

      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [routeObserver],
          home: Scaffold(
            body: Builder(
              builder: (context) {
                hostContext = context;
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      );

      final future = runOfficialFavoriteWithFolderPicker(
        hostContext,
        comics: comics,
      ).then((r) => batchResult = r);

      await waitUntil(
        tester,
        () => find.byKey(favoriteFolderPickerDialogKey).evaluate().isNotEmpty,
        reason: 'Folder picker opened for bounded batch favorite test',
      );
      await tester.tap(find.byKey(favoriteFolderOptionKey(91)));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(favoriteFolderConfirmButtonKey));

      await waitUntil(
        tester,
        () => completers.length == 4,
        reason: 'First wave of 4 concurrent favorite writes in flight',
      );
      expect(peakInFlight, equals(4));

      // Complete wave 1 in reverse order so out-of-order completion is exercised.
      for (final aid in const <int>[404, 403, 402, 401]) {
        completers[aid]!.complete();
      }
      await waitUntil(
        tester,
        () => completers.length == 6,
        reason: 'Second wave of 2 favorite writes in flight',
      );
      completers[406]!.complete();
      completers[405]!.complete();

      await tester.runAsync(() => future);
      await tester.pump();

      expect(peakInFlight, inInclusiveRange(2, 4));
      expect(batchResult, isNotNull);
      expect(batchResult!.cancelled, isFalse);
      expect(
        batchResult!.succeeded.map((c) => c.id).toList(),
        equals(<int>[401, 403, 404, 406]),
      );
      expect(
        batchResult!.failed.map((c) => c.id).toList(),
        equals(<int>[402, 405]),
      );
      for (final id in const <int>[401, 403, 404, 406]) {
        expect(fm.favorites.contains(sessionToken, id), isTrue);
      }
      for (final id in const <int>[402, 405]) {
        expect(fm.favorites.contains(sessionToken, id), isNot(isTrue));
      }
      expect(find.text('已收藏 4 项，2 项失败已保留'), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
    },
  );

  testWidgets(
    'Batch Favorite prompts login at most once on concurrent noLogin errors and stops dispatching queued items',
    (WidgetTester tester) async {
      await initEnv(tester, 'qa_batch_fav_nologin_');
      final sessionStore = _MemorySessionStore();
      await sessionStore.writeCookie(_hostA, 'uid=1; auth=ok');

      final startedIds = <int>[];
      final completers = <int, Completer<void>>{};

      account.configureAccountServiceForTest(
        account.AccountService(
          store: sessionStore,
          client: MockClient((request) async {
            final path = request.url.path;
            if (path.contains('users-users_fav')) {
              return _utf8Html(_foldersHtml(const [(id: 92, name: '失效测试夹')]));
            }
            if (path.contains('users-save_fav')) {
              final aid =
                  int.tryParse(
                    RegExp(r'id-(\d+)').firstMatch(path)?.group(1) ?? '',
                  ) ??
                  0;
              startedIds.add(aid);
              final c = completers.putIfAbsent(aid, Completer<void>.new);
              await c.future;
              return _utf8Html('{"ret":false,"msg":"请先登录"}');
            }
            return _utf8Html('''<!doctype html><html><body>
<p class="nikename_p">tester</p>
<a href="/users-users_fav.html">我的收藏</a>
<a href="/?ctl=users&amp;act=logout">退出登錄</a>
</body></html>''');
          }),
        ),
      );
      await tester.runAsync(() async {
        await login_state.initLogin();
      });

      final comics = List<ComicSimple>.generate(
        6,
        (i) => _comic(501 + i, '登录失效-${i + 1}'),
      );
      OfficialFavoriteBatchResult? batchResult;
      late BuildContext hostContext;

      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [routeObserver],
          home: Scaffold(
            body: Builder(
              builder: (context) {
                hostContext = context;
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      );

      final future = runOfficialFavoriteWithFolderPicker(
        hostContext,
        comics: comics,
      ).then((r) => batchResult = r);

      await waitUntil(
        tester,
        () => find.byKey(favoriteFolderPickerDialogKey).evaluate().isNotEmpty,
        reason: 'Folder picker opened for concurrent noLogin test',
      );
      await tester.tap(find.byKey(favoriteFolderOptionKey(92)));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(favoriteFolderConfirmButtonKey));

      await waitUntil(
        tester,
        () => completers.length == 4,
        reason: 'First wave of 4 workers in flight before concurrent noLogin',
      );

      // All 4 concurrent workers hit noLogin simultaneously.
      for (final c in completers.values) {
        if (!c.isCompleted) c.complete();
      }

      await waitUntil(
        tester,
        () => find.text('需要登录').evaluate().isNotEmpty,
        reason: 'Single login prompt dialog shown',
      );
      await tester.pumpAndSettle();
      expect(find.text('需要登录'), findsOneWidget);

      // Dismissing the single dialog completes the batch with no second dialog.
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      await tester.runAsync(() => future);

      expect(find.text('需要登录'), findsNothing);
      expect(startedIds.length, equals(4));
      expect(batchResult, isNotNull);
      expect(batchResult!.cancelled, isTrue);
      expect(batchResult!.sessionChanged, isTrue);
      expect(batchResult!.succeeded, isEmpty);
      await tester.pump(const Duration(seconds: 5));
    },
  );

  testWidgets(
    'Batch Favorite stops dispatching unclaimed items on mid-flight host switch and preserves succeeded count',
    (WidgetTester tester) async {
      await initEnv(tester, 'qa_batch_fav_host_wave_');
      final sessionStore = _MemorySessionStore();
      await sessionStore.writeCookie(_hostA, 'uid=1; auth=ok');

      final startedIds = <int>[];
      final completers = <int, Completer<void>>{};

      account.configureAccountServiceForTest(
        account.AccountService(
          store: sessionStore,
          client: MockClient((request) async {
            final path = request.url.path;
            if (path.contains('users-users_fav')) {
              return _utf8Html(_foldersHtml(const [(id: 93, name: '切流测试夹')]));
            }
            if (path.contains('users-save_fav')) {
              if (request.method == 'GET') {
                return http.Response('', 405);
              }
              final aid =
                  int.tryParse(
                    RegExp(r'id-(\d+)').firstMatch(path)?.group(1) ?? '',
                  ) ??
                  0;
              startedIds.add(aid);
              final c = completers.putIfAbsent(aid, Completer<void>.new);
              await c.future;
              return _utf8Html('{"ret":true}');
            }
            return _utf8Html('''<!doctype html><html><body>
<p class="nikename_p">tester</p>
<a href="/users-users_fav.html">我的收藏</a>
<a href="/?ctl=users&amp;act=logout">退出登錄</a>
</body></html>''');
          }),
        ),
      );
      await tester.runAsync(() async {
        await login_state.initLogin();
      });

      final comics = List<ComicSimple>.generate(
        6,
        (i) => _comic(601 + i, '切流并发-${i + 1}'),
      );
      OfficialFavoriteBatchResult? batchResult;
      late BuildContext hostContext;

      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [routeObserver],
          home: Scaffold(
            body: Builder(
              builder: (context) {
                hostContext = context;
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      );

      final future = runOfficialFavoriteWithFolderPicker(
        hostContext,
        comics: comics,
      ).then((r) => batchResult = r);

      await waitUntil(
        tester,
        () => find.byKey(favoriteFolderPickerDialogKey).evaluate().isNotEmpty,
        reason: 'Folder picker opened for host switch wave test',
      );
      await tester.tap(find.byKey(favoriteFolderOptionKey(93)));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(favoriteFolderConfirmButtonKey));

      await waitUntil(
        tester,
        () => completers.length == 4,
        reason: 'First wave of 4 items started',
      );

      // Let 601 finish while still on _hostA; worker claims 605, then switch host.
      completers[601]!.complete();
      await waitUntil(
        tester,
        () => completers.length == 5,
        reason: '5th item claimed after 601 succeeded',
      );

      // Switch mirror host -> 606 must never be claimed, and 601 remains succeeded.
      host_config.host = _hostB;
      for (final c in completers.values) {
        if (!c.isCompleted) c.complete();
      }
      await tester.runAsync(() => future);
      await tester.pump();

      expect(startedIds, isNot(contains(606)));
      expect(batchResult, isNotNull);
      expect(batchResult!.cancelled, isTrue);
      expect(batchResult!.sessionChanged, isTrue);
      expect(
        batchResult!.succeeded.map((c) => c.id).toList(),
        equals(<int>[601]),
      );
      expect(find.text('分流或登录状态已切换，已停止收藏（已成功 1 项）'), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
    },
  );
}
