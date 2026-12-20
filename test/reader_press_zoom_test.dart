import 'dart:convert' show ascii, jsonEncode, utf8;
import 'dart:io' hide BytesBuilder;
import 'dart:typed_data' show BytesBuilder, Uint8List;

import 'package:another_xlider/another_xlider.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:photo_view/photo_view.dart';
import 'package:wnacg/backend/ai.dart';
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/downloads.dart' as downloads_backend;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/commons.dart' show routeObserver;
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
import 'package:wnacg/screens/comic_reader_screen.dart';
import 'package:wnacg/screens/components/ai_reader.dart';
import 'package:wnacg/screens/components/images.dart';
import 'package:wnacg/screens/components/reader_press_zoom.dart';
import 'package:wnacg/screens/file_photo_view_screen.dart';
import 'package:zoomable_positioned_list/zoomable_positioned_list.dart'
    as zoomable;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final tempDirs = <Directory>[];
  HttpOverrides? previousHttpOverrides;

  Future<Directory> createTempRoot(WidgetTester tester, String suffix) async {
    final dir = await tester.runAsync(
      () => Directory.systemTemp.createTemp('wnacg_press_zoom_$suffix'),
    );
    if (dir == null) {
      fail('Failed to create temp directory.');
    }
    tempDirs.add(dir);
    return dir;
  }

  Future<void> initReaderConfigs({
    required ReaderType readerType,
    ReaderDirection direction = ReaderDirection.topToBottom,
    ReaderControllerType controllerType = ReaderControllerType.threeArea,
    TwoPageDirection twoPageDir = TwoPageDirection.leftToRight,
    ReaderSliderPosition sliderPosition = ReaderSliderPosition.bottom,
  }) async {
    await methods.saveProperty(k: 'readerType', v: readerType.toString());
    await methods.saveProperty(k: 'readerDirection', v: direction.toString());
    await methods.saveProperty(
      k: 'reader_controller_type',
      v: controllerType.toString(),
    );
    await methods.saveProperty(
      k: 'twoPageDirection',
      v: twoPageDir.toString(),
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

  group('Android unified 300ms press-zoom across all reader modes', () {
    for (final readerType in ReaderType.values) {
      testWidgets(
        '$readerType: holds ~300ms for 2x focal zoom, drags smoothly, restores cleanly, and suppresses old long-press menu',
        (tester) async {
          final root = await createTempRoot(tester, 'mode_${readerType.name}_');
          final pages = List<ComicPage>.generate(
            5,
            (i) => ComicPage(
              caption: '${i + 1}.png',
              url: 'https://img4.wnimg2.cfd/data/pz/${readerType.name}_$i.png',
            ),
          );

          await tester.runAsync(() async {
            await initStorage(root: root.path);
            await initReaderConfigs(
              readerType: readerType,
              direction: readerType == ReaderType.gallery ||
                      readerType == ReaderType.twoPageGallery
                  ? ReaderDirection.leftToRight
                  : ReaderDirection.topToBottom,
              controllerType: ReaderControllerType.threeArea,
            );
            for (var i = 0; i < pages.length; i++) {
              final png = _createTestPng(width: 8, height: 12, seed: i + 1);
              await _seedDiskCacheImage(
                url: pages[i].url,
                pngBytes: png,
                width: 8,
                height: 12,
              );
            }
          });

          await tester.pumpWidget(
            MaterialApp(
              theme: ThemeData.dark().copyWith(platform: TargetPlatform.android),
              navigatorObservers: [routeObserver],
              home: ComicReaderScreen(
                comic: const ComicSimple(
                  id: 71001,
                  cover: 'https://img4.wnimg2.cfd/data/pz/cover.png',
                  title: '长按缩放回归本',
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
                find.byType(ReaderPressZoom).evaluate().isNotEmpty &&
                find.byType(FlutterSlider).evaluate().isNotEmpty &&
                _noLoadingIconsInReader(tester),
          );

          expect(_pressZoomMatrix(tester).isIdentity(), isTrue);
          final initialSlider = _readerSliderIndex(tester);

          // Press at an off-center point inside the reading viewport.
          final viewportBox =
              tester.renderObject<RenderBox>(find.byType(ReaderPressZoom));
          final localFocal = Offset(
            viewportBox.size.width * 0.30,
            viewportBox.size.height * 0.40,
          );
          final globalFocal = viewportBox.localToGlobal(localFocal);

          final gesture = await tester.startGesture(globalFocal);
          // 250ms: must NOT trigger yet.
          await tester.pump(const Duration(milliseconds: 250));
          expect(_pressZoomScale(tester), closeTo(1.0, 0.001));

          // Reach 300ms hold threshold + zoom-in settle.
          await tester.pump(const Duration(milliseconds: 60));
          await tester.pump(const Duration(milliseconds: 220));

          final zoomedMatrix = _pressZoomMatrix(tester);
          expect(zoomedMatrix.getMaxScaleOnAxis(), closeTo(2.0, 0.01));

          // Focal point shifts ergonomically above fingertip (~64-88dp) with zero blank.
          final mappedFocal = MatrixUtils.transformPoint(
            zoomedMatrix,
            localFocal,
          );
          expect(mappedFocal.dx, closeTo(localFocal.dx, 0.5));
          final upwardAvoidance = localFocal.dy - mappedFocal.dy;
          expect(
            upwardAvoidance,
            inInclusiveRange(
              kReaderPressZoomMinVerticalAvoidance,
              kReaderPressZoomMaxVerticalAvoidance,
            ),
          );
          expect(
            zoomedMatrix.getTranslation().x,
            inInclusiveRange(-viewportBox.size.width, 0.0),
          );
          expect(
            zoomedMatrix.getTranslation().y,
            inInclusiveRange(-viewportBox.size.height, 0.0),
          );

          // Old long-press dialog must NOT appear in reading area.
          expect(find.text('请选择'), findsNothing);
          expect(find.text('预览图片'), findsNothing);

          // Drag smoothly while holding: translation follows finger delta.
          final beforeDragTx = zoomedMatrix.getTranslation().x;
          final beforeDragTy = zoomedMatrix.getTranslation().y;
          await gesture.moveBy(const Offset(45, -35));
          await tester.pump();
          final draggedMatrix = _pressZoomMatrix(tester);
          expect(draggedMatrix.getMaxScaleOnAxis(), closeTo(2.0, 0.01));
          expect(draggedMatrix.getTranslation().x,
              closeTo(beforeDragTx + 45, 0.5));
          expect(draggedMatrix.getTranslation().y,
              closeTo(beforeDragTy - 35, 0.5));

          // Release: smoothly animates back and settles to exact identity.
          await gesture.up();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 60));
          final midRestoreScale = _pressZoomScale(tester);
          expect(midRestoreScale, greaterThan(1.0));
          expect(midRestoreScale, lessThan(2.0));

          await tester.pump(const Duration(milliseconds: 250));
          final restoredMatrix = _pressZoomMatrix(tester);
          expect(restoredMatrix.isIdentity(), isTrue);

          // Page number and AppBar (non-fullscreen) remain unchanged.
          expect(_readerSliderIndex(tester), equals(initialSlider));
          expect(find.byType(AppBar), findsOneWidget);
          expect(tester.takeException(), isNull);

          await unmountAndFlush(tester);
        },
      );
    }

    testWidgets(
      'WebToonFreeZoom preserves prior double-tap zoom, pan, scroll offset, and page after press-zoom release',
      (tester) async {
        final root = await createTempRoot(tester, 'freezoom_restore_');
        final pages = List<ComicPage>.generate(
          6,
          (i) => ComicPage(
            caption: '${i + 1}.png',
            url: 'https://img4.wnimg2.cfd/data/pz/fz_$i.png',
          ),
        );

        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await initReaderConfigs(
            readerType: ReaderType.webToonFreeZoom,
            direction: ReaderDirection.topToBottom,
            controllerType: ReaderControllerType.controller,
          );
          for (var i = 0; i < pages.length; i++) {
            final png = _createTestPng(width: 10, height: 20, seed: 10 + i);
            await _seedDiskCacheImage(
              url: pages[i].url,
              pngBytes: png,
              width: 10,
              height: 20,
            );
          }
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark().copyWith(platform: TargetPlatform.android),
            home: ComicReaderScreen(
              comic: const ComicSimple(
                id: 71002,
                cover: 'https://img4.wnimg2.cfd/data/pz/fz_c.png',
                title: '自由缩放还原测试',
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
              find.byType(zoomable.ZoomablePositionedList).evaluate().isNotEmpty &&
              _noLoadingIconsInReader(tester),
        );

        // Double-tap to enter underlying ZoomablePositionedList zoom state.
        final tapTarget = const Offset(300, 320);
        await tester.tapAt(tapTarget);
        await tester.pump(const Duration(milliseconds: 50));
        await tester.tapAt(tapTarget);
        await tester.pumpAndSettle();

        final innerTransformFinder = find.descendant(
          of: find.byType(zoomable.ZoomablePositionedList),
          matching: find.byType(Transform),
        );
        final Matrix4 beforeInnerMatrix = tester
            .widget<Transform>(innerTransformFinder.first)
            .transform
            .clone();
        expect(beforeInnerMatrix.getMaxScaleOnAxis(), greaterThan(1.4));
        final beforePage = _readerSliderIndex(tester);

        // Now trigger temporary 2x press-zoom on top of existing zoom, drag, and release.
        final gesture = await tester.startGesture(const Offset(360, 260));
        await tester.pump(const Duration(milliseconds: 320));
        await tester.pump(const Duration(milliseconds: 220));
        expect(_pressZoomScale(tester), closeTo(2.0, 0.01));

        await gesture.moveBy(const Offset(-50, 40));
        await tester.pump();
        await gesture.up();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        // Outer press-zoom is back to identity AND inner zoom/pan/page are exact!
        expect(_pressZoomMatrix(tester).isIdentity(), isTrue);
        final afterInnerMatrix = tester
            .widget<Transform>(innerTransformFinder.first)
            .transform;
        for (var i = 0; i < 16; i++) {
          expect(afterInnerMatrix.storage[i],
              closeTo(beforeInnerMatrix.storage[i], 0.0001));
        }
        expect(_readerSliderIndex(tester), equals(beforePage));
        expect(tester.takeException(), isNull);

        await unmountAndFlush(tester);
      },
    );

    testWidgets(
      'Gallery preserves horizontal swipe page turn, RTL direction, and restores page after press-zoom',
      (tester) async {
        final root = await createTempRoot(tester, 'gallery_rtl_');
        final pages = List<ComicPage>.generate(
          4,
          (i) => ComicPage(
            caption: '${i + 1}.png',
            url: 'https://img4.wnimg2.cfd/data/pz/gal_rtl_$i.png',
          ),
        );

        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await initReaderConfigs(
            readerType: ReaderType.gallery,
            direction: ReaderDirection.rightToLeft,
            controllerType: ReaderControllerType.touchOnce,
          );
          for (var i = 0; i < pages.length; i++) {
            final png = _createTestPng(width: 8, height: 12, seed: 20 + i);
            await _seedDiskCacheImage(
              url: pages[i].url,
              pngBytes: png,
              width: 8,
              height: 12,
            );
          }
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark().copyWith(platform: TargetPlatform.android),
            home: ComicReaderScreen(
              comic: const ComicSimple(
                id: 71003,
                cover: 'https://img4.wnimg2.cfd/data/pz/gal_c.png',
                title: 'RTL 翻页与长按缩放',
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
              find.byType(PhotoView).evaluate().isNotEmpty &&
              _noLoadingIconsInReader(tester),
        );

        // Quick swipe right in RTL mode turns page 0 -> 1 without triggering press-zoom.
        await tester.fling(find.byType(PageView), const Offset(450, 0), 1200);
        await tester.pumpAndSettle();
        expect(_readerSliderIndex(tester), equals(1));
        expect(_pressZoomMatrix(tester).isIdentity(), isTrue);

        // Quick tap in touchOnce mode still toggles fullscreen cleanly
        // (allow PhotoView's DoubleTapGestureRecognizer 300ms disambiguation window).
        await tester.tapAt(const Offset(400, 300));
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pumpAndSettle();
        expect(find.byType(AppBar), findsNothing);
        await tester.tapAt(const Offset(400, 300));
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pumpAndSettle();
        expect(find.byType(AppBar), findsOneWidget);

        // Hold 300ms in touchOnce mode zooms 2x and releasing does NOT toggle fullscreen or turn page.
        final gesture = await tester.startGesture(const Offset(400, 300));
        await tester.pump(const Duration(milliseconds: 320));
        await tester.pump(const Duration(milliseconds: 220));
        expect(_pressZoomScale(tester), closeTo(2.0, 0.01));

        await gesture.moveBy(const Offset(40, 30));
        await tester.pump();
        await gesture.up();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 260));

        expect(_pressZoomMatrix(tester).isIdentity(), isTrue);
        expect(_readerSliderIndex(tester), equals(1));
        expect(find.byType(AppBar), findsOneWidget);
        expect(tester.takeException(), isNull);

        await unmountAndFlush(tester);
      },
    );
  });

  group('More menu preview (no single-image save) & non-reading area preservation', () {
    testWidgets(
      'Single-page offline reader previews current page via More menu without save entry while non-reading ComicImage directly previews or shows extra menus without save',
      (tester) async {
        final root = await createTempRoot(tester, 'more_single_offline_');
        const comicId = 72001;
        late String expectedPage1Path;
        late String standaloneCachedPath;
        const standaloneUrl = 'https://img4.wnimg2.cfd/data/pz/standalone.png';

        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await initReaderConfigs(
            readerType: ReaderType.webtoon,
            controllerType: ReaderControllerType.threeArea,
          );
          standaloneCachedPath = await _seedDiskCacheImage(
            url: standaloneUrl,
            pngBytes: _createTestPng(width: 4, height: 6, seed: 99),
            width: 4,
            height: 6,
          );

          await db.insert('downloads', <String, Object?>{
            'id': comicId,
            'host': host,
            'cover': 'https://img4.wnimg2.cfd/data/pz/off_cover.png',
            'title': '离线更多菜单本',
            'status': downloads_backend.downloadStatusSuccess,
            'cover_download': 1,
            'fetched_info': 1,
            'fetch_page': 1,
            'page_count': 2,
            'page_down': 2,
            'deleting': 0,
            'cover_path': '',
            'labels_json': '[]',
            'tags_json': '[]',
            'description': '',
            'created_at': 1000,
            'updated_at': 1000,
          });
          for (var i = 0; i < 2; i++) {
            final file = File(
              p.join(
                dataDir.path,
                downloads_backend.downloadsDirName,
                '$comicId',
                'pages',
                '${i.toString().padLeft(5, '0')}.png',
              ),
            );
            await file.parent.create(recursive: true);
            await file.writeAsBytes(
              _createTestPng(width: 6, height: 8, seed: 40 + i),
              flush: true,
            );
            if (i == 1) expectedPage1Path = file.path;
            await db.insert('download_pages', <String, Object?>{
              'comic_id': comicId,
              'page_index': i,
              'width': 6,
              'height': 8,
              'format': 'png',
              'path': file.path,
              'url': 'https://img4.wnimg2.cfd/data/pz/off_$i.png',
              'caption': '${i + 1}.png',
              'status': downloads_backend.downloadStatusSuccess,
            });
          }
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark().copyWith(platform: TargetPlatform.android),
            home: ComicReaderScreen(
              comic: ComicSimple(
                id: comicId,
                cover: methods.offlineDownloadCoverUri(comicId),
                title: '离线更多菜单本',
                favouriteId: 0,
              ),
              initRank: 1,
              loadResult: () => methods.offlineDownloadPages(comicId),
            ),
          ),
        );

        await _pumpUntil(
          tester,
          () =>
              find.byIcon(Icons.more_horiz).evaluate().isNotEmpty &&
              _noLoadingIconsInReader(tester),
        );

        // Open More menu -> no single-image save entry, preview current offline page works.
        await tester.tap(find.byIcon(Icons.more_horiz));
        await tester.pumpAndSettle();
        expect(find.text('当前图片（第 2 页）'), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('reader_more_save_image')),
          findsNothing,
        );
        expect(find.text('保存当前图片'), findsNothing);
        expect(find.text('保存图片'), findsNothing);
        expect(
          find.byKey(const ValueKey<String>('reader_more_preview_image')),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(const ValueKey<String>('reader_more_preview_image')),
        );
        await _pumpUntil(
          tester,
          () => find.byType(FilePhotoViewScreen).evaluate().isNotEmpty,
        );
        expect(find.byType(FilePhotoViewScreen), findsOneWidget);
        final preview = tester.widget<FilePhotoViewScreen>(
          find.byType(FilePhotoViewScreen),
        );
        expect(
          File(preview.filePath).resolveSymbolicLinksSync(),
          File(expectedPage1Path).resolveSymbolicLinksSync(),
        );

        // Let the real file decode finish so the indeterminate loading spinner
        // is gone and the long-press hits the actual decoded image.
        await _pumpUntil(
          tester,
          () => find
              .descendant(
                of: find.byType(FilePhotoViewScreen),
                matching: find.byType(CircularProgressIndicator),
              )
              .evaluate()
              .isEmpty,
        );
        expect(find.byIcon(Icons.broken_image), findsNothing);

        // Preview screen long-press has no single-image save menu.
        await tester.longPress(find.byType(PhotoView));
        await tester.pumpAndSettle();
        expect(find.text('请选择'), findsNothing);
        expect(find.text('保存图片'), findsNothing);

        // Non-reading area ComicImage without extra menus directly opens preview without dialog.
        await unmountAndFlush(tester);
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: Center(
                child: ComicImage(
                  url: standaloneUrl,
                  width: 160,
                  height: 240,
                ),
              ),
            ),
          ),
        );
        await _pumpUntil(tester, () => find.byType(Image).evaluate().isNotEmpty);
        await tester.longPress(find.byType(ComicImage));
        await _pumpUntil(
          tester,
          () => find.byType(FilePhotoViewScreen).evaluate().isNotEmpty,
        );
        expect(find.text('请选择'), findsNothing);
        expect(find.text('保存图片'), findsNothing);
        expect(find.byType(FilePhotoViewScreen), findsOneWidget);
        final standalonePreview = tester.widget<FilePhotoViewScreen>(
          find.byType(FilePhotoViewScreen),
        );
        expect(
          File(standalonePreview.filePath).resolveSymbolicLinksSync(),
          File(standaloneCachedPath).resolveSymbolicLinksSync(),
        );

        // Non-reading area ComicImage with extra menus keeps dialog with preview + extra menu and no save.
        await unmountAndFlush(tester);
        var extraMenuTriggered = false;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Center(
                child: ComicImage(
                  url: standaloneUrl,
                  width: 160,
                  height: 240,
                  addLongPressMenus: [
                    TextMenu('删除收藏', () {
                      extraMenuTriggered = true;
                    }),
                  ],
                ),
              ),
            ),
          ),
        );
        await _pumpUntil(tester, () => find.byType(Image).evaluate().isNotEmpty);
        await tester.longPress(find.byType(ComicImage));
        await tester.pumpAndSettle();
        expect(find.text('请选择'), findsOneWidget);
        expect(find.text('预览图片'), findsOneWidget);
        expect(find.text('删除收藏'), findsOneWidget);
        expect(find.text('保存图片'), findsNothing);
        await tester.tap(find.text('删除收藏'));
        await tester.pumpAndSettle();
        expect(extraMenuTriggered, isTrue);

        await tester.longPress(find.byType(ComicImage));
        await tester.pumpAndSettle();
        await tester.tap(find.text('预览图片'));
        await _pumpUntil(
          tester,
          () => find.byType(FilePhotoViewScreen).evaluate().isNotEmpty,
        );
        expect(find.byType(FilePhotoViewScreen), findsOneWidget);

        await unmountAndFlush(tester);
      },
    );

    testWidgets(
      'TwoPageGallery More menu offers actual visible pages for preview (LTR, RTL, and single-page odd last spread) without save entry',
      (tester) async {
        final root = await createTempRoot(tester, 'more_twopage_');
        final pages = List<ComicPage>.generate(
          5,
          (i) => ComicPage(
            caption: '${i + 1}.png',
            url: 'https://img4.wnimg2.cfd/data/pz/tp_menu_$i.png',
          ),
        );
        final cachedPaths = <String>[];

        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await initReaderConfigs(
            readerType: ReaderType.twoPageGallery,
            twoPageDir: TwoPageDirection.rightToLeft,
            controllerType: ReaderControllerType.controller,
          );
          for (var i = 0; i < pages.length; i++) {
            final png = _createTestPng(width: 6, height: 9, seed: 50 + i);
            cachedPaths.add(
              await _seedDiskCacheImage(
                url: pages[i].url,
                pngBytes: png,
                width: 6,
                height: 9,
              ),
            );
          }
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark().copyWith(platform: TargetPlatform.android),
            home: ComicReaderScreen(
              comic: const ComicSimple(
                id: 72002,
                cover: 'https://img4.wnimg2.cfd/data/pz/tp_c.png',
                title: '双页菜单测试本',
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
              find.byType(PhotoView).evaluate().isNotEmpty &&
              find.byIcon(Icons.more_horiz).evaluate().isNotEmpty,
        );

        // Spread 0 in RTL shows Left = Page 2 (index 1), Right = Page 1 (index 0).
        await tester.tap(find.byIcon(Icons.more_horiz));
        await tester.pumpAndSettle();
        expect(find.text('当前图片（左页 · 第 2 页 / 右页 · 第 1 页）'), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('reader_more_save_image')),
          findsNothing,
        );
        expect(find.text('保存当前图片'), findsNothing);
        expect(find.text('选择要保存的图片'), findsNothing);

        await tester.tap(
          find.byKey(const ValueKey<String>('reader_more_preview_image')),
        );
        await tester.pumpAndSettle();
        expect(find.text('选择要预览的图片'), findsOneWidget);
        expect(find.text('左页 · 第 2 页'), findsOneWidget);
        expect(find.text('右页 · 第 1 页'), findsOneWidget);

        // Choose Left page (Page 2 -> index 1).
        await tester.tap(find.text('左页 · 第 2 页'));
        await _pumpUntil(
          tester,
          () => find.byType(FilePhotoViewScreen).evaluate().isNotEmpty,
        );
        expect(find.byType(FilePhotoViewScreen), findsOneWidget);
        final leftPreview = tester.widget<FilePhotoViewScreen>(
          find.byType(FilePhotoViewScreen),
        );
        expect(p.normalize(leftPreview.filePath), p.normalize(cachedPaths[1]));

        // Reopen at odd last spread (index 4 -> only Page 5 exists!).
        await unmountAndFlush(tester);
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark().copyWith(platform: TargetPlatform.android),
            home: ComicReaderScreen(
              comic: const ComicSimple(
                id: 72002,
                cover: 'https://img4.wnimg2.cfd/data/pz/tp_c.png',
                title: '双页菜单测试本',
                favouriteId: 0,
              ),
              initRank: 4,
              loadResult: () async => ComicPagesResult(pages: pages),
            ),
          ),
        );

        await _pumpUntil(
          tester,
          () =>
              find.byType(PhotoView).evaluate().isNotEmpty &&
              find.byIcon(Icons.more_horiz).evaluate().isNotEmpty,
        );

        await tester.tap(find.byIcon(Icons.more_horiz));
        await tester.pumpAndSettle();
        expect(find.text('当前图片（第 5 页）'), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('reader_more_save_image')),
          findsNothing,
        );
        expect(find.text('保存当前图片'), findsNothing);

        // Preview opens Page 5 directly without showing a phantom 6th page!
        await tester.tap(
          find.byKey(const ValueKey<String>('reader_more_preview_image')),
        );
        await _pumpUntil(
          tester,
          () => find.byType(FilePhotoViewScreen).evaluate().isNotEmpty,
        );
        expect(find.text('选择要预览的图片'), findsNothing);
        expect(find.byType(FilePhotoViewScreen), findsOneWidget);
        final preview = tester.widget<FilePhotoViewScreen>(
          find.byType(FilePhotoViewScreen),
        );
        expect(p.normalize(preview.filePath), p.normalize(cachedPaths[4]));

        await unmountAndFlush(tester);
      },
    );
  });

  group('Guards: accidental triggers, interruptions, reduce motion & zero child rebuilds', () {
    testWidgets(
      'AppBar, bottom bar, in-list Next-Ep button, and active dragging never trigger press-zoom',
      (tester) async {
        final root = await createTempRoot(tester, 'guards_ui_');
        final pages = <ComicPage>[
          const ComicPage(
            caption: '1.png',
            url: 'https://img4.wnimg2.cfd/data/pz/guard_0.png',
          ),
        ];

        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await initReaderConfigs(
            readerType: ReaderType.webtoon,
            controllerType: ReaderControllerType.controller,
          );
          await _seedDiskCacheImage(
            url: pages[0].url,
            pngBytes: _createTestPng(width: 20, height: 10, seed: 70),
            width: 20,
            height: 10,
          );
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark().copyWith(platform: TargetPlatform.android),
            home: ComicReaderScreen(
              comic: const ComicSimple(
                id: 73001,
                cover: 'https://img4.wnimg2.cfd/data/pz/g_c.png',
                title: '防误触测试本',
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
              find.text('结束阅读').evaluate().isNotEmpty &&
              _noLoadingIconsInReader(tester),
        );

        // 1. Holding AppBar title for 500ms must NOT trigger press-zoom.
        final appBarGesture = await tester.startGesture(
          tester.getCenter(find.byType(AppBar)),
        );
        await tester.pump(const Duration(milliseconds: 500));
        expect(_pressZoomMatrix(tester).isIdentity(), isTrue);
        await appBarGesture.up();
        await tester.pump();

        // 2. Holding in-list Next-Ep ("结束阅读") button for 500ms must NOT trigger press-zoom.
        final nextEpGesture = await tester.startGesture(
          tester.getCenter(find.text('结束阅读')),
        );
        await tester.pump(const Duration(milliseconds: 500));
        expect(_pressZoomMatrix(tester).isIdentity(), isTrue);
        await nextEpGesture.cancel();
        await tester.pump();

        // 3. Moving beyond slop before 300ms cancels arming cleanly.
        final scrollGesture = await tester.startGesture(const Offset(300, 220));
        await tester.pump(const Duration(milliseconds: 100));
        await scrollGesture.moveBy(const Offset(0, -40));
        await tester.pump(const Duration(milliseconds: 400));
        expect(_pressZoomMatrix(tester).isIdentity(), isTrue);
        await scrollGesture.up();
        await tester.pump();

        expect(tester.takeException(), isNull);
        await unmountAndFlush(tester);
      },
    );

    testWidgets(
      'Second finger, pointer cancel, lifecycle pause, and route exit all restore cleanly without leaked timers',
      (tester) async {
        final controller = ReaderPressZoomController();
        var childBuilds = 0;

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark().copyWith(platform: TargetPlatform.android),
            home: Scaffold(
              body: ReaderPressZoom(
                controller: controller,
                child: Builder(
                  builder: (context) {
                    childBuilds++;
                    return Container(color: Colors.blueGrey);
                  },
                ),
              ),
            ),
          ),
        );
        expect(childBuilds, equals(1));

        // 1. Second finger before 300ms aborts arming cleanly.
        final p1 = await tester.startGesture(const Offset(200, 200), pointer: 1);
        await tester.pump(const Duration(milliseconds: 150));
        final p2 = await tester.startGesture(const Offset(260, 200), pointer: 2);
        await tester.pump(const Duration(milliseconds: 300));
        expect(controller.isActive, isFalse);
        expect(controller.currentScale, closeTo(1.0, 0.001));
        await p2.up();
        await p1.up();
        await tester.pump();

        // 2. Second finger AFTER press-zoom is active restores cleanly.
        final p3 = await tester.startGesture(const Offset(200, 200), pointer: 3);
        await tester.pump(const Duration(milliseconds: 320));
        await tester.pump(const Duration(milliseconds: 220));
        expect(controller.currentScale, closeTo(2.0, 0.01));

        final p4 = await tester.startGesture(const Offset(300, 220), pointer: 4);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 260));
        expect(controller.isActive, isFalse);
        expect(controller.isTransforming, isFalse);
        await p4.up();
        await p3.up();
        await tester.pump();

        // 3. Pointer cancel while zoomed restores smoothly to identity.
        final p5 = await tester.startGesture(const Offset(220, 240), pointer: 5);
        await tester.pump(const Duration(milliseconds: 320));
        await tester.pump(const Duration(milliseconds: 220));
        expect(controller.currentScale, closeTo(2.0, 0.01));
        await p5.cancel();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 260));
        expect(controller.isTransforming, isFalse);

        // 4. App lifecycle pause while zoomed resets immediately to identity.
        final p6 = await tester.startGesture(const Offset(220, 240), pointer: 6);
        await tester.pump(const Duration(milliseconds: 320));
        await tester.pump(const Duration(milliseconds: 220));
        expect(controller.currentScale, closeTo(2.0, 0.01));
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump();
        expect(controller.isTransforming, isFalse);
        expect(controller.currentScale, closeTo(1.0, 0.001));
        await p6.up();
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await tester.pump();

        // Zero child rebuilds across all zoom/drag/restore cycles!
        expect(childBuilds, equals(1));

        // 5. Unmount mid-arming leaves zero pending timers or exceptions.
        final p7 = await tester.startGesture(const Offset(220, 240), pointer: 7);
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 400));
        await p7.cancel();
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Respects disableAnimations (instant zoom/restore) and stays inactive on non-Android platforms',
      (tester) async {
        final controller = ReaderPressZoomController();

        // Reduced animations enabled on Android -> instant snap at 300ms & on release.
        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: MaterialApp(
              theme: ThemeData.dark().copyWith(platform: TargetPlatform.android),
              home: Scaffold(
                body: ReaderPressZoom(
                  controller: controller,
                  child: const SizedBox.expand(),
                ),
              ),
            ),
          ),
        );

        final g1 = await tester.startGesture(const Offset(200, 250));
        await tester.pump(const Duration(milliseconds: 300));
        expect(controller.currentScale, closeTo(2.0, 0.001));
        await g1.up();
        await tester.pump();
        expect(controller.currentScale, closeTo(1.0, 0.001));
        expect(controller.isTransforming, isFalse);

        // Non-Android (Windows) -> press-zoom stays disabled.
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark().copyWith(platform: TargetPlatform.windows),
            home: Scaffold(
              body: ReaderPressZoom(
                controller: controller,
                child: const SizedBox.expand(),
              ),
            ),
          ),
        );
        final g2 = await tester.startGesture(const Offset(200, 250));
        await tester.pump(const Duration(milliseconds: 500));
        expect(controller.isActive, isFalse);
        expect(controller.currentScale, closeTo(1.0, 0.001));
        await g2.up();
        await tester.pump();
      },
    );

    testWidgets(
      'AI reader pages scale cleanly as a single unit inside ReaderPressZoom without re-decoding',
      (tester) async {
        final root = await createTempRoot(tester, 'ai_press_zoom_');
        const pageUrl = 'https://img4.wnimg2.cfd/data/pz/ai_p0.png';
        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await initReaderConfigs(
            readerType: ReaderType.webtoon,
            controllerType: ReaderControllerType.controller,
          );
          await _seedDiskCacheImage(
            url: pageUrl,
            pngBytes: _createTestPng(width: 8, height: 12, seed: 88),
            width: 8,
            height: 12,
          );
        });

        final fakeClient = _NoopAiClient();
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark().copyWith(platform: TargetPlatform.android),
            home: AiReaderScope(
              aid: 74001,
              clientFactory: (_) => fakeClient,
              child: Scaffold(
                body: ReaderPressZoom(
                  child: const ComicImage(
                    url: pageUrl,
                    width: 240,
                    height: 360,
                    upscale: true,
                    enableLongPressMenu: false,
                  ),
                ),
              ),
            ),
          ),
        );

        await _pumpUntil(
          tester,
          () =>
              find.byType(RawImage).evaluate().isNotEmpty &&
              tester.widget<RawImage>(find.byType(RawImage)).image != null,
        );
        final rawBefore = tester.widget<RawImage>(find.byType(RawImage)).image;
        expect(rawBefore, isNotNull);

        final gesture = await tester.startGesture(const Offset(120, 180));
        await tester.pump(const Duration(milliseconds: 320));
        await tester.pump(const Duration(milliseconds: 220));
        expect(_pressZoomScale(tester), closeTo(2.0, 0.01));

        // Same decoded ui.Image instance -> zero re-decoding!
        final rawDuring = tester.widget<RawImage>(find.byType(RawImage)).image;
        expect(identical(rawDuring, rawBefore), isTrue);

        await gesture.up();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 260));
        expect(_pressZoomMatrix(tester).isIdentity(), isTrue);
        final rawAfter = tester.widget<RawImage>(find.byType(RawImage)).image;
        expect(identical(rawAfter, rawBefore), isTrue);

        await unmountAndFlush(tester);
      },
    );
  });
}

class _NoopAiClient implements AiReaderClient {
  @override
  Future<Map<String, dynamic>> status(AiKind kind) async =>
      const <String, dynamic>{'ok': 1, 'state': 'none'};

  @override
  Future<Map<String, dynamic>> request(
    AiKind kind, {
    String? style = 'default',
    bool pool = false,
  }) async =>
      const <String, dynamic>{'ok': 1, 'state': 'none'};

  @override
  Future<Map<String, dynamic>> result(AiKind kind) async =>
      const <String, dynamic>{'ok': 1, 'pages': <String, dynamic>{}};

  @override
  void close() {}
}

Matrix4 _pressZoomMatrix(WidgetTester tester) {
  final finder = find.byKey(kReaderPressZoomTransformKey);
  expect(finder, findsOneWidget);
  return tester.widget<Transform>(finder).transform;
}

double _pressZoomScale(WidgetTester tester) {
  return _pressZoomMatrix(tester).getMaxScaleOnAxis();
}

int? _readerSliderIndex(WidgetTester tester) {
  final sliderFinder = find.descendant(
    of: find.byType(ComicReaderScreen),
    matching: find.byType(FlutterSlider),
  );
  if (sliderFinder.evaluate().isEmpty) {
    return null;
  }
  final values = tester.widget<FlutterSlider>(sliderFinder.first).values;
  if (values.isEmpty) {
    return null;
  }
  return values.first.round();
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
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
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
