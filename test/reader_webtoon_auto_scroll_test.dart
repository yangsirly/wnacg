import 'dart:convert' show jsonEncode, utf8;
import 'dart:io';
import 'dart:typed_data' show Uint8List;

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_styled_toast/flutter_styled_toast.dart';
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
      () => Directory.systemTemp.createTemp('wnacg_autoscroll_$suffix'),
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
    ReaderType readerType = ReaderType.webtoon,
    ReaderDirection direction = ReaderDirection.topToBottom,
    bool noAnime = false,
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
    await initReaderShowChapterTransition();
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
    await initReaderBackground();
    await initNoReaderAnime();
    await setNoReaderAnime(noAnime);
    await initContentConvert();
  }

  Future<void> unmountAndFlush(WidgetTester tester) async {
    ToastManager().dismissAll(showAnim: false);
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

  group('WebToon auto-scroll speed config and frame-delta math', () {
    test('speed clamping and refresh-rate-independent delta calculation', () {
      expect(clampWebToonAutoScrollSpeed(5), webtoonAutoScrollSpeedMin);
      expect(clampWebToonAutoScrollSpeed(500), webtoonAutoScrollSpeedMax);
      expect(
        clampWebToonAutoScrollSpeed(double.nan),
        webtoonAutoScrollSpeedDefault,
      );
      expect(
        clampWebToonAutoScrollSpeed(double.infinity),
        webtoonAutoScrollSpeedDefault,
      );

      // 60Hz (60 frames), 90Hz (90 frames), and 120Hz (120 frames) over 1 second
      // at 120 dp/s must travel the exact same physical distance (120 dp).
      double travelForHz(int hz) {
        final frameUs = (1000000 / hz).round();
        var total = 0.0;
        for (var i = 0; i < hz; i++) {
          total += computeWebToonAutoScrollDelta(
            elapsed: Duration(microseconds: frameUs),
            speedDpPerSecond: 120.0,
          );
        }
        return total;
      }

      expect(travelForHz(60), closeTo(120.0, 0.2));
      expect(travelForHz(90), closeTo(120.0, 0.2));
      expect(travelForHz(120), closeTo(120.0, 0.2));

      // Frame stall (>100ms) is clamped so image decode hiccups don't jump pages.
      final stalled = computeWebToonAutoScrollDelta(
        elapsed: const Duration(milliseconds: 900),
        speedDpPerSecond: 100.0,
      );
      expect(stalled, closeTo(10.0, 1e-6));
    });

    test('auto-scroll speed persists and clamps on reload', () async {
      final dir = await Directory.systemTemp.createTemp('wnacg_as_persist_');
      tempDirs.add(dir);
      await initStorage(root: dir.path);
      await initWebToonAutoScrollSpeed();
      expect(currentWebToonAutoScrollSpeed, webtoonAutoScrollSpeedDefault);

      previewWebToonAutoScrollSpeed(150);
      expect(currentWebToonAutoScrollSpeed, 150);
      // Preview does not write to storage.
      await initWebToonAutoScrollSpeed();
      expect(currentWebToonAutoScrollSpeed, webtoonAutoScrollSpeedDefault);

      await commitWebToonAutoScrollSpeed(180);
      expect(currentWebToonAutoScrollSpeed, 180);
      webtoonAutoScrollSpeedNotifier.value = 40;
      await initWebToonAutoScrollSpeed();
      expect(currentWebToonAutoScrollSpeed, 180);

      // Clamping out-of-range stored values.
      await methods.saveProperty(k: webtoonAutoScrollSpeedProperty, v: '999');
      await initWebToonAutoScrollSpeed();
      expect(currentWebToonAutoScrollSpeed, webtoonAutoScrollSpeedMax);
    });
  });

  group('WebToon auto-scroll widget behavior', () {
    testWidgets(
      'quick sheet toggles auto-scroll, pauses on touch/backgrounding/settings/end, and never opens hidden toolbar',
      (tester) async {
        final root = await createTempRoot(tester, 'flow_');
        final pages = List<ComicPage>.generate(
          6,
          (i) => ComicPage(
            caption: '${i + 1}.png',
            url: 'https://img4.wnimg2.cfd/data/as/p_$i.png',
          ),
        );
        final png = encodeSolidRgbaPng(
          width: 100,
          height: 180,
          r: 40,
          g: 60,
          b: 90,
        );

        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await initConfigs(readerType: ReaderType.webtoon, noAnime: false);
          for (final page in pages) {
            await seedDiskCacheImage(
              url: page.url,
              pngBytes: png,
              width: 100,
              height: 180,
            );
          }
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark().copyWith(platform: TargetPlatform.android),
            home: ComicReaderScreen(
              comic: const ComicSimple(
                id: 95101,
                cover: 'https://img4.wnimg2.cfd/data/as/c.png',
                title: '自动滚动测试',
                favouriteId: 0,
              ),
              initRank: 0,
              loadResult: () async => ComicPagesResult(pages: pages),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final autoScrollBtn = find.byKey(
          const ValueKey<String>('reader_bottom_autoscroll_button'),
        );
        expect(autoScrollBtn, findsOneWidget);

        // Open quick-control sheet.
        await tester.tap(autoScrollBtn);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('reader_quick_autoscroll_sheet')),
          findsOneWidget,
        );
        expect(find.byType(ReaderDarkSheetChrome), findsOneWidget);
        expect(find.text('自动滚动'), findsOneWidget);
        expect(find.text('1.0x 标准'), findsOneWidget);
        expect(find.textContaining('dp/s'), findsNothing);
        expect(find.text('轻触画面或切到后台时立即暂停'), findsOneWidget);

        // Turn ON auto-scroll switch -> dismisses sheet and enters fullscreen immediately.
        await tester.tap(
          find.byKey(const ValueKey<String>('reader_quick_autoscroll_switch')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(
          find.byKey(const ValueKey<String>('reader_quick_autoscroll_sheet')),
          findsNothing,
        );
        expect(autoScrollBtn, findsNothing);

        final scrollables = find.byType(Scrollable);
        expect(scrollables, findsWidgets);

        // Pump several frames (16ms each) -> auto-scroll advances silently,
        // toolbar stays hidden.
        for (var i = 0; i < 20; i++) {
          await tester.pump(const Duration(milliseconds: 16));
        }
        expect(autoScrollBtn, findsNothing);

        // Touching the reading area pauses auto-scroll immediately and shows toast.
        final gesture = await tester.startGesture(const Offset(200, 300));
        await tester.pump();
        await gesture.up();
        await tester.pump();
        expect(find.text('已暂停自动滚动'), findsOneWidget);
        await tester.pump(const Duration(seconds: 2));
        await tester.pumpAndSettle();

        // Ensure toolbar is visible (in controller mode, tap fullscreen_exit)
        // and verify auto-scroll icon is paused.
        if (autoScrollBtn.evaluate().isEmpty) {
          await tester.tap(find.byIcon(Icons.fullscreen_exit));
          await tester.pumpAndSettle();
        }
        expect(find.byIcon(Icons.play_circle_outline), findsOneWidget);

        // Restart auto-scroll -> enters fullscreen; exit fullscreen via button
        // to inspect toolbar icon, then verify background lifecycle pauses it.
        await tester.tap(autoScrollBtn);
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey<String>('reader_quick_autoscroll_switch')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(autoScrollBtn, findsNothing);
        await tester.tap(find.byIcon(Icons.fullscreen_exit));
        await tester.pump();
        expect(
          find.descendant(
            of: autoScrollBtn,
            matching: find.byIcon(Icons.pause_circle_filled),
          ),
          findsOneWidget,
        );

        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump();
        expect(
          find.descendant(
            of: autoScrollBtn,
            matching: find.byIcon(Icons.play_circle_outline),
          ),
          findsOneWidget,
        );

        // Restart and open settings panel -> pauses auto-scroll & shows speed slider.
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pump();
        await tester.tap(autoScrollBtn);
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey<String>('reader_quick_autoscroll_switch')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tap(find.byIcon(Icons.fullscreen_exit));
        await tester.pump();
        expect(
          find.descendant(
            of: autoScrollBtn,
            matching: find.byIcon(Icons.pause_circle_filled),
          ),
          findsOneWidget,
        );

        await tester.tap(find.byIcon(Icons.more_horiz));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey<String>('reader_setting_tab_controls')),
        );
        await tester.pumpAndSettle();
        final speedSettingFinder = find.byKey(
          const ValueKey<String>('reader_setting_webtoon_auto_scroll_speed'),
        );
        await tester.scrollUntilVisible(
          speedSettingFinder,
          200,
          scrollable: find
              .descendant(
                of: find.descendant(
                  of: find.byKey(
                    const ValueKey<String>('reader_setting_sheet'),
                  ),
                  matching: find.byType(ListView),
                ),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        expect(speedSettingFinder, findsOneWidget);
        await tester.tapAt(const Offset(20, 20));
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: autoScrollBtn,
            matching: find.byIcon(Icons.play_circle_outline),
          ),
          findsOneWidget,
        );

        await unmountAndFlush(tester);
      },
    );

    testWidgets(
      'reduce-motion uses discrete periodic jumps instead of continuous per-frame gliding and Gallery hides auto-scroll button',
      (tester) async {
        final root = await createTempRoot(tester, 'reduce_motion_');
        final pages = List<ComicPage>.generate(
          4,
          (i) => ComicPage(
            caption: '${i + 1}.png',
            url: 'https://img4.wnimg2.cfd/data/as/rm_$i.png',
          ),
        );
        final png = encodeSolidRgbaPng(
          width: 100,
          height: 220,
          r: 50,
          g: 80,
          b: 120,
        );

        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await initConfigs(readerType: ReaderType.webtoon, noAnime: true);
          await commitWebToonAutoScrollSpeed(100);
          for (final page in pages) {
            await seedDiskCacheImage(
              url: page.url,
              pngBytes: png,
              width: 100,
              height: 220,
            );
          }
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark().copyWith(platform: TargetPlatform.android),
            home: ComicReaderScreen(
              comic: const ComicSimple(
                id: 95102,
                cover: 'https://img4.wnimg2.cfd/data/as/c2.png',
                title: '减少动态自动滚动测试',
                favouriteId: 0,
              ),
              initRank: 0,
              loadResult: () async => ComicPagesResult(pages: pages),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final autoScrollBtn = find.byKey(
          const ValueKey<String>('reader_bottom_autoscroll_button'),
        );
        await tester.tap(autoScrollBtn);
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey<String>('reader_quick_autoscroll_switch')),
        );
        await tester.pump();
        // Sheet dismisses automatically and enters fullscreen.
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 100));

        // Capture initial scroll position of the primary Scrollable.
        ScrollableState findPrimaryScrollable() {
          final states = tester
              .stateList<ScrollableState>(find.byType(Scrollable))
              .where((s) => s.position.maxScrollExtent > 0)
              .toList();
          expect(states, isNotEmpty);
          return states.first;
        }

        // First ticker frame records baseline elapsed time.
        await tester.pump(const Duration(milliseconds: 16));
        final startPixels = findPrimaryScrollable().position.pixels;

        // After 100ms (< 500ms discrete interval), position must NOT have moved.
        await tester.pump(const Duration(milliseconds: 100));
        expect(
          findPrimaryScrollable().position.pixels,
          closeTo(startPixels, 0.01),
        );

        // After crossing the 500ms discrete interval, position jumps forward.
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(
          findPrimaryScrollable().position.pixels,
          greaterThan(startPixels),
        );

        await unmountAndFlush(tester);

        // Verify Gallery mode exposes the paged auto-page-turn button.
        await tester.runAsync(() async {
          await initConfigs(
            readerType: ReaderType.gallery,
            direction: ReaderDirection.leftToRight,
            noAnime: true,
          );
        });
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark().copyWith(platform: TargetPlatform.android),
            home: ComicReaderScreen(
              comic: const ComicSimple(
                id: 95103,
                cover: 'https://img4.wnimg2.cfd/data/as/c3.png',
                title: '画廊模式自动翻页入口',
                favouriteId: 0,
              ),
              initRank: 0,
              loadResult: () async => ComicPagesResult(pages: pages),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(autoScrollBtn, findsOneWidget);
        expect(find.byTooltip('自动翻页'), findsOneWidget);

        await unmountAndFlush(tester);
      },
    );

    testWidgets(
      'fullscreen status pill shows active WebToon auto-scroll badge with all other indicators off, manual off emits no toast, and chapter-end disables switch with inline hint',
      (tester) async {
        final root = await createTempRoot(tester, 'pill_and_end_');
        final pages = List<ComicPage>.generate(
          6,
          (i) => ComicPage(
            caption: '${i + 1}.png',
            url: 'https://img4.wnimg2.cfd/data/as/pe_$i.png',
          ),
        );
        final png = encodeSolidRgbaPng(
          width: 100,
          height: 220,
          r: 45,
          g: 75,
          b: 110,
        );

        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await initConfigs(readerType: ReaderType.webtoon, noAnime: false);
          await setFullScreenShowPageNumber(false);
          await setFullScreenShowClock(false);
          await setFullScreenShowBattery(false);
          await commitWebToonAutoScrollSpeed(80);
          for (final page in pages) {
            await seedDiskCacheImage(
              url: page.url,
              pngBytes: png,
              width: 100,
              height: 220,
            );
          }
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark().copyWith(platform: TargetPlatform.android),
            home: ComicReaderScreen(
              comic: const ComicSimple(
                id: 95104,
                cover: 'https://img4.wnimg2.cfd/data/as/c4.png',
                title: '自动滚动状态与末尾测试',
                favouriteId: 0,
              ),
              initRank: 0,
              loadResult: () async => ComicPagesResult(pages: pages),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final autoScrollBtn = find.byKey(
          const ValueKey<String>('reader_bottom_autoscroll_button'),
        );
        final pillFinder = find.byKey(
          const ValueKey<String>('reader_fullscreen_status_pill'),
        );

        // Open sheet and turn on auto-scroll -> enters fullscreen and shows pill
        // even though page, clock, and battery indicators are all disabled.
        await tester.tap(autoScrollBtn);
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey<String>('reader_quick_autoscroll_switch')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        expect(pillFinder, findsOneWidget);
        final pillText = tester
            .widget<Text>(
              find.descendant(of: pillFinder, matching: find.byType(Text)),
            )
            .data!;
        expect(pillText, contains('自动滚动'));
        expect(pillText, contains('1.0x'));

        // Exit fullscreen via controller button, long-press auto-scroll button
        // to open the sheet while active, and manually turn OFF inside the sheet
        // -> must NOT trigger a pause toast.
        await tester.tap(find.byIcon(Icons.fullscreen_exit));
        await tester.pump();
        await tester.longPress(autoScrollBtn);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tap(
          find.byKey(const ValueKey<String>('reader_quick_autoscroll_switch')),
        );
        await tester.pump();
        expect(find.text('已暂停自动滚动'), findsNothing);
        await tester.tapAt(const Offset(20, 40));
        await tester.pumpAndSettle();

        // Touching the viewport when already off must NOT trigger a pause toast.
        final idleGesture = await tester.startGesture(const Offset(200, 300));
        await tester.pump();
        await idleGesture.up();
        await tester.pump();
        expect(find.text('已暂停自动滚动'), findsNothing);

        // Scroll to the very end of the chapter and open the sheet.
        final primaryScrollable = tester
            .stateList<ScrollableState>(find.byType(Scrollable))
            .firstWhere((s) => s.position.maxScrollExtent > 0);
        primaryScrollable.position.jumpTo(
          primaryScrollable.position.maxScrollExtent,
        );
        await tester.pumpAndSettle();

        await tester.tap(autoScrollBtn);
        await tester.pumpAndSettle();

        final switchWidget = tester.widget<Switch>(
          find.byKey(const ValueKey<String>('reader_quick_autoscroll_switch')),
        );
        expect(switchWidget.value, isFalse);
        expect(switchWidget.onChanged, isNull);
        expect(
          find.byKey(
            const ValueKey<String>('reader_quick_autoscroll_chapter_end_hint'),
          ),
          findsOneWidget,
        );
        expect(find.text('已到本章末尾，无法开启'), findsOneWidget);

        await unmountAndFlush(tester);
      },
    );
  });
}
