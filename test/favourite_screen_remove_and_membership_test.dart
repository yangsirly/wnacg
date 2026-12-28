import 'dart:async';
import 'dart:convert' show utf8;
import 'dart:io';
import 'dart:ui' show SemanticsAction;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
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
import 'package:wnacg/screens/components/comic_list.dart'
    show comicListShelfRemoveButtonKey;
import 'package:wnacg/screens/components/comic_pager.dart'
    show
        ComicPager,
        comicPagerClearFilterButtonKey,
        comicPagerFilterEmptyErrorKey,
        comicPagerFilterEmptyLoadNextButtonKey,
        comicPagerFilterEmptyViewKey,
        comicPagerMoveActionKey;
import 'package:wnacg/screens/components/favorite_folder_picker.dart'
    show
        favoriteFolderCancelButtonKey,
        favoriteFolderConfirmButtonKey,
        favoriteFolderOptionKey;
import 'package:wnacg/screens/components/main_tab_header.dart'
    show mainTabOverflowActionKey, mainTabSettingsActionKey;
import 'package:wnacg/screens/favourite_screen.dart';
import 'package:wnacg/screens/rank_screen.dart';

const String _originA = 'https://www.wnacg.buzz';
const String _originB = 'https://www.wnacg.site';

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

String _userCenterHtml(String username) =>
    '''
<!doctype html>
<html>
  <body>
    <p class="nikename_p">$username</p>
    <a href="/users-users_fav.html">我的收藏</a>
    <a href="/?ctl=users&amp;act=logout">退出登錄</a>
  </body>
</html>
''';

String _favoritesHtml({
  required String username,
  required List<({int id, String name})> folders,
  required List<({int comicId, int favId, String title})> items,
  int currentPage = 1,
  int maxPage = 1,
}) {
  final folderLinks = folders
      .map((f) => '<a href="/users-users_fav-c-${f.id}.html">${f.name}</a>')
      .join('\n');
  final itemRows = items
      .map((item) {
        final deleteAnchor = item.favId > 0
            ? '<a href="/users-fav_del-aid-${item.favId}.html">删除</a>'
            : '';
        return '''
      <li class="gallary_item">
        <a href="/photos-index-aid-${item.comicId}.html" title="${item.title}">${item.title}</a>
        $deleteAnchor
      </li>''';
      })
      .join('\n');
  final pageLinks = <String>[
    for (var p = 1; p <= maxPage; p++)
      p == currentPage
          ? '<span class="thispage">$p</span>'
          : '<a href="/users-users_fav-page-$p.html">$p</a>',
  ].join('\n');
  return '''
<!doctype html>
<html>
  <body>
    <div class="user_name">$username</div>
    <a href="/users-logout.html">退出登錄</a>
    <div class="fav_sidebar">
      <a href="/users-users_fav.html">全部</a>
      $folderLinks
      <a href="/users-fav_class.html">收藏夹管理</a>
    </div>
    <ul class="fav_list">
      $itemRows
    </ul>
    <div class="paginator">$pageLinks</div>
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
      'Condition not satisfied within ${timeout.inMilliseconds}ms. '
      'texts=[$texts]',
    );
  }

  Future<void> initTestEnv(
    WidgetTester tester,
    String suffix, {
    PagerViewMode viewMode = PagerViewMode.info,
    PagerControllerMode controllerMode = PagerControllerMode.stream,
  }) async {
    final dir = await runRealAsync<Directory>(
      tester,
      () => Directory.systemTemp.createTemp('wnacg_shelf43_$suffix'),
    );
    tempDirs.add(dir);
    await runRealAsync<void>(tester, () async {
      await initStorage(root: dir.path);
      await writeProperty('pager_view_mode', viewMode.toString());
      await writeProperty('pager_controller_mode', controllerMode.toString());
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
    await tester.pump(const Duration(seconds: 5));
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

  group('Shelf top bar contract & narrow selection bar', () {
    testWidgets(
      'keeps single header folder trigger and single-row local shortcuts at 320px/1.25x and 2x, and fits selection bar at 1.25x',
      (tester) async {
        await initTestEnv(tester, 'topbar_narrow_');
        tester.view.physicalSize = const Size(320, 568);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final store = _MemorySessionStore();
        await store.writeCookie(_originA, 'MPIC_AUTH=tok_topbar');
        final service = account.AccountService(
          store: store,
          client: MockClient((request) async {
            if (request.url.path == '/users-login.html' ||
                request.url.path == '/users.html') {
              return _utf8Html(_userCenterHtml('TopBarUser'));
            }
            if (request.url.path == '/users-users_fav.html') {
              return _utf8Html(
                _favoritesHtml(
                  username: 'TopBarUser',
                  folders: const [(id: 11, name: '常用')],
                  items: const [(comicId: 501, favId: 9501, title: '窄屏书架本')],
                ),
              );
            }
            return _utf8Html('not found', statusCode: 404);
          }),
        );
        account.configureAccountServiceForTest(service);
        await runRealAsync<void>(tester, () => login_state.initLogin());

        Future<void> pumpShelf(double textScale) => tester.pumpWidget(
          MaterialApp(
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(textScale)),
              child: child!,
            ),
            home: const FavouriteScreen(inMainTab: true),
          ),
        );
        await pumpShelf(1.25);
        await pumpUntil(tester, () => find.text('窄屏书架本').evaluate().isNotEmpty);

        // Display layout overflow menu and duplicate manage button are removed;
        // a single visible header folder trigger sits before share and settings.
        expect(find.byKey(mainTabOverflowActionKey), findsNothing);
        expect(
          find.byKey(const Key('FAVOURITE_PARTITION_MANAGE_BUTTON')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('FAVOURITE_PARTITION_RETRY_BUTTON')),
          findsNothing,
        );
        final selector = find.byKey(favouritePartitionSelectorKey);
        expect(selector, findsOneWidget);
        expect(
          find.descendant(of: find.byType(AppBar), matching: selector),
          findsOneWidget,
        );
        final selectorRect = tester.getRect(selector);
        expect(selectorRect.width, greaterThan(0));
        expect(selectorRect.left, greaterThanOrEqualTo(0));
        expect(selectorRect.right, lessThanOrEqualTo(320));

        expect(find.byKey(favouriteRecommendEntryKey), findsOneWidget);
        expect(find.byKey(favouriteShareMenuButtonKey), findsOneWidget);
        expect(find.byKey(mainTabSettingsActionKey), findsOneWidget);
        final selectorDx = selectorRect.center.dx;
        final recommendDx = tester
            .getCenter(find.byKey(favouriteRecommendEntryKey))
            .dx;
        final shareDx = tester
            .getCenter(find.byKey(favouriteShareMenuButtonKey))
            .dx;
        final settingsDx = tester
            .getCenter(find.byKey(mainTabSettingsActionKey))
            .dx;
        expect(selectorDx, lessThan(recommendDx));
        expect(recommendDx, lessThan(shareDx));
        expect(shareDx, lessThan(settingsDx));

        // Single-row local shortcuts keep 阅读历史, 我的清单, 下载 without duplicates.
        expect(find.byKey(favouriteHistoryEntryKey), findsOneWidget);
        expect(find.byKey(favouriteLocalReadingListsEntryKey), findsOneWidget);
        expect(find.byKey(favouriteDownloadsEntryKey), findsOneWidget);
        for (final entry in <(Key, String)>[
          (favouriteHistoryEntryKey, '阅读历史'),
          (favouriteLocalReadingListsEntryKey, '我的清单'),
          (favouriteDownloadsEntryKey, '下载'),
        ]) {
          final control = find.byKey(entry.$1);
          expect(control.hitTestable(), findsOneWidget);
          expect(
            find.descendant(of: control, matching: find.text(entry.$2)),
            findsOneWidget,
          );
        }
        expect(find.byKey(const Key('FAVOURITE_LATER_ENTRY')), findsNothing);
        expect(
          find.byKey(const Key('FAVOURITE_LOCAL_SHELF_ENTRY')),
          findsNothing,
        );
        expect(find.text('稍后再看'), findsNothing);
        expect(find.text('本地书架'), findsNothing);

        // Exercise actual inherited text scaling, including 2x accessibility
        // text, without hiding the title or wrapping the three entry controls.
        for (final scale in <double>[2.0, 1.25]) {
          await pumpShelf(scale);
          await tester.pump();
          final header = find.byType(AppBar);
          final title = find.descendant(
            of: header,
            matching: find.text('我的书架'),
          );
          expect(title, findsOneWidget);
          final paragraph = tester.renderObject<RenderParagraph>(title);
          expect(paragraph.didExceedMaxLines, isFalse);
          final boxes = paragraph.getBoxesForSelection(
            const TextSelection(baseOffset: 0, extentOffset: 4),
          );
          expect(boxes, isNotEmpty);
          for (final box in boxes) {
            expect(box.left, greaterThanOrEqualTo(0));
            expect(box.right, lessThanOrEqualTo(paragraph.size.width + 0.01));
          }
          final titleRect = tester.getRect(title);
          final headerRect = tester.getRect(header);
          expect(titleRect.top, greaterThanOrEqualTo(headerRect.top));
          expect(titleRect.bottom, lessThanOrEqualTo(headerRect.bottom));
          final folderRect = tester.getRect(selector);
          expect(selector.hitTestable(), findsOneWidget);
          expect(folderRect.width, greaterThanOrEqualTo(48));
          expect(folderRect.height, greaterThanOrEqualTo(48));
          expect(folderRect.top, greaterThanOrEqualTo(titleRect.bottom));
          expect(folderRect.bottom, lessThanOrEqualTo(headerRect.bottom));
          expect(folderRect.right, lessThanOrEqualTo(320));
          final entries = <Key>[
            favouriteHistoryEntryKey,
            favouriteLocalReadingListsEntryKey,
            favouriteDownloadsEntryKey,
          ].map((key) => tester.getRect(find.byKey(key))).toList();
          expect(entries[1].top, entries[0].top);
          expect(entries[2].top, entries[0].top);
          expect(entries[0].right, lessThan(entries[1].left));
          expect(entries[1].right, lessThan(entries[2].left));
          expect(entries[2].right, lessThanOrEqualTo(320));
          for (final key in <Key>[
            favouriteHistoryEntryKey,
            favouriteLocalReadingListsEntryKey,
            favouriteDownloadsEntryKey,
          ]) {
            expect(find.byKey(key).hitTestable(), findsOneWidget);
          }
          expect(tester.takeException(), isNull);
        }

        // Entering selection mode fits cleanly at 320px/1.25x without overflow.
        expect(find.text('移除收藏'), findsNothing);
        await tester.longPress(find.text('窄屏书架本'));
        await tester.pumpAndSettle();
        expect(find.text('已选 1'), findsOneWidget);
        expect(find.text('移除收藏'), findsOneWidget);
        expect(find.text('取消'), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();
        expect(find.text('移除收藏'), findsNothing);
        expect(tester.takeException(), isNull);
        await unmountAndDrain(tester);
      },
    );
  });

  testWidgets(
    'keeps FavouriteScreen local shortcuts compact, aligned, and usable at 320/390dp',
    (tester) async {
      await initTestEnv(tester, 'local_shortcuts_compact_');
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);

      Future<void> pumpShelf({
        required double width,
        double textScale = 1.0,
      }) async {
        tester.view.physicalSize = Size(width, 640);
        await tester.pumpWidget(
          MaterialApp(
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(textScale)),
              child: child!,
            ),
            home: const FavouriteScreen(inMainTab: true),
          ),
        );
        await tester.pump();
      }

      final shortcuts = <(Key, String)>[
        (favouriteHistoryEntryKey, '阅读历史'),
        (favouriteLocalReadingListsEntryKey, '我的清单'),
        (favouriteDownloadsEntryKey, '下载'),
      ];

      Future<void> verifyNormalFontRow(double width) async {
        await pumpShelf(width: width);
        final rects = <Rect>[];
        for (final (key, label) in shortcuts) {
          final control = find.byKey(key);
          expect(control, findsOneWidget);
          expect(control.hitTestable(), findsOneWidget);
          final semanticsData = tester.getSemantics(control).getSemanticsData();
          expect(semanticsData.hasAction(SemanticsAction.tap), isTrue);
          expect(semanticsData.label, contains(label));

          final labelFinder = find.descendant(
            of: control,
            matching: find.text(label),
          );
          expect(labelFinder, findsOneWidget);
          final labelRender = tester.renderObject<RenderParagraph>(labelFinder);
          final labelBoxes = labelRender.getBoxesForSelection(
            TextSelection(baseOffset: 0, extentOffset: label.length),
          );
          expect(labelBoxes, isNotEmpty);
          for (final box in labelBoxes) {
            expect(box.top, closeTo(labelBoxes.first.top, 0.01));
            expect(box.bottom, closeTo(labelBoxes.first.bottom, 0.01));
          }
          final labelRect = tester.getRect(labelFinder);
          expect(labelRect.height, lessThanOrEqualTo(24));

          final icon = find.descendant(
            of: control,
            matching: find.byType(Icon),
          );
          expect(icon, findsOneWidget);
          final iconRect = tester.getRect(icon);
          final verticalOverlap =
              (iconRect.bottom.clamp(labelRect.top, labelRect.bottom) -
                      iconRect.top.clamp(labelRect.top, labelRect.bottom))
                  .toDouble();
          expect(verticalOverlap, greaterThan(0));
          expect(
            iconRect.right <= labelRect.left ||
                labelRect.right <= iconRect.left,
            isTrue,
          );

          final tapRect = tester.getRect(control);
          expect(tester.getSize(control).height, greaterThanOrEqualTo(48));
          expect(tapRect.left, greaterThanOrEqualTo(0));
          expect(tapRect.right, lessThanOrEqualTo(width));
          rects.add(tapRect);

          final outlined = find.descendant(
            of: control,
            matching: find.byWidgetPredicate((widget) {
              if (widget is! Material) return false;
              final shape = widget.shape;
              return shape is OutlinedBorder &&
                  shape.side.style != BorderStyle.none &&
                  shape.side.width > 0;
            }),
          );
          expect(outlined, findsOneWidget);
          final outlineRect = tester.getRect(outlined);
          expect(outlineRect.height, lessThanOrEqualTo(36));
          expect(outlineRect.height, lessThan(tapRect.height));
          expect(outlineRect.top, greaterThanOrEqualTo(tapRect.top));
          expect(outlineRect.bottom, lessThanOrEqualTo(tapRect.bottom));
          expect(outlineRect.left, greaterThanOrEqualTo(tapRect.left));
          expect(outlineRect.right, lessThanOrEqualTo(tapRect.right));
        }

        expect(rects[1].top, closeTo(rects[0].top, 0.01));
        expect(rects[2].top, closeTo(rects[0].top, 0.01));
        expect(rects[1].bottom, closeTo(rects[0].bottom, 0.01));
        expect(rects[2].bottom, closeTo(rects[0].bottom, 0.01));
        expect(rects[0].right, lessThan(rects[1].left));
        expect(rects[1].right, lessThan(rects[2].left));
        expect(rects[2].right, lessThanOrEqualTo(width));
        expect(tester.takeException(), isNull);
      }

      await verifyNormalFontRow(320);
      await verifyNormalFontRow(390);

      // Larger accessibility text on the narrow screen may choose any
      // accessible fallback, but must not overflow or lose a shortcut.
      await pumpShelf(width: 320, textScale: 2.0);
      for (final (key, label) in shortcuts) {
        final control = find.byKey(key);
        expect(control, findsOneWidget);
        expect(control.hitTestable(), findsOneWidget);
        final semanticsData = tester.getSemantics(control).getSemanticsData();
        expect(semanticsData.hasAction(SemanticsAction.tap), isTrue);
        expect(semanticsData.label, contains(label));
        expect(
          find.descendant(of: control, matching: find.text(label)),
          findsOneWidget,
        );
        final rect = tester.getRect(control);
        expect(tester.getSize(control).height, greaterThanOrEqualTo(48));
        expect(rect.left, greaterThanOrEqualTo(0));
        expect(rect.right, lessThanOrEqualTo(320));
      }
      expect(tester.takeException(), isNull);
      await unmountAndDrain(tester);
    },
  );

  group('Shelf one-tap item remove affordance across layouts & folders', () {
    for (final mode in PagerViewMode.values) {
      testWidgets(
        '${mode.name}: visible one-tap remove opens per-work confirm, cancels cleanly, removes once on confirm, updates fm.favorites, and keeps folder & history',
        (tester) async {
          await initTestEnv(tester, 'onetap_${mode.name}_', viewMode: mode);
          await runRealAsync<void>(
            tester,
            () => methods.saveViewInfo(
              const ComicSimple(
                id: 701,
                cover: '',
                title: '保留历史本',
                favouriteId: 0,
              ),
            ),
          );

          final store = _MemorySessionStore();
          await store.writeCookie(_originA, 'MPIC_AUTH=tok_${mode.name}');
          final folderItems = <({int comicId, int favId, String title})>[
            (comicId: 701, favId: 8701, title: '分类内收藏本'),
            (comicId: 702, favId: 8702, title: '分类内保留本'),
          ];
          final deleteCalls = <String>[];
          var folderDeleteCalls = 0;
          var customFolderGets = 0;

          final service = account.AccountService(
            store: store,
            client: MockClient((request) async {
              if (request.url.path == '/users-login.html' ||
                  request.url.path == '/users.html') {
                return _utf8Html(_userCenterHtml('LayoutUser'));
              }
              if (request.url.path.contains('fav_class_del')) {
                folderDeleteCalls++;
                return _utf8Html('{"ret": true}');
              }
              if (request.url.path.startsWith('/users-fav_del-aid-')) {
                deleteCalls.add(request.url.path);
                folderItems.removeWhere(
                  (e) =>
                      request.url.path == '/users-fav_del-aid-${e.favId}.html',
                );
                return _utf8Html('{"ret": true}');
              }
              if (request.url.path == '/users-users_fav.html' ||
                  request.url.path == '/users-users_fav-c-55.html') {
                if (request.url.path == '/users-users_fav-c-55.html') {
                  customFolderGets++;
                }
                return _utf8Html(
                  _favoritesHtml(
                    username: 'LayoutUser',
                    folders: const [(id: 55, name: '精选夹')],
                    items: List.of(folderItems),
                  ),
                );
              }
              return _utf8Html('not found', statusCode: 404);
            }),
          );
          account.configureAccountServiceForTest(service);
          await runRealAsync<void>(tester, () => login_state.initLogin());
          final token = login_state.loginSessionToken!;

          await tester.pumpWidget(
            const MaterialApp(home: FavouriteScreen(inMainTab: true)),
          );
          const targetItem = ComicSimple(
            id: 701,
            cover: '',
            title: '分类内收藏本',
            favouriteId: 8701,
          );
          final targetBtn = find.byKey(
            comicListShelfRemoveButtonKey(targetItem),
          );
          await pumpUntil(tester, () => targetBtn.evaluate().isNotEmpty);

          // Valid shelf fetch recorded positives into fm.favorites.
          expect(fm.favorites.contains(token, 701), isTrue);
          expect(fm.favorites.contains(token, 702), isTrue);

          // Switch to custom folder view via unified top-bar selector sheet
          // and verify affordance remains visible.
          await tester.tap(find.byKey(favouritePartitionSelectorKey));
          await pumpUntil(
            tester,
            () => find
                .descendant(
                  of: find.byType(BottomSheet),
                  matching: find.text('精选夹'),
                )
                .evaluate()
                .isNotEmpty,
          );
          await tester.pumpAndSettle();
          await tester.tap(
            find.descendant(
              of: find.byType(BottomSheet),
              matching: find.text('精选夹'),
            ),
          );
          await pumpUntil(
            tester,
            () =>
                customFolderGets >= 1 &&
                find
                    .descendant(
                      of: find.byKey(favouritePartitionSelectorKey),
                      matching: find.text('精选夹'),
                    )
                    .evaluate()
                    .isNotEmpty &&
                targetBtn.evaluate().isNotEmpty,
          );

          // Tapping item remove opens explicit per-work confirmation dialog.
          final revBeforeCancel = fm.favorites.revision;
          await tester.tap(targetBtn);
          await tester.pumpAndSettle();
          expect(find.text('确认移除收藏'), findsOneWidget);
          expect(find.textContaining('分类内收藏本'), findsWidgets);
          expect(find.textContaining('不会删除收藏夹、阅读历史或本地下载'), findsOneWidget);

          // Cancelling confirmation sends 0 requests and preserves item & cache.
          await tester.tap(find.text('取消'));
          await tester.pumpAndSettle();
          expect(deleteCalls, isEmpty);
          expect(targetBtn, findsOneWidget);
          expect(fm.favorites.contains(token, 701), isTrue);
          expect(fm.favorites.revision, revBeforeCancel);

          // Confirming sends exactly 1 delete, updates shelf & fm.favorites once.
          await tester.tap(targetBtn);
          await tester.pumpAndSettle();
          await tester.tap(find.text('确定'));
          await pumpUntil(tester, () => targetBtn.evaluate().isEmpty);

          expect(deleteCalls, equals(<String>['/users-fav_del-aid-8701.html']));
          expect(folderDeleteCalls, 0);
          expect(fm.favorites.contains(token, 701), isFalse);
          expect(fm.favorites.contains(token, 702), isTrue);
          expect(fm.favorites.revision, revBeforeCancel + 1);

          // Local reading history was NOT deleted.
          final history = await runRealAsync<FetchComicResult>(
            tester,
            () => methods.fetchHistory(1),
          );
          expect(history.comics.any((c) => c.id == 701), isTrue);
          expect(tester.takeException(), isNull);
          await unmountAndDrain(tester);
        },
      );
    }
  });

  group('Missing favouriteId handling without fabricating IDs', () {
    testWidgets(
      'single unidentified item and mixed batch never invent delete IDs, keep missing item, and explain clearly',
      (tester) async {
        await initTestEnv(tester, 'missing_fav_id_');
        final store = _MemorySessionStore();
        await store.writeCookie(_originA, 'MPIC_AUTH=tok_missing_id');
        final deleteCalls = <String>[];

        final service = account.AccountService(
          store: store,
          client: MockClient((request) async {
            if (request.url.path == '/users-login.html' ||
                request.url.path == '/users.html') {
              return _utf8Html(_userCenterHtml('MissingIdUser'));
            }
            if (request.url.path.startsWith('/users-fav_del-aid-')) {
              deleteCalls.add(request.url.path);
              return _utf8Html('{"ret": true}');
            }
            if (request.url.path == '/users-users_fav.html') {
              return _utf8Html(
                _favoritesHtml(
                  username: 'MissingIdUser',
                  folders: const [],
                  items: const [
                    (comicId: 801, favId: 0, title: '无删除标识作品'),
                    (comicId: 802, favId: 9802, title: '有效标识作品'),
                  ],
                ),
              );
            }
            return _utf8Html('not found', statusCode: 404);
          }),
        );
        account.configureAccountServiceForTest(service);
        await runRealAsync<void>(tester, () => login_state.initLogin());
        final token = login_state.loginSessionToken!;

        await tester.pumpWidget(
          const MaterialApp(home: FavouriteScreen(inMainTab: true)),
        );
        await pumpUntil(
          tester,
          () => find.text('无删除标识作品').evaluate().isNotEmpty,
        );

        // 1) One-tap remove on unidentified item: never calls delete API, keeps item, explains.
        const missingItem = ComicSimple(
          id: 801,
          cover: '',
          title: '无删除标识作品',
          favouriteId: 0,
        );
        final revBefore = fm.favorites.revision;
        await tester.tap(
          find.byKey(comicListShelfRemoveButtonKey(missingItem)),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('确定'));
        await pumpUntil(
          tester,
          () => find.textContaining('无法识别该作品的收藏移除标识').evaluate().isNotEmpty,
        );

        expect(deleteCalls, isEmpty);
        expect(find.text('无删除标识作品'), findsOneWidget);
        expect(find.textContaining('无法识别该作品的收藏移除标识'), findsOneWidget);
        expect(fm.favorites.contains(token, 801), isTrue);
        expect(fm.favorites.revision, revBefore);

        // Drain toast before next action.
        await tester.pump(const Duration(seconds: 5));

        // 2) Mixed batch (missing + valid): deletes only 9802, never 0 or 801, keeps missing item.
        await tester.tap(find.text('选择'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('全选'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('移除收藏'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('确定'));
        await pumpUntil(
          tester,
          () =>
              find.text('有效标识作品').evaluate().isEmpty &&
              find.textContaining('缺少有效的收藏移除标识').evaluate().isNotEmpty,
        );

        expect(deleteCalls, equals(<String>['/users-fav_del-aid-9802.html']));
        expect(find.text('无删除标识作品'), findsOneWidget);
        expect(find.textContaining('缺少有效的收藏移除标识'), findsOneWidget);
        expect(fm.favorites.contains(token, 802), isFalse);
        expect(fm.favorites.contains(token, 801), isTrue);
        expect(fm.favorites.revision, revBefore + 1);
        expect(tester.takeException(), isNull);
        await unmountAndDrain(tester);
      },
    );
  });

  group('FavoriteMembership freshness & in-progress delete protection', () {
    for (final mode in PagerControllerMode.values) {
      testWidgets(
        '${mode.name}: defers external added refresh while covered or deleting, coalesces to one refresh, and avoids stale session pollution',
        (tester) async {
          await initTestEnv(
            tester,
            'fm_fresh_${mode.name}_',
            controllerMode: mode,
          );
          final store = _MemorySessionStore();
          await store.writeCookie(_originA, 'MPIC_AUTH=tok_fm_a_${mode.name}');
          await store.writeCookie(_originB, 'MPIC_AUTH=tok_fm_b_${mode.name}');

          final serverItems = <({int comicId, int favId, String title})>[
            (comicId: 901, favId: 9901, title: '初始书架本'),
          ];
          var originAFavGets = 0;
          final holdDelete = Completer<http.Response>();
          var deleteHeld = false;

          final service = account.AccountService(
            store: store,
            client: MockClient((request) async {
              final isOriginB = request.url.origin == _originB;
              final user = isOriginB ? 'UserB' : 'UserA';
              if (request.url.path == '/users-login.html' ||
                  request.url.path == '/users.html') {
                return _utf8Html(_userCenterHtml(user));
              }
              if (request.url.path == '/users-fav_del-aid-9901.html') {
                deleteHeld = true;
                return holdDelete.future;
              }
              if (request.url.path == '/users-users_fav.html') {
                if (isOriginB) {
                  return _utf8Html(
                    _favoritesHtml(
                      username: user,
                      folders: const [],
                      items: const [(comicId: 999, favId: 9999, title: '乙源本')],
                    ),
                  );
                }
                originAFavGets++;
                return _utf8Html(
                  _favoritesHtml(
                    username: user,
                    folders: const [],
                    items: List.of(serverItems),
                  ),
                );
              }
              return _utf8Html('not found', statusCode: 404);
            }),
          );
          account.configureAccountServiceForTest(service);
          await runRealAsync<void>(tester, () => login_state.initLogin());
          final tokenA = login_state.loginSessionToken!;

          await tester.pumpWidget(
            MaterialApp(
              navigatorObservers: [routeObserver],
              home: const FavouriteScreen(inMainTab: true),
            ),
          );
          await pumpUntil(
            tester,
            () =>
                originAFavGets >= 2 && find.text('初始书架本').evaluate().isNotEmpty,
          );
          expect(fm.favorites.contains(tokenA, 901), isTrue);

          // 1) Push a covering route -> multiple fm.favorites.added calls defer and coalesce.
          final nav = Navigator.of(
            tester.element(find.byType(FavouriteScreen)),
          );
          unawaited(
            nav.push<void>(
              MaterialPageRoute<void>(
                builder: (_) => const Scaffold(body: Text('覆盖详情页')),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.text('覆盖详情页'), findsOneWidget);

          final getsWhileCovered = originAFavGets;
          serverItems.insert(0, (comicId: 902, favId: 9902, title: '新加收藏本-1'));
          serverItems.insert(0, (comicId: 903, favId: 9903, title: '新加收藏本-2'));
          fm.favorites.added(tokenA, 902);
          fm.favorites.added(tokenA, 903);
          await tester.pump();
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 30)),
          );
          await tester.pump();
          expect(originAFavGets, getsWhileCovered);

          // Popping back triggers exactly ONE coalesced refresh.
          nav.pop();
          await pumpUntil(
            tester,
            () => find.text('新加收藏本-2').evaluate().isNotEmpty,
          );
          expect(originAFavGets, getsWhileCovered + 1);
          expect(find.text('新加收藏本-1'), findsOneWidget);

          // 2) Start deleting 901; an external added arrives mid-delete -> does NOT reset/interrupt delete.
          const item901 = ComicSimple(
            id: 901,
            cover: '',
            title: '初始书架本',
            favouriteId: 9901,
          );
          final item901Btn = find.byKey(comicListShelfRemoveButtonKey(item901));
          await tester.ensureVisible(item901Btn);
          await tester.tap(item901Btn);
          await tester.pumpAndSettle();
          await tester.tap(find.text('确定'));
          await pumpUntil(tester, () => deleteHeld);

          final getsDuringDelete = originAFavGets;
          serverItems
            ..removeWhere((e) => e.comicId == 901)
            ..insert(0, (comicId: 904, favId: 9904, title: '删除后补齐新本'));
          fm.favorites.added(tokenA, 904);
          await tester.pump();
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 30)),
          );
          await tester.pump();
          expect(originAFavGets, getsDuringDelete);

          // Completing delete removes 901, updates fm.favorites, then flushes the single deferred refresh.
          holdDelete.complete(_utf8Html('{"ret": true}'));
          await pumpUntil(
            tester,
            () =>
                find.text('初始书架本').evaluate().isEmpty &&
                find.text('删除后补齐新本').evaluate().isNotEmpty,
          );
          expect(originAFavGets, getsDuringDelete + 1);
          expect(fm.favorites.contains(tokenA, 901), isFalse);
          expect(fm.favorites.contains(tokenA, 904), isTrue);

          // 3) Switching host isolates tokenA and does not pollute tokenB.
          // Host switch leaves origin A's session token valid; A's authenticated
          // page already reported 904, so it stays positive for tokenA only.
          await runRealAsync<void>(
            tester,
            () => host_config.applyHostSelection(_originB, isCustom: false),
          );
          await pumpUntil(tester, () => find.text('乙源本').evaluate().isNotEmpty);
          final tokenB = login_state.loginSessionToken!;
          expect(tokenB, isNot(tokenA));
          expect(fm.favorites.contains(tokenB, 999), isTrue);
          expect(fm.favorites.contains(tokenB, 904), isNull);
          expect(fm.favorites.contains(tokenA, 904), isTrue);
          expect(fm.favorites.contains(tokenA, 999), isNull);

          expect(tester.takeException(), isNull);
          await unmountAndDrain(tester);
        },
      );
    }
  });

  group('Downloaded badges, batch folder move, and local title filter', () {
    testWidgets(
      'hides viewed badge on FavouriteScreen while keeping showViewedMark on RankScreen',
      (tester) async {
        await initTestEnv(tester, 'viewed_badges_');
        await runRealAsync<void>(tester, () async {
          await writeProperty('showViewedMark', 'true');
          await initShowViewedMark();
          await methods.updateViewLog(601, 1);
        });

        final store = _MemorySessionStore();
        await store.writeCookie(_originA, 'MPIC_AUTH=tok_viewed');
        final service = account.AccountService(
          store: store,
          client: MockClient((request) async {
            if (request.url.path == '/users-login.html' ||
                request.url.path == '/users.html') {
              return _utf8Html(_userCenterHtml('ViewedUser'));
            }
            if (request.url.path == '/users-users_fav.html') {
              return _utf8Html(
                _favoritesHtml(
                  username: 'ViewedUser',
                  folders: const [(id: 11, name: '常用')],
                  items: const [
                    (comicId: 601, favId: 9601, title: '已读作品'),
                    (comicId: 602, favId: 9602, title: '未读作品'),
                  ],
                ),
              );
            }
            return _utf8Html('not found', statusCode: 404);
          }),
        );
        account.configureAccountServiceForTest(service);
        await runRealAsync<void>(tester, () => login_state.initLogin());

        await tester.pumpWidget(
          const MaterialApp(home: FavouriteScreen(inMainTab: true)),
        );
        await pumpUntil(tester, () => find.text('已读作品').evaluate().isNotEmpty);
        expect(find.text('已读作品'), findsOneWidget);
        expect(find.text('未读作品'), findsOneWidget);
        expect(find.byIcon(Icons.visibility), findsNothing);
        final favPager = tester.widget<ComicPager>(find.byType(ComicPager));
        expect(favPager.showViewedMark, isFalse);

        // Verify RankScreen still passes showViewedMark: true to ComicPager.
        site.setSiteHttpClient(
          MockClient(
            (request) async => _utf8Html('<html><body></body></html>'),
          ),
        );
        await tester.pumpWidget(const MaterialApp(home: RankScreen()));
        await tester.pump();
        final rankPager = tester.widget<ComicPager>(find.byType(ComicPager));
        expect(rankPager.showViewedMark, isTrue);

        expect(tester.takeException(), isNull);
        await unmountAndDrain(tester);
      },
    );

    for (final mode in <PagerControllerMode>[
      PagerControllerMode.stream,
      PagerControllerMode.pager,
    ]) {
      testWidgets(
        '${mode.name}: batch move enforces save-before-delete, retains failed items, and handles all-favorites & cancel',
        (tester) async {
          await initTestEnv(
            tester,
            'batch_move_${mode.name}_',
            controllerMode: mode,
          );
          final store = _MemorySessionStore();
          await store.writeCookie(_originA, 'MPIC_AUTH=tok_move_${mode.name}');

          final requestLog = <String>[];
          var failSaveForComicId = -1;
          var failDeleteForFavId = -1;
          final folder11Items = <({int comicId, int favId, String title})>[
            (comicId: 701, favId: 9701, title: '移动甲'),
            (comicId: 702, favId: 9702, title: '移动乙'),
          ];
          final allItems = <({int comicId, int favId, String title})>[
            (comicId: 701, favId: 9701, title: '移动甲'),
            (comicId: 702, favId: 9702, title: '移动乙'),
          ];

          final service = account.AccountService(
            store: store,
            client: MockClient((request) async {
              final path = request.url.path;
              if (path == '/users-login.html' || path == '/users.html') {
                return _utf8Html(_userCenterHtml('MoveUser'));
              }
              if (path == '/users-users_fav.html') {
                return _utf8Html(
                  _favoritesHtml(
                    username: 'MoveUser',
                    folders: const [(id: 11, name: '常用'), (id: 22, name: '精选')],
                    items: allItems,
                  ),
                );
              }
              if (path == '/users-users_fav-c-11.html') {
                return _utf8Html(
                  _favoritesHtml(
                    username: 'MoveUser',
                    folders: const [(id: 11, name: '常用'), (id: 22, name: '精选')],
                    items: folder11Items,
                  ),
                );
              }
              final saveMatch = RegExp(
                r'^/users-save_fav-id-(\d+)\.html$',
              ).firstMatch(path);
              if (saveMatch != null) {
                final comicId = int.parse(saveMatch.group(1)!);
                if (request.method == 'GET') {
                  return _utf8Html('{"ret": false}', statusCode: 405);
                }
                requestLog.add('SAVE:$comicId:${request.body}');
                if (comicId == failSaveForComicId) {
                  return _utf8Html('{"ret": false}', statusCode: 500);
                }
                return _utf8Html('{"ret": true}');
              }
              final delMatch = RegExp(
                r'^/users-fav_del-aid-(\d+)\.html$',
              ).firstMatch(path);
              if (delMatch != null) {
                final favId = int.parse(delMatch.group(1)!);
                requestLog.add('DEL:$favId');
                if (favId == failDeleteForFavId) {
                  return _utf8Html('error', statusCode: 500);
                }
                folder11Items.removeWhere((e) => e.favId == favId);
                return _utf8Html('{"ret": true}');
              }
              return _utf8Html('not found', statusCode: 404);
            }),
          );
          account.configureAccountServiceForTest(service);
          await runRealAsync<void>(tester, () => login_state.initLogin());

          await tester.pumpWidget(
            const MaterialApp(home: FavouriteScreen(inMainTab: true)),
          );
          await pumpUntil(tester, () => find.text('移动甲').evaluate().isNotEmpty);

          // 1) In all-favorites (_partitionId == 0), assign to folder 22 without deleting source.
          await tester.tap(find.text('选择'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('移动甲'));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(comicPagerMoveActionKey));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(favoriteFolderOptionKey(22)));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(favoriteFolderConfirmButtonKey));
          await pumpUntil(tester, () => requestLog.length == 1);
          await tester.pumpAndSettle();

          expect(requestLog, equals(<String>['SAVE:701:favc_id=22']));
          expect(find.text('移动甲'), findsOneWidget);
          expect(find.text('已选 1'), findsNothing);
          requestLog.clear();

          // 2) Switch to folder 11 (常用).
          await tester.tap(find.byKey(favouritePartitionSelectorKey));
          await tester.pumpAndSettle();
          await tester.tap(
            find.descendant(
              of: find.byType(BottomSheet),
              matching: find.text('常用'),
            ),
          );
          await pumpUntil(tester, () => find.text('移动甲').evaluate().isNotEmpty);
          await tester.pumpAndSettle();

          // 3) Cancel and same-folder pick make zero write calls.
          await tester.tap(find.text('选择'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('全选'));
          await tester.pumpAndSettle();
          expect(find.text('已选 2'), findsOneWidget);

          await tester.tap(find.byKey(comicPagerMoveActionKey));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(favoriteFolderCancelButtonKey));
          await tester.pumpAndSettle();
          expect(requestLog, isEmpty);
          expect(find.text('已选 2'), findsOneWidget);

          await tester.tap(find.byKey(comicPagerMoveActionKey));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(favoriteFolderOptionKey(11)));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(favoriteFolderConfirmButtonKey));
          await tester.pumpAndSettle();
          expect(requestLog, isEmpty);
          expect(find.text('已选 2'), findsOneWidget);

          // 4) Partial failure: 701 succeeds (save before delete), 702 fails save -> never deletes 702.
          failSaveForComicId = 702;
          await tester.tap(find.byKey(comicPagerMoveActionKey));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(favoriteFolderOptionKey(22)));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(favoriteFolderConfirmButtonKey));
          await pumpUntil(tester, () => find.text('移动甲').evaluate().isEmpty);
          await tester.pumpAndSettle();

          expect(
            requestLog.toSet(),
            equals(<String>{
              'SAVE:701:favc_id=22',
              'DEL:9701',
              'SAVE:702:favc_id=22',
            }),
          );
          expect(requestLog.length, equals(3));
          expect(requestLog, isNot(contains('DEL:9702')));
          expect(
            requestLog.indexOf('SAVE:701:favc_id=22'),
            lessThan(requestLog.indexOf('DEL:9701')),
          );
          expect(find.text('移动甲'), findsNothing);
          expect(find.text('移动乙'), findsOneWidget);
          expect(find.text('已选 1'), findsOneWidget);
          requestLog.clear();

          // 5) Partial failure: 702 save succeeds but delete fails -> retained in list and selected.
          failSaveForComicId = -1;
          failDeleteForFavId = 9702;
          await tester.tap(find.byKey(comicPagerMoveActionKey));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(favoriteFolderOptionKey(22)));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(favoriteFolderConfirmButtonKey));
          await pumpUntil(tester, () => requestLog.length == 2);
          await tester.pumpAndSettle();

          expect(
            requestLog,
            equals(<String>['SAVE:702:favc_id=22', 'DEL:9702']),
          );
          expect(find.text('移动乙'), findsOneWidget);
          expect(find.text('已选 1'), findsOneWidget);

          expect(tester.takeException(), isNull);
          await unmountAndDrain(tester);
        },
      );

      testWidgets(
        '${mode.name}: inline local title filter filters in memory, scopes select-all, shows clear-filter empty state, and clears on folder switch',
        (tester) async {
          await initTestEnv(
            tester,
            'local_filter_${mode.name}_',
            controllerMode: mode,
          );
          await runRealAsync<void>(
            tester,
            () => setContentConvertMode(ContentConvertMode.t2s),
          );

          final store = _MemorySessionStore();
          await store.writeCookie(
            _originA,
            'MPIC_AUTH=tok_filter_${mode.name}',
          );
          var favListGets = 0;

          final service = account.AccountService(
            store: store,
            client: MockClient((request) async {
              final path = request.url.path;
              if (path == '/users-login.html' || path == '/users.html') {
                return _utf8Html(_userCenterHtml('FilterUser'));
              }
              if (path == '/users-users_fav.html') {
                favListGets++;
                return _utf8Html(
                  _favoritesHtml(
                    username: 'FilterUser',
                    folders: const [(id: 11, name: '常用')],
                    items: const [
                      (comicId: 801, favId: 9801, title: 'Alpha 漫畫集'),
                      (comicId: 802, favId: 9802, title: 'Beta Story'),
                    ],
                  ),
                );
              }
              if (path == '/users-users_fav-c-11.html') {
                return _utf8Html(
                  _favoritesHtml(
                    username: 'FilterUser',
                    folders: const [(id: 11, name: '常用')],
                    items: const [(comicId: 803, favId: 9803, title: '常用夹作品')],
                  ),
                );
              }
              return _utf8Html('not found', statusCode: 404);
            }),
          );
          account.configureAccountServiceForTest(service);
          await runRealAsync<void>(tester, () => login_state.initLogin());

          await tester.pumpWidget(
            const MaterialApp(home: FavouriteScreen(inMainTab: true)),
          );
          await pumpUntil(
            tester,
            () => find.text('Beta Story').evaluate().isNotEmpty,
          );
          final getsAfterLoad = favListGets;

          // Case-insensitive match on ccConvert simplified title ('漫画' matches '漫畫') without network calls.
          await tester.enterText(
            find.byKey(favouriteFilterInputKey),
            'alpha 漫画',
          );
          await tester.pump();
          expect(favListGets, getsAfterLoad);
          expect(find.text('Beta Story'), findsNothing);
          expect(find.textContaining('Alpha'), findsOneWidget);

          // Select-all scopes to visible filtered items only (1 item, not 2).
          await tester.tap(find.text('选择'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('全选'));
          await tester.pumpAndSettle();
          expect(find.text('已选 1'), findsOneWidget);
          await tester.tap(find.text('取消'));
          await tester.pumpAndSettle();

          // Non-matching query shows clear-filter empty state; tapping clear restores items.
          await tester.enterText(
            find.byKey(favouriteFilterInputKey),
            'NoSuchTitle',
          );
          await tester.pump();
          expect(find.byKey(comicPagerClearFilterButtonKey), findsOneWidget);
          expect(find.text('Beta Story'), findsNothing);
          await tester.tap(find.byKey(comicPagerClearFilterButtonKey));
          await tester.pump();
          expect(find.text('Beta Story'), findsOneWidget);
          expect(favListGets, getsAfterLoad);

          // Switching folders clears active filter.
          await tester.enterText(find.byKey(favouriteFilterInputKey), 'beta');
          await tester.pump();
          expect(find.byKey(favouriteFilterClearButtonKey), findsOneWidget);
          await tester.tap(find.byKey(favouritePartitionSelectorKey));
          await tester.pumpAndSettle();
          await tester.tap(
            find.descendant(
              of: find.byType(BottomSheet),
              matching: find.text('常用'),
            ),
          );
          await pumpUntil(
            tester,
            () => find.text('常用夹作品').evaluate().isNotEmpty,
          );
          expect(find.byKey(favouriteFilterClearButtonKey), findsNothing);

          expect(tester.takeException(), isNull);
          await unmountAndDrain(tester);
        },
      );
    }

    for (final mode in PagerViewMode.values) {
      testWidgets(
        '${mode.name}: separates downloaded badge from 48x48 remove hit target without overlap and hides viewed badge',
        (tester) async {
          await initTestEnv(
            tester,
            'badge_target_${mode.name}_',
            viewMode: mode,
          );
          await runRealAsync<void>(tester, () async {
            await writeProperty('showViewedMark', 'true');
            await initShowViewedMark();
            await methods.updateViewLog(611, 1);
            await db.insert('downloads', <String, Object?>{
              'id': 611,
              'host': _originA,
              'cover': '',
              'title': '已读已下载作品',
              'status': downloads.downloadStatusSuccess,
              'cover_download': 1,
              'fetched_info': 1,
              'fetch_page': 1,
              'page_count': 10,
              'page_down': 10,
              'deleting': 0,
              'cover_path': '',
              'created_at': 1000,
            });
          });

          final store = _MemorySessionStore();
          await store.writeCookie(_originA, 'MPIC_AUTH=tok_bt_${mode.name}');
          final service = account.AccountService(
            store: store,
            client: MockClient((request) async {
              if (request.url.path == '/users-login.html' ||
                  request.url.path == '/users.html') {
                return _utf8Html(_userCenterHtml('BadgeUser'));
              }
              if (request.url.path == '/users-users_fav.html') {
                return _utf8Html(
                  _favoritesHtml(
                    username: 'BadgeUser',
                    folders: const [(id: 11, name: '常用')],
                    items: const [
                      (comicId: 611, favId: 9611, title: '已读已下载作品'),
                      (comicId: 612, favId: 9612, title: '普通未读作品'),
                    ],
                  ),
                );
              }
              return _utf8Html('not found', statusCode: 404);
            }),
          );
          account.configureAccountServiceForTest(service);
          await runRealAsync<void>(tester, () => login_state.initLogin());

          await tester.pumpWidget(
            const MaterialApp(home: FavouriteScreen(inMainTab: true)),
          );
          const item611 = ComicSimple(
            id: 611,
            cover: '',
            title: '已读已下载作品',
            favouriteId: 9611,
          );
          final removeFinder = find.byKey(
            comicListShelfRemoveButtonKey(item611),
          );
          await pumpUntil(
            tester,
            () =>
                find
                    .byIcon(Icons.download_done_rounded)
                    .evaluate()
                    .isNotEmpty &&
                removeFinder.evaluate().isNotEmpty,
          );

          expect(find.byIcon(Icons.visibility), findsNothing);
          final downloadedRect = tester.getRect(
            find.byIcon(Icons.download_done_rounded),
          );
          final removeRect = tester.getRect(removeFinder);

          expect(removeRect.width, greaterThanOrEqualTo(48));
          expect(removeRect.height, greaterThanOrEqualTo(48));
          expect(downloadedRect.overlaps(removeRect), isFalse);

          if (mode == PagerViewMode.info) {
            final coverCardRect = tester.getRect(find.byType(Card).first);
            expect(
              downloadedRect.left,
              greaterThanOrEqualTo(coverCardRect.left),
            );
            expect(
              downloadedRect.right,
              lessThanOrEqualTo(coverCardRect.right),
            );
            expect(downloadedRect.top, greaterThanOrEqualTo(coverCardRect.top));
            expect(
              downloadedRect.bottom,
              lessThanOrEqualTo(coverCardRect.bottom),
            );
          } else {
            expect(downloadedRect.left, lessThan(removeRect.left));
          }

          expect(tester.takeException(), isNull);
          await unmountAndDrain(tester);
        },
      );
    }

    testWidgets(
      'inline all/downloaded status chips filter locally, hide read/unread chips, combine with title search, and reset via clear actions',
      (tester) async {
        tester.view.physicalSize = const Size(400, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });
        await initTestEnv(tester, 'status_chips_');
        await runRealAsync<void>(tester, () async {
          await writeProperty('showViewedMark', 'true');
          await initShowViewedMark();
          // 811: downloaded + read
          // 812: downloaded + unread
          // 813: not downloaded (pending only) + read
          // 814: not downloaded + unread
          await methods.updateViewLog(811, 1);
          await methods.updateViewLog(813, 1);
          for (final entry in const [
            (id: 811, status: downloads.downloadStatusSuccess, deleting: 0),
            (id: 812, status: downloads.downloadStatusSuccess, deleting: 0),
            (id: 813, status: downloads.downloadStatusPending, deleting: 0),
          ]) {
            await db.insert('downloads', <String, Object?>{
              'id': entry.id,
              'host': _originA,
              'cover': '',
              'title': 'Comic ${entry.id}',
              'status': entry.status,
              'cover_download': 1,
              'fetched_info': 1,
              'fetch_page': 1,
              'page_count': 10,
              'page_down': 10,
              'deleting': entry.deleting,
              'cover_path': '',
              'created_at': 1000 + entry.id,
            });
          }
        });

        final store = _MemorySessionStore();
        await store.writeCookie(_originA, 'MPIC_AUTH=tok_chips');
        var favListGets = 0;
        final service = account.AccountService(
          store: store,
          client: MockClient((request) async {
            final path = request.url.path;
            if (path == '/users-login.html' || path == '/users.html') {
              return _utf8Html(_userCenterHtml('ChipUser'));
            }
            if (path == '/users-users_fav.html') {
              favListGets++;
              return _utf8Html(
                _favoritesHtml(
                  username: 'ChipUser',
                  folders: const [(id: 11, name: '常用')],
                  items: const [
                    (comicId: 811, favId: 9811, title: 'Alpha 已下已读'),
                    (comicId: 812, favId: 9812, title: 'Alpha 已下未读'),
                    (comicId: 813, favId: 9813, title: 'Beta 未下已读'),
                    (comicId: 814, favId: 9814, title: 'Beta 未下未读'),
                  ],
                ),
              );
            }
            return _utf8Html('not found', statusCode: 404);
          }),
        );
        account.configureAccountServiceForTest(service);
        await runRealAsync<void>(tester, () => login_state.initLogin());

        await tester.pumpWidget(
          const MaterialApp(home: FavouriteScreen(inMainTab: true)),
        );
        await pumpUntil(
          tester,
          () =>
              find.text('Beta 未下未读').evaluate().isNotEmpty &&
              find.byIcon(Icons.download_done_rounded).evaluate().length == 2,
        );
        final getsAfterLoad = favListGets;

        // Read/unread chips and viewed icons are removed from FavouriteScreen.
        expect(find.widgetWithText(FilterChip, '未读'), findsNothing);
        expect(find.widgetWithText(FilterChip, '已读'), findsNothing);
        expect(find.byIcon(Icons.visibility), findsNothing);

        // Downloaded chip shows only completed local downloads (811, 812).
        await tester.tap(find.byKey(favouriteFilterDownloadedChipKey));
        await tester.pump();
        expect(find.text('Alpha 已下已读'), findsOneWidget);
        expect(find.text('Alpha 已下未读'), findsOneWidget);
        expect(find.text('Beta 未下已读'), findsNothing);
        expect(find.text('Beta 未下未读'), findsNothing);
        expect(favListGets, getsAfterLoad);

        // Combine with title search that matches nothing -> empty-state clear resets both text and chip.
        await tester.enterText(find.byKey(favouriteFilterInputKey), 'Beta');
        await tester.pump();
        expect(find.byKey(comicPagerClearFilterButtonKey), findsOneWidget);
        await tester.tap(find.byKey(comicPagerClearFilterButtonKey));
        await tester.pump();
        expect(find.text('Alpha 已下已读'), findsOneWidget);
        expect(find.text('Beta 未下未读'), findsOneWidget);
        expect(
          tester
              .widget<FilterChip>(find.byKey(favouriteFilterAllChipKey))
              .selected,
          isTrue,
        );
        expect(favListGets, getsAfterLoad);

        // Batch selection operates safely on visible filtered items (2 downloaded items).
        await tester.tap(find.byKey(favouriteFilterDownloadedChipKey));
        await tester.pump();
        await tester.tap(find.text('选择'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('全选'));
        await tester.pumpAndSettle();
        expect(find.text('已选 2'), findsOneWidget);
        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();

        // Filter bar clear button resets status chip as well.
        await tester.tap(find.byKey(favouriteFilterClearButtonKey));
        await tester.pump();
        expect(find.text('Beta 未下未读'), findsOneWidget);
        expect(favListGets, getsAfterLoad);

        expect(tester.takeException(), isNull);
        await unmountAndDrain(tester);
      },
    );

    for (final mode in PagerControllerMode.values) {
      testWidgets(
        '${mode.name}: multi-page filter-empty view shows page progress, loading state, error retry, match discovery, and final-page exhaustion',
        (tester) async {
          await initTestEnv(
            tester,
            'fav_filter_recovery_${mode.name}_',
            controllerMode: mode,
          );
          final store = _MemorySessionStore();
          await store.writeCookie(
            _originA,
            'MPIC_AUTH=tok_recovery_${mode.name}',
          );
          final page2Attempt1 = Completer<http.Response>();
          var page2Calls = 0;
          var page3Calls = 0;

          final service = account.AccountService(
            store: store,
            client: MockClient((request) async {
              if (request.url.path == '/users-login.html' ||
                  request.url.path == '/users.html') {
                return _utf8Html(_userCenterHtml('Tester'));
              }
              if (request.url.path.startsWith('/users-users_fav')) {
                final pageMatch = RegExp(
                  r'-page-(\d+)',
                ).firstMatch(request.url.path);
                final page = int.tryParse(pageMatch?.group(1) ?? '') ?? 1;
                if (page == 1) {
                  return _utf8Html(
                    _favoritesHtml(
                      username: 'Tester',
                      folders: const <({int id, String name})>[],
                      currentPage: 1,
                      maxPage: 3,
                      items: const [
                        (comicId: 901, favId: 1901, title: '普通作品一'),
                        (comicId: 902, favId: 1902, title: '普通作品二'),
                      ],
                    ),
                  );
                }
                if (page == 2) {
                  page2Calls++;
                  if (page2Calls == 1) {
                    return page2Attempt1.future;
                  }
                  return _utf8Html(
                    _favoritesHtml(
                      username: 'Tester',
                      folders: const <({int id, String name})>[],
                      currentPage: 2,
                      maxPage: 3,
                      items: const [
                        (comicId: 903, favId: 1903, title: '异世界冒险录'),
                      ],
                    ),
                  );
                }
                if (page == 3) {
                  page3Calls++;
                  return _utf8Html(
                    _favoritesHtml(
                      username: 'Tester',
                      folders: const <({int id, String name})>[],
                      currentPage: 3,
                      maxPage: 3,
                      items: const [
                        (comicId: 904, favId: 1904, title: '尾页普通作品'),
                      ],
                    ),
                  );
                }
              }
              return _utf8Html('not found', statusCode: 404);
            }),
          );
          account.configureAccountServiceForTest(service);
          await runRealAsync<void>(tester, () => login_state.initLogin());

          await tester.pumpWidget(
            const MaterialApp(home: FavouriteScreen(inMainTab: true)),
          );
          await pumpUntil(
            tester,
            () => find.text('普通作品一').evaluate().isNotEmpty,
          );

          // Filter to a title only on page 2 -> page 1 shows loaded progress + 加载下一页 + 清除筛选.
          await tester.enterText(find.byKey(favouriteFilterInputKey), '异世界');
          await tester.pump();
          expect(find.byKey(comicPagerFilterEmptyViewKey), findsOneWidget);
          expect(
            find.descendant(
              of: find.byKey(comicPagerFilterEmptyViewKey),
              matching: find.textContaining('已加载 1 / 3 页'),
            ),
            findsOneWidget,
          );
          expect(
            find.byKey(comicPagerFilterEmptyLoadNextButtonKey),
            findsOneWidget,
          );
          expect(find.text('加载下一页'), findsOneWidget);
          expect(find.byKey(comicPagerClearFilterButtonKey), findsOneWidget);

          // Tapping 加载下一页 disables button and shows 正在加载下一页… while in flight.
          await tester.tap(find.byKey(comicPagerFilterEmptyLoadNextButtonKey));
          await tester.pump();
          expect(find.text('正在加载下一页…'), findsOneWidget);
          expect(
            tester
                .widget<FilledButton>(
                  find.byKey(comicPagerFilterEmptyLoadNextButtonKey),
                )
                .onPressed,
            isNull,
          );

          // Fail page 2 -> shows inline error text and 重试加载下一页 without clearing filter.
          page2Attempt1.completeError(const SocketException('page 2 failed'));
          await pumpUntil(
            tester,
            () =>
                find.byKey(comicPagerFilterEmptyErrorKey).evaluate().isNotEmpty,
          );
          expect(find.text('重试加载下一页'), findsOneWidget);
          expect(
            tester
                .widget<FilledButton>(
                  find.byKey(comicPagerFilterEmptyLoadNextButtonKey),
                )
                .onPressed,
            isNotNull,
          );

          // Retry page 2 -> succeeds and immediately shows matching comic without clearing query.
          await tester.tap(find.byKey(comicPagerFilterEmptyLoadNextButtonKey));
          await pumpUntil(
            tester,
            () => find.text('异世界冒险录').evaluate().isNotEmpty,
          );
          expect(page2Calls, 2);
          expect(find.byKey(favouriteFilterClearButtonKey), findsOneWidget);

          // Enter a non-matching query on page 2 -> still has page 3 available.
          await tester.enterText(
            find.byKey(favouriteFilterInputKey),
            '绝不存在的标题',
          );
          await tester.pump();
          expect(
            find.descendant(
              of: find.byKey(comicPagerFilterEmptyViewKey),
              matching: find.textContaining('已加载 2 / 3 页'),
            ),
            findsOneWidget,
          );
          expect(
            find.byKey(comicPagerFilterEmptyLoadNextButtonKey),
            findsOneWidget,
          );

          // Load final page 3 -> hides 加载下一页 and allows 清除筛选.
          await tester.tap(find.byKey(comicPagerFilterEmptyLoadNextButtonKey));
          await pumpUntil(
            tester,
            () => find.textContaining('已加载全部 3 / 3 页').evaluate().isNotEmpty,
          );
          expect(page3Calls, 1);
          expect(
            find.byKey(comicPagerFilterEmptyLoadNextButtonKey),
            findsNothing,
          );
          expect(find.byKey(comicPagerClearFilterButtonKey), findsOneWidget);

          await tester.tap(find.byKey(comicPagerClearFilterButtonKey));
          await tester.pump();
          expect(
            find.text(mode == PagerControllerMode.stream ? '普通作品一' : '尾页普通作品'),
            findsOneWidget,
          );

          expect(tester.takeException(), isNull);
          await unmountAndDrain(tester);
        },
      );
    }

    testWidgets(
      'batch delete and batch move run with bounded 4-worker concurrency and enforce per-item save-before-delete',
      (tester) async {
        await initTestEnv(
          tester,
          'batch_bounded_concurrency_',
          controllerMode: PagerControllerMode.stream,
        );
        final store = _MemorySessionStore();
        await store.writeCookie(_originA, 'MPIC_AUTH=tok_pool');

        final folder11Items =
            List<({int comicId, int favId, String title})>.generate(
              6,
              (i) =>
                  (comicId: 801 + i, favId: 9801 + i, title: '并发作品-${i + 1}'),
            );
        final folder22Items =
            List<({int comicId, int favId, String title})>.generate(
              6,
              (i) => (comicId: 811 + i, favId: 9811 + i, title: '删并发-${i + 1}'),
            );

        final moveEvents = <String>[];
        var moveInFlight = 0;
        var movePeakInFlight = 0;
        final moveSaveCompleters = <int, Completer<void>>{};

        var deleteInFlight = 0;
        var deletePeakInFlight = 0;
        final deleteCompleters = <int, Completer<void>>{};

        final service = account.AccountService(
          store: store,
          client: MockClient((request) async {
            final path = request.url.path;
            if (path == '/users-login.html' || path == '/users.html') {
              return _utf8Html(_userCenterHtml('PoolUser'));
            }
            if (path == '/users-users_fav.html' ||
                path == '/users-users_fav-c-11.html') {
              return _utf8Html(
                _favoritesHtml(
                  username: 'PoolUser',
                  folders: const [(id: 11, name: '常用'), (id: 22, name: '精选')],
                  items: folder11Items,
                ),
              );
            }
            if (path == '/users-users_fav-c-22.html') {
              return _utf8Html(
                _favoritesHtml(
                  username: 'PoolUser',
                  folders: const [(id: 11, name: '常用'), (id: 22, name: '精选')],
                  items: folder22Items,
                ),
              );
            }
            final saveMatch = RegExp(
              r'^/users-save_fav-id-(\d+)\.html$',
            ).firstMatch(path);
            if (saveMatch != null) {
              final comicId = int.parse(saveMatch.group(1)!);
              if (request.method == 'GET') {
                return _utf8Html('{"ret": false}', statusCode: 405);
              }
              moveInFlight++;
              if (moveInFlight > movePeakInFlight) {
                movePeakInFlight = moveInFlight;
              }
              moveEvents.add('SAVE:$comicId');
              final completer = moveSaveCompleters.putIfAbsent(
                comicId,
                Completer<void>.new,
              );
              try {
                await completer.future;
              } finally {
                moveInFlight--;
              }
              return _utf8Html('{"ret": true}');
            }
            final delMatch = RegExp(
              r'^/users-fav_del-aid-(\d+)\.html$',
            ).firstMatch(path);
            if (delMatch != null) {
              final favId = int.parse(delMatch.group(1)!);
              if (favId >= 9801 && favId <= 9806) {
                moveEvents.add('DEL:$favId');
                folder11Items.removeWhere((e) => e.favId == favId);
                return _utf8Html('{"ret": true}');
              }
              deleteInFlight++;
              if (deleteInFlight > deletePeakInFlight) {
                deletePeakInFlight = deleteInFlight;
              }
              final completer = deleteCompleters.putIfAbsent(
                favId,
                Completer<void>.new,
              );
              try {
                await completer.future;
              } finally {
                deleteInFlight--;
              }
              folder22Items.removeWhere((e) => e.favId == favId);
              return _utf8Html('{"ret": true}');
            }
            return _utf8Html('not found', statusCode: 404);
          }),
        );
        account.configureAccountServiceForTest(service);
        await runRealAsync<void>(tester, () => login_state.initLogin());

        await tester.pumpWidget(
          const MaterialApp(home: FavouriteScreen(inMainTab: true)),
        );
        await pumpUntil(
          tester,
          () => find.text('并发作品-1').evaluate().isNotEmpty,
        );

        // Switch to folder 11 and batch-move all 6 items to folder 22.
        await tester.tap(find.byKey(favouritePartitionSelectorKey));
        await tester.pumpAndSettle();
        await tester.tap(
          find.descendant(
            of: find.byType(BottomSheet),
            matching: find.text('常用'),
          ),
        );
        await pumpUntil(
          tester,
          () => find.text('并发作品-1').evaluate().isNotEmpty,
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('选择'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('全选'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(comicPagerMoveActionKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(favoriteFolderOptionKey(22)));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(favoriteFolderConfirmButtonKey));

        // Wait until the first wave of 4 workers is simultaneously in flight.
        await pumpUntil(tester, () => moveSaveCompleters.length == 4);
        expect(movePeakInFlight, inInclusiveRange(2, 4));
        expect(movePeakInFlight, equals(4));

        // Release wave 1, then release wave 2 as soon as both start.
        for (final c in moveSaveCompleters.values.toList()) {
          if (!c.isCompleted) c.complete();
        }
        await pumpUntil(tester, () => moveSaveCompleters.length == 6);
        for (final c in moveSaveCompleters.values.toList()) {
          if (!c.isCompleted) c.complete();
        }
        await pumpUntil(tester, () => folder11Items.isEmpty);
        await tester.pumpAndSettle();

        expect(movePeakInFlight, inInclusiveRange(2, 4));
        for (var i = 0; i < 6; i++) {
          final saveIdx = moveEvents.indexOf('SAVE:${801 + i}');
          final delIdx = moveEvents.indexOf('DEL:${9801 + i}');
          expect(saveIdx, greaterThanOrEqualTo(0));
          expect(delIdx, greaterThan(saveIdx));
        }

        // Switch to folder 22 and batch-delete all 6 items with bounded 4-worker pool.
        await tester.tap(find.byKey(favouritePartitionSelectorKey));
        await tester.pumpAndSettle();
        await tester.tap(
          find.descendant(
            of: find.byType(BottomSheet),
            matching: find.text('精选'),
          ),
        );
        await pumpUntil(tester, () => find.text('删并发-1').evaluate().isNotEmpty);
        await tester.pumpAndSettle();

        await tester.tap(find.text('选择'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('全选'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('移除收藏'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('确定'));

        await pumpUntil(tester, () => deleteCompleters.length == 4);
        expect(deletePeakInFlight, inInclusiveRange(2, 4));
        expect(deletePeakInFlight, equals(4));

        for (final c in deleteCompleters.values.toList()) {
          if (!c.isCompleted) c.complete();
        }
        await pumpUntil(tester, () => deleteCompleters.length == 6);
        for (final c in deleteCompleters.values.toList()) {
          if (!c.isCompleted) c.complete();
        }
        await pumpUntil(tester, () => folder22Items.isEmpty);
        await tester.pumpAndSettle();

        expect(deletePeakInFlight, inInclusiveRange(2, 4));
        expect(tester.takeException(), isNull);
        await unmountAndDrain(tester);
      },
    );

    testWidgets(
      'mid-batch session change stops unclaimed favourite delete items from starting',
      (tester) async {
        await initTestEnv(
          tester,
          'batch_delete_session_change_',
          controllerMode: PagerControllerMode.stream,
        );
        final store = _MemorySessionStore();
        await store.writeCookie(_originA, 'MPIC_AUTH=tok_sess_del');

        final items = List<({int comicId, int favId, String title})>.generate(
          6,
          (i) => (comicId: 831 + i, favId: 9831 + i, title: '切会话-${i + 1}'),
        );
        final startedFavIds = <int>[];
        final completers = <int, Completer<void>>{};

        final service = account.AccountService(
          store: store,
          client: MockClient((request) async {
            final path = request.url.path;
            if (path == '/users-login.html' || path == '/users.html') {
              return _utf8Html(_userCenterHtml('SessUser'));
            }
            if (path == '/users-users_fav.html') {
              return _utf8Html(
                _favoritesHtml(
                  username: 'SessUser',
                  folders: const [(id: 11, name: '常用')],
                  items: items,
                ),
              );
            }
            final delMatch = RegExp(
              r'^/users-fav_del-aid-(\d+)\.html$',
            ).firstMatch(path);
            if (delMatch != null) {
              final favId = int.parse(delMatch.group(1)!);
              startedFavIds.add(favId);
              final c = completers.putIfAbsent(favId, Completer<void>.new);
              await c.future;
              return _utf8Html('{"ret": true}');
            }
            return _utf8Html('not found', statusCode: 404);
          }),
        );
        account.configureAccountServiceForTest(service);
        await runRealAsync<void>(tester, () => login_state.initLogin());

        await tester.pumpWidget(
          const MaterialApp(home: FavouriteScreen(inMainTab: true)),
        );
        await pumpUntil(tester, () => find.text('切会话-1').evaluate().isNotEmpty);

        await tester.tap(find.text('选择'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('全选'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('移除收藏'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('确定'));

        // First wave of 4 workers starts; items 5 and 6 remain unclaimed.
        await pumpUntil(tester, () => startedFavIds.length == 4);

        // Switch mirror host mid-batch to invalidate the active session snapshot.
        host_config.host = _originB;
        for (final c in completers.values) {
          if (!c.isCompleted) c.complete();
        }
        await tester.pumpAndSettle();

        // Remaining 2 items must never have been claimed or started.
        expect(startedFavIds.length, equals(4));
        expect(tester.takeException(), isNull);
        await unmountAndDrain(tester);
      },
    );
  });
}
