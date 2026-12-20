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
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/commons.dart' show routeObserver;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/basic/methods.dart';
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
import 'package:wnacg/screens/comic_info_screen.dart';
import 'package:wnacg/screens/components/comic_list.dart';
import 'package:wnacg/screens/components/comic_pager.dart';
import 'package:wnacg/screens/components/feed_prefetch_controller.dart';
import 'package:wnacg/screens/components/images.dart';
import 'package:wnacg/screens/favourite_screen.dart';
import 'package:wnacg/screens/file_photo_view_screen.dart';

const String _shelfOrigin = 'https://www.wnacg.buzz';

const List<int> _tinyPngBytes = <int>[
  0x89,
  0x50,
  0x4E,
  0x47,
  0x0D,
  0x0A,
  0x1A,
  0x0A,
  0x00,
  0x00,
  0x00,
  0x0D,
  0x49,
  0x48,
  0x44,
  0x52,
  0x00,
  0x00,
  0x00,
  0x01,
  0x00,
  0x00,
  0x00,
  0x01,
  0x08,
  0x06,
  0x00,
  0x00,
  0x00,
  0x1F,
  0x15,
  0xC4,
  0x89,
  0x00,
  0x00,
  0x00,
  0x0A,
  0x49,
  0x44,
  0x41,
  0x54,
  0x78,
  0x9C,
  0x63,
  0x00,
  0x01,
  0x00,
  0x00,
  0x05,
  0x00,
  0x01,
  0x0D,
  0x0A,
  0x2D,
  0xB4,
  0x00,
  0x00,
  0x00,
  0x00,
  0x49,
  0x45,
  0x4E,
  0x44,
  0xAE,
  0x42,
  0x60,
  0x82,
];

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

class _ShelfRowFixture {
  final int comicId;
  final int favId;
  final String title;
  final String? coverUrl;

  const _ShelfRowFixture({
    required this.comicId,
    required this.favId,
    required this.title,
    this.coverUrl,
  });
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
    <p class="nikename_p">ShelfTester</p>
    <a href="/users-users_fav.html">我的收藏</a>
    <a href="/?ctl=users&amp;act=logout">退出登錄</a>
  </body>
</html>
''';

const String _detailPageHtml = '''
<!doctype html>
<html>
  <body>
    <div class="asTB">
      <div class="asTBcell uwconn">
        <label>分類：單行本</label>
        <label>頁數：2P</label>
        <p>簡介：离线详情占位</p>
      </div>
      <div class="asTBcell uwuinfo">
        <a href="/albums-user-uid-99.html"><p>测试作者</p></a>
      </div>
    </div>
  </body>
</html>
''';

String _favoritesHtml(List<_ShelfRowFixture> items) {
  final rows = items
      .map((item) {
        final imgTag = item.coverUrl != null && item.coverUrl!.isNotEmpty
            ? '<img src="${item.coverUrl}" />'
            : '';
        final deleteLink = item.favId > 0
            ? '<a href="/users-fav_del-aid-${item.favId}.html">删除</a>'
            : '';
        return '''
      <li class="gallary_item">
        $imgTag
        <a href="/photos-index-aid-${item.comicId}.html" title="${item.title}">${item.title}</a>
        $deleteLink
      </li>''';
      })
      .join('\n');
  return '''
<!doctype html>
<html>
  <body>
    <div class="user_name">ShelfTester</div>
    <a href="/users-logout.html">退出登錄</a>
    <div class="fav_sidebar">
      <a href="/users-users_fav.html">全部</a>
      <a href="/users-fav_class.html">收藏夹管理</a>
    </div>
    <ul class="fav_list">
      $rows
    </ul>
    <div class="paginator"><span class="thispage">1</span></div>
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
    Duration timeout = const Duration(seconds: 10),
    String? reason,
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

  Future<Directory> initEnv(
    WidgetTester tester,
    String suffix, {
    required PagerControllerMode controllerMode,
    required PagerViewMode viewMode,
    int columns = 2,
  }) async {
    tester.view.physicalSize = const Size(410, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final dir = await runRealAsync<Directory>(
      tester,
      () => Directory.systemTemp.createTemp('wnacg_lp43_$suffix'),
    );
    tempDirs.add(dir);
    await runRealAsync<void>(tester, () async {
      await initStorage(root: dir.path);
      await writeProperty('host', _shelfOrigin);
      await writeProperty('pager_controller_mode', controllerMode.toString());
      await writeProperty('pager_view_mode', viewMode.toString());
      await writeProperty('pager_column_number', '$columns');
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
    return dir;
  }

  Future<void> seedOfflineCover(
    WidgetTester tester,
    Directory dir,
    List<String> urls,
  ) async {
    final pngFile = File('${dir.path}${Platform.pathSeparator}cover_1x1.png');
    final metaFile = File(
      '${dir.path}${Platform.pathSeparator}cover_1x1.meta.json',
    );
    await runRealAsync<void>(tester, () async {
      await pngFile.writeAsBytes(_tinyPngBytes, flush: true);
      await metaFile.writeAsString('{}', flush: true);
    });
    final cached = CacheImageResult(
      localPath: pngFile.path,
      width: 1,
      height: 1,
    );
    for (final url in urls) {
      rememberResolvedCoverImage(
        url,
        cached,
        expectedEpoch: methods.imageCacheEpoch,
      );
    }
  }

  Future<void> configureShelfBackend(
    WidgetTester tester, {
    required List<_ShelfRowFixture> serverItems,
    required List<String> deleteCalls,
    Future<http.Response> Function(String path)? onDeleteRequest,
  }) async {
    final store = _MemorySessionStore();
    await store.writeCookie(_shelfOrigin, 'MPIC_AUTH=fixture_lp43_tok');
    site.setSiteHttpClient(
      MockClient((request) async => _utf8Html(_detailPageHtml)),
    );
    final service = account.AccountService(
      store: store,
      client: MockClient((request) async {
        final path = request.url.path;
        if (path == '/users-login.html' || path == '/users.html') {
          return _utf8Html(_userCenterHtml);
        }
        if (path.startsWith('/users-fav_del-aid-')) {
          deleteCalls.add(path);
          if (onDeleteRequest != null) {
            return onDeleteRequest(path);
          }
          final match = RegExp(r'aid-(\d+)').firstMatch(path);
          final favId = int.tryParse(match?.group(1) ?? '');
          if (favId != null) {
            serverItems.removeWhere((item) => item.favId == favId);
          }
          return _utf8Html('{"ret": true}');
        }
        if (path.startsWith('/users-users_fav')) {
          return _utf8Html(_favoritesHtml(serverItems));
        }
        return _utf8Html('not found', statusCode: 404);
      }),
    );
    account.configureAccountServiceForTest(service);
    await runRealAsync<void>(tester, () => login_state.initLogin());
  }

  ComicList renderedList(WidgetTester tester) =>
      tester.widget<ComicList>(find.byType(ComicList));

  Finder coverByUrl(String url) => find.byWidgetPredicate(
    (widget) => widget is ComicImage && widget.url == url,
  );

  Future<void> tapConfirmInDialog(WidgetTester tester) async {
    final dialog = find.byType(AlertDialog);
    expect(dialog, findsOneWidget);
    final candidates = <Finder>[
      find.descendant(of: dialog, matching: find.text('确定')),
      find.descendant(of: dialog, matching: find.text('移除收藏')),
      find.descendant(of: dialog, matching: find.text('确认')),
    ];
    Finder? target;
    for (final candidate in candidates) {
      if (candidate.evaluate().isNotEmpty) {
        target = candidate.first;
        break;
      }
    }
    expect(
      target,
      isNotNull,
      reason: 'Expected confirm action (确定/移除收藏/确认) inside AlertDialog',
    );
    await tester.tap(target!);
    await tester.pump();
  }

  Future<void> tapCancelInDialog(WidgetTester tester) async {
    final dialog = find.byType(AlertDialog);
    expect(dialog, findsOneWidget);
    final cancel = find.descendant(of: dialog, matching: find.text('取消'));
    expect(cancel, findsOneWidget);
    await tester.tap(cancel);
    await settleRouteTransition(tester);
    expect(find.byType(AlertDialog), findsNothing);
  }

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

  group('coord43 shelf direct long-press selection', () {
    testWidgets(
      'stream + detail mode: scroll and tap stay normal; direct longPress on row and loaded cover selects, cancels, and removes once',
      (tester) async {
        final dir = await initEnv(
          tester,
          'stream_info_',
          controllerMode: PagerControllerMode.stream,
          viewMode: PagerViewMode.info,
        );
        const cover1 = '$_shelfOrigin/covers/info_101.png';
        const cover3 = '$_shelfOrigin/covers/info_103.png';
        await seedOfflineCover(tester, dir, const <String>[cover1, cover3]);

        final serverItems = <_ShelfRowFixture>[
          const _ShelfRowFixture(
            comicId: 101,
            favId: 501,
            title: '书架详情-1',
            coverUrl: cover1,
          ),
          const _ShelfRowFixture(comicId: 102, favId: 502, title: '书架详情-2'),
          const _ShelfRowFixture(
            comicId: 103,
            favId: 0,
            title: '书架详情-无FavId',
            coverUrl: cover3,
          ),
          for (var i = 4; i <= 8; i++)
            _ShelfRowFixture(
              comicId: 100 + i,
              favId: 500 + i,
              title: '书架详情-$i',
            ),
        ];
        final deleteCalls = <String>[];
        final holdDelete = Completer<http.Response>();
        var deleteHeld = false;

        await configureShelfBackend(
          tester,
          serverItems: serverItems,
          deleteCalls: deleteCalls,
          onDeleteRequest: (path) {
            if (path == '/users-fav_del-aid-501.html' && !deleteHeld) {
              deleteHeld = true;
              return holdDelete.future;
            }
            return Future<http.Response>.value(_utf8Html('{"ret": true}'));
          },
        );

        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [routeObserver],
            home: const FavouriteScreen(inMainTab: true),
          ),
        );
        await pumpUntil(
          tester,
          () => find.text('书架详情-1').evaluate().isNotEmpty,
          reason: 'Initial detail shelf rows did not load',
        );
        expect(find.text('移除收藏'), findsNothing);
        expect(renderedList(tester).selected, isNull);

        // Short vertical scroll must not enter selection mode.
        final scrollable = find.descendant(
          of: find.byType(ComicList),
          matching: find.byType(Scrollable),
        );
        await tester.drag(scrollable, const Offset(0, -80));
        await tester.pump(const Duration(milliseconds: 200));
        expect(renderedList(tester).selected, isNull);
        expect(find.text('移除收藏'), findsNothing);
        expect(deleteCalls, isEmpty);
        await tester.drag(scrollable, const Offset(0, 60));
        await tester.pump(const Duration(milliseconds: 200));

        // Normal tap still opens detail screen.
        await tester.tap(find.text('书架详情-1'));
        await pumpUntil(
          tester,
          () => find.byType(ComicInfoScreen).evaluate().isNotEmpty,
          reason: 'Normal tap on shelf row did not open ComicInfoScreen',
        );
        expect(
          tester
              .widget<ComicInfoScreen>(find.byType(ComicInfoScreen))
              .comicSimple
              .id,
          101,
        );
        Navigator.of(tester.element(find.byType(ComicInfoScreen))).pop();
        await pumpUntil(
          tester,
          () => find.byType(ComicInfoScreen).evaluate().isEmpty,
          reason: 'ComicInfoScreen did not pop back to shelf',
        );
        expect(renderedList(tester).selected, isNull);
        expect(deleteCalls, isEmpty);

        // Direct longPress on row title (without tapping 选择) selects item 1.
        await tester.longPress(find.text('书架详情-1'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.byType(SimpleDialog), findsNothing);
        expect(find.byType(FilePhotoViewScreen), findsNothing);
        expect(find.text('已选 1'), findsOneWidget);
        expect(find.text('移除收藏'), findsOneWidget);
        expect(find.text('取消'), findsOneWidget);
        expect(
          renderedList(tester).selected?.map((item) => item.id).toList(),
          equals(<int>[101]),
        );
        expect(deleteCalls, isEmpty);

        // Cancel exits selection mode cleanly with zero deletions.
        await tester.tap(find.text('取消'));
        await tester.pump();
        expect(renderedList(tester).selected, isNull);
        expect(find.text('移除收藏'), findsNothing);
        expect(find.text('选择'), findsOneWidget);
        expect(deleteCalls, isEmpty);

        // Direct longPress on loaded cover inside detail row also selects.
        expect(coverByUrl(cover1), findsOneWidget);
        await tester.longPress(coverByUrl(cover1));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.byType(FilePhotoViewScreen), findsNothing);
        expect(find.byType(SimpleDialog), findsNothing);
        expect(find.text('已选 1'), findsOneWidget);
        expect(find.text('移除收藏'), findsOneWidget);
        expect(
          renderedList(tester).selected?.map((item) => item.id).toList(),
          equals(<int>[101]),
        );

        // Cancel inside confirmation dialog keeps item and fires zero deletes.
        await tester.tap(find.text('移除收藏'));
        await settleRouteTransition(tester);
        await tapCancelInDialog(tester);
        expect(deleteCalls, isEmpty);
        expect(find.text('书架详情-1'), findsOneWidget);
        expect(find.text('移除收藏'), findsOneWidget);

        // Confirm removal -> exactly one delete request even if tapped again.
        await tester.tap(find.text('移除收藏'));
        await settleRouteTransition(tester);
        await tapConfirmInDialog(tester);
        await pumpUntil(
          tester,
          () => deleteHeld,
          reason: 'Confirmed removal did not issue delete request',
        );
        if (find.text('移除收藏').evaluate().isNotEmpty) {
          await tester.tap(find.text('移除收藏'), warnIfMissed: false);
          await tester.pump();
        }
        expect(deleteCalls, equals(<String>['/users-fav_del-aid-501.html']));

        serverItems.removeWhere((item) => item.favId == 501);
        holdDelete.complete(_utf8Html('{"ret": true}'));
        await pumpUntil(
          tester,
          () => find.text('书架详情-1').evaluate().isEmpty,
          reason: 'Removed shelf row did not disappear from UI',
        );
        await tester.pump(const Duration(milliseconds: 100));
        expect(deleteCalls, equals(<String>['/users-fav_del-aid-501.html']));
        expect(find.text('书架详情-2'), findsOneWidget);
        expect(renderedList(tester).selected, isNull);
        expect(find.text('移除收藏'), findsNothing);
        expect(tester.takeException(), isNull);
        await unmountAndDrain(tester);
      },
    );

    testWidgets(
      'stream + cover mode: scroll and tap stay normal; direct longPress on loaded and unloaded covers selects, cancels, and removes once',
      (tester) async {
        final dir = await initEnv(
          tester,
          'stream_cover_',
          controllerMode: PagerControllerMode.stream,
          viewMode: PagerViewMode.cover,
          columns: 2,
        );
        const cover1 = '$_shelfOrigin/covers/cov_201.png';
        final fillerCovers = <String>[
          for (var i = 3; i <= 8; i++) '$_shelfOrigin/covers/cov_20$i.png',
        ];
        await seedOfflineCover(tester, dir, <String>[cover1, ...fillerCovers]);

        final serverItems = <_ShelfRowFixture>[
          const _ShelfRowFixture(
            comicId: 201,
            favId: 601,
            title: '封面本-1',
            coverUrl: cover1,
          ),
          const _ShelfRowFixture(comicId: 202, favId: 602, title: '封面本-2-未缓存'),
          for (var i = 3; i <= 8; i++)
            _ShelfRowFixture(
              comicId: 200 + i,
              favId: 600 + i,
              title: '封面本-$i',
              coverUrl: fillerCovers[i - 3],
            ),
        ];
        final deleteCalls = <String>[];
        await configureShelfBackend(
          tester,
          serverItems: serverItems,
          deleteCalls: deleteCalls,
        );

        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [routeObserver],
            home: const FavouriteScreen(inMainTab: true),
          ),
        );
        await pumpUntil(
          tester,
          () => coverByUrl(cover1).evaluate().isNotEmpty,
          reason: 'Cover-mode shelf items did not load',
        );
        expect(coverByUrl(''), findsOneWidget);
        expect(find.text('移除收藏'), findsNothing);
        expect(renderedList(tester).selected, isNull);

        // Short vertical scroll on cover grid must not select.
        final scrollable = find.descendant(
          of: find.byType(ComicList),
          matching: find.byType(Scrollable),
        );
        await tester.drag(scrollable, const Offset(0, -80));
        await tester.pump(const Duration(milliseconds: 200));
        expect(renderedList(tester).selected, isNull);
        expect(find.text('移除收藏'), findsNothing);
        await tester.drag(scrollable, const Offset(0, 60));
        await tester.pump(const Duration(milliseconds: 200));

        // Normal tap on loaded cover opens detail screen.
        await tester.tap(coverByUrl(cover1));
        await pumpUntil(
          tester,
          () => find.byType(ComicInfoScreen).evaluate().isNotEmpty,
          reason: 'Normal tap on cover tile did not open ComicInfoScreen',
        );
        expect(
          tester
              .widget<ComicInfoScreen>(find.byType(ComicInfoScreen))
              .comicSimple
              .id,
          201,
        );
        Navigator.of(tester.element(find.byType(ComicInfoScreen))).pop();
        await pumpUntil(
          tester,
          () => find.byType(ComicInfoScreen).evaluate().isEmpty,
          reason: 'ComicInfoScreen did not pop back to cover shelf',
        );
        expect(renderedList(tester).selected, isNull);

        // Direct longPress on loaded cover (without tapping 选择) enters selection.
        await tester.longPress(coverByUrl(cover1));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.byType(FilePhotoViewScreen), findsNothing);
        expect(find.byType(SimpleDialog), findsNothing);
        expect(find.text('已选 1'), findsOneWidget);
        expect(find.text('移除收藏'), findsOneWidget);
        expect(find.text('取消'), findsOneWidget);
        expect(
          renderedList(tester).selected?.map((item) => item.id).toList(),
          equals(<int>[201]),
        );
        expect(deleteCalls, isEmpty);

        // Cancel exits selection mode cleanly.
        await tester.tap(find.text('取消'));
        await tester.pump();
        expect(renderedList(tester).selected, isNull);
        expect(find.text('移除收藏'), findsNothing);
        expect(deleteCalls, isEmpty);

        // Direct longPress on unloaded/empty cover also selects and removes once.
        await tester.longPress(coverByUrl(''));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.text('已选 1'), findsOneWidget);
        expect(find.text('移除收藏'), findsOneWidget);
        expect(
          renderedList(tester).selected?.map((item) => item.id).toList(),
          equals(<int>[202]),
        );

        await tester.tap(find.text('移除收藏'));
        await settleRouteTransition(tester);
        await tapConfirmInDialog(tester);
        await pumpUntil(
          tester,
          () => renderedList(tester).data.every((item) => item.id != 202),
          reason: 'Confirmed removal did not remove unloaded-cover item',
        );
        await tester.pump(const Duration(milliseconds: 100));
        expect(deleteCalls, equals(<String>['/users-fav_del-aid-602.html']));
        expect(renderedList(tester).data.any((item) => item.id == 201), isTrue);
        expect(renderedList(tester).selected, isNull);
        expect(find.text('移除收藏'), findsNothing);
        expect(tester.takeException(), isNull);
        await unmountAndDrain(tester);
      },
    );

    for (final viewMode in const <PagerViewMode>[
      PagerViewMode.cover,
      PagerViewMode.info,
    ]) {
      testWidgets(
        'pager mode (${viewMode.name}): direct longPress selects without pre-tap, cancels, and removes once',
        (tester) async {
          final dir = await initEnv(
            tester,
            'pager_${viewMode.name}_',
            controllerMode: PagerControllerMode.pager,
            viewMode: viewMode,
            columns: 2,
          );
          const cover1 = '$_shelfOrigin/covers/pager_301.png';
          const cover2 = '$_shelfOrigin/covers/pager_302.png';
          await seedOfflineCover(tester, dir, const <String>[cover1, cover2]);

          final serverItems = <_ShelfRowFixture>[
            const _ShelfRowFixture(
              comicId: 301,
              favId: 701,
              title: '分页书架-1',
              coverUrl: cover1,
            ),
            const _ShelfRowFixture(
              comicId: 302,
              favId: 702,
              title: '分页书架-2',
              coverUrl: cover2,
            ),
          ];
          final deleteCalls = <String>[];
          await configureShelfBackend(
            tester,
            serverItems: serverItems,
            deleteCalls: deleteCalls,
          );

          await tester.pumpWidget(
            MaterialApp(
              navigatorObservers: [routeObserver],
              home: const FavouriteScreen(inMainTab: true),
            ),
          );
          await pumpUntil(
            tester,
            () =>
                find.byType(ComicList).evaluate().isNotEmpty &&
                renderedList(tester).data.length == 2,
            reason: 'Pager-mode shelf did not load',
          );
          expect(find.text('移除收藏'), findsNothing);
          expect(renderedList(tester).selected, isNull);

          final targetFinder = viewMode == PagerViewMode.cover
              ? coverByUrl(cover1)
              : find.text('分页书架-1');
          expect(targetFinder, findsOneWidget);

          // Direct longPress enters selection with item 301 selected.
          await tester.longPress(targetFinder);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 200));
          expect(find.byType(FilePhotoViewScreen), findsNothing);
          expect(find.byType(SimpleDialog), findsNothing);
          expect(find.text('已选 1'), findsOneWidget);
          expect(find.text('移除收藏'), findsOneWidget);
          expect(find.text('取消'), findsOneWidget);
          expect(
            renderedList(tester).selected?.map((item) => item.id).toList(),
            equals(<int>[301]),
          );

          // Cancel exits selection with zero delete calls.
          await tester.tap(find.text('取消'));
          await tester.pump();
          expect(renderedList(tester).selected, isNull);
          expect(find.text('移除收藏'), findsNothing);
          expect(deleteCalls, isEmpty);

          // Direct longPress again and confirm removal.
          await tester.longPress(targetFinder);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 200));
          await tester.tap(find.text('移除收藏'));
          await settleRouteTransition(tester);
          await tapConfirmInDialog(tester);
          await pumpUntil(
            tester,
            () => renderedList(tester).data.every((item) => item.id != 301),
            reason: 'Pager-mode confirmed removal did not remove item 301',
          );
          await tester.pump(const Duration(milliseconds: 100));
          expect(deleteCalls, equals(<String>['/users-fav_del-aid-701.html']));
          expect(
            renderedList(tester).data.map((e) => e.id),
            equals(<int>[302]),
          );
          expect(renderedList(tester).selected, isNull);
          expect(find.text('移除收藏'), findsNothing);
          expect(tester.takeException(), isNull);
          await unmountAndDrain(tester);
        },
      );
    }

    testWidgets(
      'favouriteId == 0 shelf row still selects via direct longPress, keeps controls reachable, and never fabricates a fake delete id',
      (tester) async {
        final dir = await initEnv(
          tester,
          'fav_id_zero_',
          controllerMode: PagerControllerMode.stream,
          viewMode: PagerViewMode.info,
        );
        const coverZero = '$_shelfOrigin/covers/zero_401.png';
        await seedOfflineCover(tester, dir, const <String>[coverZero]);

        final serverItems = <_ShelfRowFixture>[
          const _ShelfRowFixture(
            comicId: 401,
            favId: 0,
            title: '缺失收藏ID作品',
            coverUrl: coverZero,
          ),
          const _ShelfRowFixture(comicId: 402, favId: 802, title: '正常收藏作品'),
        ];
        final deleteCalls = <String>[];
        await configureShelfBackend(
          tester,
          serverItems: serverItems,
          deleteCalls: deleteCalls,
        );

        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [routeObserver],
            home: const FavouriteScreen(inMainTab: true),
          ),
        );
        await pumpUntil(
          tester,
          () => find.text('缺失收藏ID作品').evaluate().isNotEmpty,
          reason: 'favouriteId=0 row did not render on FavouriteScreen',
        );

        final parsedZeroRow = renderedList(
          tester,
        ).data.firstWhere((item) => item.id == 401);
        expect(parsedZeroRow.favouriteId, 0);

        // Direct longPress on favouriteId == 0 row must enter selection mode.
        await tester.longPress(find.text('缺失收藏ID作品'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.byType(SimpleDialog), findsNothing);
        expect(find.byType(FilePhotoViewScreen), findsNothing);
        expect(find.text('已选 1'), findsOneWidget);
        expect(find.text('移除收藏'), findsOneWidget);
        expect(find.text('取消'), findsOneWidget);
        expect(
          renderedList(tester).selected?.map((item) => item.id).toList(),
          equals(<int>[401]),
        );

        // Reaching 移除收藏 must never fabricate aid-0 or aid-401.
        await tester.tap(find.text('移除收藏'));
        await settleRouteTransition(tester);
        if (find.byType(AlertDialog).evaluate().isNotEmpty) {
          await tapConfirmInDialog(tester);
          await tester.pump(const Duration(milliseconds: 200));
        }
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 40)),
        );
        await tester.pump();

        expect(deleteCalls, isEmpty);
        expect(find.text('缺失收藏ID作品'), findsOneWidget);
        if (renderedList(tester).selected != null) {
          expect(find.text('取消'), findsOneWidget);
          await tester.tap(find.text('取消'));
          await tester.pump();
        }
        expect(renderedList(tester).selected, isNull);
        expect(find.text('移除收藏'), findsNothing);
        expect(tester.takeException(), isNull);
        await unmountAndDrain(tester);
      },
    );

    for (final mode in PagerControllerMode.values) {
      testWidgets(
        'non-shelf ComicPager (${mode.name} + detail): preserves existing PagerMenu longPress without shelf selection or 移除收藏',
        (tester) async {
          await initEnv(
            tester,
            'non_shelf_info_${mode.name}_',
            controllerMode: mode,
            viewMode: PagerViewMode.info,
          );
          final menuInvoked = <int>[];
          const item = ComicSimple(
            id: 901,
            cover: '',
            title: '非书架列表作品',
            favouriteId: 0,
          );

          await tester.pumpWidget(
            MaterialApp(
              navigatorObservers: [routeObserver],
              home: Scaffold(
                body: ComicPager(
                  showViewedMark: false,
                  prefetchConfig: const FeedPrefetchConfig(enabled: false),
                  onPage: (page) async => const FetchComicResult(
                    comics: <ComicSimple>[item],
                    currentPage: 1,
                    maxPage: 1,
                  ),
                  menus: <PagerMenu>[
                    PagerMenu(
                      name: '自定义菜单项',
                      callback: (comic) => menuInvoked.add(comic.id),
                    ),
                  ],
                ),
              ),
            ),
          );
          await pumpUntil(
            tester,
            () => find.text('非书架列表作品').evaluate().isNotEmpty,
            reason: 'Non-shelf detail ComicPager did not load',
          );

          await tester.longPress(find.text('非书架列表作品'));
          await settleRouteTransition(tester);
          expect(find.byType(SimpleDialog), findsOneWidget);
          expect(find.text('自定义菜单项'), findsOneWidget);
          expect(find.text('移除收藏'), findsNothing);
          expect(renderedList(tester).selected, isNull);

          await tester.tap(find.text('自定义菜单项'));
          await settleRouteTransition(tester);
          expect(menuInvoked, equals(<int>[901]));
          expect(renderedList(tester).selected, isNull);
          expect(find.text('移除收藏'), findsNothing);

          // Entering manual selection on non-shelf pager must not show 移除收藏.
          await tester.tap(find.text('选择'));
          await tester.pump();
          expect(find.text('移除收藏'), findsNothing);
          expect(tester.takeException(), isNull);
          await unmountAndDrain(tester);
        },
      );
    }

    testWidgets(
      'non-shelf ComicPager (stream + cover): preserves existing loaded-cover longPress menu without shelf selection',
      (tester) async {
        final dir = await initEnv(
          tester,
          'non_shelf_cover_',
          controllerMode: PagerControllerMode.stream,
          viewMode: PagerViewMode.cover,
          columns: 2,
        );
        const coverUrl = '$_shelfOrigin/covers/non_shelf_902.png';
        await seedOfflineCover(tester, dir, const <String>[coverUrl]);

        final menuInvoked = <int>[];
        const item = ComicSimple(
          id: 902,
          cover: coverUrl,
          title: '非书架封面作品',
          favouriteId: 0,
        );

        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [routeObserver],
            home: Scaffold(
              body: ComicPager(
                showViewedMark: false,
                prefetchConfig: const FeedPrefetchConfig(enabled: false),
                onPage: (page) async => const FetchComicResult(
                  comics: <ComicSimple>[item],
                  currentPage: 1,
                  maxPage: 1,
                ),
                menus: <PagerMenu>[
                  PagerMenu(
                    name: '自定义封面菜单',
                    callback: (comic) => menuInvoked.add(comic.id),
                  ),
                ],
              ),
            ),
          ),
        );
        await pumpUntil(
          tester,
          () => coverByUrl(coverUrl).evaluate().isNotEmpty,
          reason: 'Non-shelf cover ComicPager did not load',
        );

        await tester.longPress(coverByUrl(coverUrl));
        await settleRouteTransition(tester);
        expect(find.byType(SimpleDialog), findsOneWidget);
        expect(find.text('预览图片'), findsOneWidget);
        expect(find.text('自定义封面菜单'), findsOneWidget);
        expect(find.text('移除收藏'), findsNothing);
        expect(renderedList(tester).selected, isNull);

        await tester.tap(find.text('自定义封面菜单'));
        await settleRouteTransition(tester);
        expect(menuInvoked, equals(<int>[902]));
        expect(renderedList(tester).selected, isNull);
        expect(find.text('移除收藏'), findsNothing);
        expect(tester.takeException(), isNull);
        await unmountAndDrain(tester);
      },
    );
  });
}
