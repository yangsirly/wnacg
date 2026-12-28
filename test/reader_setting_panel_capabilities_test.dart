import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/downloads.dart' as downloads_backend;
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
import 'package:wnacg/screens/comic_reader_screen.dart';
import 'package:wnacg/screens/components/images.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final tempDirs = <Directory>[];
  HttpOverrides? previousHttpOverrides;

  Future<Directory> createTempRoot(WidgetTester tester, String suffix) async {
    final dir = await tester.runAsync(
      () => Directory.systemTemp.createTemp('wnacg_panel_caps_$suffix'),
    );
    if (dir == null) {
      fail('Failed to create temp directory.');
    }
    tempDirs.add(dir);
    return dir;
  }

  Future<void> initReaderConfigs({
    required ReaderType readerType,
    required ReaderDirection direction,
    WebToonScrollMode scrollMode = WebToonScrollMode.image,
  }) async {
    await methods.saveProperty(k: 'readerDirection', v: direction.toString());
    await methods.saveProperty(
      k: readerTypePropertyKey(direction),
      v: readerType.toString(),
    );
    await methods.saveProperty(k: 'readerType', v: readerType.toString());
    await methods.saveProperty(
      k: 'webtoonScrollMode',
      v: scrollMode.toString(),
    );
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

  Future<void> openSettingsSheet(
    WidgetTester tester, {
    required TargetPlatform platform,
    required ComicSimple comic,
    required List<ComicPage> pages,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark().copyWith(platform: platform),
        home: ComicReaderScreen(
          comic: comic,
          initRank: 0,
          loadResult: () async => ComicPagesResult(pages: pages),
        ),
      ),
    );
    await _pumpUntil(
      tester,
      () => find.byIcon(Icons.more_horiz).evaluate().isNotEmpty,
    );
    await tester.tap(find.byIcon(Icons.more_horiz));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await _pumpUntil(
      tester,
      () => find
          .byKey(const ValueKey<String>('reader_setting_sheet'))
          .evaluate()
          .isNotEmpty,
    );
  }

  Finder sheetScrollableFinder() {
    final sheet = find.byKey(const ValueKey<String>('reader_setting_sheet'));
    return find.descendant(
      of: find.descendant(of: sheet, matching: find.byType(ListView)),
      matching: find.byType(Scrollable),
    );
  }

  Future<void> scrollSheetToTop(WidgetTester tester) async {
    final scrollable = tester.widget<Scrollable>(sheetScrollableFinder());
    final controller = scrollable.controller;
    if (controller != null && controller.hasClients) {
      controller.jumpTo(0);
      await tester.pump();
    }
  }

  Future<void> selectSettingsTab(WidgetTester tester, String tabKey) async {
    await tester.tap(find.byKey(ValueKey<String>(tabKey)));
    await tester.pump();
  }

  Future<bool> _tabContains(WidgetTester tester, Finder target) async {
    final sheet = find.byKey(const ValueKey<String>('reader_setting_sheet'));
    final scopedTarget = find.descendant(of: sheet, matching: target);
    await scrollSheetToTop(tester);
    if (scopedTarget.evaluate().isNotEmpty) {
      return true;
    }
    final scrollable = sheetScrollableFinder();
    final controller = tester.widget<Scrollable>(scrollable).controller;
    if (controller != null && controller.hasClients) {
      final maxExtent = controller.position.maxScrollExtent;
      for (double offset = 280; offset <= maxExtent + 280; offset += 280) {
        final targetOffset = offset > maxExtent ? maxExtent : offset;
        controller.jumpTo(targetOffset);
        await tester.pump();
        if (scopedTarget.evaluate().isNotEmpty) {
          return true;
        }
        if (targetOffset >= maxExtent) break;
      }
      return false;
    }
    for (var i = 0; i < 12; i++) {
      await tester.drag(scrollable, const Offset(0, -320));
      await tester.pump();
      if (scopedTarget.evaluate().isNotEmpty) {
        return true;
      }
    }
    return false;
  }

  Future<bool> sheetContains(WidgetTester tester, Finder target) async {
    for (final tabKey in const <String>[
      'reader_setting_tab_layout',
      'reader_setting_tab_display',
      'reader_setting_tab_controls',
    ]) {
      await selectSettingsTab(tester, tabKey);
      if (await _tabContains(tester, target)) {
        return true;
      }
    }
    return false;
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
      try {
        if (dir.existsSync()) {
          await dir.delete(recursive: true);
        }
      } catch (_) {}
    }
    tempDirs.clear();
  });

  group('ReaderSettingCapabilities matrix', () {
    test(
      'resolves expected flags across all modes, directions, scroll modes, and platforms',
      () {
        for (final type in ReaderType.values) {
          for (final direction in ReaderDirection.values) {
            for (final scrollMode in WebToonScrollMode.values) {
              for (final platform in <TargetPlatform>[
                TargetPlatform.android,
                TargetPlatform.iOS,
                TargetPlatform.windows,
                TargetPlatform.macOS,
                TargetPlatform.linux,
              ]) {
                final caps = ReaderSettingCapabilities.resolve(
                  readerType: type,
                  readerDirection: direction,
                  webToonScrollMode: scrollMode,
                  platform: platform,
                );
                final isMobile =
                    platform == TargetPlatform.android ||
                    platform == TargetPlatform.iOS;
                final isContinuous =
                    type == ReaderType.webtoon ||
                    type == ReaderType.webToonFreeZoom;
                final isFreeZoom = type == ReaderType.webToonFreeZoom;

                expect(caps.isMobilePlatform, isMobile);
                expect(
                  caps.isAndroidPlatform,
                  platform == TargetPlatform.android,
                );
                expect(
                  caps.isTwoPageMode,
                  type == ReaderType.twoPageGallery ||
                      type == ReaderType.autoTwoPageGallery,
                );
                expect(caps.showSideInsetSection, isTrue);
                expect(caps.showContinuousScrollSection, isContinuous);
                expect(
                  caps.showScrollByScreenPercentage,
                  isContinuous && scrollMode == WebToonScrollMode.screen,
                );
                expect(caps.showZoomMaxScale, type != ReaderType.webtoon);
                expect(caps.showFreeZoomControls, isFreeZoom);
                expect(caps.showZoomGestureSection, type != ReaderType.webtoon);
                expect(caps.showReaderTrim, isTrue);
                expect(
                  caps.showWidePageControls,
                  type == ReaderType.gallery ||
                      type == ReaderType.twoPageGallery ||
                      type == ReaderType.autoTwoPageGallery,
                );
                expect(
                  caps.showPagedScaleControls,
                  type == ReaderType.gallery ||
                      type == ReaderType.twoPageGallery ||
                      type == ReaderType.autoTwoPageGallery,
                );
                expect(caps.showDesktopWheelSection, !isMobile);
                expect(
                  caps.showDesktopWheelModeAndStep,
                  !isMobile && isContinuous,
                );
                expect(caps.showDesktopWheelPageControls, !isMobile);
              }
            }
          }
        }
      },
    );
  });

  group('_SettingPanel capability gating', () {
    const comic = ComicSimple(
      id: 99101,
      cover: '',
      title: '能力门控测试漫画',
      favouriteId: 0,
    );
    const pages = <ComicPage>[
      ComicPage(
        caption: '1.png',
        url: 'https://img4.wnimg2.cfd/data/caps/1.png',
      ),
      ComicPage(
        caption: '2.png',
        url: 'https://img4.wnimg2.cfd/data/caps/2.png',
      ),
    ];

    testWidgets(
      'gallery and twoPageGallery show 画面留白, 放大倍数, and desktop page-wheel controls while hiding continuous-scroll, extra zoom, and trim controls',
      (tester) async {
        for (final type in <ReaderType>[
          ReaderType.gallery,
          ReaderType.twoPageGallery,
        ]) {
          for (final platform in <TargetPlatform>[
            TargetPlatform.android,
            TargetPlatform.windows,
          ]) {
            final root = await createTempRoot(
              tester,
              '${type.name}_${platform.name}_',
            );
            await tester.runAsync(() async {
              await initStorage(root: root.path);
              await initReaderConfigs(
                readerType: type,
                direction: ReaderDirection.rightToLeft,
              );
              for (final page in pages) {
                await _seedDiskCacheImage(url: page.url);
              }
            });

            await openSettingsSheet(
              tester,
              platform: platform,
              comic: comic,
              pages: pages,
            );

            // Top scoped card preserved inside 排版 tab.
            expect(
              find.byKey(const ValueKey<String>('reader_setting_scoped_card')),
              findsOneWidget,
            );
            expect(
              find.byKey(const ValueKey<String>('reader_setting_scope_toggle')),
              findsOneWidget,
            );

            // Margin section unlocked in gallery & twoPageGallery.
            expect(await sheetContains(tester, find.text('画面留白')), isTrue);
            expect(await sheetContains(tester, find.text('两侧留白方式')), isTrue);
            expect(await sheetContains(tester, find.text('竖屏留白')), isTrue);
            expect(await sheetContains(tester, find.text('横屏留白')), isTrue);

            // Zoom section shows only 放大倍数.
            expect(await sheetContains(tester, find.text('缩放与手势')), isTrue);
            expect(await sheetContains(tester, find.text('放大倍数')), isTrue);
            expect(await sheetContains(tester, find.text('缩小倍数')), isFalse);
            expect(await sheetContains(tester, find.text('双击缩放倍数')), isFalse);
            expect(await sheetContains(tester, find.text('锁定拖动边界')), isFalse);
            expect(await sheetContains(tester, find.text('手势速度倍率')), isFalse);

            // Continuous-scroll section and webtoon trim are hidden; paged trim & scale controls are shown.
            expect(await sheetContains(tester, find.text('长图与缩放')), isFalse);
            expect(
              await sheetContains(tester, find.text('WebToon 滚动方式')),
              isFalse,
            );
            expect(await sheetContains(tester, find.text('连续滚动方式')), isFalse);
            expect(await sheetContains(tester, find.text('按距离翻页长度')), isFalse);
            expect(
              await sheetContains(tester, find.byType(ReaderTrimSetting)),
              isFalse,
            );
            expect(
              await sheetContains(tester, find.byType(ReaderPagedTrimSetting)),
              isTrue,
            );
            expect(await sheetContains(tester, find.text('翻页缩放方式')), isTrue);
            expect(await sheetContains(tester, find.text('缩放起始位置')), isTrue);

            // Desktop wheel controls: page controls only on desktop, none on mobile.
            final isDesktop = platform == TargetPlatform.windows;
            expect(await sheetContains(tester, find.text('桌面滚轮')), isDesktop);
            expect(
              await sheetContains(tester, find.text('滚轮翻一页所需次数')),
              isDesktop,
            );
            expect(
              await sheetContains(tester, find.text('取消滚轮翻页动画')),
              isDesktop,
            );
            expect(await sheetContains(tester, find.text('滚轮翻页方式')), isFalse);
            expect(await sheetContains(tester, find.text('滚轮每次滚动距离')), isFalse);

            await unmountAndFlush(tester);
            await tester.runAsync(closeStorage);
          }
        }
      },
    );

    testWidgets(
      'webtoon hides all zoom controls, gates 按距离翻页长度 on screen mode, gates ReaderTrimSetting on vertical direction, and uses plain Chinese scroll labels',
      (tester) async {
        // 1. Vertical webtoon + image mode on desktop.
        final root1 = await createTempRoot(tester, 'webtoon_v_img_');
        await tester.runAsync(() async {
          await initStorage(root: root1.path);
          await initReaderConfigs(
            readerType: ReaderType.webtoon,
            direction: ReaderDirection.topToBottom,
            scrollMode: WebToonScrollMode.image,
          );
          for (final page in pages) {
            await _seedDiskCacheImage(url: page.url);
          }
        });

        await openSettingsSheet(
          tester,
          platform: TargetPlatform.windows,
          comic: comic,
          pages: pages,
        );

        expect(
          await sheetContains(tester, find.byType(ReaderTrimSetting)),
          isTrue,
        );
        expect(await sheetContains(tester, find.text('画面留白')), isTrue);
        expect(await sheetContains(tester, find.text('连续滚动方式')), isTrue);
        expect(await sheetContains(tester, find.text('WebToon 滚动方式')), isFalse);
        expect(await sheetContains(tester, find.text('按距离翻页长度')), isFalse);
        expect(await sheetContains(tester, find.text('缩放与手势')), isFalse);
        expect(await sheetContains(tester, find.text('缩小倍数')), isFalse);
        expect(await sheetContains(tester, find.text('放大倍数')), isFalse);
        expect(await sheetContains(tester, find.text('双击缩放倍数')), isFalse);
        expect(await sheetContains(tester, find.text('锁定拖动边界')), isFalse);
        expect(await sheetContains(tester, find.text('手势速度倍率')), isFalse);

        // All 4 desktop wheel controls are visible in continuous scroll on desktop.
        expect(await sheetContains(tester, find.text('桌面滚轮')), isTrue);
        expect(await sheetContains(tester, find.text('滚轮翻页方式')), isTrue);
        expect(await sheetContains(tester, find.text('滚轮翻一页所需次数')), isTrue);
        expect(await sheetContains(tester, find.text('滚轮每次滚动距离')), isTrue);
        expect(await sheetContains(tester, find.text('取消滚轮翻页动画')), isTrue);

        // Tap 按屏幕 inline option under 连续滚动方式 (no modal dialog) and verify live update.
        expect(await sheetContains(tester, find.text('连续滚动方式')), isTrue);
        expect(find.byType(SimpleDialog), findsNothing);
        expect(find.byType(AlertDialog), findsNothing);
        await tester.tap(find.text('按屏幕'));
        await _pumpUntil(
          tester,
          () => currentWebToonScrollMode == WebToonScrollMode.screen,
        );
        await tester.pump(const Duration(milliseconds: 300));
        expect(currentWebToonScrollMode, WebToonScrollMode.screen);
        expect(await sheetContains(tester, find.text('按距离翻页长度')), isTrue);

        await unmountAndFlush(tester);
        await tester.runAsync(closeStorage);

        // 2. Horizontal webtoon on mobile shows ReaderTrimSetting and hides desktop wheel.
        final root2 = await createTempRoot(tester, 'webtoon_h_mobile_');
        await tester.runAsync(() async {
          await initStorage(root: root2.path);
          await initReaderConfigs(
            readerType: ReaderType.webtoon,
            direction: ReaderDirection.leftToRight,
            scrollMode: WebToonScrollMode.screen,
          );
          for (final page in pages) {
            await _seedDiskCacheImage(url: page.url);
          }
        });

        await openSettingsSheet(
          tester,
          platform: TargetPlatform.android,
          comic: comic,
          pages: pages,
        );

        expect(
          await sheetContains(tester, find.byType(ReaderTrimSetting)),
          isTrue,
        );
        expect(
          await sheetContains(tester, find.byType(ReaderPagedTrimSetting)),
          isFalse,
        );
        expect(await sheetContains(tester, find.text('按距离翻页长度')), isTrue);
        expect(await sheetContains(tester, find.text('缩放与手势')), isFalse);
        expect(await sheetContains(tester, find.text('桌面滚轮')), isFalse);

        await unmountAndFlush(tester);
      },
    );

    testWidgets(
      'webToonFreeZoom shows all 5 zoom/pan controls and gates ReaderTrimSetting on topToBottom',
      (tester) async {
        for (final direction in <ReaderDirection>[
          ReaderDirection.topToBottom,
          ReaderDirection.leftToRight,
        ]) {
          final root = await createTempRoot(
            tester,
            'freezoom_${direction.name}_',
          );
          await tester.runAsync(() async {
            await initStorage(root: root.path);
            await initReaderConfigs(
              readerType: ReaderType.webToonFreeZoom,
              direction: direction,
              scrollMode: WebToonScrollMode.image,
            );
            for (final page in pages) {
              await _seedDiskCacheImage(url: page.url);
            }
          });

          await openSettingsSheet(
            tester,
            platform: TargetPlatform.android,
            comic: comic,
            pages: pages,
          );

          expect(
            await sheetContains(tester, find.byType(ReaderTrimSetting)),
            isTrue,
          );
          expect(
            await sheetContains(tester, find.byType(ReaderPagedTrimSetting)),
            isFalse,
          );
          expect(await sheetContains(tester, find.text('画面留白')), isTrue);
          expect(await sheetContains(tester, find.text('连续滚动方式')), isTrue);
          expect(await sheetContains(tester, find.text('按距离翻页长度')), isFalse);
          expect(await sheetContains(tester, find.text('缩放与手势')), isTrue);
          expect(await sheetContains(tester, find.text('缩小倍数')), isTrue);
          expect(await sheetContains(tester, find.text('放大倍数')), isTrue);
          expect(await sheetContains(tester, find.text('双击缩放倍数')), isTrue);
          expect(await sheetContains(tester, find.text('锁定拖动边界')), isTrue);
          expect(await sheetContains(tester, find.text('手势速度倍率')), isTrue);

          await unmountAndFlush(tester);
          await tester.runAsync(closeStorage);
        }
      },
    );

    testWidgets(
      'switching activeDirection and activeType inside the open sheet updates visible sections immediately without closing the sheet',
      (tester) async {
        final root = await createTempRoot(tester, 'live_switch_');
        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await initReaderConfigs(
            readerType: ReaderType.webtoon,
            direction: ReaderDirection.topToBottom,
            scrollMode: WebToonScrollMode.image,
          );
          for (final page in pages) {
            await _seedDiskCacheImage(url: page.url);
          }
        });

        await openSettingsSheet(
          tester,
          platform: TargetPlatform.windows,
          comic: comic,
          pages: pages,
        );

        // Start in topToBottom + webtoon: trim visible, zoom hidden.
        expect(
          await sheetContains(tester, find.byType(ReaderTrimSetting)),
          isTrue,
        );
        expect(await sheetContains(tester, find.text('缩放与手势')), isFalse);

        // Switch mode to 连续滚动（自由缩放） inline while sheet remains open.
        await selectSettingsTab(tester, 'reader_setting_tab_layout');
        await scrollSheetToTop(tester);
        await tester.tap(
          find.descendant(
            of: find.byType(ChoiceChip),
            matching: find.text('连续滚动（自由缩放）'),
          ),
        );
        await _pumpUntil(
          tester,
          () => currentReaderType == ReaderType.webToonFreeZoom,
        );
        await tester.pump(const Duration(milliseconds: 300));

        expect(
          find.byKey(const ValueKey<String>('reader_setting_sheet')),
          findsOneWidget,
        );
        expect(await sheetContains(tester, find.text('缩放与手势')), isTrue);
        expect(await sheetContains(tester, find.text('缩小倍数')), isTrue);
        expect(await sheetContains(tester, find.text('放大倍数')), isTrue);
        expect(await sheetContains(tester, find.text('手势速度倍率')), isTrue);

        // Switch direction to 从左到右 inline (restores gallery): trim & continuous-scroll hide immediately.
        await selectSettingsTab(tester, 'reader_setting_tab_layout');
        await scrollSheetToTop(tester);
        await tester.tap(
          find.descendant(
            of: find.byType(SegmentedButton<ReaderDirection>),
            matching: find.text('从左到右'),
          ),
        );
        await _pumpUntil(
          tester,
          () => currentReaderDirection == ReaderDirection.leftToRight,
        );
        await tester.pump(const Duration(milliseconds: 300));

        expect(
          find.byKey(const ValueKey<String>('reader_setting_sheet')),
          findsOneWidget,
        );
        expect(
          await sheetContains(tester, find.byType(ReaderTrimSetting)),
          isFalse,
        );
        expect(
          await sheetContains(tester, find.byType(ReaderPagedTrimSetting)),
          isTrue,
        );
        expect(await sheetContains(tester, find.text('连续滚动方式')), isFalse);
        expect(await sheetContains(tester, find.text('画面留白')), isTrue);
        expect(await sheetContains(tester, find.text('放大倍数')), isTrue);
        expect(await sheetContains(tester, find.text('缩小倍数')), isFalse);
        expect(await sheetContains(tester, find.text('滚轮翻页方式')), isFalse);
        expect(await sheetContains(tester, find.text('滚轮翻一页所需次数')), isTrue);
        expect(await sheetContains(tester, find.text('取消滚轮翻页动画')), isTrue);

        await unmountAndFlush(tester);
      },
    );
  });
}

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() predicate, {
  int maxPumps = 80,
}) async {
  for (var i = 0; i < maxPumps; i++) {
    if (predicate()) return;
    await tester.pump(const Duration(milliseconds: 25));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
  }
}

Future<void> _seedDiskCacheImage({required String url}) async {
  final uri = Uri.parse(url);
  final canonical = 'https://${uri.host.toLowerCase()}${uri.path}';
  final cacheKey = sha256.convert(utf8.encode(canonical)).toString();
  final cacheDir = Directory(
    p.normalize(p.join(dataDir.path, cache.imageCacheDirName)),
  );
  if (!await cacheDir.exists()) {
    await cacheDir.create(recursive: true);
  }
  final fileName = '$cacheKey.png';
  final dataFile = File(p.join(cacheDir.path, fileName));
  await dataFile.writeAsBytes(_tinyPngBytes, flush: true);
  final stat = await dataFile.stat();
  final nowMs = DateTime.now().millisecondsSinceEpoch;
  final metaFile = File(p.join(cacheDir.path, '$cacheKey.meta.json'));
  await metaFile.writeAsString(
    jsonEncode(<String, Object>{
      'file': fileName,
      'width': 1,
      'height': 1,
      'size': _tinyPngBytes.length,
      'updatedAt': nowMs,
      'accessedAt': nowMs,
      'fileMtime': stat.modified.millisecondsSinceEpoch,
    }),
    flush: true,
  );
}

final Uint8List _tinyPngBytes = Uint8List.fromList(const <int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, // PNG signature
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52, // IHDR
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x02, 0x00, 0x00, 0x00, 0x90, 0x77, 0x53,
  0xDE, 0x00, 0x00, 0x00, 0x0C, 0x49, 0x44, 0x41, // IDAT
  0x54, 0x08, 0xD7, 0x63, 0xF8, 0xCF, 0xC0, 0x00,
  0x00, 0x03, 0x01, 0x01, 0x00, 0x18, 0xDD, 0x8D,
  0xB4, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, // IEND
  0x44, 0xAE, 0x42, 0x60, 0x82,
]);

class _BlockAllHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw const SocketException('Network disabled in test');
  }
}
