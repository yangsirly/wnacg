import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/backend/downloads.dart' as downloads;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/cates.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/configs/login_state.dart' as login_state;
import 'package:wnacg/configs/pager_column_number.dart';
import 'package:wnacg/configs/pager_controller_mode.dart';
import 'package:wnacg/configs/pager_view_mode.dart';
import 'package:wnacg/configs/show_viewed_mark.dart';
import 'package:wnacg/lab/discover/creator_watch.dart' show creatorWatchController;
import 'package:wnacg/screens/comic_info_screen.dart';
import 'package:wnacg/screens/rank_position_store.dart';
import 'package:wnacg/screens/rank_screen.dart';
import 'package:wnacg/screens/search_screen.dart';

http.Response _utf8Html(String body, {int statusCode = 200}) {
  return http.Response.bytes(
    utf8.encode(body),
    statusCode,
    headers: const <String, String>{'content-type': 'text/html'},
  );
}

http.Response _utf8Json(Object payload, {int statusCode = 200}) {
  return http.Response.bytes(
    utf8.encode(jsonEncode(payload)),
    statusCode,
    headers: const <String, String>{'content-type': 'application/json'},
  );
}

class _MemSessionStore implements account.SessionStore {
  final Map<String, String> entries = <String, String>{};

  @override
  Future<String?> readCookie(String origin) async {
    return entries[account.normalizeHttpsOrigin(origin)];
  }

  @override
  Future<void> writeCookie(String origin, String cookieHeader) async {
    entries[account.normalizeHttpsOrigin(origin)] =
        account.sanitizeCookieHeader(cookieHeader);
  }

  @override
  Future<void> deleteCookie(String origin) async {
    entries.remove(account.normalizeHttpsOrigin(origin));
  }
}

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('wnacg_site_compat_');
    await initStorage(root: tempDir.path);
    await writeProperty(
      'pager_controller_mode',
      PagerControllerMode.pager.toString(),
    );
    await writeProperty('pager_view_mode', PagerViewMode.info.toString());
    await initPagerControllerMode();
    await initPagerViewMode();
    await initPagerColumnCount();
    await initShowViewedMark();
    await host_config.initHost();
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
        await tempDir.delete(recursive: true);
      } catch (_) {}
    }
  });

  group('cates.dart compatibility', () {
    test('removes HTTP 404 Korean comic categories and keeps bijective valid maps',
        () {
      expect(catesNvMap.values, isNot(contains('19')));
      expect(catesNvMap.values, isNot(contains('20')));
      expect(catesNvMap.values, isNot(contains('21')));
      expect(catesVnMap.containsKey('19'), isFalse);
      expect(catesVnMap.containsKey('20'), isFalse);
      expect(catesVnMap.containsKey('21'), isFalse);

      // AI gallery (37) and all 16 live categories + "all" remain present.
      expect(catesVnMap['37'], '同人誌 - AI圖集');
      expect(catesNvMap.length, 17);
      expect(catesVnMap.length, 17);

      for (final entry in catesNvMap.entries) {
        expect(catesVnMap[entry.value], entry.key);
      }
      expect(sanitizeCateValue('19'), '');
      expect(sanitizeCateValue('20'), '');
      expect(sanitizeCateValue('21'), '');
      expect(sanitizeCateValue('37'), '37');
      expect(sanitizeCateValue('5'), '5');
      expect(sanitizeCateValue(''), '');
    });
  });

  group('host.dart presets, custom source preservation, and account isolation',
      () {
    test('presets only expose verified publish-page hosts and exclude legacy domains',
        () {
      expect(
        host_config.presetHostMap.keys.toSet(),
        equals(<String>{
          'https://www.wnacg.buzz',
          'https://www.wnacg.site',
        }),
      );
      for (final retired in host_config.retiredPresetHosts) {
        expect(host_config.presetHostMap.containsKey(retired), isFalse);
      }
    });

    test('migrates retired legacy preset to default host without wiping custom sources',
        () async {
      // 1. Legacy preset from older install -> migrates to defaultSiteHost.
      await writeProperty('fc_host', 'true');
      await writeProperty('host', 'https://www.cloudwn.shop');
      await writeProperty('host_source', '');

      await host_config.initHost();
      expect(host_config.host, host_config.defaultSiteHost);
      expect(await readProperty('host'), host_config.defaultSiteHost);
      expect(host_config.currentHost(), 'ACGBUZZ');

      // 2. User-configured custom origin saved without host_source (including
      //    explicit standard port 443) -> normalized and preserved!
      await writeProperty('fc_host', '');
      await writeProperty('host', 'https://Custom.Mirror.Example:443/');
      await writeProperty('host_source', '');

      await host_config.initHost();
      expect(host_config.host, 'https://custom.mirror.example');
      expect(host_config.currentHost(), '自定义 (custom.mirror.example)');

      // 3. Explicit manual entry (even of a retired domain) -> preserved!
      final ok = await host_config.applyHostSelection(
        'https://www.wn07.ru',
        isCustom: true,
      );
      expect(ok, isTrue);
      await host_config.initHost();
      expect(host_config.host, 'https://www.wn07.ru');

      // 4. Unsupported non-443 port (rejected by image cache/preview/AI) and
      //    non-HTTPS saved hosts -> fall back safely to defaultSiteHost.
      await writeProperty('host', 'https://Custom.Mirror.Example:8443/');
      await writeProperty('host_source', 'custom');
      await host_config.initHost();
      expect(host_config.host, host_config.defaultSiteHost);

      await writeProperty('host', 'http://insecure.example');
      await host_config.initHost();
      expect(host_config.host, host_config.defaultSiteHost);
    });

    test('switching host preserves per-origin account session isolation',
        () async {
      const mirrorA = 'https://www.wnacg.buzz';
      const mirrorB = 'https://www.wnacg.site';
      final store = _MemSessionStore();
      await store.writeCookie(mirrorA, 'MPIC_AUTH=tok_a');

      final requestedHosts = <String>[];
      final service = account.AccountService(
        store: store,
        client: MockClient((request) async {
          requestedHosts.add(request.url.host);
          if (request.url.host == 'www.wnacg.buzz') {
            return _utf8Html(
              '<html><body><p class="nikename_p">UserBuzz</p>'
              '<a href="/?ctl=users&amp;act=logout">退出登錄</a></body></html>',
            );
          }
          return _utf8Html('<html><body>您沒有權限，需要登錄！</body></html>');
        }),
      );
      account.configureAccountServiceForTest(service);
      login_state.resetLoginStateForTest();

      await host_config.applyHostSelection(mirrorA, isCustom: false);
      await login_state.initLogin();
      expect(login_state.loginState, login_state.LoginState.success);
      expect(login_state.loginUserInfo?.nicename, 'UserBuzz');

      // Switch to mirrorB -> broadcasts hostEvent -> mirrorB has no session,
      // makes zero network requests, and mirrorA's stored session remains intact.
      requestedHosts.clear();
      await host_config.applyHostSelection(mirrorB, isCustom: false);
      await login_state.activeLoginCheckFuture;
      expect(login_state.loginState, login_state.LoginState.noLogin);
      expect(requestedHosts, isEmpty);
      expect(await service.hasSession(host: mirrorA), isTrue);
      expect(await service.hasSession(host: mirrorB), isFalse);
    });
  });

  group('RankScreen, SearchScreen, and ComicInfoScreen UI integration', () {
    testWidgets('RankScreen renders 年榜 tab and fetches year ranking',
        (WidgetTester tester) async {
      final requestedPaths = <String>[];
      site.setSiteHttpClient(
        MockClient((request) async {
          requestedPaths.add(request.url.path);
          return _utf8Html(_simpleListHtml(
            id: request.url.path.contains('year') ? 990001 : 100001,
            title: request.url.path.contains('year') ? '年榜示例作品' : '日榜示例作品',
          ));
        }),
      );
      final positionProperties = <String, String>{};
      await tester.pumpWidget(MaterialApp(
        home: RankScreen(
          positionStore: RankPositionStore(
            readProperty: (key) async => positionProperties[key] ?? '',
            writeProperty: (key, value) async {
              positionProperties[key] = value;
            },
          ),
        ),
      ));
      await tester.pumpAndSettle();

      expect(find.text('日榜'), findsOneWidget);
      expect(find.text('周榜'), findsOneWidget);
      expect(find.text('月榜'), findsOneWidget);
      expect(find.text('年榜'), findsOneWidget);
      expect(
        requestedPaths,
        contains('/albums-favorite_ranking-type-day-cate.html'),
      );

      await tester.tap(find.text('年榜'));
      await tester.pumpAndSettle();

      expect(
        requestedPaths,
        contains('/albums-favorite_ranking-type-year-cate.html'),
      );
      expect(find.text('年榜示例作品'), findsOneWidget);
      expect(positionProperties, isEmpty);
    });

    testWidgets('SearchScreen switches heat sort and carries cursor for deep pagination',
        (WidgetTester tester) async {
      final requestedUris = <Uri>[];
      site.setSiteHttpClient(
        MockClient((request) async {
          requestedUris.add(request.url);
          final p = request.url.queryParameters['p'] ?? '1';
          final s = request.url.queryParameters['s'] ?? '';
          if (p == '1') {
            return _utf8Html('''
<!doctype html><html><body>
<div class="gallary_wrap"><ul class="cc">
  <li class="li gallary_item"><div class="pic_box">
    <a href="/photos-index-aid-500001.html" title="搜索页1-$s">
      <img src="https://t4.cdn.example.test/data/t/5000/01/c.webp" />
    </a>
  </div></li>
</ul></div>
<div class="f_left paginator">
  <span class="thispage">1</span>
  <a href="/search/index.php?q=%E6%BC%A2%E5%8C%96&amp;f=_all&amp;s=$s&amp;syn=yes&amp;p=2&amp;c=a~0~cursor_p2~0">2</a>
</div>
</body></html>
''');
          }
          return _utf8Html('''
<!doctype html><html><body>
<div class="gallary_wrap"><ul class="cc">
  <li class="li gallary_item"><div class="pic_box">
    <a href="/photos-index-aid-500002.html" title="搜索页2-$s">
      <img src="https://t4.cdn.example.test/data/t/5000/02/c.webp" />
    </a>
  </div></li>
</ul></div>
<div class="f_left paginator">
  <a href="/search/index.php?q=%E6%BC%A2%E5%8C%96&amp;f=_all&amp;s=$s&amp;syn=yes&amp;p=1">1</a>
  <span class="thispage">2</span>
</div>
</body></html>
''');
        }),
      );
      // Creator-watch storage is loaded outside fake time.
      await tester.runAsync(creatorWatchController.load);
      await tester.pumpWidget(
        const MaterialApp(home: SearchScreen(keyword: '漢化')),
      );
      await tester.pumpAndSettle();

      expect(requestedUris.first.queryParameters['s'], site.searchSortCreateTimeDesc);
      expect(find.text('搜索页1-create_time_DESC'), findsOneWidget);

      // Navigate to page 2 -> must pass cursor extracted from page 1 paginator.
      await tester.tap(find.text('下一页'));
      await tester.pumpAndSettle();
      expect(requestedUris.last.queryParameters['p'], '2');
      expect(requestedUris.last.queryParameters['c'], 'a~0~cursor_p2~0');
      expect(find.text('搜索页2-create_time_DESC'), findsOneWidget);

      // Switch sort to 本周热度 -> resets to page 1 with heat_week_DESC and clears old cursors.
      await tester.tap(find.byKey(const Key('SEARCH_SORT_BUTTON')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.ancestor(
          of: find.text('本周热度'),
          matching: find.byType(CheckedPopupMenuItem<String>),
        ),
      );
      await tester.pumpAndSettle();

      expect(requestedUris.last.queryParameters['s'], site.searchSortHeatWeekDesc);
      expect(requestedUris.last.queryParameters.containsKey('p'), isFalse);
      expect(requestedUris.last.queryParameters.containsKey('c'), isFalse);
      expect(find.text('搜索页1-heat_week_DESC'), findsOneWidget);
    });

    testWidgets(
        'ComicInfoScreen makes single detail GET, shows uploader & description, and tracks series download status by chapter IDs',
        (WidgetTester tester) async {
      final requestedUris = <String>[];
      site.setSiteHttpClient(
        MockClient((request) async {
          requestedUris.add(
            '${request.url.path}${request.url.hasQuery ? '?${request.url.query}' : ''}',
          );
          if (request.url.path == '/photos-index-aid-720000.html') {
            return _utf8Html(_seriesDetailTwoPagesHtml);
          }
          if (request.url.path == '/photos-index-aid-720001.html') {
            return _utf8Html(_firstChapterDetailHtml);
          }
          if (request.url.path == '/' &&
              request.url.queryParameters['act'] == 'chapters' &&
              request.url.queryParameters['sid'] == '720000') {
            return _utf8Json(<String, dynamic>{
              'code': 0,
              'total': 2,
              'list': <Map<String, dynamic>>[
                {'id': 720001, 'idx': 1, 'name': '第1話 合集第一章'},
                {'id': 720002, 'idx': 2, 'name': '第2話 合集第二章'},
              ],
            });
          }
          return _utf8Html('not found', statusCode: 404);
        }),
      );

      const seriesComic = ComicSimple(
        id: 720000,
        cover: '',
        title: '测试连载合集',
        favouriteId: 0,
      );

      Future<void> waitUntilFound(Finder finder) async {
        for (var i = 0; i < 40; i++) {
          await tester.pump(const Duration(milliseconds: 50));
          if (finder.evaluate().isNotEmpty) {
            return;
          }
          await tester.runAsync(() async {
            await Future<void>.delayed(const Duration(milliseconds: 25));
          });
        }
      }

      Future<void> waitUntil(bool Function() condition) async {
        for (var i = 0; i < 40; i++) {
          await tester.pump(const Duration(milliseconds: 50));
          if (condition()) {
            return;
          }
          await tester.runAsync(() async {
            await Future<void>.delayed(const Duration(milliseconds: 25));
          });
        }
      }

      const perMountRequests = <String>[
        '/photos-index-aid-720000.html',
        '/?ctl=photos&act=chapters&sid=720000',
        '/photos-index-aid-720001.html',
      ];

      Future<void> seedDownloadRow(int id, String title) async {
        await tester.runAsync(() async {
          await db.insert('downloads', <String, Object?>{
            'id': id,
            'host': host_config.host,
            'cover': '',
            'title': title,
            'status': downloads.downloadStatusSuccess,
            'cover_download': 1,
            'fetched_info': 1,
            'fetch_page': 1,
            'page_count': 1,
            'page_down': 1,
            'deleting': 0,
            'cover_path': '',
            'labels_json': '[]',
            'tags_json': '[]',
            'description': '',
            'created_at': DateTime.now().millisecondsSinceEpoch,
            'updated_at': DateTime.now().millisecondsSinceEpoch,
          });
        });
      }

      await tester.pumpWidget(
        const MaterialApp(home: ComicInfoScreen(seriesComic)),
      );
      await waitUntilFound(find.byKey(const Key('DOWNLOAD_BUTTON')));
      await waitUntil(() => requestedUris.length >= perMountRequests.length);
      await tester.pumpAndSettle();

      // Per mount: exactly 1 parent detail GET, 1 chapters JSON GET, and
      // 1 first-chapter preview detail GET (no duplicate detail/preview GETs).
      expect(
        requestedUris.where((u) => u == '/photos-index-aid-720000.html'),
        hasLength(1),
      );
      expect(
        requestedUris.where((u) => u == '/photos-index-aid-720001.html'),
        hasLength(1),
      );
      expect(
        requestedUris.where((u) => u.contains('act=chapters')),
        hasLength(1),
      );
      expect(requestedUris, equals(perMountRequests));

      // Target the main CustomScrollView hosting the detail slivers so nested
      // scrollables (e.g. tag/action widgets) cannot capture the drags.
      final detailScroll = find
          .descendant(
            of: find
                .descendant(
                  of: find.byType(ComicInfoScreen),
                  matching: find.byType(CustomScrollView),
                )
                .first,
            matching: find.byType(Scrollable),
          )
          .first;

      // Uploader and multi-line description are rendered (scroll down past cover image).
      await tester.scrollUntilVisible(
        find.text('上传者：测试合集上传者'),
        200,
        scrollable: detailScroll,
      );
      await tester.pumpAndSettle();
      expect(find.text('上传者：测试合集上传者'), findsOneWidget);

      await tester.scrollUntilVisible(
        find.text('第一行简介\n第二行简介'),
        200,
        scrollable: detailScroll,
      );
      await tester.pumpAndSettle();
      expect(find.text('简介'), findsOneWidget);
      expect(find.text('第一行简介\n第二行简介'), findsOneWidget);

      // Newest chapters start collapsed and must not be in the tree yet.
      expect(find.text('第1話 合集第一章'), findsNothing);
      expect(find.text('第2話 合集第二章'), findsNothing);

      // Bring the real chapter header toggle into view (scrolling clear of the
      // tags sliver) and verify it is hittable before tapping it.
      final chapterToggle = find.byKey(comicInfoChapterToggleKey);
      await tester.scrollUntilVisible(
        chapterToggle,
        200,
        scrollable: detailScroll,
      );
      await tester.ensureVisible(chapterToggle);
      await tester.pumpAndSettle();
      expect(find.text('章节 (2)'), findsOneWidget);
      expect(chapterToggle.hitTestable(), findsOneWidget);
      expect(find.text('第1話 合集第一章'), findsNothing);
      expect(find.text('第2話 合集第二章'), findsNothing);

      await tester.tap(chapterToggle);
      await tester.pumpAndSettle();

      final firstChapter = find.text('第1話 合集第一章');
      final secondChapter = find.text('第2話 合集第二章');
      await tester.scrollUntilVisible(
        firstChapter,
        200,
        scrollable: detailScroll,
      );
      await tester.pumpAndSettle();
      expect(firstChapter, findsOneWidget);
      await tester.scrollUntilVisible(
        secondChapter,
        200,
        scrollable: detailScroll,
      );
      await tester.pumpAndSettle();
      expect(firstChapter, findsOneWidget);
      expect(secondChapter, findsOneWidget);

      // Initially 0/2 chapters downloaded -> offers downloading all 2 chapters.
      expect(find.byKey(const Key('DOWNLOAD_BUTTON')), findsOneWidget);
      expect(find.byKey(const Key('DOWNLOAD_DONE_BUTTON')), findsNothing);
      await tester.tap(find.byKey(const Key('DOWNLOAD_BUTTON')));
      await tester.pumpAndSettle();
      expect(find.text('这是合集，下载全部 2 话吗？'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();

      // 1/2 chapters downloaded (parent series ID 720000 is not in downloads table)
      // -> offers downloading only the remaining 1 chapter.
      await seedDownloadRow(720001, '第1話 合集第一章');
      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
      await tester.pumpWidget(
        const MaterialApp(home: ComicInfoScreen(seriesComic)),
      );
      await waitUntilFound(find.byKey(const Key('DOWNLOAD_BUTTON')));
      await waitUntil(() => requestedUris.length >= perMountRequests.length * 2);
      await tester.pumpAndSettle();
      expect(
        requestedUris.sublist(perMountRequests.length),
        equals(perMountRequests),
      );
      await tester.tap(find.byKey(const Key('DOWNLOAD_BUTTON')));
      await tester.pumpAndSettle();
      expect(find.text('已下载 1/2 话，下载剩余 1 话吗？'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();

      // 2/2 chapters downloaded (series ID 720000 still absent) -> shows DOWNLOAD_DONE_BUTTON!
      await seedDownloadRow(720002, '第2話 合集第二章');
      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
      await tester.pumpWidget(
        const MaterialApp(home: ComicInfoScreen(seriesComic)),
      );
      await waitUntilFound(find.byKey(const Key('DOWNLOAD_DONE_BUTTON')));
      await waitUntil(() => requestedUris.length >= perMountRequests.length * 3);
      await tester.pumpAndSettle();
      expect(
        requestedUris.sublist(perMountRequests.length * 2),
        equals(perMountRequests),
      );
      expect(find.byKey(const Key('DOWNLOAD_DONE_BUTTON')), findsOneWidget);
      expect(find.byKey(const Key('DOWNLOAD_BUTTON')), findsNothing);
    });
  });
}

String _simpleListHtml({required int id, required String title}) => '''
<!doctype html>
<html>
<body>
  <div class="gallary_wrap">
    <ul class="cc">
      <li class="li gallary_item">
        <div class="pic_box">
          <a href="/photos-index-aid-$id.html" title="$title">
            <img src="https://t4.cdn.example.test/data/t/1/cover.webp" />
          </a>
        </div>
        <div class="info">
          <div class="title"><a href="/photos-index-aid-$id.html">$title</a></div>
        </div>
      </li>
    </ul>
  </div>
  <div class="f_left paginator"><span class="thispage">1</span></div>
</body>
</html>
''';

const String _firstChapterDetailHtml = '''
<!doctype html>
<html>
<body>
  <div class="asTB">
    <div class="asTBcell uwconn">
      <label>分類：同人誌</label>
      <label>頁數：1P</label>
      <p>簡介：第一章單話預覽</p>
    </div>
    <div class="asTBcell uwuinfo">
      <a href="/albums-user-uid-999.html"><p>测试合集上传者</p></a>
    </div>
  </div>
</body>
</html>
''';

const String _seriesDetailTwoPagesHtml = '''
<!doctype html>
<html>
<body>
  <div class="asTB">
    <div class="asTBcell uwconn">
      <label>分類：同人誌</label>
      <label>章節：2 話</label>
      <div class="addtags">
        <a class="tagshow" href="/albums-index-tag-%E6%BC%A2%E5%8C%96.html">漢化</a>
      </div>
      <p>簡介：第一行简介<br/>第二行简介</p>
    </div>
    <div class="asTBcell uwuinfo">
      <a href="/albums-user-uid-999.html"><p>测试合集上传者</p></a>
    </div>
  </div>
  <div class="cc filter sr_filter" id="sr_pub" data-order="asc" data-mode="list" data-aid="720000" data-page="1" data-total="2" data-per="1" data-pageurl="/photos-index-aid-720000-page-%5B%23page%23%5D.html"></div>
  <div class="sr_compact">
    <a class="tagshow" data-chid="720001" href="/photos-slide-aid-720001-sid-720000.html" title="第1話 合集第一章">第1話 合集第一章</a>
  </div>
  <div class="bot_toolbar cc">
    <div class="f_left paginator">
      <span class="thispage">1</span>
      <a href="/photos-index-aid-720000-page-2.html">2</a>
    </div>
  </div>
</body>
</html>
''';
