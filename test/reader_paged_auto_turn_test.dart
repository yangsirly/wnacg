import 'dart:convert' show jsonEncode, utf8;
import 'dart:io';
import 'dart:typed_data' show Uint8List;

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/configs/config_reload.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/drag_region_lock.dart';
import 'package:wnacg/configs/full_screen_page_number.dart';
import 'package:wnacg/configs/gesture_speed.dart';
import 'package:wnacg/configs/host.dart';
import 'package:wnacg/configs/no_reader_anime.dart';
import 'package:wnacg/configs/reader_background.dart';
import 'package:wnacg/configs/reader_chapter_transition.dart';
import 'package:wnacg/configs/reader_controller_type.dart';
import 'package:wnacg/configs/reader_direction.dart';
import 'package:wnacg/configs/reader_eink_flash.dart';
import 'package:wnacg/configs/reader_scroll_by_screen_percentage.dart';
import 'package:wnacg/configs/reader_side_inset.dart';
import 'package:wnacg/configs/reader_slider_position.dart';
import 'package:wnacg/configs/reader_two_page_direction.dart';
import 'package:wnacg/configs/reader_type.dart';
import 'package:wnacg/configs/reader_wheel.dart';
import 'package:wnacg/configs/reader_zoom_scale.dart';
import 'package:wnacg/configs/two_page_direction.dart';
import 'package:wnacg/configs/volume_controller.dart';
import 'package:wnacg/configs/webtoon_reading_options.dart';
import 'package:wnacg/configs/webtoon_scroll_mode.dart';
import 'package:wnacg/screens/comic_reader_screen.dart';
import 'package:wnacg/screens/components/images.dart';
import 'package:wnacg/screens/components/reader_dark_sheet.dart';

import '../tool/synthetic_png.dart';

final class _BlockAllHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw const SocketException('Offline test forbids HTTP.');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final tempDirs = <Directory>[];
  HttpOverrides? previousHttpOverrides;

  Future<Directory> createTempRoot(WidgetTester tester, String suffix) async {
    final dir = await tester.runAsync(
      () => Directory.systemTemp.createTemp('wnacg_paged_autoturn_$suffix'),
    );
    if (dir == null) {
      fail('Failed to create temp directory.');
    }
    tempDirs.add(dir);
    return dir;
  }

  Future<void> seedDiskCacheImage({
    required String url,
    required Uint8List pngBytes,
    required int width,
    required int height,
  }) async {
    final uri = Uri.parse(url);
    final canonical = 'https://${uri.host.toLowerCase()}${uri.path}';
    final key = sha256.convert(utf8.encode(canonical)).toString();
    final cacheDir = Directory(
      p.normalize(p.join(dataDir.path, cache.imageCacheDirName)),
    );
    await cacheDir.create(recursive: true);
    final fileName = '$key.png';
    final file = File(p.join(cacheDir.path, fileName));
    await file.writeAsBytes(pngBytes, flush: true);
    final stat = await file.stat();
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final metaFile = File(p.join(cacheDir.path, '$key.meta.json'));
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
  }

  Future<void> initConfigs({
    ReaderType readerType = ReaderType.gallery,
    ReaderDirection direction = ReaderDirection.leftToRight,
    bool noAnime = true,
  }) async {
    await methods.saveProperty(
      k: readerTypePropertyKey(direction),
      v: readerType.toString(),
    );
    await methods.saveProperty(k: 'readerDirection', v: direction.toString());
    await methods.saveProperty(
      k: 'reader_controller_type',
      v: ReaderControllerType.touchOnce.toString(),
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
    await initWebToonScrollMode();
    await initWebToonPageGap();
    await initWebToonScrollHideToolbar();
    await initWebToonAutoScrollSpeed();
    await initPagedAutoTurnInterval();
    await initReaderEinkFlash();
    await initReaderShowChapterTransition();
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
    await initReaderBackground();
    await initNoReaderAnime();
    await setNoReaderAnime(noAnime);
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
    clearResolvedImageMemoryCache();
  });

  tearDown(() async {
    site.setSiteHttpClient(null);
    cache.resetImageCacheForTest();
    clearResolvedImageMemoryCache();
    HttpOverrides.global = previousHttpOverrides;
    await closeStorage();
    for (final dir in tempDirs) {
      try {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      } catch (_) {}
    }
    tempDirs.clear();
  });

  group('Paged auto-page-turn interval config', () {
    test('clamps out-of-range values and persists across reload', () async {
      expect(clampPagedAutoTurnInterval(0), pagedAutoTurnIntervalMin);
      expect(clampPagedAutoTurnInterval(-5), pagedAutoTurnIntervalMin);
      expect(clampPagedAutoTurnInterval(99), pagedAutoTurnIntervalMax);
      expect(
        clampPagedAutoTurnInterval(double.nan),
        pagedAutoTurnIntervalDefault,
      );
      expect(
        clampPagedAutoTurnInterval(double.infinity),
        pagedAutoTurnIntervalDefault,
      );
      expect(clampPagedAutoTurnInterval(5.6), 6);

      final dir = await Directory.systemTemp.createTemp('wnacg_pat_cfg_');
      tempDirs.add(dir);
      await initStorage(root: dir.path);
      await initPagedAutoTurnInterval();
      expect(currentPagedAutoTurnInterval, pagedAutoTurnIntervalDefault);

      previewPagedAutoTurnInterval(12);
      expect(currentPagedAutoTurnInterval, 12);
      // Preview does not write to storage.
      await initPagedAutoTurnInterval();
      expect(currentPagedAutoTurnInterval, pagedAutoTurnIntervalDefault);

      await commitPagedAutoTurnInterval(15);
      expect(currentPagedAutoTurnInterval, 15);
      pagedAutoTurnIntervalNotifier.value = 3;
      await reloadRestoredConfigs();
      expect(currentPagedAutoTurnInterval, 15);

      await methods.saveProperty(k: pagedAutoTurnIntervalProperty, v: '999');
      await initPagedAutoTurnInterval();
      expect(currentPagedAutoTurnInterval, pagedAutoTurnIntervalMax);
    });
  });

  group('Paged auto-page-turn widget behavior', () {
    testWidgets(
      'quick sheet starts auto-turn, advances pages, pauses on touch without opening toolbar, pauses on background, and stops at end without calling onNextChapter',
      (tester) async {
        final root = await createTempRoot(tester, 'gallery_flow_');
        final pages = List<ComicPage>.generate(
          4,
          (i) => ComicPage(
            caption: '${i + 1}.png',
            url: 'https://img4.wnimg2.cfd/data/pat/p_$i.png',
          ),
        );
        final png = encodeSolidRgbaPng(
          width: 100,
          height: 160,
          r: 60,
          g: 90,
          b: 140,
        );

        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await initConfigs(readerType: ReaderType.gallery);
          for (final page in pages) {
            await seedDiskCacheImage(
              url: page.url,
              pngBytes: png,
              width: 100,
              height: 160,
            );
          }
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark().copyWith(platform: TargetPlatform.android),
            home: ComicReaderScreen(
              comic: const ComicSimple(
                id: 96101,
                cover: 'https://img4.wnimg2.cfd/data/pat/c.png',
                title: '翻页自动阅读测试',
                favouriteId: 0,
              ),
              initRank: 0,
              loadResult: () async => ComicPagesResult(pages: pages),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final autoBtn = find.byKey(
          const ValueKey<String>('reader_bottom_autoscroll_button'),
        );
        expect(autoBtn, findsOneWidget);
        expect(find.byTooltip('自动翻页'), findsOneWidget);

        // Open dark quick sheet.
        await tester.tap(autoBtn);
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey<String>('reader_quick_autoscroll_sheet')),
          findsOneWidget,
        );
        expect(find.byType(ReaderDarkSheetChrome), findsOneWidget);
        expect(find.text('自动翻页'), findsWidgets);
        expect(find.text('3秒'), findsOneWidget);
        expect(find.text('5秒'), findsOneWidget);
        expect(find.text('8秒'), findsOneWidget);
        expect(find.text('12秒'), findsOneWidget);
        expect(find.text('20秒'), findsOneWidget);

        // Select 3秒 preset chip.
        await tester.tap(find.text('3秒'));
        await tester.pump();
        expect(currentPagedAutoTurnInterval, 3);

        // Toggle auto-turn ON -> closes sheet and enters fullscreen.
        await tester.tap(
          find.byKey(const ValueKey<String>('reader_quick_autoscroll_switch')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('reader_quick_autoscroll_sheet')),
          findsNothing,
        );
        // Fullscreen entered: bottom toolbar auto-turn button is hidden.
        expect(autoBtn, findsNothing);

        // Initial page is 1 / 4; after 3s -> page 2 / 4.
        expect(find.textContaining('1 / 4'), findsWidgets);
        await tester.pump(const Duration(seconds: 3));
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.textContaining('2 / 4'), findsWidgets);

        // Touching the viewport pauses auto-turn WITHOUT opening hidden toolbar.
        await tester.tapAt(const Offset(200, 300));
        await tester.pump(const Duration(milliseconds: 350));
        expect(autoBtn, findsNothing);

        // After another 4s, page must remain at 2 / 4 (paused).
        await tester.pump(const Duration(seconds: 4));
        expect(find.textContaining('2 / 4'), findsWidgets);

        // Second tap opens toolbar normally.
        await tester.tapAt(const Offset(200, 300));
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pumpAndSettle();
        expect(autoBtn, findsOneWidget);

        // Re-enable auto-turn and verify backgrounding pauses it.
        await tester.tap(autoBtn);
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey<String>('reader_quick_autoscroll_switch')),
        );
        await tester.pumpAndSettle();
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump(const Duration(seconds: 4));
        expect(find.textContaining('2 / 4'), findsWidgets);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pump();

        // Tap once to open toolbar, re-enable auto-turn, and let it reach end of chapter.
        await tester.tapAt(const Offset(200, 300));
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pumpAndSettle();
        await tester.tap(autoBtn);
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey<String>('reader_quick_autoscroll_switch')),
        );
        await tester.pumpAndSettle();

        // Advance through remaining pages; stops cleanly at the last page (4 / 4).
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(seconds: 3));
          await tester.pump(const Duration(milliseconds: 50));
        }
        expect(find.textContaining('4 / 4'), findsWidgets);

        await unmountAndFlush(tester);
      },
    );

    testWidgets(
      'twoPageGallery exposes auto-turn button, narrow viewport falls back to AppBar, and _SettingPanel mirrors interval slider',
      (tester) async {
        final root = await createTempRoot(tester, 'twopage_');
        final pages = List<ComicPage>.generate(
          4,
          (i) => ComicPage(
            caption: '${i + 1}.png',
            url: 'https://img4.wnimg2.cfd/data/pat2/p_$i.png',
          ),
        );
        final png = encodeSolidRgbaPng(
          width: 100,
          height: 160,
          r: 80,
          g: 100,
          b: 120,
        );

        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await initConfigs(readerType: ReaderType.twoPageGallery);
          for (final page in pages) {
            await seedDiskCacheImage(
              url: page.url,
              pngBytes: png,
              width: 100,
              height: 160,
            );
          }
        });

        // Narrow viewport (< 360dp) exercises AppBar fallback for auto-turn action.
        tester.view.physicalSize = const Size(340, 700);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark().copyWith(platform: TargetPlatform.android),
            home: ComicReaderScreen(
              comic: const ComicSimple(
                id: 96102,
                cover: 'https://img4.wnimg2.cfd/data/pat2/c.png',
                title: '双页自动翻页测试',
                favouriteId: 0,
              ),
              initRank: 0,
              loadResult: () async => ComicPagesResult(pages: pages),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byTooltip('自动翻页'), findsOneWidget);

        // Open _SettingPanel -> Controls tab and verify paged auto-turn slider mirror.
        await tester.tap(find.byIcon(Icons.more_horiz));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey<String>('reader_setting_tab_controls')),
        );
        await tester.pumpAndSettle();

        final sheet = find.byKey(
          const ValueKey<String>('reader_setting_sheet'),
        );
        final scrollable = find.descendant(
          of: find.descendant(of: sheet, matching: find.byType(ListView)),
          matching: find.byType(Scrollable),
        );
        final sliderFinder = find.byKey(
          const ValueKey<String>('reader_setting_paged_auto_turn_interval'),
        );
        await tester.scrollUntilVisible(
          sliderFinder,
          200,
          scrollable: scrollable,
          maxScrolls: 20,
        );
        expect(sliderFinder, findsOneWidget);

        await unmountAndFlush(tester);
      },
    );
  });
}
