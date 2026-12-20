import 'dart:async';
import 'dart:convert' show ascii, jsonEncode, utf8;
import 'dart:io' hide BytesBuilder;
import 'dart:math' as math;
import 'dart:typed_data' show BytesBuilder, Uint8List;

import 'package:another_xlider/another_xlider.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:photo_view/photo_view.dart';
import 'package:wnacg/backend/cache.dart' as cache;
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
import 'package:wnacg/configs/pager_column_number.dart';
import 'package:wnacg/configs/pager_controller_mode.dart';
import 'package:wnacg/configs/pager_view_mode.dart';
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
import 'package:wnacg/screens/comic_reader_screen.dart';
import 'package:wnacg/screens/components/images.dart';
import 'package:wnacg/screens/components/reader_wheel.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final tempDirs = <Directory>[];
  HttpOverrides? previousHttpOverrides;

  Future<Directory> createTempRoot(WidgetTester tester, String suffix) async {
    final dir = await tester.runAsync(
      () => Directory.systemTemp.createTemp('wnacg_followup3_$suffix'),
    );
    if (dir == null) {
      fail('Failed to create temp directory.');
    }
    tempDirs.add(dir);
    return dir;
  }

  Future<void> initReaderConfigs({
    ReaderType readerType = ReaderType.gallery,
    bool disableReaderAnime = false,
  }) async {
    await methods.saveProperty(k: 'readerType', v: readerType.toString());
    await methods.saveProperty(
      k: 'reader_controller_type',
      v: ReaderControllerType.threeArea.toString(),
    );
    await methods.saveProperty(
      k: 'pager_view_mode',
      v: PagerViewMode.titleAndCover.toString(),
    );
    await methods.saveProperty(k: 'pager_column_number', v: '3');
    await methods.saveProperty(
      k: 'pager_controller_mode',
      v: PagerControllerMode.stream.toString(),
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
    await initTwoPageDirection();
    await initReaderTwoPageDirection();
    await initVolumeController();
    await initNoReaderAnime();
    await setNoReaderAnime(disableReaderAnime);
    await initContentConvert();
    await initPagerViewMode();
    await initPagerColumnCount();
    await initPagerControllerMode();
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

  group('Item 6: Reader animation & system disableAnimations', () {
    testWidgets(
      'noAnimation respects system accessibility disableAnimations even when noReaderAnime is false',
      (tester) async {
        final root = await createTempRoot(tester, 'no_anime_flag_');
        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await initReaderConfigs(disableReaderAnime: false);
        });
        addTearDown(
          tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
        );

        tester.platformDispatcher.accessibilityFeaturesTestValue =
            const FakeAccessibilityFeatures(disableAnimations: false);
        expect(noAnimation(), isFalse);

        tester.platformDispatcher.accessibilityFeaturesTestValue =
            const FakeAccessibilityFeatures(disableAnimations: true);
        expect(noAnimation(), isTrue);

        tester.platformDispatcher.accessibilityFeaturesTestValue =
            const FakeAccessibilityFeatures(disableAnimations: false);
        expect(noAnimation(), isFalse);

        await tester.runAsync(() => setNoReaderAnime(true));
        expect(noAnimation(), isTrue);
      },
    );

    testWidgets(
      'ComicReaderScreen Gallery page turn animates normally when enabled and jumps with zero intermediate frames when system disableAnimations is enabled',
      (tester) async {
        Future<List<double>> recordGalleryTurnTrajectory({
          required bool systemDisableAnimations,
          required String suffix,
        }) async {
          final root = await createTempRoot(tester, suffix);
          final pages = List<ComicPage>.generate(
            3,
            (i) => ComicPage(
              caption: '${i + 1}.png',
              url: 'https://img4.wnimg2.cfd/data/followup3/${suffix}_$i.png',
            ),
          );
          await tester.runAsync(() async {
            await initStorage(root: root.path);
            await initReaderConfigs(
              readerType: ReaderType.gallery,
              disableReaderAnime: false,
            );
            for (var i = 0; i < pages.length; i++) {
              final png = _createTestPng(width: 4, height: 6, seed: 50 + i);
              await _seedDiskCacheImage(
                url: pages[i].url,
                pngBytes: png,
                width: 4,
                height: 6,
              );
            }
          });

          tester.platformDispatcher.accessibilityFeaturesTestValue =
              FakeAccessibilityFeatures(
                disableAnimations: systemDisableAnimations,
              );

          try {
            await tester.pumpWidget(
              MaterialApp(
                home: ComicReaderScreen(
                  comic: const ComicSimple(
                    id: 71001,
                    cover: 'https://img4.wnimg2.cfd/data/followup3/c_g.png',
                    title: 'Gallery System Reduce Motion',
                    favouriteId: 0,
                  ),
                  initRank: 0,
                  loadResult: () async => ComicPagesResult(pages: pages),
                ),
              ),
            );

            await _pumpUntil(
              tester,
              () =>
                  find.byType(FlutterSlider).evaluate().isNotEmpty &&
                  find.byType(PageView).evaluate().isNotEmpty &&
                  find.byType(PhotoView).evaluate().isNotEmpty,
            );

            final pageView = tester.widget<PageView>(find.byType(PageView));
            final controller = pageView.controller!;
            expect(controller.page, equals(0.0));

            final samples = <double>[];
            await tester.tapAt(const Offset(400, 470));
            for (var i = 0; i < 50; i++) {
              await tester.pump(const Duration(milliseconds: 20));
              final currentPage = controller.page;
              if (currentPage != null) {
                samples.add(currentPage);
                if (currentPage >= 1.0) {
                  break;
                }
              }
            }
            expect(controller.page, equals(1.0));
            expect(
              tester
                  .widget<FlutterSlider>(find.byType(FlutterSlider))
                  .values
                  .first,
              equals(1.0),
            );
            expect(tester.takeException(), isNull);
            return samples;
          } finally {
            await unmountAndFlush(tester);
            await tester.runAsync(() => closeStorage());
          }
        }

        addTearDown(
          tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
        );

        final animatedSamples = await recordGalleryTurnTrajectory(
          systemDisableAnimations: false,
          suffix: 'gallery_anim_on_',
        );
        final animatedIntermediate = animatedSamples
            .where((p) => p > 0.001 && p < 0.999)
            .toList();
        expect(
          animatedIntermediate,
          isNotEmpty,
          reason: 'Normal mode should animate across intermediate page offsets',
        );

        final reducedSamples = await recordGalleryTurnTrajectory(
          systemDisableAnimations: true,
          suffix: 'gallery_anim_off_',
        );
        final reducedIntermediate = reducedSamples
            .where((p) => p > 0.001 && p < 0.999)
            .toList();
        expect(
          reducedIntermediate,
          isEmpty,
          reason:
              'System disableAnimations should jump directly to page 1 with zero intermediate animation frames',
        );
      },
    );
  });

  group('Item 6: ReaderWheel frame-accurate first step & reduce motion', () {
    testWidgets(
      'distance mode uses real elapsed frame delta at 120 Hz and 144 Hz without 1/60 first-frame jump',
      (tester) async {
        addTearDown(
          tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
        );
        tester.platformDispatcher.accessibilityFeaturesTestValue =
            const FakeAccessibilityFeatures(disableAnimations: false);

        Future<void> verifyRefreshRate(int hz) async {
          var offset = 0.0;
          final jumps = <double>[];
          final wheel = ReaderWheel(
            turnPage: (_) async {},
            readOffset: () => offset,
            jumpOffset: (next) {
              offset = next;
              jumps.add(next);
            },
            viewport: () => 1000.0,
            limits: () => const ReaderWheelRange(0.0, 5000.0),
            pageMode: () => false,
            eventsPerPage: () => 1,
            stepFraction: () => 0.5, // step = 500.0
            noAnimation: () => false,
          );
          addTearDown(wheel.dispose);

          final frameUs = (1e6 / hz).round();
          final frameDuration = Duration(microseconds: frameUs);
          final dt = frameUs / 1e6;
          final expectedK = 1 - math.exp(-dt / 0.10);
          final fixed60K = 1 - math.exp(-(1 / 60) / 0.10);

          wheel.onScroll(
            const PointerScrollEvent(
              kind: PointerDeviceKind.mouse,
              scrollDelta: Offset(0, 120),
            ),
          );

          // Frame 0: coalesce callback accepts scroll and records timestamp T0.
          await tester.pump();
          expect(jumps, isEmpty);

          // Zero-delta frame must not invent a 1/60 jump.
          await tester.pump(Duration.zero);
          expect(jumps, isEmpty);

          // Frame 1 at T0 + 1/hz: first animation step uses real dt.
          await tester.pump(frameDuration);
          expect(jumps.length, equals(1));
          final firstStepFraction = jumps[0] / 500.0;
          expect(firstStepFraction, closeTo(expectedK, 0.002));
          if (hz > 60) {
            expect(firstStepFraction, lessThan(fixed60K * 0.75));
          }

          // Frame 2 at T0 + 2/hz: matches the exact same decay factor as Frame 1.
          final remainingBeforeFrame2 = 500.0 - jumps[0];
          await tester.pump(frameDuration);
          expect(jumps.length, equals(2));
          final secondStepFraction =
              (jumps[1] - jumps[0]) / remainingBeforeFrame2;
          expect(secondStepFraction, closeTo(expectedK, 0.002));
          expect(
            (firstStepFraction - secondStepFraction).abs(),
            lessThan(0.002),
          );

          // Converges cleanly to the exact target.
          await tester.pumpAndSettle();
          expect(offset, equals(500.0));
        }

        await verifyRefreshRate(60);
        await verifyRefreshRate(120);
        await verifyRefreshRate(144);
      },
    );

    testWidgets(
      'ReaderWheel distance mode jumps immediately and clamps when system disableAnimations is enabled',
      (tester) async {
        addTearDown(
          tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
        );
        tester.platformDispatcher.accessibilityFeaturesTestValue =
            const FakeAccessibilityFeatures(disableAnimations: true);

        var offset = 800.0;
        final jumps = <double>[];
        final wheel = ReaderWheel(
          turnPage: (_) async {},
          readOffset: () => offset,
          jumpOffset: (next) {
            offset = next;
            jumps.add(next);
          },
          viewport: () => 1000.0,
          limits: () => const ReaderWheelRange(0.0, 1000.0),
          pageMode: () => false,
          eventsPerPage: () => 1,
          stepFraction: () => 0.5, // +500 clamped to 1000
          noAnimation: () => false,
        );
        addTearDown(wheel.dispose);

        wheel.onScroll(
          const PointerScrollEvent(
            kind: PointerDeviceKind.mouse,
            scrollDelta: Offset(0, 120),
          ),
        );

        await tester.pump();
        expect(jumps, equals(<double>[1000.0]));
        expect(offset, equals(1000.0));

        // No further follow-up animation frames are scheduled.
        await tester.pump(const Duration(milliseconds: 16));
        expect(jumps.length, equals(1));
      },
    );

    testWidgets(
      'ReaderWheel snaps to target on next frame if system disableAnimations toggles on mid-animation',
      (tester) async {
        addTearDown(
          tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
        );
        tester.platformDispatcher.accessibilityFeaturesTestValue =
            const FakeAccessibilityFeatures(disableAnimations: false);

        var offset = 0.0;
        final jumps = <double>[];
        final wheel = ReaderWheel(
          turnPage: (_) async {},
          readOffset: () => offset,
          jumpOffset: (next) {
            offset = next;
            jumps.add(next);
          },
          viewport: () => 1000.0,
          limits: () => const ReaderWheelRange(0.0, 2000.0),
          pageMode: () => false,
          eventsPerPage: () => 1,
          stepFraction: () => 0.5,
          noAnimation: () => false,
        );
        addTearDown(wheel.dispose);

        wheel.onScroll(
          const PointerScrollEvent(
            kind: PointerDeviceKind.mouse,
            scrollDelta: Offset(0, 120),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(microseconds: 8333));
        expect(offset, greaterThan(0.0));
        expect(offset, lessThan(500.0));

        // Enable system disableAnimations mid-flight -> next frame snaps directly to 500.
        tester.platformDispatcher.accessibilityFeaturesTestValue =
            const FakeAccessibilityFeatures(disableAnimations: true);
        await tester.pump(const Duration(microseconds: 8333));
        expect(offset, equals(500.0));
        final countAtSnap = jumps.length;

        await tester.pump(const Duration(milliseconds: 16));
        expect(jumps.length, equals(countAtSnap));
      },
    );
  });

  group('Item 7: Memory path cache linkage & zero main-thread sync disk IO', () {
    testWidgets(
      'ComicImage remount hits memory cache on frame 0 with zero sync disk IO and no loading flash',
      (tester) async {
        final root = await createTempRoot(tester, 'zero_sync_io_');
        const url = 'https://img4.wnimg2.cfd/data/followup3/zero_sync_1.png';
        late String cacheDirPath;

        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await initReaderConfigs();
          final png = _createTestPng(width: 6, height: 8, seed: 7);
          await _seedDiskCacheImage(url: url, pngBytes: png, width: 6, height: 8);
          cacheDirPath = p.normalize(
            p.join(dataDir.path, cache.imageCacheDirName),
          );
        });

        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: ComicImage(url: url, width: 200, height: 300, upscale: true),
            ),
          ),
        );
        await _pumpUntil(tester, () => find.byType(Image).evaluate().isNotEmpty);
        expect(debugHasResolvedImageInMemoryCache(url), isTrue);

        // Unmount and remount inside IOOverrides that tracks synchronous disk IO.
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();

        var syncDiskIoCount = 0;
        final parentZone = Zone.current;
        try {
          await IOOverrides.runZoned(
            () async {
              await tester.pumpWidget(
                const MaterialApp(
                  home: Scaffold(
                    body: ComicImage(
                      url: url,
                      width: 200,
                      height: 300,
                      upscale: true,
                    ),
                  ),
                ),
              );
            },
            createFile: (String path) {
              final normalized = p.normalize(path);
              final inner = parentZone.run(() => File(path));
              if (p.isWithin(cacheDirPath, normalized)) {
                return _SyncIoCountingFile(
                  inner,
                  onSyncIo: () => syncDiskIoCount++,
                );
              }
              return inner;
            },
          );

          // Frame 0 renders Image immediately without downloading icon or sync stat/existsSync.
          expect(syncDiskIoCount, equals(0));
          expect(find.byType(Image), findsOneWidget);
          expect(find.byIcon(Icons.downloading), findsNothing);
          expect(tester.takeException(), isNull);
        } finally {
          await unmountAndFlush(tester);
        }
      },
    );

    testWidgets(
      'methods.cleanAllCache and methods.autoClean immediately invalidate resolved image memory cache',
      (tester) async {
        final root = await createTempRoot(tester, 'clean_linkage_');
        const url1 = 'https://img4.wnimg2.cfd/data/followup3/clean_all_1.png';
        const url2 = 'https://img4.wnimg2.cfd/data/followup3/auto_clean_2.png';

        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await initReaderConfigs();
          final png = _createTestPng(width: 4, height: 6, seed: 11);
          await _seedDiskCacheImage(url: url1, pngBytes: png, width: 4, height: 6);
          await _seedDiskCacheImage(url: url2, pngBytes: png, width: 4, height: 6);
        });

        try {
          // 1. Mount url1 -> populates memory cache.
          await tester.pumpWidget(
            const MaterialApp(
              home: Scaffold(
                body: ComicImage(url: url1, width: 200, height: 300, upscale: true),
              ),
            ),
          );
          await _pumpUntil(tester, () => find.byType(Image).evaluate().isNotEmpty);
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 50)),
          );
          await tester.pump();
          expect(debugHasResolvedImageInMemoryCache(url1), isTrue);

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();

          // Call methods.cleanAllCache() directly (no manual clearResolvedImageMemoryCache).
          await tester.runAsync(() => methods.cleanAllCache());
          expect(debugHasResolvedImageInMemoryCache(url1), isFalse);

          // Remount while offline -> must not reuse stale memory path; must fall back & error.
          await tester.pumpWidget(
            const MaterialApp(
              home: Scaffold(
                body: ComicImage(url: url1, width: 200, height: 300, upscale: true),
              ),
            ),
          );
          await _pumpUntil(
            tester,
            () => find.byIcon(Icons.error_outline).evaluate().isNotEmpty,
          );
          expect(find.byIcon(Icons.error_outline), findsOneWidget);

          // 2. Mount url2 -> populates memory cache.
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
          await tester.runAsync(() async {
            final png = _createTestPng(width: 4, height: 6, seed: 12);
            await _seedDiskCacheImage(url: url2, pngBytes: png, width: 4, height: 6);
          });
          await tester.pumpWidget(
            const MaterialApp(
              home: Scaffold(
                body: ComicImage(url: url2, width: 200, height: 300, upscale: true),
              ),
            ),
          );
          await _pumpUntil(tester, () => find.byType(Image).evaluate().isNotEmpty);
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 50)),
          );
          await tester.pump();
          expect(debugHasResolvedImageInMemoryCache(url2), isTrue);

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();

          // Call methods.autoClean(time: 0) directly (no manual clearResolvedImageMemoryCache).
          await tester.runAsync(() => methods.autoClean(time: 0));
          expect(debugHasResolvedImageInMemoryCache(url2), isFalse);

          // Remount while offline -> must fall back & error.
          await tester.pumpWidget(
            const MaterialApp(
              home: Scaffold(
                body: ComicImage(url: url2, width: 200, height: 300, upscale: true),
              ),
            ),
          );
          await _pumpUntil(
            tester,
            () => find.byIcon(Icons.error_outline).evaluate().isNotEmpty,
          );
          expect(find.byIcon(Icons.error_outline), findsOneWidget);
        } finally {
          await unmountAndFlush(tester);
        }
      },
    );

    testWidgets(
      'externally deleted disk files recover smoothly online without staying stuck on error',
      (tester) async {
        final root = await createTempRoot(tester, 'external_delete_recover_');
        const url = 'https://img4.wnimg2.cfd/data/followup3/recover_1.png';
        final pngV1 = _createTestPng(width: 4, height: 6, seed: 21);
        final pngV2 = _createTestPng(width: 8, height: 10, seed: 22);
        var downloadCount = 0;
        late String dataPath;
        late String metaPath;

        cache.configureImageCacheForTest(
          httpClientFactory: () => _FakeImageHttpClient((Uri uri) async {
            downloadCount++;
            return pngV2;
          }),
        );

        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await initReaderConfigs();
          dataPath = await _seedDiskCacheImage(
            url: url,
            pngBytes: pngV1,
            width: 4,
            height: 6,
          );
          final key = _cacheKeyFor(url);
          metaPath = p.join(
            dataDir.path,
            cache.imageCacheDirName,
            '$key.meta.json',
          );
        });

        try {
          await tester.pumpWidget(
            const MaterialApp(
              home: Scaffold(
                body: ComicImage(url: url, width: 200, height: 300, upscale: true),
              ),
            ),
          );
          await _pumpUntil(tester, () => find.byType(Image).evaluate().isNotEmpty);
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 50)),
          );
          await tester.pump();
          expect(downloadCount, equals(0));
          expect(debugHasResolvedImageInMemoryCache(url), isTrue);

          // Unmount and delete disk files externally (without calling cleanAllCache).
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
          PaintingBinding.instance.imageCache.clear();
          PaintingBinding.instance.imageCache.clearLiveImages();
          await tester.runAsync(() async {
            if (await File(metaPath).exists()) {
              await File(metaPath).delete();
            }
            try {
              if (await File(dataPath).exists()) {
                await File(dataPath).delete();
              }
            } catch (_) {}
          });

          Size? reportedSize;
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: ComicImage(
                  url: url,
                  width: 200,
                  height: 300,
                  upscale: true,
                  onTrueSize: (s) => reportedSize = s,
                ),
              ),
            ),
          );

          // Async disk verification detects deletion, evicts stale entry, re-downloads v2,
          // and recovers to a valid Image without getting stuck on Icons.error_outline.
          await _pumpUntil(
            tester,
            () =>
                downloadCount == 1 &&
                reportedSize == const Size(8, 10) &&
                find.byType(Image).evaluate().isNotEmpty &&
                find.byIcon(Icons.error_outline).evaluate().isEmpty,
          );
          expect(downloadCount, equals(1));
          expect(reportedSize, equals(const Size(8, 10)));
          expect(find.byType(Image), findsOneWidget);
          expect(find.byIcon(Icons.error_outline), findsNothing);
          expect(tester.takeException(), isNull);
        } finally {
          await unmountAndFlush(tester);
        }
      },
    );

    testWidgets(
      'in-flight cacheImage completing after cleanAllCache does not repopulate stale memory cache',
      (tester) async {
        final root = await createTempRoot(tester, 'inflight_race_');
        const url = 'https://img4.wnimg2.cfd/data/followup3/inflight_1.png';
        final png = _createTestPng(width: 4, height: 6, seed: 31);
        final requestStarted = Completer<void>();
        final releaseResponse = Completer<void>();

        cache.configureImageCacheForTest(
          httpClientFactory: () => _FakeImageHttpClient((Uri uri) async {
            if (!requestStarted.isCompleted) {
              requestStarted.complete();
            }
            await releaseResponse.future;
            return png;
          }),
        );

        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await initReaderConfigs();
        });

        try {
          await tester.pumpWidget(
            const MaterialApp(
              home: Scaffold(
                body: ComicImage(url: url, width: 200, height: 300, upscale: true),
              ),
            ),
          );
          await _pumpUntil(tester, () => requestStarted.isCompleted);

          // Trigger cleanAllCache while the image fetch is still in flight.
          await tester.runAsync(() => methods.cleanAllCache());
          releaseResponse.complete();
          await _pumpUntil(
            tester,
            () => find.byType(Image).evaluate().isNotEmpty,
          );
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 50)),
          );
          await tester.pump();

          // Pre-clean in-flight response must not pollute memory cache.
          expect(debugHasResolvedImageInMemoryCache(url), isFalse);
        } finally {
          if (!releaseResponse.isCompleted) {
            releaseResponse.complete();
          }
          await unmountAndFlush(tester);
        }
      },
    );

    test(
      'ComicImageProvider validates cached disk entry asynchronously and evicts when meta is missing',
      () async {
        final root = await Directory.systemTemp.createTemp(
          'wnacg_followup3_provider_',
        );
        tempDirs.add(root);
        await initStorage(root: root.path);
        await initHost();

        const url = 'https://img4.wnimg2.cfd/data/followup3/provider_meta.png';
        final png = _createTestPng(width: 6, height: 8, seed: 41);
        await _seedDiskCacheImage(url: url, pngBytes: png, width: 6, height: 8);
        final key = _cacheKeyFor(url);
        final metaPath = p.join(
          dataDir.path,
          cache.imageCacheDirName,
          '$key.meta.json',
        );

        final provider = ComicImageProvider(url: url);
        final size1 = await _resolveProviderSize(provider);
        expect(size1, equals(const Size(6, 8)));
        expect(debugHasResolvedImageInMemoryCache(url), isTrue);

        // Evict PaintingBinding imageCache and remove .meta.json externally.
        PaintingBinding.instance.imageCache.clear();
        PaintingBinding.instance.imageCache.clearLiveImages();
        await File(metaPath).delete();

        // Next resolve must detect missing .meta.json, evict memory cache, and fail offline.
        final err = await _resolveProviderError(provider);
        expect(err, isNotNull);
        expect(debugHasResolvedImageInMemoryCache(url), isFalse);
      },
    );
  });
}

Future<Size> _resolveProviderSize(ImageProvider<Object> provider) {
  final completer = Completer<Size>();
  final stream = provider.resolve(ImageConfiguration.empty);
  late ImageStreamListener listener;
  listener = ImageStreamListener(
    (info, _) {
      final size = Size(
        info.image.width.toDouble(),
        info.image.height.toDouble(),
      );
      info.dispose();
      stream.removeListener(listener);
      if (!completer.isCompleted) {
        completer.complete(size);
      }
    },
    onError: (error, st) {
      stream.removeListener(listener);
      if (!completer.isCompleted) {
        completer.completeError(error, st);
      }
    },
  );
  stream.addListener(listener);
  return completer.future;
}

Future<Object> _resolveProviderError(ImageProvider<Object> provider) {
  final completer = Completer<Object>();
  final stream = provider.resolve(ImageConfiguration.empty);
  late ImageStreamListener listener;
  listener = ImageStreamListener(
    (info, _) {
      info.dispose();
      stream.removeListener(listener);
      if (!completer.isCompleted) {
        completer.completeError(StateError('Expected image load error'));
      }
    },
    onError: (error, _) {
      stream.removeListener(listener);
      if (!completer.isCompleted) {
        completer.complete(error);
      }
    },
  );
  stream.addListener(listener);
  return completer.future;
}

class _SyncIoCountingFile implements File {
  final File _inner;
  final VoidCallback onSyncIo;

  _SyncIoCountingFile(this._inner, {required this.onSyncIo});

  @override
  bool existsSync() {
    onSyncIo();
    return _inner.existsSync();
  }

  @override
  FileStat statSync() {
    onSyncIo();
    return _inner.statSync();
  }

  @override
  int lengthSync() {
    onSyncIo();
    return _inner.lengthSync();
  }

  @override
  Uint8List readAsBytesSync() {
    onSyncIo();
    return _inner.readAsBytesSync();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) {
    switch (invocation.memberName) {
      case #path:
        return _inner.path;
      case #uri:
        return _inner.uri;
      case #absolute:
        return _inner.absolute;
      case #exists:
        return _inner.exists();
      case #length:
        return _inner.length();
      case #stat:
        return _inner.stat();
      case #readAsBytes:
        return _inner.readAsBytes();
      case #openRead:
        final args = invocation.positionalArguments;
        return _inner.openRead(
          args.isNotEmpty ? args[0] as int? : null,
          args.length > 1 ? args[1] as int? : null,
        );
      default:
        return super.noSuchMethod(invocation);
    }
  }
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
  String Function()? debugInfo,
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
  final extra = debugInfo == null ? '' : ' (${debugInfo()})';
  fail('Timed out waiting for expected widget state.$extra');
}

Future<void> _deleteDirBestEffort(Directory dir) async {
  if (!await dir.exists()) return;
  try {
    await dir.delete(recursive: true);
  } catch (_) {}
}

class _FakeImageHttpClient implements HttpClient {
  final Future<Uint8List> Function(Uri uri) _onGet;

  _FakeImageHttpClient(this._onGet);

  @override
  Duration? connectionTimeout;

  @override
  Duration idleTimeout = const Duration(seconds: 15);

  @override
  bool autoUncompress = true;

  @override
  Future<HttpClientRequest> getUrl(Uri url) async =>
      _FakeImageHttpRequest(url, _onGet);

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) => getUrl(url);

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeImageHttpRequest implements HttpClientRequest {
  @override
  final Uri uri;

  final Future<Uint8List> Function(Uri uri) _onGet;

  _FakeImageHttpRequest(this.uri, this._onGet);

  @override
  final HttpHeaders headers = _FakeHttpHeaders();

  @override
  bool followRedirects = true;

  @override
  int maxRedirects = 5;

  @override
  Future<HttpClientResponse> close() async {
    final bytes = await _onGet(uri);
    return _FakeImageHttpResponse(bytes);
  }

  @override
  void abort([Object? exception, StackTrace? stackTrace]) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeImageHttpResponse extends Stream<List<int>>
    implements HttpClientResponse {
  final Uint8List _bytes;

  _FakeImageHttpResponse(this._bytes);

  @override
  int get statusCode => HttpStatus.ok;

  @override
  int get contentLength => _bytes.length;

  @override
  String get reasonPhrase => 'OK';

  @override
  bool get isRedirect => false;

  @override
  final HttpHeaders headers = _FakeHttpHeaders(
    initial: const <String, List<String>>{
      HttpHeaders.contentTypeHeader: <String>['image/png'],
    },
  );

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    return Stream<List<int>>.fromIterable(<List<int>>[_bytes]).listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHttpHeaders implements HttpHeaders {
  final Map<String, List<String>> _values;

  _FakeHttpHeaders({Map<String, List<String>>? initial})
      : _values = <String, List<String>>{
          if (initial != null)
            for (final entry in initial.entries)
              entry.key.toLowerCase(): List<String>.of(entry.value),
        };

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    _values[name.toLowerCase()] = <String>['$value'];
  }

  @override
  void add(String name, Object value, {bool preserveHeaderCase = false}) {
    _values.putIfAbsent(name.toLowerCase(), () => <String>[]).add('$value');
  }

  @override
  String? value(String name) {
    final list = _values[name.toLowerCase()];
    if (list == null || list.isEmpty) return null;
    return list.single;
  }

  @override
  List<String>? operator [](String name) => _values[name.toLowerCase()];

  @override
  ContentType? get contentType {
    final raw = value(HttpHeaders.contentTypeHeader);
    return raw == null ? null : ContentType.parse(raw);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _BlockAllHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) => _BlockAllHttpClient();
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
      Future.error(const SocketException('Offline test'));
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
      raw.addByte((seed * 41 + x * 17) & 0xff);
      raw.addByte((seed * 23 + y * 29) & 0xff);
      raw.addByte((seed * 13 + x + y) & 0xff);
      raw.addByte(0xff);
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
  final compressed = Uint8List.fromList(zlib.encode(raw.toBytes()));
  final out = BytesBuilder(copy: false)
    ..add(const <int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    ..add(_pngChunk('IHDR', ihdr.toBytes()))
    ..add(_pngChunk('IDAT', compressed))
    ..add(_pngChunk('IEND', Uint8List(0)));
  return out.toBytes();
}

Uint8List _pngChunk(String type, Uint8List data) {
  final typeBytes = ascii.encode(type);
  final crcInput = BytesBuilder(copy: false)
    ..add(typeBytes)
    ..add(data);
  final crc = _crc32(crcInput.toBytes());
  final chunk = BytesBuilder(copy: false)
    ..add(_uint32be(data.length))
    ..add(typeBytes)
    ..add(data)
    ..add(_uint32be(crc));
  return chunk.toBytes();
}

Uint8List _uint32be(int value) => Uint8List.fromList(<int>[
      (value >> 24) & 0xff,
      (value >> 16) & 0xff,
      (value >> 8) & 0xff,
      value & 0xff,
    ]);

int _crc32(List<int> bytes) {
  var crc = 0xffffffff;
  for (final byte in bytes) {
    crc ^= byte;
    for (var bit = 0; bit < 8; bit++) {
      if ((crc & 1) != 0) {
        crc = (crc >>> 1) ^ 0xedb88320;
      } else {
        crc = crc >>> 1;
      }
    }
  }
  return (crc ^ 0xffffffff) & 0xffffffff;
}
