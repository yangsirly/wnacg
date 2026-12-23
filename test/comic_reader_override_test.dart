import 'dart:convert' show ascii, jsonEncode, utf8;
import 'dart:io' hide BytesBuilder;
import 'dart:typed_data' show BytesBuilder, Uint8List;

import 'package:another_xlider/another_xlider.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:photo_view/photo_view_gallery.dart';
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/downloads.dart' as downloads_backend;
import 'package:wnacg/backend/history.dart' as reader_history;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/configs/comic_reader_override.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/drag_region_lock.dart';
import 'package:wnacg/configs/full_screen_page_number.dart';
import 'package:wnacg/configs/gesture_speed.dart';
import 'package:wnacg/configs/host.dart';
import 'package:wnacg/configs/no_reader_anime.dart';
import 'package:wnacg/configs/reader_controller_type.dart';
import 'package:wnacg/configs/reader_direction.dart';
import 'package:wnacg/configs/reader_scroll_by_screen_percentage.dart';
import 'package:wnacg/configs/reader_side_inset.dart';
import 'package:wnacg/configs/reader_slider_position.dart';
import 'package:wnacg/configs/reader_trim.dart';
import 'package:wnacg/configs/reader_two_page_direction.dart';
import 'package:wnacg/configs/reader_type.dart';
import 'package:wnacg/configs/reader_wheel.dart';
import 'package:wnacg/configs/reader_zoom_scale.dart';
import 'package:wnacg/configs/two_page_direction.dart';
import 'package:wnacg/configs/two_page_single_cover.dart';
import 'package:wnacg/configs/volume_controller.dart';
import 'package:wnacg/configs/webtoon_scroll_mode.dart';
import 'package:wnacg/screens/app_screen.dart';
import 'package:wnacg/screens/comic_reader_screen.dart';
import 'package:wnacg/screens/components/images.dart';
import 'package:wnacg/screens/components/reader_position.dart';
import 'package:wnacg/screens/init_screen.dart';
import 'package:zoomable_positioned_list/zoomable_positioned_list.dart'
    as zoomable;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final tempDirs = <Directory>[];
  HttpOverrides? previousHttpOverrides;

  Future<Directory> createTempRoot(WidgetTester tester, String suffix) async {
    final dir = await tester.runAsync(
      () => Directory.systemTemp.createTemp('wnacg_override_$suffix'),
    );
    if (dir == null) {
      fail('Failed to create temp directory.');
    }
    tempDirs.add(dir);
    return dir;
  }

  Future<Directory> createPlainTempRoot(String suffix) async {
    final dir = await Directory.systemTemp.createTemp('wnacg_override_$suffix');
    tempDirs.add(dir);
    return dir;
  }

  Future<void> initAllReaderConfigs() async {
    await methods.saveProperty(
      k: 'reader_controller_type',
      v: ReaderControllerType.controller.toString(),
    );
    await methods.saveProperty(
      k: 'reader_slider_position',
      v: ReaderSliderPosition.bottom.toString(),
    );
    await initHost();
    await initReaderControllerType();
    await initReaderDirection();
    await initReaderSliderPosition();
    await initReaderType();
    await initComicReaderOverrides();
    await initWebToonScrollMode();
    await initReaderScrollByScreenPercentage();
    await initReaderZoomScale();
    await initReaderSideInset();
    await initReaderWheel();
    await initDragRegionLock();
    await initGestureSpeed();
    await initFullScreenPageNumber();
    await setFullScreenShowPageNumber(true);
    await initTwoPageDirection();
    await initTwoPageSingleCover();
    await initReaderTwoPageDirection();
    await initVolumeController();
    await initNoReaderAnime();
    await setNoReaderAnime(true);
    await initContentConvert();
  }

  Future<void> unmountAndFlush(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    clearResolvedImageMemoryCache();
  }

  setUp(() {
    previousHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = _BlockAllHttpOverrides();
    site.setSiteHttpClient(
      MockClient((_) async => throw const SocketException('Offline test')),
    );
    cache.resetImageCacheForTest();
    cache.configureImageCacheForTest(
      httpClientFactory: () => throw const SocketException('Offline test'),
    );
    resetContentConvertForTest();
    resetComicReaderOverridesForTest();
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    clearResolvedImageMemoryCache();
  });

  tearDown(() async {
    await downloads_backend.stopDownloads();
    downloads_backend.resetDownloadManagerConfig();
    cache.resetImageCacheForTest();
    resetContentConvertForTest();
    resetComicReaderOverridesForTest();
    site.setSiteHttpClient(null);
    site.closeSiteHttpClient();
    await closeStorage();
    HttpOverrides.global = previousHttpOverrides;
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    clearResolvedImageMemoryCache();
    for (final dir in tempDirs) {
      await _deleteDirBestEffort(dir);
    }
    tempDirs.clear();
  });

  group('Per-comic reader override config store', () {
    test(
      'keeps schema version unchanged, resolves global defaults when empty, and isolates overrides from global properties',
      () async {
        expect(storageSchemaVersion, 2);

        final root = await createPlainTempRoot('store_basic_');
        await initStorage(root: root.path);
        await initReaderDirection();
        await initReaderType();
        await initComicReaderOverrides();

        expect(comicReaderOverrideCount, 0);
        expect(hasComicReaderOverride(101), isFalse);

        final before = resolveReaderSettingsForComic(101);
        expect(before.direction, ReaderDirection.topToBottom);
        expect(before.type, ReaderType.webtoon);
        expect(before.hasOverride, isFalse);

        // Set per-comic direction to rightToLeft.
        await setComicReaderDirectionOverride(101, ReaderDirection.rightToLeft);
        expect(hasComicReaderOverride(101), isTrue);
        expect(currentReaderDirection, ReaderDirection.topToBottom);
        expect(currentReaderType, ReaderType.webtoon);

        final afterDir = resolveReaderSettingsForComic(101);
        expect(afterDir.direction, ReaderDirection.rightToLeft);
        expect(afterDir.type, ReaderType.gallery);
        expect(afterDir.hasOverride, isTrue);

        // Set per-comic mode to twoPageGallery.
        await setComicReaderTypeOverride(101, ReaderType.twoPageGallery);
        expect(
          readerTypeForDirection(ReaderDirection.rightToLeft),
          ReaderType.gallery,
        );
        final afterType = resolveReaderSettingsForComic(101);
        expect(afterType.direction, ReaderDirection.rightToLeft);
        expect(afterType.type, ReaderType.twoPageGallery);

        // Other comics stay on global defaults.
        final other = resolveReaderSettingsForComic(202);
        expect(other.direction, ReaderDirection.topToBottom);
        expect(other.type, ReaderType.webtoon);
        expect(other.hasOverride, isFalse);

        // Restart storage and reload overrides.
        await closeStorage();
        resetComicReaderOverridesForTest();
        await initStorage(root: root.path);
        await initReaderDirection();
        await initReaderType();
        await initComicReaderOverrides();

        final reloaded = resolveReaderSettingsForComic(101);
        expect(reloaded.direction, ReaderDirection.rightToLeft);
        expect(reloaded.type, ReaderType.twoPageGallery);
        expect(reloaded.hasOverride, isTrue);

        // Clearing removes the override and reverts to global defaults.
        await clearComicReaderOverride(101);
        expect(hasComicReaderOverride(101), isFalse);
        final cleared = resolveReaderSettingsForComic(101);
        expect(cleared.direction, ReaderDirection.topToBottom);
        expect(cleared.type, ReaderType.webtoon);
        expect(cleared.hasOverride, isFalse);
      },
    );

    test(
      'ignores malformed JSON, unknown schema versions, and invalid enum values cleanly',
      () async {
        final root = await createPlainTempRoot('store_malformed_');
        await initStorage(root: root.path);
        await initReaderDirection();
        await initReaderType();

        // Completely invalid JSON.
        await methods.saveProperty(
          k: comicReaderOverridesPropertyName,
          v: '{not valid json',
        );
        await initComicReaderOverrides();
        expect(comicReaderOverrideCount, 0);
        expect(
          resolveReaderSettingsForComic(1).direction,
          ReaderDirection.topToBottom,
        );

        // Unknown schema version.
        await methods.saveProperty(
          k: comicReaderOverridesPropertyName,
          v: jsonEncode(<String, Object>{
            'version': 999,
            'entries': <String, Object>{
              '1': <String, Object>{'direction': 'rightToLeft'},
            },
          }),
        );
        await initComicReaderOverrides();
        expect(comicReaderOverrideCount, 0);

        // Mixed valid, partial, and invalid entries.
        await methods.saveProperty(
          k: comicReaderOverridesPropertyName,
          v: jsonEncode(<String, Object>{
            'version': 1,
            'entries': <String, Object>{
              'bad_id': <String, Object>{'direction': 'rightToLeft'},
              '10': <String, Object>{
                'direction': 'unknownDirection',
                'type': 'unknownType',
              },
              '20': <String, Object>{
                'direction': 'rightToLeft',
                'type': 'bogusType',
              },
              '30': <String, Object>{
                'direction': 'ReaderDirection.leftToRight',
                'type': 'ReaderType.twoPageGallery',
              },
              '40': 'not-a-map',
            },
          }),
        );
        await initComicReaderOverrides();

        expect(hasComicReaderOverride(10), isFalse);
        expect(hasComicReaderOverride(40), isFalse);

        final c20 = resolveReaderSettingsForComic(20);
        expect(c20.hasOverride, isTrue);
        expect(c20.direction, ReaderDirection.rightToLeft);
        expect(c20.type, ReaderType.gallery);

        final c30 = resolveReaderSettingsForComic(30);
        expect(c30.hasOverride, isTrue);
        expect(c30.direction, ReaderDirection.leftToRight);
        expect(c30.type, ReaderType.twoPageGallery);
      },
    );

    test(
      'caps overrides at 500 entries with LRU eviction and stays well below 512 KiB',
      () async {
        final root = await createPlainTempRoot('store_lru_');
        await initStorage(root: root.path);
        await initReaderDirection();
        await initReaderType();
        await initComicReaderOverrides();

        // Seed 505 entries with monotonically increasing timestamps.
        final seedEntries = <String, Object>{};
        for (var i = 1; i <= 505; i++) {
          seedEntries['$i'] = <String, Object>{
            'direction': 'rightToLeft',
            'type': 'gallery',
            'updatedAt': i,
          };
        }
        await methods.saveProperty(
          k: comicReaderOverridesPropertyName,
          v: jsonEncode(<String, Object>{'version': 1, 'entries': seedEntries}),
        );
        await initComicReaderOverrides();

        // Loading trims to maxComicReaderOverrides (500), dropping oldest 1..5.
        expect(comicReaderOverrideCount, maxComicReaderOverrides);
        expect(hasComicReaderOverride(1), isFalse);
        expect(hasComicReaderOverride(5), isFalse);
        expect(hasComicReaderOverride(6), isTrue);
        expect(hasComicReaderOverride(505), isTrue);

        // Touch comic 6 via resolveReaderSettingsForComic so it becomes MRU.
        expect(resolveReaderSettingsForComic(6).hasOverride, isTrue);

        // Adding comic 999 should evict comic 7 (now oldest), keeping comic 6!
        await setComicReaderDirectionOverride(
          999,
          ReaderDirection.leftToRight,
          nowMs: 1000,
        );
        expect(comicReaderOverrideCount, maxComicReaderOverrides);
        expect(hasComicReaderOverride(6), isTrue);
        expect(hasComicReaderOverride(7), isFalse);
        expect(hasComicReaderOverride(999), isTrue);

        final storedRaw = await methods.loadProperty(
          k: comicReaderOverridesPropertyName,
        );
        expect(storedRaw.length, lessThan(512 * 1024));
      },
    );
  });

  group('ComicReaderScreen per-comic override UI & restart flow', () {
    testWidgets(
      'scope toggle routes per-comic vs global settings, restores across restart with reading position, and reset immediately reloads global defaults',
      (tester) async {
        final root = await createTempRoot(tester, 'reader_ui_');
        final pages = List<ComicPage>.generate(
          6,
          (i) => ComicPage(
            caption: '${i + 1}.png',
            url: 'https://img4.wnimg2.cfd/data/override_test/p_$i.png',
          ),
        );
        final comicA = ComicSimple(
          id: 8101,
          cover: pages.first.url,
          title: 'Manga A',
          favouriteId: 0,
        );
        final comicB = ComicSimple(
          id: 8102,
          cover: pages.first.url,
          title: 'Webtoon B',
          favouriteId: 0,
        );

        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await initAllReaderConfigs();
          for (var i = 0; i < pages.length; i++) {
            final png = _createTestPng(width: 240, height: 360, seed: 30 + i);
            await _seedDiskCacheImage(
              url: pages[i].url,
              pngBytes: png,
              width: 240,
              height: 360,
            );
          }
        });

        // 1. Open Comic A with global defaults (topToBottom + webtoon).
        await tester.pumpWidget(
          MaterialApp(
            home: ComicReaderScreen(
              comic: comicA,
              initRank: 0,
              loadResult: () async => ComicPagesResult(pages: pages),
            ),
          ),
        );
        await _pumpUntil(
          tester,
          () =>
              find
                  .byType(zoomable.ZoomablePositionedList)
                  .evaluate()
                  .isNotEmpty &&
              find.byType(FlutterSlider).evaluate().isNotEmpty,
        );

        // 2. Open settings panel: defaults to Global default, no reset button.
        await tester.tap(find.byIcon(Icons.more_horiz));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));

        expect(
          find.byKey(const ValueKey<String>('reader_setting_scope_toggle')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('reader_setting_reset_override')),
          findsNothing,
        );

        // Switch scope toggle to "仅本漫画" (This comic).
        await tester.tap(
          find.byKey(const ValueKey<String>('reader_setting_scope_this_comic')),
        );
        await tester.pump();

        // Pick "从右到左" direction for Comic A.
        await tester.tap(find.text('阅读方向'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await tester.tap(
          find.descendant(
            of: find.byType(SimpleDialog),
            matching: find.text('从右到左'),
          ),
        );
        await _pumpUntil(
          tester,
          () =>
              resolveReaderSettingsForComic(comicA.id).direction ==
              ReaderDirection.rightToLeft,
        );
        await tester.pump(const Duration(milliseconds: 200));

        // Global default must remain unchanged!
        expect(currentReaderDirection, ReaderDirection.topToBottom);
        expect(currentReaderType, ReaderType.webtoon);
        expect(
          find.byKey(const ValueKey<String>('reader_setting_reset_override')),
          findsOneWidget,
        );

        // Dismiss sheet -> Comic A reloads immediately into rightToLeft gallery.
        Navigator.of(
          tester.element(
            find.byKey(const ValueKey<String>('reader_setting_scope_toggle')),
          ),
        ).pop();
        await _pumpUntil(
          tester,
          () => find.byType(PhotoViewGallery).evaluate().isNotEmpty,
        );
        expect(find.byType(zoomable.ZoomablePositionedList), findsNothing);
        final gallery = tester.widget<PhotoViewGallery>(
          find.byType(PhotoViewGallery),
        );
        expect(gallery.reverse, isTrue);

        // 3. Open Comic B without override -> still uses global topToBottom + webtoon.
        await unmountAndFlush(tester);
        await tester.pumpWidget(
          MaterialApp(
            home: ComicReaderScreen(
              comic: comicB,
              initRank: 0,
              loadResult: () async => ComicPagesResult(pages: pages),
            ),
          ),
        );
        await _pumpUntil(
          tester,
          () => find
              .byType(zoomable.ZoomablePositionedList)
              .evaluate()
              .isNotEmpty,
        );
        expect(find.byType(PhotoViewGallery), findsNothing);

        // 4. Simulate full app restart via InitScreen and verify Comic A restores
        //    its saved override on the first frame.
        await unmountAndFlush(tester);
        await tester.runAsync(() async {
          await closeStorage();
          resetComicReaderOverridesForTest();
          await initStorage(root: root.path);
        });

        await tester.pumpWidget(const MaterialApp(home: InitScreen()));
        await _pumpUntil(
          tester,
          () => find.byType(AppScreen).evaluate().isNotEmpty,
        );
        expect(hasComicReaderOverride(comicA.id), isTrue);
        expect(
          resolveReaderSettingsForComic(comicA.id).direction,
          ReaderDirection.rightToLeft,
        );
        expect(
          resolveReaderSettingsForComic(comicA.id).type,
          ReaderType.gallery,
        );

        await unmountAndFlush(tester);
        await tester.pumpWidget(
          MaterialApp(
            home: ComicReaderScreen(
              comic: comicA,
              initRank: 2,
              loadResult: () async => ComicPagesResult(pages: pages),
            ),
          ),
        );
        await _pumpUntil(
          tester,
          () =>
              find.byType(PhotoViewGallery).evaluate().isNotEmpty &&
              find.byType(FlutterSlider).evaluate().isNotEmpty,
        );
        expect(find.text('3/6'), findsOneWidget);

        // 5. Open settings panel on Comic A: defaults to "仅本漫画" and shows reset.
        await tester.tap(find.byIcon(Icons.more_horiz));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(
          find.byKey(const ValueKey<String>('reader_setting_reset_override')),
          findsOneWidget,
        );

        // Switch to "全局默认", change global direction to "从左到右".
        await tester.tap(
          find.byKey(
            const ValueKey<String>('reader_setting_scope_global_default'),
          ),
        );
        await tester.pump();
        await tester.tap(find.text('阅读方向'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await tester.tap(
          find.descendant(
            of: find.byType(SimpleDialog),
            matching: find.text('从左到右'),
          ),
        );
        await _pumpUntil(
          tester,
          () => currentReaderDirection == ReaderDirection.leftToRight,
        );
        await tester.pump(const Duration(milliseconds: 200));

        // Comic A's override is still preserved (rightToLeft)!
        expect(
          resolveReaderSettingsForComic(comicA.id).direction,
          ReaderDirection.rightToLeft,
        );

        // 6. Tap "恢复为全局默认" -> removes Comic A override and immediately
        //    reloads Comic A with global settings (leftToRight, reverse == false).
        await tester.tap(
          find.byKey(const ValueKey<String>('reader_setting_reset_override')),
        );
        await _pumpUntil(
          tester,
          () =>
              !hasComicReaderOverride(comicA.id) &&
              find.byType(PhotoViewGallery).evaluate().isNotEmpty &&
              !tester
                  .widget<PhotoViewGallery>(find.byType(PhotoViewGallery))
                  .reverse,
        );

        expect(hasComicReaderOverride(comicA.id), isFalse);
        expect(
          tester
              .widget<PhotoViewGallery>(find.byType(PhotoViewGallery))
              .reverse,
          isFalse,
        );

        // 7. Verify synchronous _loadPosition works when global is horizontal
        //    but comic B has a per-comic topToBottom + webtoon override.
        await unmountAndFlush(tester);
        await tester.runAsync(() async {
          await setComicReaderDirectionOverride(
            comicB.id,
            ReaderDirection.topToBottom,
          );
          await setComicReaderTypeOverride(comicB.id, ReaderType.webtoon);
          await methods.saveViewInfo(comicB, initialRank: 2);
          await reader_history.saveReaderPosition(
            comicB.id,
            2,
            ReaderType.webtoon.name,
            ReaderDirection.topToBottom.name,
            ReaderPosition(
              chapterId: comicB.id,
              page: 2,
              fraction: 0.4,
            ).encode(),
          );
          await closeStorage();
          resetComicReaderOverridesForTest();
          await initStorage(root: root.path);
          await initAllReaderConfigs();
        });

        await tester.pumpWidget(
          MaterialApp(
            home: ComicReaderScreen(
              comic: comicB,
              initRank: 2,
              loadResult: () async => ComicPagesResult(pages: pages),
            ),
          ),
        );
        await _pumpUntil(
          tester,
          () =>
              find
                  .byType(zoomable.ZoomablePositionedList)
                  .evaluate()
                  .isNotEmpty &&
              find.byType(FlutterSlider).evaluate().isNotEmpty,
        );
        expect(currentReaderDirection, ReaderDirection.leftToRight);
        expect(find.byType(zoomable.ZoomablePositionedList), findsOneWidget);
        expect(find.text('3/6'), findsOneWidget);

        await unmountAndFlush(tester);
      },
    );

    testWidgets(
      'settings sheet separates scoped card from global section and adapts to landscape viewport',
      (tester) async {
        final root = await createTempRoot(tester, 'settings_layout_');
        final png = _createTestPng(width: 24, height: 32, seed: 1);
        const comic = ComicSimple(
          id: 92001,
          cover: 'https://img4.wnimg2.cfd/data/layout/cover.png',
          title: 'Settings Layout Comic',
          favouriteId: 0,
        );
        final pages = List<ComicPage>.generate(
          4,
          (i) => ComicPage(
            caption: '${i + 1}.png',
            url: 'https://img4.wnimg2.cfd/data/layout/p$i.png',
          ),
        );

        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await initAllReaderConfigs();
          for (final page in pages) {
            await _seedDiskCacheImage(
              url: page.url,
              pngBytes: png,
              width: 24,
              height: 32,
            );
          }
        });

        await tester.pumpWidget(
          MaterialApp(
            home: ComicReaderScreen(
              comic: comic,
              initRank: 0,
              loadResult: () async => ComicPagesResult(pages: pages),
            ),
          ),
        );
        await _pumpUntil(
          tester,
          () => find.byType(FlutterSlider).evaluate().isNotEmpty,
        );

        // Open settings sheet in portrait.
        await tester.tap(find.byIcon(Icons.more_horiz));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));

        final cardFinder = find.byKey(
          const ValueKey<String>('reader_setting_scoped_card'),
        );
        final globalHeaderFinder = find.byKey(
          const ValueKey<String>('reader_setting_global_header'),
        );
        final dragHandleFinder = find.byKey(
          const ValueKey<String>('reader_setting_drag_handle'),
        );
        expect(cardFinder, findsOneWidget);
        expect(globalHeaderFinder, findsOneWidget);
        expect(dragHandleFinder, findsOneWidget);

        // Direction & mode are inside the scoped card; global trim & others are outside.
        expect(
          find.descendant(of: cardFinder, matching: find.text('阅读方向')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: cardFinder, matching: find.text('阅读模式')),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: cardFinder,
            matching: find.byType(ReaderTrimSetting),
          ),
          findsNothing,
        );
        expect(
          find.descendant(of: cardFinder, matching: find.text('预览当前页图片')),
          findsNothing,
        );

        // Scroll down to verify ReaderTrimSetting is below the global header.
        final listView = find.descendant(
          of: find.byKey(const ValueKey<String>('reader_setting_sheet')),
          matching: find.byType(ListView),
        );
        await tester.drag(listView, const Offset(0, -350));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.byType(ReaderTrimSetting), findsOneWidget);
        expect(tester.takeException(), isNull);

        // Close sheet and verify 360dp-tall landscape viewport height >= 75%.
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();

        tester.view.physicalSize = const Size(800, 360);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pump();

        await tester.tap(find.byIcon(Icons.more_horiz));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));

        expect(dragHandleFinder, findsOneWidget);
        final sheetSize = tester.getSize(
          find.byKey(const ValueKey<String>('reader_setting_sheet')),
        );
        expect(sheetSize.height, greaterThanOrEqualTo(360 * 0.75));
        expect(tester.takeException(), isNull);

        await unmountAndFlush(tester);
      },
    );

    test(
      'twoPageSingleCover spread math covers 0..6 pages and override JSON round-trip',
      () async {
        // singleCover == false
        expect(twoPageSpreadCount(0, singleCover: false), 0);
        expect(twoPageSpreadCount(1, singleCover: false), 1);
        expect(twoPageSpreadCount(2, singleCover: false), 1);
        expect(twoPageSpreadCount(3, singleCover: false), 2);
        expect(twoPageSpreadCount(4, singleCover: false), 2);
        expect(twoPageSpreadCount(5, singleCover: false), 3);
        expect(twoPageSpreadCount(6, singleCover: false), 3);

        expect(twoPageSpreadPages(0, 5, singleCover: false), <int>[0, 1]);
        expect(twoPageSpreadPages(1, 5, singleCover: false), <int>[2, 3]);
        expect(twoPageSpreadPages(2, 5, singleCover: false), <int>[4]);
        expect(twoPageToSpread(0, 5, singleCover: false), 0);
        expect(twoPageToSpread(1, 5, singleCover: false), 0);
        expect(twoPageToSpread(2, 5, singleCover: false), 1);
        expect(twoPageSpreadFirstPage(1, 5, singleCover: false), 2);

        // singleCover == true
        expect(twoPageSpreadCount(0, singleCover: true), 0);
        expect(twoPageSpreadCount(1, singleCover: true), 1);
        expect(twoPageSpreadCount(2, singleCover: true), 2);
        expect(twoPageSpreadCount(3, singleCover: true), 2);
        expect(twoPageSpreadCount(4, singleCover: true), 3);
        expect(twoPageSpreadCount(5, singleCover: true), 3);
        expect(twoPageSpreadCount(6, singleCover: true), 4);

        expect(twoPageSpreadPages(0, 5, singleCover: true), <int>[0]);
        expect(twoPageSpreadPages(1, 5, singleCover: true), <int>[1, 2]);
        expect(twoPageSpreadPages(2, 5, singleCover: true), <int>[3, 4]);
        expect(twoPageSpreadPages(0, 2, singleCover: true), <int>[0]);
        expect(twoPageSpreadPages(1, 2, singleCover: true), <int>[1]);
        expect(twoPageToSpread(0, 5, singleCover: true), 0);
        expect(twoPageToSpread(1, 5, singleCover: true), 1);
        expect(twoPageToSpread(2, 5, singleCover: true), 1);
        expect(twoPageToSpread(3, 5, singleCover: true), 2);
        expect(twoPageToSpread(4, 5, singleCover: true), 2);
        expect(twoPageSpreadFirstPage(0, 5, singleCover: true), 0);
        expect(twoPageSpreadFirstPage(1, 5, singleCover: true), 1);
        expect(twoPageSpreadFirstPage(2, 5, singleCover: true), 3);

        // ComicReaderOverride JSON round-trip preserves twoPageSingleCover.
        final root = await createPlainTempRoot('single_cover_json_');
        await initStorage(root: root.path);
        await initAllReaderConfigs();
        await setComicReaderTwoPageSingleCoverOverride(777, true);
        expect(hasComicReaderOverride(777), isTrue);
        expect(resolveReaderSettingsForComic(777).twoPageSingleCover, isTrue);
        expect(resolveReaderSettingsForComic(778).twoPageSingleCover, isFalse);

        await closeStorage();
        resetComicReaderOverridesForTest();
        await initStorage(root: root.path);
        await initAllReaderConfigs();
        expect(resolveReaderSettingsForComic(777).twoPageSingleCover, isTrue);
        expect(resolveReaderSettingsForComic(778).twoPageSingleCover, isFalse);
      },
    );

    testWidgets(
      'two-page gallery with single cover renders solo cover, pairs (1,2)/(3,4), and hides next pill on 2-page spread 0',
      (tester) async {
        final root = await createTempRoot(tester, 'two_page_cover_');
        final png = _createTestPng(width: 24, height: 32, seed: 2);
        const comic5 = ComicSimple(
          id: 93001,
          cover: 'https://img4.wnimg2.cfd/data/tp/cover.png',
          title: 'Two Page Cover Comic',
          favouriteId: 0,
        );
        final pages5 = List<ComicPage>.generate(
          5,
          (i) => ComicPage(
            caption: '${i + 1}.png',
            url: 'https://img4.wnimg2.cfd/data/tp/p$i.png',
          ),
        );

        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await initAllReaderConfigs();
          await setReaderDirection(ReaderDirection.leftToRight);
          await setReaderType(ReaderType.twoPageGallery);
          await setTwoPageSingleCover(true);
          for (final page in pages5) {
            await _seedDiskCacheImage(
              url: page.url,
              pngBytes: png,
              width: 24,
              height: 32,
            );
          }
        });

        await tester.pumpWidget(
          MaterialApp(
            home: ComicReaderScreen(
              comic: comic5,
              initRank: 0,
              loadResult: () async => ComicPagesResult(pages: pages5),
            ),
          ),
        );
        await _pumpUntil(
          tester,
          () => find.byType(PhotoViewGallery).evaluate().isNotEmpty,
        );

        // Spread 0 renders solo cover centered.
        expect(
          find.byKey(const ValueKey<String>('reader_two_page_solo_cover')),
          findsOneWidget,
        );
        expect(find.text('1/5'), findsOneWidget);
        expect(find.text('结束阅读'), findsNothing);

        // Settings sheet shows 封面单页 inside scoped card in two-page mode.
        await tester.tap(find.byIcon(Icons.more_horiz));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(
          find.descendant(
            of: find.byKey(
              const ValueKey<String>('reader_setting_scoped_card'),
            ),
            matching: find.byKey(
              const ValueKey<String>('reader_setting_two_page_single_cover'),
            ),
          ),
          findsOneWidget,
        );
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();

        // Advance to spread 1 -> pages (1, 2) (1-based 2/5).
        final gallery = tester.widget<PhotoViewGallery>(
          find.byType(PhotoViewGallery),
        );
        gallery.pageController!.jumpToPage(1);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(
          find.byKey(const ValueKey<String>('reader_two_page_solo_cover')),
          findsNothing,
        );
        expect(find.text('2/5'), findsOneWidget);

        // Advance to spread 2 (final spread) -> pages (3, 4) (1-based 4/5) + 结束阅读 pill.
        gallery.pageController!.jumpToPage(2);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.text('4/5'), findsOneWidget);
        expect(find.text('结束阅读'), findsOneWidget);

        // 2-page comic with singleCover == true: spread 0 hides 结束阅读, spread 1 shows it.
        await unmountAndFlush(tester);
        final pages2 = pages5.sublist(0, 2);
        await tester.pumpWidget(
          MaterialApp(
            home: ComicReaderScreen(
              key: const ValueKey<String>('two_page_2p'),
              comic: comic5,
              initRank: 0,
              loadResult: () async => ComicPagesResult(pages: pages2),
            ),
          ),
        );
        await _pumpUntil(
          tester,
          () => find.byType(PhotoViewGallery).evaluate().isNotEmpty,
        );
        expect(find.text('1/2'), findsOneWidget);
        expect(find.text('结束阅读'), findsNothing);

        final gallery2 = tester.widget<PhotoViewGallery>(
          find.byType(PhotoViewGallery),
        );
        gallery2.pageController!.jumpToPage(1);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.text('2/2'), findsOneWidget);
        expect(find.text('结束阅读'), findsOneWidget);

        await unmountAndFlush(tester);
      },
    );
  });
}

String _cacheKeyFor(String url) {
  final uri = Uri.parse(url);
  final canonical = 'https://${uri.host.toLowerCase()}${uri.path}';
  return sha256.convert(utf8.encode(canonical)).toString();
}

Future<String> _seedDiskCacheImage({
  required String url,
  required Uint8List pngBytes,
  required int width,
  required int height,
}) async {
  final cacheKey = _cacheKeyFor(url);
  final cacheDir = Directory(
    p.normalize(p.join(dataDir.path, cache.imageCacheDirName)),
  );
  if (!await cacheDir.exists()) {
    await cacheDir.create(recursive: true);
  }
  final fileName = '$cacheKey.png';
  final dataFile = File(p.join(cacheDir.path, fileName));
  await dataFile.writeAsBytes(pngBytes, flush: true);

  final stat = await dataFile.stat();
  final nowMs = DateTime.now().millisecondsSinceEpoch;
  final metaFile = File(p.join(cacheDir.path, '$cacheKey.meta.json'));
  await metaFile.writeAsString(
    jsonEncode(<String, Object>{
      'file': fileName,
      'width': width,
      'height': height,
      'size': pngBytes.length,
      'updatedAt': nowMs,
      'accessedAt': nowMs,
      'fileMtime': stat.modified.millisecondsSinceEpoch,
    }),
    flush: true,
  );
  return p.normalize(dataFile.path);
}

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() ready, {
  int maxAttempts = 120,
}) async {
  for (var i = 0; i < maxAttempts; i++) {
    await tester.pump();
    if (ready()) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 30));
    if (ready()) return;
  }
  fail('Timed out waiting for expected widget state.');
}

Future<void> _deleteDirBestEffort(Directory dir) async {
  if (!await dir.exists()) return;
  try {
    await dir.delete(recursive: true);
  } catch (_) {}
}

class _BlockAllHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      _BlockAllHttpClient();
}

class _BlockAllHttpClient implements HttpClient {
  @override
  bool autoUncompress = true;
  @override
  Duration? connectionTimeout;
  @override
  Duration idleTimeout = const Duration(seconds: 15);
  @override
  int? maxConnectionsPerHost;
  @override
  String? userAgent;
  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) =>
      Future.error(const SocketException('Offline test'));
  @override
  Future<HttpClientRequest> getUrl(Uri url) => openUrl('GET', url);
  @override
  Future<HttpClientRequest> postUrl(Uri url) => openUrl('POST', url);
  @override
  void close({bool force = false}) {}
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw const SocketException('Offline test');
}

Uint8List _createTestPng({
  required int width,
  required int height,
  required int seed,
}) {
  final raw = BytesBuilder(copy: false);
  for (var y = 0; y < height; y++) {
    raw.addByte(0);
    for (var x = 0; x < width; x++) {
      raw
        ..addByte((seed * 37 + x * 17 + y * 9) & 0xFF)
        ..addByte((seed * 73 + x * 11 + y * 13) & 0xFF)
        ..addByte((seed * 19 + x * 23 + y * 5) & 0xFF)
        ..addByte(0xFF);
    }
  }
  final ihdr = BytesBuilder(copy: false)
    ..add(_uint32be(width))
    ..add(_uint32be(height))
    ..addByte(8)
    ..addByte(6)
    ..addByte(0)
    ..addByte(0)
    ..addByte(0);
  final idat = zlib.encode(raw.toBytes());
  final out = BytesBuilder(copy: false)
    ..add(const <int>[137, 80, 78, 71, 13, 10, 26, 10])
    ..add(_pngChunk('IHDR', ihdr.toBytes()))
    ..add(_pngChunk('IDAT', idat))
    ..add(_pngChunk('IEND', const <int>[]));
  return out.toBytes();
}

Uint8List _pngChunk(String type, List<int> data) {
  final typeBytes = ascii.encode(type);
  final crcInput = BytesBuilder(copy: false)
    ..add(typeBytes)
    ..add(data);
  final out = BytesBuilder(copy: false)
    ..add(_uint32be(data.length))
    ..add(typeBytes)
    ..add(data)
    ..add(_uint32be(_crc32(crcInput.toBytes())));
  return out.toBytes();
}

List<int> _uint32be(int v) => <int>[
  (v >> 24) & 0xFF,
  (v >> 16) & 0xFF,
  (v >> 8) & 0xFF,
  v & 0xFF,
];

int _crc32(List<int> bytes) {
  var crc = 0xFFFFFFFF;
  for (final b in bytes) {
    crc ^= b;
    for (var i = 0; i < 8; i++) {
      crc = (crc & 1) != 0 ? ((crc >>> 1) ^ 0xEDB88320) : (crc >>> 1);
    }
  }
  return crc ^ 0xFFFFFFFF;
}
