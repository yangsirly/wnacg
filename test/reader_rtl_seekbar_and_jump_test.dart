import 'dart:convert' show jsonEncode, utf8;
import 'dart:io';
import 'dart:typed_data' show Uint8List;

import 'package:another_xlider/another_xlider.dart';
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
import 'package:wnacg/configs/reader_scroll_by_screen_percentage.dart';
import 'package:wnacg/configs/reader_side_inset.dart';
import 'package:wnacg/configs/reader_slider_position.dart';
import 'package:wnacg/configs/reader_two_page_direction.dart';
import 'package:wnacg/configs/reader_type.dart';
import 'package:wnacg/configs/reader_wheel.dart';
import 'package:wnacg/configs/reader_zoom_scale.dart';
import 'package:wnacg/configs/two_page_direction.dart';
import 'package:wnacg/configs/two_page_single_cover.dart';
import 'package:wnacg/configs/volume_controller.dart';
import 'package:wnacg/configs/webtoon_reading_options.dart';
import 'package:wnacg/configs/webtoon_scroll_mode.dart';
import 'package:wnacg/screens/comic_reader_screen.dart';
import 'package:wnacg/screens/components/images.dart';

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
      () => Directory.systemTemp.createTemp('wnacg_rtl_jump_$suffix'),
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
    ReaderDirection direction = ReaderDirection.rightToLeft,
    ReaderSliderPosition sliderPosition = ReaderSliderPosition.bottom,
    bool twoPageSingleCover = false,
  }) async {
    await methods.saveProperty(
      k: readerTypePropertyKey(direction),
      v: readerType.toString(),
    );
    await methods.saveProperty(k: 'readerDirection', v: direction.toString());
    await methods.saveProperty(
      k: 'reader_controller_type',
      v: ReaderControllerType.controller.toString(),
    );
    await methods.saveProperty(
      k: 'reader_slider_position',
      v: sliderPosition.toString(),
    );
    await methods.saveProperty(
      k: 'twoPageSingleCover',
      v: twoPageSingleCover.toString(),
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
    await initReaderShowChapterTransition();
    await initReaderScrollByScreenPercentage();
    await initReaderZoomScale();
    await initReaderSideInset();
    await initReaderWheel();
    await initDragRegionLock();
    await initGestureSpeed();
    await initFullScreenPageNumber();
    await initTwoPageDirection();
    await initTwoPageSingleCover();
    await initReaderTwoPageDirection();
    await initVolumeController();
    await initReaderBackground();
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

  group('RTL seekbar mirroring & chapter buttons', () {
    testWidgets(
      'FlutterSlider.rtl is true only for horizontal RTL, false for LTR/TTB/vertical side sliders',
      (tester) async {
        final root = await createTempRoot(tester, 'rtl_slider_');
        final pages = List<ComicPage>.generate(
          6,
          (i) => ComicPage(
            caption: '${i + 1}.png',
            url: 'https://img4.wnimg2.cfd/data/rtl/p_$i.png',
          ),
        );
        final png = encodeSolidRgbaPng(
          width: 24,
          height: 32,
          r: 50,
          g: 70,
          b: 100,
        );

        await tester.runAsync(() async {
          await initStorage(root: root.path);
          for (final page in pages) {
            await seedDiskCacheImage(
              url: page.url,
              pngBytes: png,
              width: 24,
              height: 32,
            );
          }
        });

        Future<bool> checkSliderRtl({
          required ReaderDirection direction,
          required ReaderSliderPosition sliderPosition,
        }) async {
          await tester.runAsync(
            () => initConfigs(
              readerType: ReaderType.gallery,
              direction: direction,
              sliderPosition: sliderPosition,
            ),
          );
          await tester.pumpWidget(
            MaterialApp(
              theme: ThemeData.dark().copyWith(
                platform: TargetPlatform.android,
              ),
              home: ComicReaderScreen(
                comic: const ComicSimple(
                  id: 96001,
                  cover: 'https://img4.wnimg2.cfd/data/rtl/c.png',
                  title: 'RTL Seekbar',
                  favouriteId: 0,
                ),
                initRank: 0,
                loadResult: () async => ComicPagesResult(pages: pages),
              ),
            ),
          );
          await tester.pumpAndSettle();
          final slider = tester.widget<FlutterSlider>(
            find.byType(FlutterSlider),
          );
          final rtl = slider.rtl;
          await unmountAndFlush(tester);
          return rtl;
        }

        expect(
          await checkSliderRtl(
            direction: ReaderDirection.rightToLeft,
            sliderPosition: ReaderSliderPosition.bottom,
          ),
          isTrue,
        );
        expect(
          await checkSliderRtl(
            direction: ReaderDirection.leftToRight,
            sliderPosition: ReaderSliderPosition.bottom,
          ),
          isFalse,
        );
        expect(
          await checkSliderRtl(
            direction: ReaderDirection.topToBottom,
            sliderPosition: ReaderSliderPosition.bottom,
          ),
          isFalse,
        );
        expect(
          await checkSliderRtl(
            direction: ReaderDirection.rightToLeft,
            sliderPosition: ReaderSliderPosition.left,
          ),
          isFalse,
        );
        expect(
          await checkSliderRtl(
            direction: ReaderDirection.rightToLeft,
            sliderPosition: ReaderSliderPosition.right,
          ),
          isFalse,
        );
      },
    );

    testWidgets(
      'RTL mode mirrors chapter buttons at 320dp width without overflow',
      (tester) async {
        final root = await createTempRoot(tester, 'rtl_chapters_');
        tester.view.physicalSize = const Size(320, 640);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        const ch1 = ComicSimple(
          id: 96101,
          cover: '',
          title: '第 1 话',
          favouriteId: 0,
        );
        const ch2 = ComicSimple(
          id: 96102,
          cover: '',
          title: '第 2 话',
          favouriteId: 0,
        );
        const ch3 = ComicSimple(
          id: 96103,
          cover: '',
          title: '第 3 话',
          favouriteId: 0,
        );
        final pages = List<ComicPage>.generate(
          4,
          (i) => ComicPage(
            caption: '${i + 1}.png',
            url: 'https://img4.wnimg2.cfd/data/rtl/ch_$i.png',
          ),
        );
        final png = encodeSolidRgbaPng(
          width: 24,
          height: 32,
          r: 60,
          g: 80,
          b: 110,
        );

        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await initConfigs(
            readerType: ReaderType.gallery,
            direction: ReaderDirection.rightToLeft,
            sliderPosition: ReaderSliderPosition.bottom,
          );
          for (final page in pages) {
            await seedDiskCacheImage(
              url: page.url,
              pngBytes: png,
              width: 24,
              height: 32,
            );
          }
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark().copyWith(platform: TargetPlatform.android),
            home: ComicReaderScreen(
              comic: ch2,
              chapters: const <ComicSimple>[ch1, ch2, ch3],
              chapterIndex: 1,
              initRank: 0,
              loadResult: () async => ComicPagesResult(pages: pages),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        final nextBtn = find.byKey(
          const ValueKey<String>('reader_bottom_next_chapter'),
        );
        final prevBtn = find.byKey(
          const ValueKey<String>('reader_bottom_prev_chapter'),
        );
        expect(nextBtn, findsOneWidget);
        expect(prevBtn, findsOneWidget);

        // In RTL mode, 下一章 is on the left with skip_previous_outlined and
        // 上一章 is on the right with skip_next_outlined.
        final nextCenter = tester.getCenter(nextBtn);
        final prevCenter = tester.getCenter(prevBtn);
        expect(nextCenter.dx, lessThan(prevCenter.dx));
        expect(
          find.descendant(
            of: nextBtn,
            matching: find.byIcon(Icons.skip_previous_outlined),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: prevBtn,
            matching: find.byIcon(Icons.skip_next_outlined),
          ),
          findsOneWidget,
        );

        await unmountAndFlush(tester);
      },
    );
  });

  group('Tap-to-jump page dialog', () {
    testWidgets(
      'supports valid jump, clamping, cancel, single-page disable, and two-page canonical spread sync',
      (tester) async {
        final root = await createTempRoot(tester, 'page_jump_');
        final pages = List<ComicPage>.generate(
          10,
          (i) => ComicPage(
            caption: '${i + 1}.png',
            url: 'https://img4.wnimg2.cfd/data/jump/p_$i.png',
          ),
        );
        final png = encodeSolidRgbaPng(
          width: 24,
          height: 32,
          r: 70,
          g: 90,
          b: 120,
        );

        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await initConfigs(
            readerType: ReaderType.gallery,
            direction: ReaderDirection.rightToLeft,
          );
          for (final page in pages) {
            await seedDiskCacheImage(
              url: page.url,
              pngBytes: png,
              width: 24,
              height: 32,
            );
          }
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark().copyWith(platform: TargetPlatform.android),
            home: ComicReaderScreen(
              comic: const ComicSimple(
                id: 96201,
                cover: '',
                title: '跳转页码测试',
                favouriteId: 0,
              ),
              initRank: 0,
              loadResult: () async => ComicPagesResult(pages: pages),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final jumpBtn = find.byKey(
          const ValueKey<String>('reader_bottom_page_jump_button'),
        );
        expect(jumpBtn, findsOneWidget);

        // 1. Valid jump to page 7.
        await tester.tap(jumpBtn);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('reader_page_jump_dialog')),
          findsOneWidget,
        );
        await tester.enterText(
          find.byKey(const ValueKey<String>('reader_page_jump_input')),
          '7',
        );
        await tester.tap(
          find.byKey(const ValueKey<String>('reader_page_jump_confirm')),
        );
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<Text>(
                find.byKey(
                  const ValueKey<String>('reader_bottom_page_indicator'),
                ),
              )
              .data,
          '7/10',
        );

        // 2. Out-of-range high input (999) clamps to 10.
        await tester.tap(jumpBtn);
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey<String>('reader_page_jump_input')),
          '999',
        );
        await tester.tap(
          find.byKey(const ValueKey<String>('reader_page_jump_confirm')),
        );
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<Text>(
                find.byKey(
                  const ValueKey<String>('reader_bottom_page_indicator'),
                ),
              )
              .data,
          '10/10',
        );

        // 3. Out-of-range low input (0) clamps to 1.
        await tester.tap(jumpBtn);
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey<String>('reader_page_jump_input')),
          '0',
        );
        await tester.tap(
          find.byKey(const ValueKey<String>('reader_page_jump_confirm')),
        );
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<Text>(
                find.byKey(
                  const ValueKey<String>('reader_bottom_page_indicator'),
                ),
              )
              .data,
          '1/10',
        );

        // 4. Cancel leaves page unchanged.
        await tester.tap(jumpBtn);
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey<String>('reader_page_jump_input')),
          '5',
        );
        await tester.tap(
          find.byKey(const ValueKey<String>('reader_page_jump_cancel')),
        );
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<Text>(
                find.byKey(
                  const ValueKey<String>('reader_bottom_page_indicator'),
                ),
              )
              .data,
          '1/10',
        );

        await unmountAndFlush(tester);

        // 5. Single-page comic disables tap-to-jump.
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark().copyWith(platform: TargetPlatform.android),
            home: ComicReaderScreen(
              comic: const ComicSimple(
                id: 96202,
                cover: '',
                title: '单页禁用跳转',
                favouriteId: 0,
              ),
              initRank: 0,
              loadResult: () async =>
                  ComicPagesResult(pages: <ComicPage>[pages.first]),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(jumpBtn, findsNothing);
        expect(
          tester
              .widget<Text>(
                find.byKey(
                  const ValueKey<String>('reader_bottom_page_indicator'),
                ),
              )
              .data,
          '1/1',
        );

        await unmountAndFlush(tester);

        // 6. Two-page gallery mode maps jumped page to canonical spread index.
        await tester.runAsync(
          () => initConfigs(
            readerType: ReaderType.twoPageGallery,
            direction: ReaderDirection.leftToRight,
            twoPageSingleCover: false,
          ),
        );
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark().copyWith(platform: TargetPlatform.android),
            home: ComicReaderScreen(
              comic: const ComicSimple(
                id: 96203,
                cover: '',
                title: '双页跳页同步',
                favouriteId: 0,
              ),
              initRank: 0,
              loadResult: () async => ComicPagesResult(pages: pages),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Jump to 1-based page 4 (0-based index 3) -> spread (2, 3) -> canonical index 2 -> '3/10'.
        await tester.tap(jumpBtn);
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey<String>('reader_page_jump_input')),
          '4',
        );
        await tester.tap(
          find.byKey(const ValueKey<String>('reader_page_jump_confirm')),
        );
        await tester.pumpAndSettle();
        final slider = tester.widget<FlutterSlider>(find.byType(FlutterSlider));
        expect(slider.values.first.round(), 2);
        expect(
          tester
              .widget<Text>(
                find.byKey(
                  const ValueKey<String>('reader_bottom_page_indicator'),
                ),
              )
              .data,
          '3/10',
        );

        await unmountAndFlush(tester);
      },
    );
  });
}
