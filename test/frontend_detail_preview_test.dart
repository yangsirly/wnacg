import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/cache.dart' show ImageRequestCancelToken;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/screens/components/detail_preview.dart';

void main() {
  test('preview reader index refuses ambiguous and missing image matches', () {
    const thumb = site.ComicPreviewThumbnail(
      photoId: 17,
      url: 'https://images.example.com/data/t/fixture/04.webp',
    );
    const first = ComicPage(
      caption: 'first',
      url: 'https://images.example.com/data/fixture/01.webp',
    );
    const exact = ComicPage(
      caption: 'fourth',
      url: 'https://images.example.com/data/fixture/04.webp?sign=fixture',
    );
    expect(resolveDetailPreviewPageIndex(thumb, [first, exact]), 1);
    expect(resolveDetailPreviewPageIndex(thumb, [first]), isNull);
    expect(resolveDetailPreviewPageIndex(thumb, [first, exact, exact]), isNull);
  });

  test(
    'preview resolver handles live CDN resize/prefix/encoding and verified divergent stems while failing closed',
    () {
      const resizedPages = <ComicPage>[
        ComicPage(
          caption: '',
          url:
              'https://img4.wnimg2.cfd/data/2588/65/page%20%5B1%5D.jpg.w1200.webp?verify=v1',
        ),
        ComicPage(
          caption: '',
          url:
              'https://img4.wnimg2.cfd/data/2588/65/002.png.W800.WEBP?verify=v2',
        ),
      ];
      expect(
        resolveDetailPreviewPageIndex(
          const site.ComicPreviewThumbnail(
            photoId: 101,
            url: 'https://t1.wnacg.site/t/data/2588/65/page%20%5b1%5d.jpg',
          ),
          resizedPages,
        ),
        0,
      );
      expect(
        resolveDetailPreviewPageIndex(
          const site.ComicPreviewThumbnail(
            photoId: 102,
            url: 'https://t4.wnimg2.cfd/data/t/2588/65/002.webp',
          ),
          resizedPages,
        ),
        1,
      );

      // Live wnacg divergent opaque 17-digit thumb stem vs 4-digit page stem.
      const livePages = <ComicPage>[
        ComicPage(
          caption: '',
          url: 'https://img2.wnimg2.cfd/data/2026/05/0001.webp?verify=s0',
        ),
        ComicPage(
          caption: '',
          url: 'https://img2.wnimg2.cfd/data/2026/05/0002.webp?verify=s1',
        ),
        ComicPage(
          caption: '',
          url: 'https://img2.wnimg2.cfd/data/2026/05/0003.jpg?verify=s2',
        ),
      ];
      expect(
        resolveDetailPreviewPageIndex(
          const site.ComicPreviewThumbnail(
            photoId: 201,
            url: 'https://t4.wnimg2.cfd/data/t/2026/05/17654321098765432.jpg',
            label: '0003',
            pageIndex: 2,
          ),
          livePages,
        ),
        2,
      );
      // Missing verified pageIndex fails closed even on live divergent stem.
      expect(
        resolveDetailPreviewPageIndex(
          const site.ComicPreviewThumbnail(
            photoId: 201,
            url: 'https://t4.wnimg2.cfd/data/t/2026/05/17654321098765432.jpg',
            label: '0003',
          ),
          livePages,
        ),
        isNull,
      );
      // Synthetic mismatched stem fails closed even with pageIndex set.
      expect(
        resolveDetailPreviewPageIndex(
          const site.ComicPreviewThumbnail(
            photoId: 202,
            url: 'https://t4.wnimg2.cfd/data/t/2026/05/missing.webp',
            pageIndex: 1,
          ),
          livePages,
        ),
        isNull,
      );
    },
  );

  test(
    'preview resolver rejects conflicting numeric labels and same-stem extension ambiguity',
    () {
      const pages = <ComicPage>[
        ComicPage(
          caption: '',
          url: 'https://img2.wnimg2.cfd/data/2026/05/0001.webp?verify=s0',
        ),
        ComicPage(
          caption: '',
          url: 'https://img2.wnimg2.cfd/data/2026/05/0002.webp?verify=s1',
        ),
        ComicPage(
          caption: '',
          url: 'https://img2.wnimg2.cfd/data/2026/05/0003.jpg?verify=s2',
        ),
        ComicPage(
          caption: '',
          url: 'https://img2.wnimg2.cfd/data/2026/05/0004.webp?verify=s3',
        ),
      ];
      const opaque =
          'https://t4.wnimg2.cfd/data/t/2026/05/17654321098765432.webp';

      expect(
        resolveDetailPreviewPageIndex(
          const site.ComicPreviewThumbnail(
            photoId: 301,
            url: opaque,
            label: '0002',
            pageIndex: 1,
          ),
          pages,
        ),
        1,
      );
      expect(
        resolveDetailPreviewPageIndex(
          const site.ComicPreviewThumbnail(
            photoId: 302,
            url: opaque,
            label: '0004',
            pageIndex: 1,
          ),
          pages,
        ),
        isNull,
      );
      expect(
        resolveDetailPreviewPageIndex(
          const site.ComicPreviewThumbnail(
            photoId: 303,
            url: opaque,
            label: '0002',
            pageIndex: 0,
          ),
          pages,
        ),
        isNull,
      );
      const reorderedPages = <ComicPage>[
        ComicPage(
          caption: '',
          url: 'https://img2.wnimg2.cfd/data/2026/05/0001.webp?verify=s0',
        ),
        ComicPage(
          caption: '',
          url: 'https://img2.wnimg2.cfd/data/2026/05/0004.webp?verify=s3',
        ),
        ComicPage(
          caption: '',
          url: 'https://img2.wnimg2.cfd/data/2026/05/0003.jpg?verify=s2',
        ),
        ComicPage(
          caption: '',
          url: 'https://img2.wnimg2.cfd/data/2026/05/0002.webp?verify=s1',
        ),
      ];
      expect(
        resolveDetailPreviewPageIndex(
          const site.ComicPreviewThumbnail(
            photoId: 304,
            url: opaque,
            label: '0002',
            pageIndex: 1,
          ),
          reorderedPages,
        ),
        isNull,
      );
      const sameStemPages = <ComicPage>[
        ComicPage(
          caption: '',
          url: 'https://img2.wnimg2.cfd/data/2026/05/0001.webp?verify=s0',
        ),
        ComicPage(
          caption: '',
          url: 'https://img2.wnimg2.cfd/data/2026/05/0002.webp?verify=s1',
        ),
        ComicPage(
          caption: '',
          url: 'https://img2.wnimg2.cfd/data/2026/05/0002.jpg?verify=s2',
        ),
      ];
      expect(
        resolveDetailPreviewPageIndex(
          const site.ComicPreviewThumbnail(
            photoId: 305,
            url: opaque,
            label: '0002',
            pageIndex: 1,
          ),
          sameStemPages,
        ),
        isNull,
      );
    },
  );

  testWidgets(
    'cover and row viewport gate at most two preview slots and cancel offscreen work',
    (tester) async {
      tester.view.physicalSize = const Size(320, 230);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final cover = ValueNotifier(false);
      final scrollController = ScrollController();
      addTearDown(cover.dispose);
      addTearDown(scrollController.dispose);
      final dir = await tester.runAsync(
        () => Directory.systemTemp.createTemp('frontend_preview_rows_'),
      );
      if (dir == null) fail('Could not prepare isolated image storage');
      final file = File('${dir.path}${Platform.pathSeparator}tiny.png');
      addTearDown(() async {
        await dir.delete(recursive: true);
      });
      await tester.runAsync(
        () => file.writeAsBytes(
          base64Decode(
            'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAACklEQVR4nGMAA'
            'QAABQABDQottAAAAABJRU5ErkJggg==',
          ),
        ),
      );

      final urls = List<String>.generate(
        6,
        (i) => 'https://thumbs.example.com/fixture/$i.webp',
      );
      final ready = CacheImageResult(localPath: file.path, width: 1, height: 1);
      final requested = <String>[];
      final inFlightSecondRow = <String, ImageRequestCancelToken>{};
      final completions = <Completer<CacheImageResult>>[];

      Future<CacheImageResult> load(String url, ImageRequestCancelToken token) {
        requested.add(url);
        if (urls.take(3).contains(url)) return Future.value(ready);
        inFlightSecondRow[url] = token;
        final completion = Completer<CacheImageResult>();
        completions.add(completion);
        return completion.future;
      }

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              controller: scrollController,
              child: Column(
                children: [
                  const SizedBox(height: 120),
                  DetailPreview(
                    preview: site.ComicPreviewResult(
                      comicId: 81,
                      thumbnails: List<site.ComicPreviewThumbnail>.generate(
                        urls.length,
                        (i) => site.ComicPreviewThumbnail(
                          photoId: i + 1,
                          url: urls[i],
                        ),
                      ),
                    ),
                    coverSettled: cover,
                    onOpenPage: (_) =>
                        fail('Passive viewing must not open a page'),
                    imageLoaderForTest: load,
                  ),
                  const SizedBox(height: 300),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final viewport = tester.getRect(find.byType(SingleChildScrollView));
      final row1 = tester.getRect(
        find.byKey(const Key('DETAIL_PREVIEW_TILE_1')),
      );
      final row2 = tester.getRect(
        find.byKey(const Key('DETAIL_PREVIEW_TILE_4')),
      );
      expect(row1.overlaps(viewport), isTrue);
      expect(row2.top, greaterThanOrEqualTo(viewport.bottom));
      expect(requested, isEmpty);

      cover.value = true;
      await tester.pumpAndSettle();
      expect(requested, unorderedEquals(urls.take(3)));

      scrollController.jumpTo(row2.top - viewport.top);
      await tester.pumpAndSettle();
      expect(inFlightSecondRow.keys, unorderedEquals(urls.skip(3).take(2)));
      expect(
        inFlightSecondRow.values.every((token) => !token.isCancelled),
        true,
      );

      scrollController.jumpTo(0);
      await tester.pumpAndSettle();
      expect(
        inFlightSecondRow.values.every((token) => token.isCancelled),
        true,
      );
      for (final completion in completions) {
        completion.complete(ready);
      }
      await tester.pumpAndSettle();
      expect(requested, unorderedEquals(urls.take(5)));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'single-page cover-only and empty original lists settle without retry loop',
    (tester) async {
      final cover = ValueNotifier<bool>(true);
      addTearDown(cover.dispose);

      var loadCalls = 0;
      const coverThumbUrl = 'https://images.example.com/data/t/82/01.webp';
      const coverFullUrl = 'https://images.example.com/data/82/01.webp';

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DetailPreview(
              preview: site.ComicPreviewResult(
                comicId: 82,
                thumbnails: const <site.ComicPreviewThumbnail>[],
                coverUrl: coverThumbUrl,
              ),
              coverSettled: cover,
              onOpenPage: (_) => fail('Must not open thumbnail page'),
              loadOriginalPages: () async {
                loadCalls++;
                return const ComicPagesResult(
                  pages: <ComicPage>[
                    ComicPage(caption: '1', url: coverFullUrl),
                  ],
                );
              },
              onOpenOriginalPage: (_, _) => fail('No remaining original page'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(detailPreviewOriginalButtonKey), findsOneWidget);
      expect(find.text('加载预览图'), findsOneWidget);
      expect(find.text('重试'), findsNothing);

      await tester.tap(find.byKey(detailPreviewOriginalButtonKey));
      await tester.pumpAndSettle();

      expect(loadCalls, 1);
      expect(find.byKey(detailPreviewOriginalButtonKey), findsNothing);
      expect(find.text('重试'), findsNothing);
      expect(find.byKey(detailPreviewGridKey), findsNothing);

      // Real fetch error shows retry without exposing raw exception text, then
      // settles cleanly if retry returns no remaining pages.
      var retryCalls = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DetailPreview(
              preview: site.ComicPreviewResult(
                comicId: 83,
                thumbnails: const <site.ComicPreviewThumbnail>[],
              ),
              coverSettled: cover,
              onOpenPage: (_) {},
              loadOriginalPages: () async {
                retryCalls++;
                if (retryCalls == 1) {
                  throw StateError('raw-secret-network-error');
                }
                return const ComicPagesResult(pages: <ComicPage>[]);
              },
              onOpenOriginalPage: (_, _) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(detailPreviewOriginalButtonKey));
      await tester.pumpAndSettle();
      expect(retryCalls, 1);
      expect(find.text('重试'), findsOneWidget);
      expect(find.textContaining('raw-secret-network-error'), findsNothing);

      await tester.tap(find.byKey(detailPreviewOriginalButtonKey));
      await tester.pumpAndSettle();
      expect(retryCalls, 2);
      expect(find.byKey(detailPreviewOriginalButtonKey), findsNothing);
      expect(find.text('重试'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'empty-thumbnail original reveal preserves page order and real page numbers',
    (tester) async {
      tester.view.physicalSize = const Size(360, 480);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final dir = await tester.runAsync(
        () => Directory.systemTemp.createTemp('frontend_preview_n04_'),
      );
      if (dir == null) fail('Could not prepare isolated image storage');
      final file = File('${dir.path}${Platform.pathSeparator}tiny.png');
      addTearDown(() async {
        PaintingBinding.instance.imageCache.clear();
        PaintingBinding.instance.imageCache.clearLiveImages();
        if (await dir.exists()) {
          await dir.delete(recursive: true);
        }
      });
      await tester.runAsync(
        () => file.writeAsBytes(
          base64Decode(
            'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAACklEQVR4nGMAA'
            'QAABQABDQottAAAAABJRU5ErkJggg==',
          ),
        ),
      );
      final ready = CacheImageResult(localPath: file.path, width: 1, height: 1);

      final cover = ValueNotifier<bool>(true);
      addTearDown(cover.dispose);

      // Case 1: cover is page 2 (index 1) and page 3 (index 2) has empty URL.
      var loadCalls = 0;
      final openedIndices = <int>[];
      const pages = ComicPagesResult(
        pages: <ComicPage>[
          ComicPage(
            caption: '1',
            url: 'https://images.example.com/data/84/01.webp',
          ),
          ComicPage(
            caption: '2',
            url: 'https://images.example.com/data/84/02.webp',
          ),
          ComicPage(caption: '3', url: '   '),
          ComicPage(
            caption: '4',
            url: 'https://images.example.com/data/84/04.webp',
          ),
          ComicPage(
            caption: '5',
            url: 'https://images.example.com/data/84/05.webp',
          ),
        ],
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: DetailPreview(
                preview: site.ComicPreviewResult(
                  comicId: 84,
                  thumbnails: const <site.ComicPreviewThumbnail>[],
                  coverUrl: 'https://images.example.com/data/t/84/02.webp',
                ),
                coverSettled: cover,
                onOpenPage: (_) => fail('Must open original page'),
                loadOriginalPages: () async {
                  loadCalls++;
                  return pages;
                },
                onOpenOriginalPage: (_, index) => openedIndices.add(index),
                imageLoaderForTest: (_, _) =>
                    Future<CacheImageResult>.value(ready),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('加载预览图'), findsOneWidget);
      await tester.tap(find.byKey(detailPreviewOriginalButtonKey));
      await tester.pumpAndSettle();
      expect(loadCalls, 1);
      expect(find.text('第 1 页'), findsOneWidget);
      expect(find.text('加载第 4 页'), findsOneWidget);

      await tester.tap(find.byKey(detailPreviewOriginalButtonKey));
      await tester.pumpAndSettle();
      expect(loadCalls, 1);
      expect(find.text('第 4 页'), findsOneWidget);
      expect(find.text('加载第 5 页'), findsOneWidget);

      await tester.tap(find.byKey(detailPreviewOriginalButtonKey));
      await tester.pumpAndSettle();
      expect(loadCalls, 1);
      expect(find.text('第 5 页'), findsOneWidget);
      expect(find.byKey(detailPreviewOriginalButtonKey), findsNothing);

      final t0 = find.byKey(
        const ValueKey<String>('DETAIL_PREVIEW_TILE_original-0'),
      );
      final t3 = find.byKey(
        const ValueKey<String>('DETAIL_PREVIEW_TILE_original-3'),
      );
      final t4 = find.byKey(
        const ValueKey<String>('DETAIL_PREVIEW_TILE_original-4'),
      );
      expect(tester.getRect(t0).left, lessThan(tester.getRect(t3).left));
      expect(tester.getRect(t3).left, lessThan(tester.getRect(t4).left));

      await tester.tap(t0);
      await tester.tap(t3);
      await tester.tap(t4);
      expect(openedIndices, <int>[0, 3, 4]);

      // Case 2: cover is page 1 (index 0) -> first revealed tile is page 2.
      final coverFirstOpened = <int>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: DetailPreview(
                preview: site.ComicPreviewResult(
                  comicId: 85,
                  thumbnails: const <site.ComicPreviewThumbnail>[],
                  coverUrl: 'https://images.example.com/data/t/85/01.webp',
                ),
                coverSettled: cover,
                onOpenPage: (_) {},
                loadOriginalPages: () async => const ComicPagesResult(
                  pages: <ComicPage>[
                    ComicPage(
                      caption: '1',
                      url: 'https://images.example.com/data/85/01.webp',
                    ),
                    ComicPage(
                      caption: '2',
                      url: 'https://images.example.com/data/85/02.webp',
                    ),
                    ComicPage(
                      caption: '3',
                      url: 'https://images.example.com/data/85/03.webp',
                    ),
                  ],
                ),
                onOpenOriginalPage: (_, index) => coverFirstOpened.add(index),
                imageLoaderForTest: (_, _) =>
                    Future<CacheImageResult>.value(ready),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(detailPreviewOriginalButtonKey));
      await tester.pumpAndSettle();
      expect(find.text('第 2 页'), findsOneWidget);
      expect(find.text('加载第 3 页'), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey<String>('DETAIL_PREVIEW_TILE_original-1')),
      );
      expect(coverFirstOpened, <int>[1]);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
