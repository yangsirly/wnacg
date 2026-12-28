import 'dart:convert' show jsonDecode, jsonEncode, utf8;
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
import 'package:wnacg/configs/comic_reader_override.dart';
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
      () => Directory.systemTemp.createTemp('wnacg_autotwopage_$suffix'),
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
    ReaderType readerType = ReaderType.autoTwoPageGallery,
    ReaderDirection direction = ReaderDirection.leftToRight,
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
    await initComicReaderOverrides();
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
    resetComicReaderOverridesForTest();
  });

  tearDown(() async {
    site.setSiteHttpClient(null);
    cache.resetImageCacheForTest();
    clearResolvedImageMemoryCache();
    resetComicReaderOverridesForTest();
    HttpOverrides.global = previousHttpOverrides;
    await closeStorage();
    for (final dir in tempDirs) {
      try {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      } catch (_) {}
    }
    tempDirs.clear();
  });

  group('resolveConcreteReaderType and persistence', () {
    test(
      'resolves autoTwoPageGallery dynamically from viewport aspect ratio',
      () {
        expect(
          resolveConcreteReaderType(
            ReaderType.autoTwoPageGallery,
            const Size(400, 800),
          ),
          ReaderType.gallery,
        );
        expect(
          resolveConcreteReaderType(
            ReaderType.autoTwoPageGallery,
            const Size(900, 600),
          ),
          ReaderType.twoPageGallery,
        );
        expect(
          resolveConcreteReaderType(
            ReaderType.autoTwoPageGallery,
            const Size(600, 600),
          ),
          ReaderType.gallery,
        );
        for (final fixed in const <ReaderType>[
          ReaderType.webtoon,
          ReaderType.gallery,
          ReaderType.webToonFreeZoom,
          ReaderType.twoPageGallery,
        ]) {
          expect(resolveConcreteReaderType(fixed, const Size(900, 600)), fixed);
        }
      },
    );

    test(
      'persists autoTwoPageGallery per direction and per-comic override (schema v1) while keeping topToBottom default webtoon',
      () async {
        final dir = await Directory.systemTemp.createTemp('wnacg_atp_cfg_');
        tempDirs.add(dir);
        await initStorage(root: dir.path);
        await initReaderDirection();
        await initReaderType();
        await initComicReaderOverrides();

        expect(
          readerTypeForDirection(ReaderDirection.topToBottom),
          ReaderType.webtoon,
        );

        await setReaderTypeForDirection(
          ReaderDirection.leftToRight,
          ReaderType.autoTwoPageGallery,
        );
        await initReaderType();
        expect(
          readerTypeForDirection(ReaderDirection.leftToRight),
          ReaderType.autoTwoPageGallery,
        );
        expect(
          readerTypeForDirection(ReaderDirection.topToBottom),
          ReaderType.webtoon,
        );

        await setComicReaderTypeOverride(
          4242,
          ReaderType.autoTwoPageGallery,
          fallbackDirection: ReaderDirection.rightToLeft,
        );
        final raw = await methods.loadProperty(
          k: comicReaderOverridesPropertyName,
        );
        final decoded = jsonDecode(raw) as Map<String, dynamic>;
        expect(decoded['version'], 1);

        resetComicReaderOverridesForTest();
        await initComicReaderOverrides();
        expect(
          resolveReaderSettingsForComic(4242).type,
          ReaderType.autoTwoPageGallery,
        );
      },
    );
  });

  group('Viewport-aware auto dual-page widget behavior', () {
    testWidgets(
      'switches between single-page and two-page on viewport resize while preserving page index and fullscreen state, and shows live status hint in _SettingPanel',
      (tester) async {
        final root = await createTempRoot(tester, 'resize_');
        final pages = List<ComicPage>.generate(
          6,
          (i) => ComicPage(
            caption: '${i + 1}.png',
            url: 'https://img4.wnimg2.cfd/data/atp/p_$i.png',
          ),
        );
        final png = encodeSolidRgbaPng(
          width: 120,
          height: 180,
          r: 90,
          g: 110,
          b: 130,
        );

        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await initConfigs(readerType: ReaderType.autoTwoPageGallery);
          for (final page in pages) {
            await seedDiskCacheImage(
              url: page.url,
              pngBytes: png,
              width: 120,
              height: 180,
            );
          }
        });

        // Start in portrait (400x800) at page index 2 in fullscreen.
        tester.view.physicalSize = const Size(400, 800);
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
                id: 98101,
                cover: 'https://img4.wnimg2.cfd/data/atp/c.png',
                title: '宽屏自动双页测试',
                favouriteId: 0,
              ),
              initRank: 2,
              fullScreenOnInit: true,
              loadResult: () async => ComicPagesResult(pages: pages),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Fullscreen preserved and at page 3 / 6.
        expect(find.byIcon(Icons.more_horiz), findsNothing);
        expect(find.textContaining('3 / 6'), findsWidgets);

        // Rotate / expand to landscape (900x600) -> resolves to twoPageGallery, preserving page & fullscreen.
        tester.view.physicalSize = const Size(900, 600);
        await tester.pumpAndSettle();
        expect(find.byIcon(Icons.more_horiz), findsNothing);
        expect(find.textContaining('3 / 6'), findsWidgets);

        // Tap viewport to reveal toolbar and open _SettingPanel.
        await tester.tapAt(const Offset(450, 300));
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pumpAndSettle();
        expect(find.byIcon(Icons.more_horiz), findsOneWidget);
        await tester.tap(find.byIcon(Icons.more_horiz));
        await tester.pumpAndSettle();

        // Live landscape hint and two-page cover setting visible.
        expect(find.textContaining('宽屏'), findsWidgets);
        expect(find.text('封面单页'), findsOneWidget);

        // Close sheet and rotate back to portrait (400x800) -> stays on page 3 / 6 with toolbar visible.
        Navigator.of(
          tester.element(
            find.byKey(const ValueKey<String>('reader_setting_sheet')),
          ),
        ).pop();
        await tester.pumpAndSettle();

        tester.view.physicalSize = const Size(400, 800);
        await tester.pumpAndSettle();
        expect(find.byIcon(Icons.more_horiz), findsOneWidget);
        // Re-enter fullscreen to check the canonical page badge (3 / 6).
        await tester.tapAt(const Offset(200, 300));
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pumpAndSettle();
        expect(find.textContaining('3 / 6'), findsWidgets);

        await unmountAndFlush(tester);
      },
    );
  });
}
