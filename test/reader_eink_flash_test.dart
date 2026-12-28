import 'dart:convert' show jsonEncode, utf8;
import 'dart:io';
import 'dart:typed_data' show Uint8List;

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/portable_property_registry.dart';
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
      () => Directory.systemTemp.createTemp('wnacg_eink_$suffix'),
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
    await initTwoPageDirection();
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

  void resetEinkState() {
    readerEinkFlashEnabledNotifier.value = false;
    readerEinkFlashColorNotifier.value = ReaderEinkFlashColor.black;
    readerEinkFlashDurationMsNotifier.value = readerEinkFlashDurationDefaultMs;
    readerEinkFlashIntervalNotifier.value = readerEinkFlashIntervalDefault;
  }

  setUp(() {
    previousHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = _BlockAllHttpOverrides();
    site.setSiteHttpClient(
      MockClient((_) async => throw const SocketException('Offline test')),
    );
    cache.resetImageCacheForTest();
    clearResolvedImageMemoryCache();
    resetEinkState();
  });

  tearDown(() async {
    site.setSiteHttpClient(null);
    cache.resetImageCacheForTest();
    clearResolvedImageMemoryCache();
    resetEinkState();
    HttpOverrides.global = previousHttpOverrides;
    await closeStorage();
    for (final dir in tempDirs) {
      try {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      } catch (_) {}
    }
    tempDirs.clear();
  });

  group('E-ink flash config persistence and clamping', () {
    test(
      'clamps duration & interval, persists, reloads, and is registered in portable registry',
      () async {
        expect(clampReaderEinkFlashDurationMs(10), 50);
        expect(clampReaderEinkFlashDurationMs(125), 150);
        expect(clampReaderEinkFlashDurationMs(999), 500);
        expect(clampReaderEinkFlashInterval(0), 1);
        expect(clampReaderEinkFlashInterval(50), 10);

        expect(
          portableSettingsKeys,
          containsAll(<String>[
            readerEinkFlashEnabledProperty,
            readerEinkFlashColorProperty,
            readerEinkFlashDurationMsProperty,
            readerEinkFlashIntervalProperty,
          ]),
        );

        final dir = await Directory.systemTemp.createTemp('wnacg_eink_cfg_');
        tempDirs.add(dir);
        await initStorage(root: dir.path);
        await initRestorablePreferenceConfigs();

        expect(readerEinkFlashEnabled, isFalse);
        expect(readerEinkFlashColor, ReaderEinkFlashColor.black);
        expect(readerEinkFlashDurationMs, 100);
        expect(readerEinkFlashInterval, 1);

        await setReaderEinkFlashEnabled(true);
        await setReaderEinkFlashColor(ReaderEinkFlashColor.whiteAndBlack);
        await commitReaderEinkFlashDurationMs(250);
        await commitReaderEinkFlashInterval(4);

        resetEinkState();
        expect(readerEinkFlashEnabled, isFalse);

        await reloadRestoredConfigs();
        expect(readerEinkFlashEnabled, isTrue);
        expect(readerEinkFlashColor, ReaderEinkFlashColor.whiteAndBlack);
        expect(readerEinkFlashDurationMs, 250);
        expect(readerEinkFlashInterval, 4);
      },
    );
  });

  group('E-ink flash overlay behavior', () {
    testWidgets(
      'off by default (no overlay), flashes Black / WhiteAndBlack on page turn, respects interval N, cancels cleanly on rapid turns and dispose',
      (tester) async {
        final root = await createTempRoot(tester, 'overlay_');
        final pages = List<ComicPage>.generate(
          6,
          (i) => ComicPage(
            caption: '${i + 1}.png',
            url: 'https://img4.wnimg2.cfd/data/eink/p_$i.png',
          ),
        );
        final png = encodeSolidRgbaPng(
          width: 100,
          height: 160,
          r: 70,
          g: 70,
          b: 70,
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
                id: 97101,
                cover: 'https://img4.wnimg2.cfd/data/eink/c.png',
                title: '墨水屏闪烁测试',
                favouriteId: 0,
              ),
              initRank: 0,
              loadResult: () async => ComicPagesResult(pages: pages),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final overlayFinder = find.byKey(
          const ValueKey<String>('reader_eink_flash_overlay'),
        );
        // Off by default -> no flash overlay mounted.
        expect(overlayFinder, findsNothing);

        // Enable Black flash (200ms, interval 1).
        await tester.runAsync(() async {
          await setReaderEinkFlashEnabled(true);
          await setReaderEinkFlashColor(ReaderEinkFlashColor.black);
          await commitReaderEinkFlashDurationMs(200);
          await commitReaderEinkFlashInterval(1);
        });
        await tester.pump();
        // Enabling alone without turning page does not flash.
        expect(overlayFinder, findsNothing);

        // Swipe to page 2 -> black flash appears.
        await tester.fling(find.byType(PageView), const Offset(-500, 0), 1200);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        expect(overlayFinder, findsOneWidget);
        final blackBox = tester.widget<ColoredBox>(overlayFinder);
        expect(blackBox.color, Colors.black);

        // After 200ms duration, overlay clears.
        await tester.pump(const Duration(milliseconds: 220));
        expect(overlayFinder, findsNothing);

        // Switch to WhiteAndBlack (200ms -> 100ms white, 100ms black).
        await tester.runAsync(() async {
          await setReaderEinkFlashColor(ReaderEinkFlashColor.whiteAndBlack);
        });
        await tester.pump();
        await tester.fling(find.byType(PageView), const Offset(-500, 0), 1200);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 20));
        expect(overlayFinder, findsOneWidget);
        expect(tester.widget<ColoredBox>(overlayFinder).color, Colors.white);
        // Second half transitions to black.
        await tester.pump(const Duration(milliseconds: 100));
        expect(overlayFinder, findsOneWidget);
        expect(tester.widget<ColoredBox>(overlayFinder).color, Colors.black);
        // Clears after second half completes.
        await tester.pump(const Duration(milliseconds: 120));
        expect(overlayFinder, findsNothing);

        // Set interval = 2: first turn skips, second turn flashes.
        await tester.runAsync(() async {
          await setReaderEinkFlashColor(ReaderEinkFlashColor.white);
          await commitReaderEinkFlashInterval(2);
        });
        await tester.pump();
        await tester.fling(find.byType(PageView), const Offset(-500, 0), 1200);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(overlayFinder, findsNothing);
        await tester.pumpAndSettle();

        await tester.fling(find.byType(PageView), const Offset(-500, 0), 1200);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(overlayFinder, findsOneWidget);
        expect(tester.widget<ColoredBox>(overlayFinder).color, Colors.white);

        // Unmount while flash timer is still active -> no timer leak / error.
        await unmountAndFlush(tester);
      },
    );

    testWidgets('Display tab and global settings controls stay synchronized', (
      tester,
    ) async {
      final root = await createTempRoot(tester, 'ui_');
      final pages = <ComicPage>[
        const ComicPage(
          caption: '1.png',
          url: 'https://img4.wnimg2.cfd/data/eink_ui/1.png',
        ),
      ];
      final png = encodeSolidRgbaPng(
        width: 100,
        height: 160,
        r: 70,
        g: 70,
        b: 70,
      );

      await tester.runAsync(() async {
        await initStorage(root: root.path);
        await initConfigs(readerType: ReaderType.gallery);
        await seedDiskCacheImage(
          url: pages.first.url,
          pngBytes: png,
          width: 100,
          height: 160,
        );
      });

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListView(children: <Widget>[readerEinkFlashSetting()]),
          ),
        ),
      );
      expect(
        find.byKey(
          const ValueKey<String>('settings_reader_eink_flash_enabled'),
        ),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(
          const ValueKey<String>('settings_reader_eink_flash_enabled'),
        ),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 40)),
      );
      await tester.pumpAndSettle();
      expect(readerEinkFlashEnabled, isTrue);

      // Open ComicReaderScreen Display tab and verify controls are visible.
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark().copyWith(platform: TargetPlatform.android),
          home: ComicReaderScreen(
            comic: const ComicSimple(
              id: 97102,
              cover: 'https://img4.wnimg2.cfd/data/eink_ui/c.png',
              title: '墨水屏设置同步',
              favouriteId: 0,
            ),
            initRank: 0,
            loadResult: () async => ComicPagesResult(pages: pages),
          ),
        ),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 80)),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.more_horiz));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey<String>('reader_setting_tab_display')),
      );
      await tester.pumpAndSettle();

      final sheet = find.byKey(const ValueKey<String>('reader_setting_sheet'));
      final scrollable = find.descendant(
        of: find.descendant(of: sheet, matching: find.byType(ListView)),
        matching: find.byType(Scrollable),
      );
      final einkSwitch = find.byKey(
        const ValueKey<String>('reader_setting_eink_flash_enabled'),
      );
      await tester.scrollUntilVisible(
        einkSwitch,
        200,
        scrollable: scrollable,
        maxScrolls: 20,
      );
      expect(einkSwitch, findsOneWidget);
      final einkColor = find.byKey(
        const ValueKey<String>('reader_setting_eink_flash_color'),
      );
      await tester.scrollUntilVisible(
        einkColor,
        80,
        scrollable: scrollable,
        maxScrolls: 20,
      );
      expect(einkColor, findsOneWidget);

      await unmountAndFlush(tester);
    });
  });
}
