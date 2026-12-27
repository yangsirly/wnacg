import 'dart:convert' show jsonEncode, utf8;
import 'dart:io';
import 'dart:typed_data' show Uint8List;

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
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
import 'package:wnacg/screens/components/reader_chapter_transition_card.dart';

import '../tool/synthetic_png.dart';

final class _BlockAllHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw const SocketException('Offline test forbids HTTP.');
  }
}

String _pagesHtml(List<String> urls) {
  final urlsJson = jsonEncode(urls);
  return 'mReader.initData({"page_url":$urlsJson});';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final tempDirs = <Directory>[];
  HttpOverrides? previousHttpOverrides;

  Future<Directory> createTempRoot(WidgetTester tester, String suffix) async {
    final dir = await tester.runAsync(
      () => Directory.systemTemp.createTemp('wnacg_transition_$suffix'),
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
    ReaderControllerType controllerType = ReaderControllerType.threeArea,
    ReaderBackgroundColor background = ReaderBackgroundColor.black,
    bool showChapterTransition = true,
  }) async {
    await methods.saveProperty(k: 'host', v: 'https://test.wnacg.invalid');
    await methods.saveProperty(
      k: readerTypePropertyKey(direction),
      v: readerType.toString(),
    );
    await methods.saveProperty(k: 'readerDirection', v: direction.toString());
    await methods.saveProperty(
      k: 'reader_controller_type',
      v: controllerType.toString(),
    );
    await methods.saveProperty(
      k: 'reader_slider_position',
      v: ReaderSliderPosition.bottom.toString(),
    );
    await methods.saveProperty(k: readerBackgroundProperty, v: background.name);
    await methods.saveProperty(
      k: readerShowChapterTransitionProperty,
      v: showChapterTransition.toString(),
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
    await downloads_backend.stopDownloads();
    downloads_backend.resetDownloadManagerConfig();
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

  group('ReaderChapterTransitionCard contrast and final-chapter layout', () {
    testWidgets(
      'adapts surface, border, and foreground across black, gray, and white reader backgrounds',
      (tester) async {
        for (final bg in <Color>[
          Colors.black,
          readerBackgroundGrayColor,
          Colors.white,
        ]) {
          final palette = ReaderCanvasPalette.fromBackground(bg);
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: ReaderCanvasScope(
                  palette: palette,
                  child: const ReaderChapterTransitionCard(
                    currentChapterTitle: '第 1 话 序章',
                    nextChapterTitle: '第 2 话 旅途',
                    hasNextChapter: true,
                    nextChapterDownloaded: true,
                    fullViewport: true,
                  ),
                ),
              ),
            ),
          );
          final card = tester.widget<Material>(
            find.byKey(
              const ValueKey<String>('reader_chapter_transition_card'),
            ),
          );
          expect(card.color, palette.surface);
          expect(
            find.byKey(
              const ValueKey<String>('reader_transition_downloaded_badge'),
            ),
            findsOneWidget,
          );
          expect(find.text('已下载'), findsOneWidget);
          expect(find.text('第 1 话 序章'), findsOneWidget);
          expect(find.text('第 2 话 旅途'), findsOneWidget);
        }
      },
    );
  });

  group('Inline chapter transition across Gallery, TwoPageGallery, and WebToon', () {
    testWidgets(
      'Gallery mode: tap-zone advance shows transition page with 已下载 badge, clamps history, and second advance opens next chapter',
      (tester) async {
        final root = await createTempRoot(tester, 'gallery_next_');
        const ch1 = ComicSimple(
          id: 97001,
          cover: '',
          title: '第 1 话 启程',
          favouriteId: 0,
        );
        const ch2 = ComicSimple(
          id: 97002,
          cover: '',
          title: '第 2 话 相遇',
          favouriteId: 0,
        );
        final ch1Pages = <ComicPage>[
          const ComicPage(
            caption: '1.png',
            url: 'https://img4.wnimg2.cfd/data/tr/1_0.png',
          ),
          const ComicPage(
            caption: '2.png',
            url: 'https://img4.wnimg2.cfd/data/tr/1_1.png',
          ),
        ];
        final ch2Pages = <ComicPage>[
          const ComicPage(
            caption: '1.png',
            url: 'https://img4.wnimg2.cfd/data/tr/2_0.png',
          ),
        ];
        final png = encodeSolidRgbaPng(
          width: 24,
          height: 32,
          r: 40,
          g: 80,
          b: 120,
        );

        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await initConfigs(
            readerType: ReaderType.gallery,
            direction: ReaderDirection.leftToRight,
            controllerType: ReaderControllerType.threeArea,
          );
          for (final page in [...ch1Pages, ...ch2Pages]) {
            await seedDiskCacheImage(
              url: page.url,
              pngBytes: png,
              width: 24,
              height: 32,
            );
          }
          // Mark ch2 as locally downloaded so 已下载 badge appears.
          final now = DateTime.now().millisecondsSinceEpoch;
          await db.insert('downloads', <String, Object?>{
            'id': ch2.id,
            'host': 'https://test.wnacg.invalid',
            'title': ch2.title,
            'cover': '',
            'cover_path': '',
            'cover_download': 1,
            'fetched_info': 1,
            'fetch_page': 1,
            'labels_json': '[]',
            'tags_json': '[]',
            'description': '',
            'page_count': 1,
            'page_down': 1,
            'status': downloads_backend.downloadStatusSuccess,
            'deleting': 0,
            'created_at': now,
            'updated_at': now,
          });
        });

        site.setSiteHttpClient(
          MockClient((http.Request req) async {
            if (req.url.path == '/photos-item-aid-${ch2.id}.html') {
              return http.Response(
                _pagesHtml(ch2Pages.map((e) => e.url).toList()),
                200,
              );
            }
            return http.Response('not found', 404);
          }),
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark().copyWith(platform: TargetPlatform.android),
            home: ComicReaderScreen(
              comic: ch1,
              chapters: const <ComicSimple>[ch1, ch2],
              chapterIndex: 0,
              initRank: 1, // Start on last page (index 1 of 2)
              loadResult: () async => ComicPagesResult(pages: ch1Pages),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 60)),
        );
        // Dismiss 2-second tap-zone hint overlay timer and flush download badge state.
        await tester.pump(const Duration(seconds: 3));

        // Corner pill should be hidden when transition page is enabled.
        expect(find.text('下一章'), findsOneWidget); // Bottom bar button only.

        // Tap right zone (next) from last page -> enters transition slot.
        final size = tester.getSize(find.byType(ComicReaderScreen));
        await tester.tapAt(Offset(size.width * 0.9, size.height * 0.5));
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey<String>('reader_chapter_transition_page')),
          findsOneWidget,
        );
        expect(find.text('第 1 话 启程'), findsWidgets);
        expect(find.text('第 2 话 相遇'), findsOneWidget);
        expect(find.text('已下载'), findsOneWidget);

        // Progress in history stays within 0 .. pages.length - 1 (i.e. <= 1).
        final rank = await tester.runAsync(() => methods.loadViewLog(ch1.id));
        if (rank != null) {
          expect(rank, lessThanOrEqualTo(1));
        }

        // Second tap-zone advance from transition slot opens ch2!
        await tester.tapAt(Offset(size.width * 0.9, size.height * 0.5));
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pumpAndSettle();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 60)),
        );
        await tester.pumpAndSettle();
        expect(find.text('第 2 话 相遇'), findsWidgets);

        await tester.pump(const Duration(seconds: 5));
        await unmountAndFlush(tester);
      },
    );

    testWidgets(
      'TwoPageGallery final chapter shows 已是最后一章, does not auto-close on advance, and 结束阅读 fires onCompletion',
      (tester) async {
        final root = await createTempRoot(tester, 'twopage_final_');
        const ch = ComicSimple(
          id: 97010,
          cover: '',
          title: '最终话 完结',
          favouriteId: 0,
        );
        final pages = <ComicPage>[
          const ComicPage(
            caption: '1.png',
            url: 'https://img4.wnimg2.cfd/data/tr/tp_0.png',
          ),
          const ComicPage(
            caption: '2.png',
            url: 'https://img4.wnimg2.cfd/data/tr/tp_1.png',
          ),
        ];
        final png = encodeSolidRgbaPng(
          width: 24,
          height: 32,
          r: 80,
          g: 50,
          b: 100,
        );

        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await initConfigs(
            readerType: ReaderType.twoPageGallery,
            direction: ReaderDirection.leftToRight,
            controllerType: ReaderControllerType.threeArea,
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

        var completed = 0;
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark().copyWith(platform: TargetPlatform.android),
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () {
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => ComicReaderScreen(
                          comic: ch,
                          initRank: 0,
                          completionWorkId: ch.id,
                          onCompletion: () => completed++,
                          loadResult: () async =>
                              ComicPagesResult(pages: pages),
                        ),
                      ),
                    );
                  },
                  child: const Text('OPEN'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('OPEN'));
        await tester.pumpAndSettle();
        // Dismiss 2-second tap-zone hint overlay timer.
        await tester.pump(const Duration(seconds: 3));

        // Advance from the single spread (2 pages) to the transition page.
        final size = tester.getSize(find.byType(ComicReaderScreen));
        await tester.tapAt(Offset(size.width * 0.9, size.height * 0.5));
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pumpAndSettle();

        expect(
          find.byKey(
            const ValueKey<String>('reader_transition_last_chapter_notice'),
          ),
          findsOneWidget,
        );
        expect(find.text('已是最后一章'), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('reader_transition_next_button')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey<String>('reader_transition_finish_button')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('reader_transition_return_button')),
          findsOneWidget,
        );

        // Advancing again on a final chapter must NOT auto-close the reader.
        await tester.tapAt(Offset(size.width * 0.9, size.height * 0.5));
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pumpAndSettle();
        expect(find.byType(ComicReaderScreen), findsOneWidget);
        expect(completed, 0);

        // Tapping 结束阅读 invokes onCompletion and closes reader.
        await tester.tap(
          find.byKey(const ValueKey<String>('reader_transition_finish_button')),
        );
        await tester.pumpAndSettle();
        expect(completed, 1);
        expect(find.byType(ComicReaderScreen), findsNothing);
        expect(find.text('OPEN'), findsOneWidget);

        await unmountAndFlush(tester);
      },
    );

    testWidgets(
      'WebToon mode shows previous-chapter header and transition card with 已下载 badge, and setting toggle disables them',
      (tester) async {
        final root = await createTempRoot(tester, 'webtoon_tr_');
        const ch1 = ComicSimple(
          id: 97021,
          cover: '',
          title: '第 1 话 前篇',
          favouriteId: 0,
        );
        const ch2 = ComicSimple(
          id: 97022,
          cover: '',
          title: '第 2 话 中篇',
          favouriteId: 0,
        );
        const ch3 = ComicSimple(
          id: 97023,
          cover: '',
          title: '第 3 话 后篇',
          favouriteId: 0,
        );
        final pages = <ComicPage>[
          const ComicPage(
            caption: '1.png',
            url: 'https://img4.wnimg2.cfd/data/tr/wt_0.png',
          ),
        ];
        final png = encodeSolidRgbaPng(
          width: 40,
          height: 60,
          r: 90,
          g: 110,
          b: 80,
        );

        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await initConfigs(
            readerType: ReaderType.webtoon,
            direction: ReaderDirection.topToBottom,
            controllerType: ReaderControllerType.controller,
          );
          await seedDiskCacheImage(
            url: pages.first.url,
            pngBytes: png,
            width: 40,
            height: 60,
          );
          final now = DateTime.now().millisecondsSinceEpoch;
          await db.insert('downloads', <String, Object?>{
            'id': ch3.id,
            'host': 'https://test.wnacg.invalid',
            'title': ch3.title,
            'cover': '',
            'cover_path': '',
            'cover_download': 1,
            'fetched_info': 1,
            'fetch_page': 1,
            'labels_json': '[]',
            'tags_json': '[]',
            'description': '',
            'page_count': 1,
            'page_down': 1,
            'status': downloads_backend.downloadStatusSuccess,
            'deleting': 0,
            'created_at': now,
            'updated_at': now,
          });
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
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 60)),
        );
        await tester.pump();

        // Scroll up slightly to reveal previous-chapter header above page 0.
        await tester.drag(find.byType(ComicReaderScreen), const Offset(0, 300));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('reader_webtoon_prev_ep_header')),
          findsOneWidget,
        );
        expect(find.text('第 1 话 前篇'), findsOneWidget);

        // Scroll down to reveal inline transition card with next chapter & 已下载 badge.
        for (
          var i = 0;
          i < 6 &&
              find
                  .byKey(
                    const ValueKey<String>('reader_chapter_transition_card'),
                  )
                  .evaluate()
                  .isEmpty;
          i++
        ) {
          await tester.drag(
            find.byType(ComicReaderScreen),
            const Offset(0, -400),
          );
          await tester.pumpAndSettle();
        }
        expect(
          find.byKey(const ValueKey<String>('reader_chapter_transition_card')),
          findsOneWidget,
        );
        expect(find.text('第 3 话 后篇'), findsOneWidget);
        expect(find.text('已下载'), findsOneWidget);

        // Toggle 显示章节过渡页 OFF in reader settings panel -> legacy footer returns.
        await tester.tap(find.byIcon(Icons.more_horiz));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey<String>('reader_setting_tab_controls')),
        );
        await tester.pumpAndSettle();
        final toggleFinder = find.byKey(
          const ValueKey<String>('reader_setting_show_chapter_transition'),
        );
        await tester.drag(
          find.byKey(const ValueKey<String>('reader_setting_sheet')),
          const Offset(0, -250),
        );
        await tester.pumpAndSettle();
        final sheetListScrollable = find.descendant(
          of: find.descendant(
            of: find.byKey(const ValueKey<String>('reader_setting_sheet')),
            matching: find.byType(ListView),
          ),
          matching: find.byType(Scrollable),
        ).first;
        await tester.scrollUntilVisible(
          toggleFinder,
          150,
          scrollable: sheetListScrollable,
          maxScrolls: 15,
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.descendant(of: toggleFinder, matching: find.byType(Switch)),
        );
        await tester.pumpAndSettle();
        expect(currentReaderShowChapterTransition, isFalse);

        // Dismiss settings sheet -> transition card replaced by legacy button.
        await tester.tapAt(const Offset(20, 20));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('reader_chapter_transition_card')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey<String>('reader_webtoon_next_ep_button')),
          findsOneWidget,
        );

        await unmountAndFlush(tester);
      },
    );
  });
}
