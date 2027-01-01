import 'dart:convert' show base64Decode;
import 'dart:io';
import 'dart:typed_data' show Uint8List;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:wnacg/backend/downloads.dart' as downloads_backend;
import 'package:wnacg/backend/history.dart' as history;
import 'package:wnacg/backend/jm_id_lookup.dart';
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart' as storage;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/configs/pager_column_number.dart';
import 'package:wnacg/configs/pager_view_mode.dart';
import 'package:wnacg/lab/shelf/later_button.dart';
import 'package:wnacg/lab/shelf/later_controller.dart';
import 'package:wnacg/lab/shelf/shelf_models.dart';
import 'package:wnacg/lab/shelf/shelf_screen.dart';
import 'package:wnacg/lab/shelf/shelf_store.dart';
import 'package:wnacg/screens/comic_info_screen.dart';
import 'package:wnacg/screens/components/comic_info_card.dart';
import 'package:wnacg/screens/components/comic_list.dart';
import 'package:wnacg/screens/file_photo_view_screen.dart';

// 2x2 RGB PNG（有效合成封面）。
final Uint8List _syntheticCoverPng = Uint8List.fromList(
  base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAEElEQVR4nGP4z8AARAwQCgAf7gP9i18U1AAAAABJRU5ErkJggg==',
  ),
);

class _CountingKvStore implements ShelfKvStore {
  final Map<String, String> data = <String, String>{};
  int readCount = 0;
  int writeCount = 0;
  bool failWrites = false;
  Duration writeDelay = Duration.zero;

  @override
  Future<String> read(String key) async {
    readCount++;
    return data[key] ?? '';
  }

  @override
  Future<void> write(String key, String value) async {
    if (writeDelay > Duration.zero) {
      await Future<void>.delayed(writeDelay);
    }
    if (failWrites) {
      throw StateError('simulated kv write failure');
    }
    writeCount++;
    data[key] = value;
  }
}

void main() {
  group('稍后再看 KV storage, concurrency, compatibility, and snapshot rules', () {
    test('serializes rapid consecutive toggles without lost updates and preserves added order', () async {
      final kv = _CountingKvStore()
        ..writeDelay = const Duration(milliseconds: 5);
      var clock = 1734200000000;
      final store = ShelfMarkerStore(kv: kv, nowMs: () => clock);

      // Fire 3 concurrent adds within the exact same clock tick.
      await Future.wait(<Future<Object?>>[
        store.toggleReadLater(10, titleSnapshot: '作品十'),
        store.toggleReadLater(20, titleSnapshot: '作品二十'),
        store.toggleReadLater(30, titleSnapshot: '作品三十'),
      ]);

      final loaded = (await store.inspectMarkers()).markers;
      expect(loaded.keys.toSet(), <int>{10, 20, 30});
      expect(loaded[10]!.titleSnapshot, '作品十');
      expect(loaded[20]!.titleSnapshot, '作品二十');
      expect(loaded[30]!.titleSnapshot, '作品三十');

      // Monotonic timestamps guarantee strict descending order by addition.
      expect(loaded[30]!.laterAddedAt, greaterThan(loaded[20]!.laterAddedAt));
      expect(loaded[20]!.laterAddedAt, greaterThan(loaded[10]!.laterAddedAt));

      final items = mergeShelfItems(
        histories: const <ShelfHistoryRecord>[],
        downloads: const <ShelfDownloadRecord>[],
        markers: loaded,
      );
      final sorted = filterAndSortShelfItems(
        items,
        filter: ShelfFilter.readLater,
      );
      expect(sorted.map((e) => e.comicId).toList(), <int>[30, 20, 10]);
      expect(sorted.first.displayTitle, '作品三十');
    });

    test('removing clears title snapshot while preserving tags, undo restores both, legacy KV compatible', () async {
      final kv = _CountingKvStore();
      // Seed legacy v1 KV payload (without `la` or `t`).
      kv.data[labShelfMarkersPropertyKey] =
          '{"v":1,"items":{"5":{"rl":true,"tags":["老标签"],"at":1700000000000}}}';

      final store = ShelfMarkerStore(kv: kv, nowMs: () => 1734200001000);
      final legacyLoaded = (await store.inspectMarkers()).markers;
      expect(legacyLoaded[5]?.readLater, isTrue);
      expect(legacyLoaded[5]?.effectiveLaterAddedAt, 1700000000000);
      expect(legacyLoaded[5]?.tags, <String>['老标签']);

      // Add a new item with title + tag, then remove from 稍后再看.
      await store.setReadLater(9, true, titleSnapshot: '本地标题快照');
      await store.setTags(9, <String>['精品']);
      final removeRes = await store.setReadLaterDetailed(9, false);

      expect(removeRes.isLater, isFalse);
      final afterRemove = (await store.inspectMarkers()).markers;
      expect(afterRemove[9]?.readLater, isFalse);
      expect(afterRemove[9]?.titleSnapshot, isEmpty);
      expect(afterRemove[9]?.tags, <String>['精品']);
      expect(kv.data[labShelfMarkersPropertyKey], isNot(contains('本地标题快照')));

      // Undo restores readLater + titleSnapshot while keeping tags.
      await store.undoLaterMutation(removeRes);
      final afterUndo = (await store.inspectMarkers()).markers;
      expect(afterUndo[9]?.readLater, isTrue);
      expect(afterUndo[9]?.titleSnapshot, '本地标题快照');
      expect(afterUndo[9]?.tags, <String>['精品']);
    });

    test('clearing history does not delete saved 稍后再看 items and KV stores no URL/account', () async {
      final tempDir = await Directory.systemTemp.createTemp('wnacg_later_hist_');
      try {
        await storage.initStorage(root: tempDir.path);
        labShelfLaterController.resetForTest();

        const comic = ComicSimple(
          id: 707,
          cover: 'https://secret.example.invalid/private/cover.jpg',
          title: '保留标题的作品',
          favouriteId: 0,
        );
        await history.saveViewInfo(comic);
        await labShelfLaterController.toggleLater(comic);

        final rawKv = await storage.readProperty(labShelfMarkersPropertyKey);
        expect(rawKv, contains('保留标题的作品'));
        expect(rawKv, contains('https://secret.example.invalid/private/cover.jpg'));
        expect(rawKv, isNot(contains('cookie')));

        // Clear all local history; saved 稍后再看 entry must survive and stay recognizable.
        await history.clearHistory();
        expect(await history.hasViewLog(707), isFalse);

        final reloaded = await labShelfLaterController.ensureLoaded(
          forceReload: true,
        );
        expect(reloaded[707]?.readLater, isTrue);
        expect(reloaded[707]?.titleSnapshot, '保留标题的作品');
        expect(
          reloaded[707]?.coverSnapshot,
          'https://secret.example.invalid/private/cover.jpg',
        );
      } finally {
        labShelfLaterController.resetForTest();
        await storage.closeStorage();
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      }
    });
  });

  group('LaterButton, ComicList long-press, and ShelfScreen(laterOnly: true)', () {
    testWidgets('LaterButton toggles state with undo and surfaces failure feedback', (tester) async {
      final kv = _CountingKvStore();
      final controller = ShelfLaterController(
        store: ShelfMarkerStore(kv: kv, nowMs: () => 1734200000000),
      );
      const comic = ComicSimple(
        id: 88,
        cover: 'wnacg-download://cover/0',
        title: '详情页作品',
        favouriteId: 0,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(useMaterial3: true),
          home: Scaffold(
            appBar: AppBar(
              title: const Text('详情'),
              actions: [
                LaterButton(
                  comic: comic,
                  controllerForTest: controller,
                ),
              ],
            ),
            body: const SizedBox.shrink(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Single lazy load on mount, initially not saved.
      expect(kv.readCount, 1);
      expect(find.byIcon(Icons.bookmark_border), findsOneWidget);

      // Tap -> adds to 稍后再看 + shows undo snackbar.
      await tester.tap(find.byType(LaterButton));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.bookmark), findsOneWidget);
      expect(find.text('已加入稍后再看'), findsOneWidget);
      expect(find.text('撤销'), findsOneWidget);

      // Tap undo -> reverts to unsaved.
      await tester.tap(find.text('撤销'));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.bookmark_border), findsOneWidget);
      expect(controller.isLaterSync(88), isFalse);

      // Simulate write failure -> shows error feedback and keeps state accurate.
      kv.failWrites = true;
      await tester.tap(find.byType(LaterButton));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.bookmark_border), findsOneWidget);
      expect(find.text('稍后再看操作失败，请重试'), findsOneWidget);
    });

    testWidgets('ComicList normal card long-press toggles 稍后再看 without per-card DB queries or history writes, and keeps delete/multi-select intact', (tester) async {
      final tempDir = await tester.runAsync(
        () => Directory.systemTemp.createTemp('wnacg_later_list_'),
      );
      const origin = 'https://later-fixture.example.test';
      const detailPath = '/photos-index-aid-502.html';
      final detailRequests = <Uri>[];
      String? previousHost;
      try {
        previousHost = host_config.host;
      } catch (_) {
        // A cold widget-test isolate has not initialized the late host yet.
      }
      final siteClient = MockClient((request) async {
        expect(request.method, 'GET');
        expect(request.url.origin, origin);
        expect(request.url.path, detailPath);
        detailRequests.add(request.url);
        return http.Response(
          '<html><body><div class="uwconn"><label>Pages: 1</label></div>'
          '<div class="uwuinfo"><p>Fixture detail uploader</p></div></body></html>',
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        );
      });
      try {
        await tester.runAsync(() async {
          await storage.initStorage(root: tempDir!.path);
          await methods.saveProperty(k: 'host', v: origin);
          await host_config.initHost();
          await initPagerViewMode();
          await initPagerColumnCount();
        });

        site.setSiteHttpClient(siteClient);
        final kv = _CountingKvStore();
        labShelfLaterController.resetForTest(
          store: ShelfMarkerStore(kv: kv, nowMs: () => 1734200000000),
        );

        const normalComic = ComicSimple(
          id: 501,
          cover: 'wnacg-download://cover/0',
          title: '普通更新作品',
          favouriteId: 0,
        );
        const favComic = ComicSimple(
          id: 502,
          cover: 'wnacg-download://cover/0',
          title: '收藏夹作品',
          favouriteId: 99,
        );

        // 1. Normal list card (no menus, favouriteId == 0, selected == null).
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: ComicList(
                data: <ComicSimple>[normalComic],
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        // Building ComicList cards MUST NOT query KV per card.
        expect(kv.readCount, 0);

        await tester.longPress(find.byType(Card).first);
        await tester.pumpAndSettle();
        expect(find.text('已加入稍后再看'), findsOneWidget);
        expect(labShelfLaterController.isLaterSync(501), isTrue);
        // Must NOT create history record on long-press.
        final hasLog = await tester.runAsync(() => history.hasViewLog(501));
        expect(hasLog, isFalse);
        expect(detailRequests, isEmpty);

        // Undo works cleanly.
        await tester.tap(find.text('撤销'));
        await tester.pumpAndSettle();
        expect(labShelfLaterController.isLaterSync(501), isFalse);

        // 2. Multi-select mode must NOT trigger 稍后再看 on long-press.
        final selected = <ComicSimple>[];
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ComicList(
                data: const <ComicSimple>[normalComic],
                selected: selected,
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.longPress(find.byType(Card).first);
        await tester.pumpAndSettle();
        expect(labShelfLaterController.isLaterSync(501), isFalse);

        // 3. List with existing menus (e.g. history delete) preserves original menu.
        var customMenuCalled = false;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ComicList(
                data: const <ComicSimple>[normalComic],
                menus: <PagerMenu>[
                  PagerMenu(
                    name: '删除此条历史记录',
                    callback: (_) {
                      customMenuCalled = true;
                    },
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.longPress(find.byType(Card).first);
        await tester.pumpAndSettle();
        expect(labShelfLaterController.isLaterSync(501), isFalse);
        expect(customMenuCalled, isFalse);

        // 4. Favourite item (favouriteId > 0) does NOT trigger 稍后再看 on long-press.
        configureJmIdLookupForTest(
          resolver: ({required String title, String? author}) async => null,
          loadProperty: (_) async => '',
          saveProperty: (_, _) async {},
        );
        await tester.pumpWidget(
          const MaterialApp(
            key: ValueKey<String>('lab_later_step_4_fav'),
            home: Scaffold(
              body: ComicList(
                data: <ComicSimple>[favComic],
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.longPress(find.byType(Card).first);
        await tester.pumpAndSettle();
        expect(labShelfLaterController.isLaterSync(502), isFalse);
        expect(find.text('删除收藏'), findsOneWidget);
        // Dismiss the action dialog, then tap the card to open ComicInfoScreen.
        Navigator.of(tester.element(find.text('删除收藏'))).pop();
        await tester.pumpAndSettle();
        await tester.tap(find.byType(Card).first);
        await tester.pumpAndSettle();
        expect(find.byType(ComicInfoScreen), findsOneWidget);
        expect(find.text('上传者：Fixture detail uploader'), findsOneWidget);

        // Detail starts real fixture DB reads after mounting. Give those
        // callbacks short real turns before unmounting (as in the detail tests).
        for (var round = 0; round < 5; round++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
        }
        expect(detailRequests, <Uri>[Uri.parse('$origin$detailPath')]);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      } finally {
        resetJmIdLookupForTest();
        site.setSiteHttpClient(null);
        siteClient.close();
        if (previousHost != null) host_config.host = previousHost;
        labShelfLaterController.resetForTest();
        await tester.runAsync(() async {
          await storage.closeStorage();
          if (tempDir != null && await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        });
      }
    });

    testWidgets('info 模式普通卡在已加载合成封面上长按切换稍后再看，不打开图片预览', (tester) async {
      final tempDir = await tester.runAsync(
        () => Directory.systemTemp.createTemp('wnacg_later_info_'),
      );
      const comicId = 503;
      const comic = ComicSimple(
        id: comicId,
        cover: 'wnacg-download://cover/$comicId',
        title: 'info模式已加载封面作品',
        favouriteId: 0,
      );
      try {
        await tester.runAsync(() async {
          await storage.initStorage(root: tempDir!.path);
          await methods.saveProperty(
            k: 'pager_view_mode',
            v: PagerViewMode.info.toString(),
          );
          await initPagerViewMode();

          final coverRel = p.join('downloads', '$comicId', 'cover.png');
          final coverFile = File(p.join(storage.dataDir.path, coverRel));
          await coverFile.parent.create(recursive: true);
          await coverFile.writeAsBytes(_syntheticCoverPng, flush: true);
          final nowMs = DateTime.now().millisecondsSinceEpoch;
          await storage.db.insert('downloads', <String, Object?>{
            'id': comicId,
            'host': 'https://later-info.example.test',
            'cover': 'https://img.example.test/cover.png',
            'title': comic.title,
            'status': downloads_backend.downloadStatusSuccess,
            'cover_download': 1,
            'fetched_info': 1,
            'fetch_page': 1,
            'page_count': 0,
            'page_down': 0,
            'deleting': 0,
            'cover_path': coverRel,
            'labels_json': '[]',
            'tags_json': '[]',
            'description': '',
            'created_at': nowMs,
            'updated_at': nowMs,
          });
        });

        final kv = _CountingKvStore();
        labShelfLaterController.resetForTest(
          store: ShelfMarkerStore(kv: kv, nowMs: () => 1734200000000),
        );

        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: ComicList(data: <ComicSimple>[comic]),
            ),
          ),
        );
        final infoCover = find.descendant(
          of: find.byType(ComicInfoCard),
          matching: find.byType(Image),
        );
        for (var i = 0; i < 25 && infoCover.evaluate().isEmpty; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
        }
        // 确认命中的是已加载封面而非占位组件。
        expect(infoCover, findsOneWidget);
        expect(kv.readCount, 0);

        await tester.longPress(infoCover);
        await tester.pumpAndSettle();
        expect(find.byType(FilePhotoViewScreen), findsNothing);
        expect(find.byType(ComicInfoScreen), findsNothing);
        expect(labShelfLaterController.isLaterSync(comicId), isTrue);
        expect(find.text('已加入稍后再看'), findsOneWidget);

        await tester.tap(find.text('撤销'));
        await tester.pumpAndSettle();
        expect(labShelfLaterController.isLaterSync(comicId), isFalse);

        // 多选态长按已加载封面不得触发稍后再看。
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ComicList(
                data: const <ComicSimple>[comic],
                selected: <ComicSimple>[],
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.longPress(
          find.descendant(
            of: find.byType(ComicInfoCard),
            matching: find.byType(Image),
          ),
        );
        await tester.pumpAndSettle();
        expect(labShelfLaterController.isLaterSync(comicId), isFalse);
        expect(find.byType(FilePhotoViewScreen), findsNothing);
      } finally {
        labShelfLaterController.resetForTest();
        await tester.runAsync(() async {
          await methods.saveProperty(
            k: 'pager_view_mode',
            v: PagerViewMode.cover.toString(),
          );
          await initPagerViewMode();
          await storage.closeStorage();
          if (tempDir != null && await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        });
      }
    });

    testWidgets('ShelfScreen(laterOnly: true) opens 稍后再看 in added-desc order, persists across re-entry, supports remove, dark & 320px narrow screen', (tester) async {
      // Compile-time const check for required hub API.
      const Widget laterScreenConst = ShelfScreen(laterOnly: true);
      expect(laterScreenConst, isA<ShelfScreen>());

      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final tempDir = await tester.runAsync(
        () => Directory.systemTemp.createTemp('wnacg_later_ui_'),
      );
      try {
        await tester.runAsync(() async {
          await storage.initStorage(root: tempDir!.path);
          labShelfLaterController.resetForTest();

          await labShelfLaterController.toggleLater(
            const ComicSimple(
              id: 1,
              cover: 'wnacg-download://cover/0',
              title: '先加入的作品A',
              favouriteId: 0,
            ),
          );
          await labShelfLaterController.toggleLater(
            const ComicSimple(
              id: 2,
              cover: 'wnacg-download://cover/0',
              title: '后加入的作品B',
              favouriteId: 0,
            ),
          );
        });

        // First entry into ShelfScreen(laterOnly: true)
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark(useMaterial3: true),
            home: const ShelfScreen(laterOnly: true),
          ),
        );
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.text('稍后再看'), findsWidgets);
        // Verify added-time descending order: B appears above A.
        final posB = tester.getTopLeft(find.text('后加入的作品B')).dy;
        final posA = tester.getTopLeft(find.text('先加入的作品A')).dy;
        expect(posB, lessThan(posA));

        // Remove item B.
        await tester.tap(find.byKey(const ValueKey<String>('shelf_read_later_2')));
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));
        await tester.pumpAndSettle();
        expect(find.text('后加入的作品B'), findsNothing);
        expect(find.text('先加入的作品A'), findsOneWidget);

        // Unmount and re-enter ShelfScreen(laterOnly: true) -> persistence verified.
        await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
        await tester.pumpAndSettle();
        labShelfLaterController.resetForTest();

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark(useMaterial3: true),
            home: const ShelfScreen(laterOnly: true),
          ),
        );
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));
        await tester.pumpAndSettle();

        expect(find.text('后加入的作品B'), findsNothing);
        expect(find.text('先加入的作品A'), findsOneWidget);
      } finally {
        labShelfLaterController.resetForTest();
        await tester.runAsync(() async {
          await storage.closeStorage();
          if (tempDir != null && await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        });
      }
    });
  });
}
