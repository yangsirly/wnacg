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
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/basic/methods.dart';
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
import 'package:wnacg/configs/reader_two_page_direction.dart';
import 'package:wnacg/configs/reader_type.dart';
import 'package:wnacg/configs/reader_wheel.dart';
import 'package:wnacg/configs/reader_zoom_scale.dart';
import 'package:wnacg/configs/two_page_direction.dart';
import 'package:wnacg/configs/volume_controller.dart';
import 'package:wnacg/configs/webtoon_scroll_mode.dart';
import 'package:wnacg/screens/app_screen.dart';
import 'package:wnacg/screens/comic_reader_screen.dart';
import 'package:wnacg/screens/components/images.dart';
import 'package:wnacg/screens/components/reader_press_zoom.dart';
import 'package:wnacg/screens/file_photo_view_screen.dart';
import 'package:wnacg/screens/init_screen.dart';
import 'package:zoomable_positioned_list/zoomable_positioned_list.dart'
    as zoomable;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final tempDirs = <Directory>[];
  HttpOverrides? previousHttpOverrides;

  Future<Directory> createTempRoot(WidgetTester tester, String suffix) async {
    final dir = await tester.runAsync(
      () => Directory.systemTemp.createTemp('wnacg_dir_reader_$suffix'),
    );
    if (dir == null) {
      fail('Failed to create temp directory.');
    }
    tempDirs.add(dir);
    return dir;
  }

  Future<Directory> createPlainTempRoot(String suffix) async {
    final dir = await Directory.systemTemp.createTemp(
      'wnacg_dir_reader_$suffix',
    );
    tempDirs.add(dir);
    return dir;
  }

  Future<void> initAllReaderConfigs({
    ReaderControllerType controllerType = ReaderControllerType.controller,
    ReaderSliderPosition sliderPosition = ReaderSliderPosition.bottom,
  }) async {
    await methods.saveProperty(
      k: 'reader_controller_type',
      v: controllerType.toString(),
    );
    await methods.saveProperty(
      k: 'reader_slider_position',
      v: sliderPosition.toString(),
    );
    await initHost();
    await initReaderControllerType();
    await initReaderDirection();
    await initReaderSliderPosition();
    await initReaderType();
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
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    clearResolvedImageMemoryCache();
  });

  tearDown(() async {
    await downloads_backend.stopDownloads();
    downloads_backend.resetDownloadManagerConfig();
    cache.resetImageCacheForTest();
    resetContentConvertForTest();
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

  group('Per-direction reader mode defaults, persistence & migration', () {
    test(
      'cold start uses topToBottom=webtoon and horizontal=gallery without polluting DB',
      () async {
        final root = await createPlainTempRoot('cold_start_');
        await initStorage(root: root.path);

        await initReaderDirection();
        await initReaderType();

        expect(currentReaderDirection, ReaderDirection.topToBottom);
        expect(currentReaderType, ReaderType.webtoon);
        expect(
          readerTypeForDirection(ReaderDirection.topToBottom),
          ReaderType.webtoon,
        );
        expect(
          readerTypeForDirection(ReaderDirection.leftToRight),
          ReaderType.gallery,
        );
        expect(
          readerTypeForDirection(ReaderDirection.rightToLeft),
          ReaderType.gallery,
        );
        expect(
          hasExplicitReaderTypeForDirection(ReaderDirection.topToBottom),
          isFalse,
        );
        expect(
          hasExplicitReaderTypeForDirection(ReaderDirection.leftToRight),
          isFalse,
        );
        expect(
          hasExplicitReaderTypeForDirection(ReaderDirection.rightToLeft),
          isFalse,
        );

        for (final d in ReaderDirection.values) {
          expect(await methods.loadProperty(k: readerTypePropertyKey(d)), '');
        }

        // Switching directions immediately restores each direction's default.
        await setReaderDirection(ReaderDirection.leftToRight);
        expect(currentReaderType, ReaderType.gallery);
        await setReaderDirection(ReaderDirection.rightToLeft);
        expect(currentReaderType, ReaderType.gallery);
        await setReaderDirection(ReaderDirection.topToBottom);
        expect(currentReaderType, ReaderType.webtoon);
      },
    );

    test(
      'each direction independently remembers explicit selections (including twoPageGallery & webToonFreeZoom) across restart',
      () async {
        final root = await createPlainTempRoot('restart_per_dir_');
        await initStorage(root: root.path);
        await initReaderDirection();
        await initReaderType();

        // Explicitly choose webToonFreeZoom for topToBottom.
        await setReaderDirection(ReaderDirection.topToBottom);
        await setReaderType(ReaderType.webToonFreeZoom);

        // Explicitly choose twoPageGallery for leftToRight.
        await setReaderDirection(ReaderDirection.leftToRight);
        expect(currentReaderType, ReaderType.gallery);
        await setReaderType(ReaderType.twoPageGallery);

        // Explicitly choose webtoon for rightToLeft.
        await setReaderDirection(ReaderDirection.rightToLeft);
        expect(currentReaderType, ReaderType.gallery);
        await setReaderType(ReaderType.webtoon);

        // Consecutive direction switches restore immediately.
        await setReaderDirection(ReaderDirection.topToBottom);
        expect(currentReaderType, ReaderType.webToonFreeZoom);
        await setReaderDirection(ReaderDirection.leftToRight);
        expect(currentReaderType, ReaderType.twoPageGallery);
        await setReaderDirection(ReaderDirection.rightToLeft);
        expect(currentReaderType, ReaderType.webtoon);

        // Explicit re-selection of a direction's default overwrites prior choice.
        await setReaderDirection(ReaderDirection.topToBottom);
        await setReaderType(ReaderType.webtoon);
        expect(currentReaderType, ReaderType.webtoon);
        expect(
          hasExplicitReaderTypeForDirection(ReaderDirection.topToBottom),
          isTrue,
        );

        // Simulate full app restart (close + reopen storage + init).
        await closeStorage();
        await initStorage(root: root.path);
        await initReaderDirection();
        await initReaderType();

        expect(currentReaderDirection, ReaderDirection.topToBottom);
        expect(currentReaderType, ReaderType.webtoon);
        expect(
          readerTypeForDirection(ReaderDirection.leftToRight),
          ReaderType.twoPageGallery,
        );
        expect(
          readerTypeForDirection(ReaderDirection.rightToLeft),
          ReaderType.webtoon,
        );
        await setReaderDirection(ReaderDirection.leftToRight);
        expect(currentReaderType, ReaderType.twoPageGallery);
        await setReaderDirection(ReaderDirection.rightToLeft);
        expect(currentReaderType, ReaderType.webtoon);
      },
    );

    test(
      'legacy readerType unset or invalid does NOT migrate or pollute horizontal default',
      () async {
        final root = await createPlainTempRoot('legacy_unset_');
        await initStorage(root: root.path);
        await methods.saveProperty(
          k: readerDirectionPropertyName,
          v: ReaderDirection.leftToRight.toString(),
        );
        // Legacy readerType intentionally unset ('').

        await initReaderDirection();
        await initReaderType();

        expect(currentReaderDirection, ReaderDirection.leftToRight);
        expect(currentReaderType, ReaderType.gallery);
        expect(
          hasExplicitReaderTypeForDirection(ReaderDirection.leftToRight),
          isFalse,
        );
        expect(
          readerTypeForDirection(ReaderDirection.topToBottom),
          ReaderType.webtoon,
        );
        expect(
          readerTypeForDirection(ReaderDirection.rightToLeft),
          ReaderType.gallery,
        );

        // Invalid legacy value also does not pollute rightToLeft.
        await methods.saveProperty(
          k: readerDirectionPropertyName,
          v: ReaderDirection.rightToLeft.toString(),
        );
        await methods.saveProperty(
          k: legacyReaderTypePropertyName,
          v: 'ReaderType.unknownMode',
        );
        await initReaderDirection();
        await initReaderType();
        expect(currentReaderDirection, ReaderDirection.rightToLeft);
        expect(currentReaderType, ReaderType.gallery);
        expect(
          hasExplicitReaderTypeForDirection(ReaderDirection.rightToLeft),
          isFalse,
        );
      },
    );

    test(
      'legacy readerType migrates ONLY to legacy selected direction without polluting others',
      () async {
        // Case 1: legacy direction was leftToRight, legacy readerType was webToonFreeZoom.
        final root1 = await createPlainTempRoot('legacy_ltr_');
        await initStorage(root: root1.path);
        await methods.saveProperty(
          k: readerDirectionPropertyName,
          v: ReaderDirection.leftToRight.toString(),
        );
        await methods.saveProperty(
          k: legacyReaderTypePropertyName,
          v: ReaderType.webToonFreeZoom.toString(),
        );

        await initReaderDirection();
        await initReaderType();

        expect(currentReaderDirection, ReaderDirection.leftToRight);
        expect(currentReaderType, ReaderType.webToonFreeZoom);
        expect(
          hasExplicitReaderTypeForDirection(ReaderDirection.leftToRight),
          isTrue,
        );
        expect(
          hasExplicitReaderTypeForDirection(ReaderDirection.topToBottom),
          isFalse,
        );
        expect(
          hasExplicitReaderTypeForDirection(ReaderDirection.rightToLeft),
          isFalse,
        );
        expect(
          readerTypeForDirection(ReaderDirection.topToBottom),
          ReaderType.webtoon,
        );
        expect(
          readerTypeForDirection(ReaderDirection.rightToLeft),
          ReaderType.gallery,
        );
        expect(await methods.loadProperty(k: legacyReaderTypePropertyName), '');

        // Switch to topToBottom without selecting a mode, then restart:
        // topToBottom must remain default webtoon (no re-migration!),
        // and leftToRight must still retain migrated webToonFreeZoom.
        await setReaderDirection(ReaderDirection.topToBottom);
        expect(currentReaderType, ReaderType.webtoon);

        await closeStorage();
        await initStorage(root: root1.path);
        await initReaderDirection();
        await initReaderType();
        expect(currentReaderDirection, ReaderDirection.topToBottom);
        expect(currentReaderType, ReaderType.webtoon);
        expect(
          readerTypeForDirection(ReaderDirection.leftToRight),
          ReaderType.webToonFreeZoom,
        );
        expect(
          readerTypeForDirection(ReaderDirection.rightToLeft),
          ReaderType.gallery,
        );
        await closeStorage();

        // Case 2: legacy direction unset (defaults to topToBottom), legacy readerType=gallery.
        final root2 = await createPlainTempRoot('legacy_default_dir_');
        await initStorage(root: root2.path);
        await methods.saveProperty(
          k: legacyReaderTypePropertyName,
          v: ReaderType.gallery.toString(),
        );

        await initReaderDirection();
        await initReaderType();
        expect(currentReaderDirection, ReaderDirection.topToBottom);
        expect(currentReaderType, ReaderType.gallery);
        expect(
          hasExplicitReaderTypeForDirection(ReaderDirection.topToBottom),
          isTrue,
        );
        expect(
          hasExplicitReaderTypeForDirection(ReaderDirection.leftToRight),
          isFalse,
        );
        expect(
          hasExplicitReaderTypeForDirection(ReaderDirection.rightToLeft),
          isFalse,
        );
        await closeStorage();

        // Case 3: legacy direction was rightToLeft, legacy readerType=webtoon.
        final root3 = await createPlainTempRoot('legacy_rtl_');
        await initStorage(root: root3.path);
        await methods.saveProperty(
          k: readerDirectionPropertyName,
          v: ReaderDirection.rightToLeft.toString(),
        );
        await methods.saveProperty(
          k: legacyReaderTypePropertyName,
          v: ReaderType.webtoon.toString(),
        );

        await initReaderDirection();
        await initReaderType();
        expect(currentReaderDirection, ReaderDirection.rightToLeft);
        expect(currentReaderType, ReaderType.webtoon);
        expect(
          readerTypeForDirection(ReaderDirection.leftToRight),
          ReaderType.gallery,
        );
        expect(
          hasExplicitReaderTypeForDirection(ReaderDirection.leftToRight),
          isFalse,
        );
      },
    );

    test(
      'reverse and repeated init order avoids circular initialization and LateInitializationError',
      () async {
        final root = await createPlainTempRoot('reverse_init_');
        await initStorage(root: root.path);
        await methods.saveProperty(
          k: readerDirectionPropertyName,
          v: ReaderDirection.rightToLeft.toString(),
        );
        await methods.saveProperty(
          k: legacyReaderTypePropertyName,
          v: ReaderType.twoPageGallery.toString(),
        );

        // Call initReaderType BEFORE initReaderDirection.
        await initReaderType();
        await initReaderDirection();

        expect(currentReaderDirection, ReaderDirection.rightToLeft);
        expect(currentReaderType, ReaderType.twoPageGallery);
        expect(
          readerTypeForDirection(ReaderDirection.topToBottom),
          ReaderType.webtoon,
        );
        expect(
          readerTypeForDirection(ReaderDirection.leftToRight),
          ReaderType.gallery,
        );

        // Repeated init calls remain idempotent and never pollute other directions.
        await initReaderDirection();
        await initReaderType();
        await initReaderType();
        await initReaderDirection();
        expect(currentReaderDirection, ReaderDirection.rightToLeft);
        expect(currentReaderType, ReaderType.twoPageGallery);
        expect(
          hasExplicitReaderTypeForDirection(ReaderDirection.topToBottom),
          isFalse,
        );
        expect(
          hasExplicitReaderTypeForDirection(ReaderDirection.leftToRight),
          isFalse,
        );

        // If a stray legacy key reappears after per-direction keys already exist,
        // it must not overwrite existing keys or pollute other directions.
        await setReaderDirection(ReaderDirection.leftToRight);
        await methods.saveProperty(
          k: legacyReaderTypePropertyName,
          v: ReaderType.webToonFreeZoom.toString(),
        );
        await initReaderDirection();
        await initReaderType();
        expect(currentReaderDirection, ReaderDirection.leftToRight);
        expect(currentReaderType, ReaderType.gallery);
        expect(
          readerTypeForDirection(ReaderDirection.rightToLeft),
          ReaderType.twoPageGallery,
        );
        expect(await methods.loadProperty(k: legacyReaderTypePropertyName), '');
      },
    );

    testWidgets(
      'InitScreen cold start & restart initializes directional reader defaults cleanly',
      (tester) async {
        final root = await createTempRoot(tester, 'init_screen_');
        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await methods.saveProperty(k: 'fc_host', v: 'true');
          await methods.saveProperty(k: 'host', v: 'https://www.wnacg.buzz');
        });

        await tester.pumpWidget(const MaterialApp(home: InitScreen()));
        await _pumpUntil(
          tester,
          () => find.byType(AppScreen).evaluate().isNotEmpty,
        );

        expect(currentReaderDirection, ReaderDirection.topToBottom);
        expect(currentReaderType, ReaderType.webtoon);
        expect(
          readerTypeForDirection(ReaderDirection.leftToRight),
          ReaderType.gallery,
        );
        expect(
          readerTypeForDirection(ReaderDirection.rightToLeft),
          ReaderType.gallery,
        );

        // Save per-direction choices and remount InitScreen (simulating restart).
        await tester.runAsync(() async {
          await setReaderDirection(ReaderDirection.leftToRight);
          await setReaderType(ReaderType.twoPageGallery);
          await setReaderDirection(ReaderDirection.topToBottom);
          await setReaderType(ReaderType.webToonFreeZoom);
          await setReaderDirection(ReaderDirection.leftToRight);
        });

        await unmountAndFlush(tester);
        await tester.runAsync(() async {
          await closeStorage();
          await initStorage(root: root.path);
        });

        await tester.pumpWidget(const MaterialApp(home: InitScreen()));
        await _pumpUntil(
          tester,
          () => find.byType(AppScreen).evaluate().isNotEmpty,
        );

        expect(currentReaderDirection, ReaderDirection.leftToRight);
        expect(currentReaderType, ReaderType.twoPageGallery);
        expect(
          readerTypeForDirection(ReaderDirection.topToBottom),
          ReaderType.webToonFreeZoom,
        );
        expect(
          readerTypeForDirection(ReaderDirection.rightToLeft),
          ReaderType.gallery,
        );
        await unmountAndFlush(tester);
      },
    );
  });

  group(
    'ComicReaderScreen directional switching, UI copy, long-press & letterboxing',
    () {
      testWidgets(
        'consecutive direction switching restores per-direction mode immediately, fixes typo, shows concise descriptions, preserves page/chapter/settings, and handles preview',
        (tester) async {
          final root = await createTempRoot(tester, 'reader_switch_');
          final pages = List<ComicPage>.generate(
            6,
            (i) => ComicPage(
              caption: '${i + 1}.png',
              url: 'https://img4.wnimg2.cfd/data/dirswitch/p_$i.png',
            ),
          );
          final chapter0 = ComicSimple(
            id: 7001,
            cover: pages.first.url,
            title: 'Chapter 1',
            favouriteId: 0,
          );
          final chapter1 = ComicSimple(
            id: 7002,
            cover: pages.first.url,
            title: 'Chapter 2',
            favouriteId: 0,
          );
          final series = ComicSimple(
            id: 7000,
            cover: pages.first.url,
            title: 'Test Series',
            favouriteId: 0,
          );

          await tester.runAsync(() async {
            await initStorage(root: root.path);
            await initAllReaderConfigs();
            for (var i = 0; i < pages.length; i++) {
              final png = _createTestPng(width: 240, height: 360, seed: 10 + i);
              await _seedDiskCacheImage(
                url: pages[i].url,
                pngBytes: png,
                width: 240,
                height: 360,
              );
            }
          });

          var loadCalls = 0;
          await tester.pumpWidget(
            MaterialApp(
              home: ComicReaderScreen(
                comic: chapter0,
                chapters: [chapter0, chapter1],
                chapterIndex: 0,
                series: series,
                initRank: 2,
                loadResult: () async {
                  loadCalls++;
                  return ComicPagesResult(pages: pages);
                },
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
                find.byType(FlutterSlider).evaluate().isNotEmpty &&
                _noLoadingIconsInReader(tester),
          );

          // Cold start starts in topToBottom + WebToon at page index 2 (3/6).
          expect(loadCalls, 1);
          expect(currentReaderDirection, ReaderDirection.topToBottom);
          expect(currentReaderType, ReaderType.webtoon);
          expect(_sliderIndex(tester), 2);
          expect(find.text('3/6'), findsOneWidget);

          // Open More panel and inspect direction options (typo fixed!) and mode descriptions.
          await tester.tap(find.byIcon(Icons.more_horiz));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));

          expect(find.text('连续滚动'), findsOneWidget);
          expect(find.text('连续滚动，无页间隙'), findsOneWidget);

          // Open direction dialog and verify typo "从又到左" is fixed to "从右到左".
          await tester.tap(find.text('阅读方向'));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));
          expect(find.text('从又到左'), findsNothing);
          expect(find.text('从上到下'), findsWidgets);
          expect(find.text('从左到右'), findsOneWidget);
          expect(find.text('从右到左'), findsOneWidget);

          // Pick "从左到右": panel must immediately show Gallery & its description!
          await tester.tap(
            find.descendant(
              of: find.byType(AlertDialog),
              matching: find.text('从左到右'),
            ),
          );
          await _pumpUntil(
            tester,
            () => currentReaderDirection == ReaderDirection.leftToRight,
          );
          await tester.pump(const Duration(milliseconds: 300));
          expect(currentReaderType, ReaderType.gallery);
          expect(find.text('逐页翻页'), findsOneWidget);
          expect(find.text('相册逐页翻页，允许黑边'), findsOneWidget);

          // Open mode dialog to verify concise Chinese descriptions for all modes.
          await tester.tap(find.text('阅读模式'));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));
          expect(find.text('连续滚动，无页间隙'), findsOneWidget);
          expect(find.text('相册逐页翻页，允许黑边'), findsWidgets);
          expect(find.text('连续滚动，支持自由缩放'), findsOneWidget);
          expect(find.text('双页逐页翻页'), findsOneWidget);

          // Cancel mode dialog without changing -> leftToRight stays gallery.
          Navigator.of(tester.element(find.byType(SimpleDialog))).pop();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));

          // Close More panel -> reader reloads into horizontal Gallery preserving page 2 & chapter!
          Navigator.of(tester.element(find.text('阅读方向'))).pop();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));
          await _pumpUntil(
            tester,
            () => find.byType(PhotoViewGallery).evaluate().isNotEmpty,
          );
          expect(loadCalls, 1);
          expect(_sliderIndex(tester), 2);
          expect(find.text('3/6'), findsOneWidget);
          final ltrGallery = tester.widget<PhotoViewGallery>(
            find.byType(PhotoViewGallery),
          );
          expect(ltrGallery.scrollDirection, Axis.horizontal);
          expect(ltrGallery.reverse, isFalse);

          // Now explicitly choose twoPageGallery for leftToRight.
          await _switchModeInMorePanel(
            tester,
            optionLabel: '双页翻页',
            expectedType: ReaderType.twoPageGallery,
          );
          expect(loadCalls, 1);
          expect(currentReaderType, ReaderType.twoPageGallery);
          expect(_sliderIndex(tester), 2);
          expect(find.byType(PhotoViewGallery), findsOneWidget);

          // Switch direction to rightToLeft: must restore default gallery (NOT twoPageGallery!).
          await _switchDirectionInMorePanel(
            tester,
            directionLabel: '从右到左',
            expectedDirection: ReaderDirection.rightToLeft,
            expectedRestoredType: ReaderType.gallery,
          );
          expect(loadCalls, 1);
          expect(_sliderIndex(tester), 2);
          final rtlGallery = tester.widget<PhotoViewGallery>(
            find.byType(PhotoViewGallery),
          );
          expect(rtlGallery.scrollDirection, Axis.horizontal);
          expect(rtlGallery.reverse, isTrue);

          // Choose webToonFreeZoom for rightToLeft.
          await _switchModeInMorePanel(
            tester,
            optionLabel: '连续滚动（自由缩放）',
            expectedType: ReaderType.webToonFreeZoom,
          );
          expect(loadCalls, 1);
          expect(_sliderIndex(tester), 2);
          final rtlFreeZoom = tester.widget<zoomable.ZoomablePositionedList>(
            find.byType(zoomable.ZoomablePositionedList),
          );
          expect(rtlFreeZoom.scrollDirection, Axis.horizontal);
          expect(rtlFreeZoom.reverse, isTrue);
          expect(rtlFreeZoom.enableZoom, isTrue);

          // Consecutive direction switches: RTL -> TTB -> LTR -> RTL -> TTB.
          await _switchDirectionInMorePanel(
            tester,
            directionLabel: '从上到下',
            expectedDirection: ReaderDirection.topToBottom,
            expectedRestoredType: ReaderType.webtoon,
          );
          expect(find.byType(zoomable.ZoomablePositionedList), findsOneWidget);
          expect(
            tester
                .widget<zoomable.ZoomablePositionedList>(
                  find.byType(zoomable.ZoomablePositionedList),
                )
                .enableZoom,
            isFalse,
          );
          expect(_sliderIndex(tester), 2);
          expect(loadCalls, 1);

          await _switchDirectionInMorePanel(
            tester,
            directionLabel: '从左到右',
            expectedDirection: ReaderDirection.leftToRight,
            expectedRestoredType: ReaderType.twoPageGallery,
          );
          expect(find.byType(PhotoViewGallery), findsOneWidget);
          expect(_sliderIndex(tester), 2);
          expect(loadCalls, 1);

          await _switchDirectionInMorePanel(
            tester,
            directionLabel: '从右到左',
            expectedDirection: ReaderDirection.rightToLeft,
            expectedRestoredType: ReaderType.webToonFreeZoom,
          );
          expect(find.byType(zoomable.ZoomablePositionedList), findsOneWidget);
          expect(_sliderIndex(tester), 2);
          expect(loadCalls, 1);

          // Change direction inside More panel AND tap "预览当前图片":
          // closing the preview must still apply the direction/mode reload.
          await tester.tap(find.byIcon(Icons.more_horiz));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));
          await tester.tap(find.text('阅读方向'));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));
          await tester.tap(
            find.descendant(
              of: find.byType(AlertDialog),
              matching: find.text('从上到下'),
            ),
          );
          await _pumpUntil(
            tester,
            () => currentReaderDirection == ReaderDirection.topToBottom,
          );
          await tester.pump(const Duration(milliseconds: 300));
          await tester.tap(
            find.byKey(const ValueKey<String>('reader_more_preview_image')),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));
          await _pumpUntil(
            tester,
            () => find.byType(FilePhotoViewScreen).evaluate().isNotEmpty,
          );
          Navigator.of(tester.element(find.byType(FilePhotoViewScreen))).pop();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));
          await _pumpUntil(
            tester,
            () =>
                find.byType(FilePhotoViewScreen).evaluate().isEmpty &&
                find
                    .byType(zoomable.ZoomablePositionedList)
                    .evaluate()
                    .isNotEmpty &&
                !tester
                    .widget<zoomable.ZoomablePositionedList>(
                      find.byType(zoomable.ZoomablePositionedList),
                    )
                    .enableZoom,
          );
          expect(loadCalls, 1);
          expect(_sliderIndex(tester), 2);
          expect(tester.takeException(), isNull);

          await unmountAndFlush(tester);
        },
      );

      testWidgets(
        'long-press zoom works cleanly before and after switching between vertical WebToon and horizontal Gallery',
        (tester) async {
          final root = await createTempRoot(tester, 'long_press_switch_');
          final pages = List<ComicPage>.generate(
            4,
            (i) => ComicPage(
              caption: '${i + 1}.png',
              url: 'https://img4.wnimg2.cfd/data/dirlp/p_$i.png',
            ),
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

          await tester.pumpWidget(
            MaterialApp(
              theme: ThemeData.dark().copyWith(
                platform: TargetPlatform.android,
              ),
              home: ComicReaderScreen(
                comic: ComicSimple(
                  id: 7101,
                  cover: pages.first.url,
                  title: 'Long Press Test',
                  favouriteId: 0,
                ),
                initRank: 1,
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
                find.byType(ReaderPressZoom).evaluate().isNotEmpty &&
                _noLoadingIconsInReader(tester),
          );

          Future<void> verifyPressZoomCycle() async {
            final zoomFinder = find.byType(ReaderPressZoom);
            final rect = tester.getRect(zoomFinder);
            final start = rect.center;
            final gesture = await tester.startGesture(start);
            try {
              await tester.pump(const Duration(milliseconds: 350));
              await tester.pump(const Duration(milliseconds: 220));
              final zoomedScale = _pressZoomScale(tester);
              expect(zoomedScale, closeTo(2.0, 0.1));

              await gesture.moveBy(const Offset(36, 24));
              await tester.pump(const Duration(milliseconds: 32));
              expect(_pressZoomScale(tester), closeTo(2.0, 0.1));
            } finally {
              await gesture.up();
            }
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 300));
            await tester.pump(const Duration(milliseconds: 200));
            expect(_pressZoomMatrix(tester).isIdentity(), isTrue);
            expect(_sliderIndex(tester), 1);
          }

          // 1. Long-press zoom in default vertical WebToon.
          await verifyPressZoomCycle();

          // 2. Switch to leftToRight -> restores default Gallery -> verify long-press zoom.
          await _switchDirectionInMorePanel(
            tester,
            directionLabel: '从左到右',
            expectedDirection: ReaderDirection.leftToRight,
            expectedRestoredType: ReaderType.gallery,
          );
          await _pumpUntil(
            tester,
            () =>
                find.byType(PhotoViewGallery).evaluate().isNotEmpty &&
                _noLoadingIconsInReader(tester),
          );
          await verifyPressZoomCycle();

          // 3. Switch to rightToLeft -> restores default Gallery -> verify long-press zoom.
          await _switchDirectionInMorePanel(
            tester,
            directionLabel: '从右到左',
            expectedDirection: ReaderDirection.rightToLeft,
            expectedRestoredType: ReaderType.gallery,
          );
          await _pumpUntil(
            tester,
            () =>
                find.byType(PhotoViewGallery).evaluate().isNotEmpty &&
                _noLoadingIconsInReader(tester),
          );
          await verifyPressZoomCycle();
          expect(tester.takeException(), isNull);

          await unmountAndFlush(tester);
        },
      );

      testWidgets(
        'vertical default WebToon has zero page gap; horizontal default Gallery allows both horizontal & vertical black bars (letterboxing)',
        (tester) async {
          final root = await createTempRoot(tester, 'gap_and_letterbox_');
          final webtoonPages = List<ComicPage>.generate(
            4,
            (i) => ComicPage(
              caption: 'webtoon_${i + 1}.png',
              url: 'https://img4.wnimg2.cfd/data/letterbox/webtoon_$i.png',
            ),
          );
          final portraitPages = List<ComicPage>.generate(
            3,
            (i) => ComicPage(
              caption: 'portrait_${i + 1}.png',
              url: 'https://img4.wnimg2.cfd/data/letterbox/portrait_$i.png',
            ),
          );
          final landscapePages = List<ComicPage>.generate(
            2,
            (i) => ComicPage(
              caption: 'landscape_${i + 1}.png',
              url: 'https://img4.wnimg2.cfd/data/letterbox/landscape_$i.png',
            ),
          );

          await tester.runAsync(() async {
            await initStorage(root: root.path);
            await initAllReaderConfigs();
            for (var i = 0; i < webtoonPages.length; i++) {
              final png = _createTestPng(width: 200, height: 150, seed: 40 + i);
              await _seedDiskCacheImage(
                url: webtoonPages[i].url,
                pngBytes: png,
                width: 200,
                height: 150,
              );
            }
            for (var i = 0; i < portraitPages.length; i++) {
              final png = _createTestPng(width: 200, height: 400, seed: 50 + i);
              await _seedDiskCacheImage(
                url: portraitPages[i].url,
                pngBytes: png,
                width: 200,
                height: 400,
              );
            }
            for (var i = 0; i < landscapePages.length; i++) {
              final png = _createTestPng(width: 400, height: 200, seed: 70 + i);
              await _seedDiskCacheImage(
                url: landscapePages[i].url,
                pngBytes: png,
                width: 400,
                height: 200,
              );
            }
          });

          // 1. Portrait viewport (400x800): vertical topToBottom default WebToon has zero gap between pages.
          tester.view.physicalSize = const Size(400, 800);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(() {
            tester.view.resetPhysicalSize();
            tester.view.resetDevicePixelRatio();
          });

          await tester.pumpWidget(
            MaterialApp(
              home: ComicReaderScreen(
                comic: ComicSimple(
                  id: 7201,
                  cover: webtoonPages.first.url,
                  title: 'WebToon Gap Check',
                  favouriteId: 0,
                ),
                loadResult: () async => ComicPagesResult(pages: webtoonPages),
              ),
            ),
          );
          await _pumpUntil(
            tester,
            () =>
                find.byType(ComicImage).evaluate().length >= 2 &&
                _noLoadingIconsInReader(tester),
          );
          // Allow onTrueSize callbacks to relayout exact aspect ratios.
          await tester.pump(const Duration(milliseconds: 120));

          final page0Rect = tester.getRect(find.byType(ComicImage).at(0));
          final page1Rect = tester.getRect(find.byType(ComicImage).at(1));
          expect(page0Rect.width, closeTo(400.0, 0.5));
          expect(page1Rect.width, closeTo(400.0, 0.5));
          // Zero vertical gap between consecutive WebToon pages.
          expect(
            (page1Rect.top - page0Rect.bottom).abs(),
            lessThanOrEqualTo(0.5),
          );

          await unmountAndFlush(tester);

          // 2. Landscape viewport (900x500) + portrait image (200x400) in horizontal Gallery -> left/right black bars (横黑边).
          tester.view.physicalSize = const Size(900, 500);
          tester.view.devicePixelRatio = 1.0;
          await tester.runAsync(
            () => setReaderDirection(ReaderDirection.leftToRight),
          );
          expect(currentReaderType, ReaderType.gallery);

          await tester.pumpWidget(
            MaterialApp(
              home: ComicReaderScreen(
                comic: ComicSimple(
                  id: 7202,
                  cover: portraitPages.first.url,
                  title: 'Pillarbox Check',
                  favouriteId: 0,
                ),
                fullScreenOnInit: true,
                loadResult: () async => ComicPagesResult(pages: portraitPages),
              ),
            ),
          );
          await _pumpUntil(
            tester,
            () =>
                find.byType(PhotoViewGallery).evaluate().isNotEmpty &&
                find.byType(Image).evaluate().isNotEmpty &&
                _noLoadingIconsInReader(tester),
          );

          final pillarGallery = tester.widget<PhotoViewGallery>(
            find.byType(PhotoViewGallery),
          );
          expect(pillarGallery.scrollDirection, Axis.horizontal);
          expect(
            pillarGallery.backgroundDecoration,
            const BoxDecoration(color: Colors.black),
          );
          final pillarImage = tester.widget<Image>(find.byType(Image).first);
          expect(pillarImage.fit, BoxFit.contain);
          final pillarContainer = tester.getSize(find.byType(PhotoViewGallery));
          final pillarPainted = applyBoxFit(
            BoxFit.contain,
            const Size(200, 400),
            pillarContainer,
          ).destination;
          // Portrait page inside 900x500 leaves horizontal black bars on left & right.
          expect(pillarPainted.height, closeTo(pillarContainer.height, 0.5));
          expect(pillarPainted.width, lessThan(pillarContainer.width - 100));

          await unmountAndFlush(tester);

          // 3. Portrait viewport (400x800) + landscape image (400x200) in rightToLeft Gallery -> top/bottom black bars (竖黑边).
          tester.view.physicalSize = const Size(400, 800);
          tester.view.devicePixelRatio = 1.0;
          await tester.runAsync(
            () => setReaderDirection(ReaderDirection.rightToLeft),
          );
          expect(currentReaderType, ReaderType.gallery);

          await tester.pumpWidget(
            MaterialApp(
              home: ComicReaderScreen(
                comic: ComicSimple(
                  id: 7203,
                  cover: landscapePages.first.url,
                  title: 'Letterbox Check',
                  favouriteId: 0,
                ),
                fullScreenOnInit: true,
                loadResult: () async => ComicPagesResult(pages: landscapePages),
              ),
            ),
          );
          await _pumpUntil(
            tester,
            () =>
                find.byType(PhotoViewGallery).evaluate().isNotEmpty &&
                find.byType(Image).evaluate().isNotEmpty &&
                _noLoadingIconsInReader(tester),
          );

          final letterGallery = tester.widget<PhotoViewGallery>(
            find.byType(PhotoViewGallery),
          );
          expect(letterGallery.scrollDirection, Axis.horizontal);
          expect(letterGallery.reverse, isTrue);
          expect(
            letterGallery.backgroundDecoration,
            const BoxDecoration(color: Colors.black),
          );
          final letterImage = tester.widget<Image>(find.byType(Image).first);
          expect(letterImage.fit, BoxFit.contain);
          final letterContainer = tester.getSize(find.byType(PhotoViewGallery));
          final letterPainted = applyBoxFit(
            BoxFit.contain,
            const Size(400, 200),
            letterContainer,
          ).destination;
          // Landscape page inside 400x800 leaves vertical black bars on top & bottom.
          expect(letterPainted.width, closeTo(letterContainer.width, 0.5));
          expect(letterPainted.height, lessThan(letterContainer.height - 100));

          await unmountAndFlush(tester);
        },
      );
    },
  );
}

Future<void> _switchDirectionInMorePanel(
  WidgetTester tester, {
  required String directionLabel,
  required ReaderDirection expectedDirection,
  required ReaderType expectedRestoredType,
}) async {
  await tester.tap(find.byIcon(Icons.more_horiz));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await tester.tap(find.text('阅读方向'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await tester.tap(
    find.descendant(
      of: find.byType(AlertDialog),
      matching: find.text(directionLabel),
    ),
  );
  await _pumpUntil(
    tester,
    () =>
        currentReaderDirection == expectedDirection &&
        currentReaderType == expectedRestoredType,
  );
  await tester.pump(const Duration(milliseconds: 300));
  Navigator.of(tester.element(find.text('阅读方向'))).pop();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await _pumpUntil(
    tester,
    () =>
        find.byType(FlutterSlider).evaluate().isNotEmpty &&
        _noLoadingIconsInReader(tester),
  );
}

Future<void> _switchModeInMorePanel(
  WidgetTester tester, {
  required String optionLabel,
  required ReaderType expectedType,
}) async {
  await tester.tap(find.byIcon(Icons.more_horiz));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await tester.tap(find.text('阅读模式'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await tester.tap(
    find.descendant(
      of: find.byType(SimpleDialog),
      matching: find.text(optionLabel),
    ),
  );
  await _pumpUntil(tester, () => currentReaderType == expectedType);
  await tester.pump(const Duration(milliseconds: 300));
  Navigator.of(tester.element(find.text('阅读模式'))).pop();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await _pumpUntil(
    tester,
    () =>
        find.byType(FlutterSlider).evaluate().isNotEmpty &&
        _noLoadingIconsInReader(tester),
  );
}

int _sliderIndex(WidgetTester tester) {
  final slider = tester.widget<FlutterSlider>(find.byType(FlutterSlider));
  return (slider.values.first as num).round();
}

Matrix4 _pressZoomMatrix(WidgetTester tester) {
  final transform = tester.widget<Transform>(
    find.descendant(
      of: find.byType(ReaderPressZoom),
      matching: find.byKey(
        const ValueKey<String>('reader_press_zoom_transform'),
      ),
    ),
  );
  return transform.transform;
}

double _pressZoomScale(WidgetTester tester) {
  return _pressZoomMatrix(tester).getMaxScaleOnAxis();
}

bool _noLoadingIconsInReader(WidgetTester tester) {
  return find
      .descendant(
        of: find.byType(ComicReaderScreen),
        matching: find.byIcon(Icons.downloading),
      )
      .evaluate()
      .isEmpty;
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
  fail('Timed out waiting for expected reader widget state.');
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
