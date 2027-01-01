import 'dart:convert' show utf8;
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart' as storage;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/lab/recommend/comic_tag_cache.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart' show RecommendKvStore;
import 'package:wnacg/lab/share/reading_list_codec.dart';
import 'package:wnacg/lab/share/reading_list_picker_sheet.dart';
import 'package:wnacg/lab/share/reading_list_store.dart';
import 'package:wnacg/lab/shelf/later_controller.dart';
import 'package:wnacg/lab/shelf/shelf_store.dart';
import 'package:wnacg/screens/comic_info_screen.dart';
import 'package:wnacg/screens/components/comic_quick_action_sheet.dart';

const String _testHost = 'https://qa-reading-list.example.com';

const String _minimalDetailHtml = '''<!doctype html><html><body>
<div id="bodywrap">
  <h2>异世界漫游记</h2>
  <div class="asTB">
    <div class="asTBcell uwthumb"><img src="/cover/501.webp" /></div>
    <div class="asTBcell uwconn">
      <label>分類：同人誌</label>
      <label>頁數：32P</label>
      <div class="addtags">
        <a class="tagshow" href="/albums-index-tag-%E5%A5%87%E5%B9%BB.html">奇幻</a>
        <a class="tagshow" href="/albums-index-tag-%E5%86%92%E9%99%A9.html">冒险</a>
      </div>
    </div>
  </div>
</div>
<div class="gallary_wrap"><ul class="cc"></ul></div>
</body></html>''';

class _RejectNetwork extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      throw const SocketException('Offline test forbids direct network');
}

class _MemoryKvStore implements ShelfKvStore, RecommendKvStore {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String> read(String key) async => values[key] ?? '';

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }
}

ReadingListStore _memoryReadingListStore([Map<String, String>? backing]) {
  final kv = backing ?? <String, String>{};
  return ReadingListStore(
    read: (key) async => kv[key],
    write: (key, value) async {
      kv[key] = value;
    },
  );
}

ComicSimple _sampleComic({
  int id = 501,
  String title = '异世界漫游记',
  String cover = '',
  int? pageCount = 32,
  DateTime? listedDate,
}) {
  return ComicSimple(
    id: id,
    cover: cover,
    title: title,
    favouriteId: 0,
    pageCount: pageCount,
    listedDate: listedDate,
  );
}

void main() {
  HttpOverrides? originalOverrides;

  setUp(() {
    originalOverrides = HttpOverrides.current;
    HttpOverrides.global = _RejectNetwork();
    host_config.host = _testHost;
    cache.configureImageCacheForTest(
      httpClientFactory: () =>
          throw const SocketException('Offline cover fixture'),
    );
  });

  tearDown(() {
    HttpOverrides.global = originalOverrides;
    cache.resetImageCacheForTest();
  });

  group('showReadingListPickerSheet', () {
    testWidgets(
      'shows empty state and creates a new list + adds comic with metadata in one flow',
      (tester) async {
        final store = _memoryReadingListStore();
        final comic = _sampleComic(
          id: 701,
          title: '星海旅人',
          cover: 'https://cdn.example.com/701.jpg',
          pageCount: 48,
          listedDate: DateTime.utc(2026, 12, 1),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => ElevatedButton(
                  onPressed: () {
                    showReadingListPickerSheet(
                      context,
                      comic: comic,
                      tags: const <String>['奇幻', '冒险'],
                      sourceHost: _testHost,
                      store: store,
                    );
                  },
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Open'));
        await tester.pumpAndSettle();

        expect(find.byKey(readingListPickerSheetKey), findsOneWidget);
        expect(find.byKey(readingListPickerEmptyStateKey), findsOneWidget);
        expect(find.text('还没有本地阅读清单'), findsOneWidget);

        // Tap + 新建清单.
        await tester.tap(find.byKey(readingListPickerCreateButtonKey));
        await tester.pumpAndSettle();

        // Empty name validation.
        await tester.tap(find.byKey(readingListPickerCreateDialogConfirmKey));
        await tester.pump();
        expect(find.text('列表名称不能为空'), findsOneWidget);

        // Enter valid name and confirm.
        await tester.enterText(
          find.byKey(readingListPickerCreateDialogInputKey),
          '周末补番清单',
        );
        await tester.tap(find.byKey(readingListPickerCreateDialogConfirmKey));
        await tester.pumpAndSettle();

        // New list appears checked with 1 部作品.
        expect(find.byKey(readingListPickerEmptyStateKey), findsNothing);
        expect(find.text('周末补番清单'), findsOneWidget);
        expect(find.text('1 部作品'), findsOneWidget);

        final savedLists = await store.load();
        expect(savedLists, hasLength(1));
        expect(savedLists.single.name, '周末补番清单');
        expect(savedLists.single.items, hasLength(1));
        final savedItem = savedLists.single.items.single;
        expect(savedItem.id, 701);
        expect(savedItem.title, '星海旅人');
        expect(savedItem.cover, 'https://cdn.example.com/701.jpg');
        expect(savedItem.sourceHost, canonicalizeReadingListHost(_testHost));
        expect(savedItem.pageCount, 48);
        expect(savedItem.listedDate, '2026-12-01');
        expect(savedItem.tags, <String>['奇幻', '冒险']);

        // Tapping 完成 closes cleanly without duplicating.
        await tester.tap(find.byKey(readingListPickerDoneButtonKey));
        await tester.pumpAndSettle();
        expect(find.byKey(readingListPickerSheetKey), findsNothing);
        expect((await store.load()).single.items, hasLength(1));
      },
    );

    testWidgets(
      'supports multi-list add and remove in one session with host-aware checkmarks and toast feedback',
      (tester) async {
        final store = _memoryReadingListStore();
        final listA = await store.createEmptyList('周末补番清单');
        final listB = await store.createEmptyList('画师精选');
        final listC = await store.createEmptyList('推荐保存');

        // Pre-populate listA with comic 501 and another work 999.
        await store.addWorkToList(
          listA.id,
          ReadingListWorkEntry(id: 501, title: '异世界漫游记', sourceHost: _testHost),
        );
        await store.addWorkToList(
          listA.id,
          ReadingListWorkEntry(id: 999, title: '其他作品', sourceHost: _testHost),
        );

        final comic = _sampleComic(id: 501, title: '异世界漫游记');
        ReadingListPickerResult? result;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => ElevatedButton(
                  onPressed: () async {
                    result = await showReadingListPickerSheet(
                      context,
                      comic: comic,
                      tags: const <String>['奇幻'],
                      sourceHost: _testHost,
                      store: store,
                    );
                  },
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Open'));
        await tester.pumpAndSettle();

        expect(find.text('周末补番清单'), findsOneWidget);
        expect(find.text('2 部作品'), findsOneWidget);
        expect(find.text('画师精选'), findsOneWidget);
        expect(find.text('推荐保存'), findsOneWidget);

        // Uncheck listA, check listB and listC.
        await tester.tap(find.byKey(readingListPickerRowKey(listA.id)));
        await tester.tap(find.byKey(readingListPickerRowKey(listB.id)));
        await tester.tap(find.byKey(readingListPickerRowKey(listC.id)));
        await tester.pump();

        await tester.tap(find.byKey(readingListPickerDoneButtonKey));
        await tester.pumpAndSettle();

        expect(result, isNotNull);
        expect(result!.addedCount, 2);
        expect(result!.removedCount, 1);
        expect(result!.membershipCount, 2);
        expect(find.text('已更新阅读清单（加入 2 个，移出 1 个）'), findsOneWidget);

        final reloaded = await store.load();
        final byId = <String, SavedReadingList>{
          for (final l in reloaded) l.id: l,
        };
        expect(
          readingListContainsWork(byId[listA.id]!, 501, sourceHost: _testHost),
          isFalse,
        );
        expect(
          readingListContainsWork(byId[listB.id]!, 501, sourceHost: _testHost),
          isTrue,
        );
        expect(
          readingListContainsWork(byId[listC.id]!, 501, sourceHost: _testHost),
          isTrue,
        );
      },
    );

    testWidgets(
      'surfaces maxSavedLists and maxSharedWorks FormatException cleanly without crashing',
      (tester) async {
        final store = _memoryReadingListStore();
        for (var i = 0; i < ReadingListStore.maxSavedLists; i++) {
          await store.createEmptyList('清单 $i');
        }

        final comic = _sampleComic(id: 801, title: '上限测试作品');

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => ElevatedButton(
                  onPressed: () {
                    showReadingListPickerSheet(
                      context,
                      comic: comic,
                      sourceHost: _testHost,
                      store: store,
                    );
                  },
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Open'));
        await tester.pumpAndSettle();

        // Try creating list #101 -> should surface maxSavedLists message.
        await tester.tap(find.byKey(readingListPickerCreateButtonKey));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(readingListPickerCreateDialogInputKey),
          '超限清单',
        );
        await tester.tap(find.byKey(readingListPickerCreateDialogConfirmKey));
        await tester.pumpAndSettle();

        expect(find.byKey(readingListPickerErrorBannerKey), findsOneWidget);
        expect(find.text('保存的阅读列表数量已达上限'), findsOneWidget);
      },
    );

    testWidgets(
      'surfaces maxSharedWorks limit error when adding to full list',
      (tester) async {
        final store = _memoryReadingListStore();
        final fullList = await store.save(<SharedWork>[
          for (var i = 1; i <= maxSharedWorks; i++)
            SharedWork(id: i, title: '作品 $i'),
        ], name: '已满清单');

        final comic = _sampleComic(id: maxSharedWorks + 50, title: '溢出作品');

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => ElevatedButton(
                  onPressed: () {
                    showReadingListPickerSheet(
                      context,
                      comic: comic,
                      sourceHost: _testHost,
                      store: store,
                    );
                  },
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Open'));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(readingListPickerRowKey(fullList.id)));
        await tester.pump();
        await tester.tap(find.byKey(readingListPickerDoneButtonKey));
        await tester.pumpAndSettle();

        expect(find.byKey(readingListPickerSheetKey), findsOneWidget);
        expect(find.byKey(readingListPickerErrorBannerKey), findsOneWidget);
        expect(find.text('阅读列表内容过多'), findsOneWidget);
      },
    );
  });

  group('ComicInfoScreen reading list integration', () {
    late Directory tempRoot;

    setUp(() async {
      tempRoot = await Directory.systemTemp.createTemp(
        'wnacg_reading_list_info_',
      );
      await storage.initStorage(root: tempRoot.path);
      await host_config.initHost();
      host_config.host = _testHost;
    });

    tearDown(() async {
      site.setSiteHttpClient(null);
      site.closeSiteHttpClient();
      await storage.closeStorage();
      if (tempRoot.existsSync()) {
        await tempRoot.delete(recursive: true);
      }
    });

    testWidgets(
      'displays 加入清单, updates live to 已在 N 个清单 on save/remove and external mutations',
      (tester) async {
        site.setSiteHttpClient(
          MockClient((request) async {
            return http.Response.bytes(
              utf8.encode(_minimalDetailHtml),
              200,
              headers: const <String, String>{
                'content-type': 'text/html; charset=utf-8',
              },
            );
          }),
        );

        final laterController = ShelfLaterController(
          store: ShelfMarkerStore(kv: _MemoryKvStore()),
        );
        final readingListStore = _memoryReadingListStore();
        final list1 = await readingListStore.createEmptyList('周末补番清单');
        final list2 = await readingListStore.createEmptyList('画师精选');

        final comic = _sampleComic(id: 501, title: '异世界漫游记');

        await tester.pumpWidget(
          MaterialApp(
            home: ComicInfoScreen(
              comic,
              laterControllerForTest: laterController,
              readingListStoreForTest: readingListStore,
            ),
          ),
        );
        for (var i = 0; i < 4; i++) {
          await tester.pump();
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
        }
        await tester.pumpAndSettle();

        expect(find.byKey(comicInfoReadingListButtonKey), findsOneWidget);
        expect(find.text('加入清单'), findsOneWidget);

        // Open picker, check two lists, confirm.
        await tester.tap(find.byKey(comicInfoReadingListButtonKey));
        await tester.pumpAndSettle();

        expect(find.byKey(readingListPickerSheetKey), findsOneWidget);
        await tester.tap(find.byKey(readingListPickerRowKey(list1.id)));
        await tester.tap(find.byKey(readingListPickerRowKey(list2.id)));
        await tester.pump();
        await tester.tap(find.byKey(readingListPickerDoneButtonKey));
        await tester.pumpAndSettle();

        expect(find.text('已在 2 个清单'), findsOneWidget);

        // Reopen picker and uncheck both lists -> reverts to 加入清单.
        await tester.tap(find.byKey(comicInfoReadingListButtonKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(readingListPickerRowKey(list1.id)));
        await tester.tap(find.byKey(readingListPickerRowKey(list2.id)));
        await tester.pump();
        await tester.tap(find.byKey(readingListPickerDoneButtonKey));
        await tester.pumpAndSettle();

        expect(find.text('加入清单'), findsOneWidget);

        // External store mutation updates badge live via revisionListenable.
        await readingListStore.addWorkToList(
          list1.id,
          ReadingListWorkEntry(id: 501, title: '异世界漫游记', sourceHost: _testHost),
        );
        await tester.pumpAndSettle();
        expect(find.text('已在 1 个清单'), findsOneWidget);
      },
    );
  });

  group('ComicQuickActionSheet reading list integration', () {
    testWidgets(
      'shows 加入阅读清单 below 加入稍后再看, dismisses quick action sheet, and opens picker',
      (tester) async {
        final store = _memoryReadingListStore();
        final list = await store.createEmptyList('快速收藏清单');
        final tagCache = ComicTagCache(kv: _MemoryKvStore());
        await tagCache.putMetadataBatch(_testHost, {
          601: (
            tags: const <String>['纯爱', '单行本'],
            pageCount: null,
            favoriteCount: null,
          ),
        });

        final comic = _sampleComic(id: 601, title: '卡片作品');

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => ElevatedButton(
                  onPressed: () {
                    showComicQuickActionSheet(
                      context,
                      comic: comic,
                      tagCache: tagCache,
                      readingListStore: store,
                    );
                  },
                  child: const Text('QuickAction'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('QuickAction'));
        await tester.pumpAndSettle();

        expect(find.byKey(comicQuickActionSheetKey), findsOneWidget);
        expect(find.byKey(comicQuickActionLaterKey), findsOneWidget);
        expect(find.byKey(comicQuickActionReadingListKey), findsOneWidget);
        expect(find.text('加入阅读清单'), findsOneWidget);

        // Verify vertical placement: below 加入稍后再看 and above 快速下载.
        final laterTop = tester.getTopLeft(
          find.byKey(comicQuickActionLaterKey),
        );
        final readingListTop = tester.getTopLeft(
          find.byKey(comicQuickActionReadingListKey),
        );
        final downloadTop = tester.getTopLeft(
          find.byKey(comicQuickActionDownloadKey),
        );
        expect(readingListTop.dy, greaterThan(laterTop.dy));
        expect(downloadTop.dy, greaterThan(readingListTop.dy));

        // Tap 加入阅读清单 -> dismisses quick action sheet and opens picker.
        await tester.tap(find.byKey(comicQuickActionReadingListKey));
        await tester.pumpAndSettle();

        expect(find.byKey(comicQuickActionSheetKey), findsNothing);
        expect(find.byKey(readingListPickerSheetKey), findsOneWidget);

        await tester.tap(find.byKey(readingListPickerRowKey(list.id)));
        await tester.pump();
        await tester.tap(find.byKey(readingListPickerDoneButtonKey));
        await tester.pumpAndSettle();

        final reloaded = await store.load();
        expect(reloaded.single.items, hasLength(1));
        expect(reloaded.single.items.single.id, 601);
        expect(reloaded.single.items.single.tags, <String>['纯爱', '单行本']);
        expect(
          reloaded.single.items.single.sourceHost,
          canonicalizeReadingListHost(_testHost),
        );
      },
    );
  });
}
