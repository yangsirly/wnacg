import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/cache.dart' show ImageRequestCancelToken;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/screens/components/detail_preview.dart';
import 'package:wnacg/screens/components/series_detail_preview.dart';

const String _originA = 'https://www.wnacg.buzz';
const String _originB = 'https://www.wnacg.site';

class _RejectHttp extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      throw const SocketException('Offline test must not access network');
}

http.Response _utf8Html(String body) => http.Response.bytes(
  utf8.encode(body),
  200,
  headers: const <String, String>{'content-type': 'text/html; charset=utf-8'},
);

String _previewCard(String href, String src) =>
    '''
<li class="gallary_item">
  <div class="pic_box"><a href="$href"><img src="$src" /></a></div>
</li>
''';

String _pagesScriptHtml(int aid, List<String> pageUrls) {
  final payload = jsonEncode(<String, Object>{
    'aid': aid,
    'page_caption': List<String>.generate(
      pageUrls.length,
      (index) => '第${index + 1}页',
    ),
    'page_url': pageUrls,
  });
  return '<!doctype html><html><body>'
      '<script>mReader.initData($payload);</script>'
      '</body></html>';
}

site.ComicDetailResult _chapterDetail({
  required int chapterId,
  List<site.ComicPreviewThumbnail> thumbnails =
      const <site.ComicPreviewThumbnail>[],
  List<ComicSimple> chapters = const <ComicSimple>[],
  bool isSeries = false,
  String? coverUrl,
  bool includePreview = true,
}) {
  return site.ComicDetailResult(
    info: const ComicInfoResult(
      comicInfo: ComicInfo(
        labels: <String>[],
        tags: <String>[],
        description: '',
      ),
      uploader: Uploader(name: '测试上传者'),
    ),
    chapters: FetchComicResult(comics: chapters, currentPage: 1, maxPage: 1),
    preview: includePreview
        ? site.ComicPreviewResult(
            comicId: chapterId,
            thumbnails: thumbnails,
            isSeries: isSeries,
            chapterCount: chapters.length,
            coverUrl: coverUrl,
          )
        : null,
  );
}

Future<CacheImageResult> _createTinyImageResult(WidgetTester tester) async {
  final dir = await tester.runAsync(
    () => Directory.systemTemp.createTemp('series_detail_preview_img_'),
  );
  if (dir == null) {
    fail('Could not create temporary image directory');
  }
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
  return CacheImageResult(localPath: file.path, width: 1, height: 1);
}

void main() {
  HttpOverrides? previousOverrides;

  setUp(() {
    previousOverrides = HttpOverrides.current;
    HttpOverrides.global = _RejectHttp();
    host_config.host = _originA;
    site.setSiteHttpClient(null);
  });

  tearDown(() {
    site.setSiteHttpClient(null);
    HttpOverrides.global = previousOverrides;
  });

  testWidgets(
    'loads first child once after cover settles, enforces CDN/non-page rules, and opens exact matched page',
    (tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final ready = await _createTinyImageResult(tester);
      final cover = ValueNotifier<bool>(false);
      addTearDown(cover.dispose);

      final requests = <String>[];
      final client = MockClient((request) async {
        requests.add('${request.url.origin}${request.url.path}');
        if (request.url.origin == _originA &&
            request.url.path == '/photos-index-aid-101.html') {
          final cards = StringBuffer()
            ..write(
              _previewCard(
                '/photos-view-id-1000.html',
                'https://t1.wnacg.buzz/data/t/101/cover.webp',
              ),
            )
            ..write(
              _previewCard(
                '/photos-view-id-1001.html',
                'https://t1.wnacg.buzz/data/t/101/02.webp',
              ),
            )
            ..write(
              _previewCard(
                '/photos-view-id-1002.html',
                '//img4.wnimg2.cfd/data/t/101/04.webp',
              ),
            )
            ..write(
              _previewCard(
                '/photos-view-id-1003.html',
                'https://wnacg.buzz/data/t/101/05.webp',
              ),
            )
            ..write(
              _previewCard(
                '/photos-view-id-1004.html',
                'https://t2.wnacg.buzz/data/t/101/06.webp',
              ),
            )
            ..write(
              _previewCard(
                '/photos-view-id-1005.html',
                'https://evil.example.net/data/t/101/99.webp',
              ),
            );
          return _utf8Html('''
<html><body>
  <div class="uwconn"><label>頁數：6P</label></div>
  <div class="uwuinfo"><p>上传者</p></div>
  <div class="uwthumb"><img src="//t1.wnacg.buzz/data/t/101/cover.webp" /></div>
  <div id="chapter_list" class="gallary_wrap"><ul>
    ${_previewCard('/photos-view-id-2001.html', 'https://t1.wnacg.buzz/data/t/101/ch.webp')}
  </ul></div>
  <div class="ar_wrap gallary_wrap"><ul>
    ${_previewCard('/photos-view-id-2002.html', 'https://t1.wnacg.buzz/data/t/101/ad.webp')}
  </ul></div>
  <div class="gallary_wrap"><ul class="cc">$cards</ul></div>
</body></html>
''');
        }
        if (request.url.origin == _originA &&
            request.url.path == '/photos-item-aid-101.html') {
          return _utf8Html(
            _pagesScriptHtml(101, const <String>[
              'https://img4.wnimg2.cfd/data/101/cover.webp?sign=s0',
              'https://img4.wnimg2.cfd/data/101/02.webp?sign=s1',
              'https://img4.wnimg2.cfd/data/101/03.webp?sign=s2',
              'https://img4.wnimg2.cfd/data/101/04.webp?sign=s3',
              'https://img4.wnimg2.cfd/data/101/05.webp?sign=s4',
              'https://img4.wnimg2.cfd/data/101/06.webp?sign=s5',
            ]),
          );
        }
        fail('Unexpected synthetic request: ${request.url}');
      });
      site.setSiteHttpClient(client);
      addTearDown(client.close);

      final opened = <(ComicPagesResult, int)>[];
      final loadedImages = <String>[];

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: SeriesDetailPreview(
                key: const ValueKey<String>('series-preview-0-1-101'),
                chapterId: 101,
                coverSettled: cover,
                enabled: true,
                onOpen: (pages, index) => opened.add((pages, index)),
                imageLoaderForTest: (url, _) {
                  loadedImages.add(url);
                  return Future<CacheImageResult>.value(ready);
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(requests, isEmpty);
      expect(find.byKey(detailPreviewGridKey), findsNothing);

      cover.value = true;
      await tester.pumpAndSettle();

      expect(requests, equals(<String>['$_originA/photos-index-aid-101.html']));
      expect(find.byKey(detailPreviewGridKey), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('DETAIL_PREVIEW_TILE_1000')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey<String>('DETAIL_PREVIEW_TILE_1005')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey<String>('DETAIL_PREVIEW_TILE_2001')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey<String>('DETAIL_PREVIEW_TILE_2002')),
        findsNothing,
      );

      final t1 = tester.getRect(
        find.byKey(const ValueKey<String>('DETAIL_PREVIEW_TILE_1001')),
      );
      final t2 = tester.getRect(
        find.byKey(const ValueKey<String>('DETAIL_PREVIEW_TILE_1002')),
      );
      final t3 = tester.getRect(
        find.byKey(const ValueKey<String>('DETAIL_PREVIEW_TILE_1003')),
      );
      final t4 = tester.getRect(
        find.byKey(const ValueKey<String>('DETAIL_PREVIEW_TILE_1004')),
      );
      expect(t1.top, closeTo(t2.top, 0.1));
      expect(t2.top, closeTo(t3.top, 0.1));
      expect(t4.top, greaterThan(t1.bottom));
      expect(
        loadedImages,
        isNot(contains('https://evil.example.net/data/t/101/99.webp')),
      );

      // No-op hostEvent with unchanged host must not trigger extra requests.
      host_config.hostEvent.broadcast();
      await tester.pumpAndSettle();
      expect(requests, hasLength(1));

      // Tapping tile 1002 matches page index 3 (04.webp), never guessed index 1.
      await tester.tap(
        find.byKey(const ValueKey<String>('DETAIL_PREVIEW_TILE_1002')),
      );
      await tester.pumpAndSettle();

      expect(
        requests,
        equals(<String>[
          '$_originA/photos-index-aid-101.html',
          '$_originA/photos-item-aid-101.html',
        ]),
      );
      expect(opened, hasLength(1));
      expect(opened.single.$2, 3);
      expect(opened.single.$1.pages, hasLength(6));

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'deduplicates rapid taps, refuses guessed or ambiguous page indices, and recovers after page load error',
    (tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final ready = await _createTinyImageResult(tester);
      final cover = ValueNotifier<bool>(true);
      addTearDown(cover.dispose);

      var pageCalls = 0;
      late Future<ComicPagesResult> Function(int chapterId) pageHandler;
      final opened = <int>[];
      final feedbacks = <String>[];

      final firstPageCompleter = Completer<ComicPagesResult>();
      pageHandler = (_) {
        pageCalls++;
        return firstPageCompleter.future;
      };

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: SeriesDetailPreview(
                key: const ValueKey<String>('series-preview-0-1-102'),
                chapterId: 102,
                coverSettled: cover,
                enabled: true,
                onOpen: (_, index) => opened.add(index),
                loadChapterDetailForTest: (id) async => _chapterDetail(
                  chapterId: id,
                  thumbnails: const <site.ComicPreviewThumbnail>[
                    site.ComicPreviewThumbnail(
                      photoId: 1,
                      url: 'https://t1.wnacg.buzz/data/t/102/01.webp',
                    ),
                    site.ComicPreviewThumbnail(
                      photoId: 2,
                      url: 'https://t1.wnacg.buzz/data/t/102/missing.webp',
                    ),
                    site.ComicPreviewThumbnail(
                      photoId: 3,
                      url: 'https://t1.wnacg.buzz/data/t/102/dup.webp',
                    ),
                  ],
                ),
                loadChapterPagesForTest: (id) => pageHandler(id),
                imageLoaderForTest: (_, _) =>
                    Future<CacheImageResult>.value(ready),
                onFeedbackForTest: feedbacks.add,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Rapid taps while first page fetch is in-flight must dedup to 1 fetch.
      await tester.tap(
        find.byKey(const ValueKey<String>('DETAIL_PREVIEW_TILE_1')),
      );
      await tester.tap(
        find.byKey(const ValueKey<String>('DETAIL_PREVIEW_TILE_2')),
      );
      await tester.tap(
        find.byKey(const ValueKey<String>('DETAIL_PREVIEW_TILE_1')),
      );
      await tester.pump();
      expect(pageCalls, 1);

      firstPageCompleter.complete(
        const ComicPagesResult(
          pages: <ComicPage>[
            ComicPage(
              caption: '1',
              url: 'https://img4.wnimg2.cfd/data/102/00.webp',
            ),
            ComicPage(
              caption: '2',
              url: 'https://img4.wnimg2.cfd/data/102/01.webp?sign=ok',
            ),
            ComicPage(
              caption: '3',
              url: 'https://img4.wnimg2.cfd/data/102/dup.webp',
            ),
            ComicPage(
              caption: '4',
              url: 'https://img4.wnimg2.cfd/data/102/dup.webp',
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();
      expect(opened, equals(<int>[1]));

      // Missing match refuses guessing index.
      pageHandler = (_) async {
        pageCalls++;
        return const ComicPagesResult(
          pages: <ComicPage>[
            ComicPage(
              caption: '1',
              url: 'https://img4.wnimg2.cfd/data/102/01.webp',
            ),
            ComicPage(
              caption: '2',
              url: 'https://img4.wnimg2.cfd/data/102/dup.webp',
            ),
            ComicPage(
              caption: '3',
              url: 'https://img4.wnimg2.cfd/data/102/dup.webp',
            ),
          ],
        );
      };
      await tester.tap(
        find.byKey(const ValueKey<String>('DETAIL_PREVIEW_TILE_2')),
      );
      await tester.pumpAndSettle();
      expect(opened, equals(<int>[1]));
      expect(feedbacks, contains('暂无法确认预览对应的页面'));

      // Ambiguous duplicate match also refuses guessing index.
      feedbacks.clear();
      await tester.tap(
        find.byKey(const ValueKey<String>('DETAIL_PREVIEW_TILE_3')),
      );
      await tester.pumpAndSettle();
      expect(opened, equals(<int>[1]));
      expect(feedbacks, contains('暂无法确认预览对应的页面'));

      // Page load failure surfaces generic feedback and allows a later retry tap.
      feedbacks.clear();
      pageHandler = (_) async {
        pageCalls++;
        throw StateError('raw-pages-secret');
      };
      await tester.tap(
        find.byKey(const ValueKey<String>('DETAIL_PREVIEW_TILE_1')),
      );
      await tester.pumpAndSettle();
      expect(opened, equals(<int>[1]));
      expect(feedbacks, equals(<String>['暂无法打开预览对应的页面']));

      pageHandler = (_) async {
        pageCalls++;
        return const ComicPagesResult(
          pages: <ComicPage>[
            ComicPage(
              caption: '1',
              url: 'https://img4.wnimg2.cfd/data/102/01.webp',
            ),
          ],
        );
      };
      await tester.tap(
        find.byKey(const ValueKey<String>('DETAIL_PREVIEW_TILE_1')),
      );
      await tester.pumpAndSettle();
      expect(opened, equals(<int>[1, 0]));
      expect(pageCalls, 5);

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'ignores stale metadata and stale page-open results when switching chapters or disabling',
    (tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final ready = await _createTinyImageResult(tester);
      final cover = ValueNotifier<bool>(true);
      addTearDown(cover.dispose);

      final detail201 = Completer<site.ComicDetailResult>();
      final detail202 = Completer<site.ComicDetailResult>();
      final pages202 = Completer<ComicPagesResult>();
      final opened = <int>[];

      Widget buildApp({required int chapterId, required bool enabled}) {
        return MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: SeriesDetailPreview(
                chapterId: chapterId,
                coverSettled: cover,
                enabled: enabled,
                onOpen: (_, index) => opened.add(index),
                loadChapterDetailForTest: (id) {
                  if (id == 201) return detail201.future;
                  if (id == 202) return detail202.future;
                  return Future<site.ComicDetailResult>.value(
                    _chapterDetail(
                      chapterId: id,
                      thumbnails: <site.ComicPreviewThumbnail>[
                        site.ComicPreviewThumbnail(
                          photoId: 303,
                          url: 'https://t1.wnacg.buzz/data/t/$id/01.webp',
                        ),
                      ],
                    ),
                  );
                },
                loadChapterPagesForTest: (id) {
                  if (id == 202) return pages202.future;
                  return Future<ComicPagesResult>.value(
                    ComicPagesResult(
                      pages: <ComicPage>[
                        ComicPage(
                          caption: '1',
                          url: 'https://img4.wnimg2.cfd/data/$id/01.webp',
                        ),
                      ],
                    ),
                  );
                },
                imageLoaderForTest: (_, _) =>
                    Future<CacheImageResult>.value(ready),
              ),
            ),
          ),
        );
      }

      await tester.pumpWidget(buildApp(chapterId: 201, enabled: true));
      await tester.pump();
      await tester.pump();

      // Switch to chapter 202 while 201 is still in flight.
      await tester.pumpWidget(buildApp(chapterId: 202, enabled: true));
      await tester.pump();
      await tester.pump();

      detail202.complete(
        _chapterDetail(
          chapterId: 202,
          thumbnails: const <site.ComicPreviewThumbnail>[
            site.ComicPreviewThumbnail(
              photoId: 2021,
              url: 'https://t1.wnacg.buzz/data/t/202/01.webp',
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('DETAIL_PREVIEW_TILE_2021')),
        findsOneWidget,
      );

      // Late completion for 201 must never overwrite 202.
      detail201.complete(
        _chapterDetail(
          chapterId: 201,
          thumbnails: const <site.ComicPreviewThumbnail>[
            site.ComicPreviewThumbnail(
              photoId: 2011,
              url: 'https://t1.wnacg.buzz/data/t/201/01.webp',
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('DETAIL_PREVIEW_TILE_2021')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('DETAIL_PREVIEW_TILE_2011')),
        findsNothing,
      );

      // Start opening tile on 202, then switch to 203 before pages resolve.
      await tester.tap(
        find.byKey(const ValueKey<String>('DETAIL_PREVIEW_TILE_2021')),
      );
      await tester.pump();

      await tester.pumpWidget(buildApp(chapterId: 203, enabled: true));
      await tester.pumpAndSettle();

      pages202.complete(
        const ComicPagesResult(
          pages: <ComicPage>[
            ComicPage(
              caption: '1',
              url: 'https://img4.wnimg2.cfd/data/202/01.webp',
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();
      expect(opened, isEmpty);
      expect(
        find.byKey(const ValueKey<String>('DETAIL_PREVIEW_TILE_303')),
        findsOneWidget,
      );

      // Disabling preview blocks taps immediately.
      await tester.pumpWidget(buildApp(chapterId: 203, enabled: false));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey<String>('DETAIL_PREVIEW_TILE_303')),
      );
      await tester.pumpAndSettle();
      expect(opened, isEmpty);

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'enforces host switch and non-current route guards for metadata and opens',
    (tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final ready = await _createTinyImageResult(tester);
      final cover = ValueNotifier<bool>(true);
      addTearDown(cover.dispose);

      var detailCalls = 0;
      var pageCalls = 0;
      final firstDetailCompleter = Completer<site.ComicDetailResult>();
      final pageCompleter = Completer<ComicPagesResult>();
      final opened = <int>[];
      late BuildContext pageContext;

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) {
              pageContext = context;
              return Scaffold(
                body: SingleChildScrollView(
                  child: SeriesDetailPreview(
                    key: const ValueKey<String>('series-preview-0-1-301'),
                    chapterId: 301,
                    coverSettled: cover,
                    enabled: true,
                    onOpen: (_, index) => opened.add(index),
                    loadChapterDetailForTest: (id) {
                      detailCalls++;
                      if (detailCalls == 1) return firstDetailCompleter.future;
                      return Future<site.ComicDetailResult>.value(
                        _chapterDetail(
                          chapterId: id,
                          thumbnails: const <site.ComicPreviewThumbnail>[
                            site.ComicPreviewThumbnail(
                              photoId: 3011,
                              url: 'https://t1.wnacg.buzz/data/t/301/01.webp',
                            ),
                          ],
                        ),
                      );
                    },
                    loadChapterPagesForTest: (_) {
                      pageCalls++;
                      return pageCompleter.future;
                    },
                    imageLoaderForTest: (_, _) =>
                        Future<CacheImageResult>.value(ready),
                  ),
                ),
              );
            },
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(detailCalls, 1);

      // Push another route while initial metadata is in-flight.
      unawaited(
        Navigator.of(pageContext).push(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Text('OtherRoute')),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Completing stale metadata while off-route must be discarded.
      firstDetailCompleter.complete(
        _chapterDetail(
          chapterId: 301,
          thumbnails: const <site.ComicPreviewThumbnail>[
            site.ComicPreviewThumbnail(
              photoId: 9999,
              url: 'https://t1.wnacg.buzz/data/t/301/stale.webp',
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();

      // Pop back -> loads cleanly once and renders active tile 3011.
      Navigator.of(pageContext).pop();
      await tester.pumpAndSettle();
      expect(detailCalls, 2);
      expect(
        find.byKey(const ValueKey<String>('DETAIL_PREVIEW_TILE_3011')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('DETAIL_PREVIEW_TILE_9999')),
        findsNothing,
      );

      // Tap tile, then switch host before pages return -> must not call onOpen.
      await tester.tap(
        find.byKey(const ValueKey<String>('DETAIL_PREVIEW_TILE_3011')),
      );
      await tester.pump();
      expect(pageCalls, 1);

      host_config.host = _originB;
      host_config.hostEvent.broadcast();
      await tester.pump();

      pageCompleter.complete(
        const ComicPagesResult(
          pages: <ComicPage>[
            ComicPage(
              caption: '1',
              url: 'https://img4.wnimg2.cfd/data/301/01.webp',
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();
      expect(opened, isEmpty);

      // Further taps under stale host must trigger zero page loads.
      await tester.tap(
        find.byKey(const ValueKey<String>('DETAIL_PREVIEW_TILE_3011')),
      );
      await tester.pumpAndSettle();
      expect(pageCalls, 1);
      expect(opened, isEmpty);

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'keeps in-flight metadata across a transient dialog without duplicate fetch',
    (tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final ready = await _createTinyImageResult(tester);
      final cover = ValueNotifier<bool>(true);
      addTearDown(cover.dispose);

      var detailCalls = 0;
      final firstDetailCompleter = Completer<site.ComicDetailResult>();
      final opened = <int>[];
      late BuildContext pageContext;

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) {
              pageContext = context;
              return Scaffold(
                body: SingleChildScrollView(
                  child: SeriesDetailPreview(
                    key: const ValueKey<String>('series-preview-0-1-701'),
                    chapterId: 701,
                    coverSettled: cover,
                    enabled: true,
                    onOpen: (_, index) => opened.add(index),
                    loadChapterDetailForTest: (id) {
                      detailCalls++;
                      if (detailCalls == 1) return firstDetailCompleter.future;
                      return Future<site.ComicDetailResult>.value(
                        _chapterDetail(
                          chapterId: id,
                          thumbnails: const <site.ComicPreviewThumbnail>[
                            site.ComicPreviewThumbnail(
                              photoId: 7011,
                              url: 'https://t1.wnacg.buzz/data/t/701/01.webp',
                            ),
                          ],
                        ),
                      );
                    },
                    loadChapterPagesForTest: (_) async =>
                        const ComicPagesResult(
                          pages: <ComicPage>[
                            ComicPage(
                              caption: '1',
                              url: 'https://img4.wnimg2.cfd/data/701/01.webp',
                            ),
                          ],
                        ),
                    imageLoaderForTest: (_, _) =>
                        Future<CacheImageResult>.value(ready),
                  ),
                ),
              );
            },
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(detailCalls, 1);

      unawaited(
        showDialog<void>(
          context: pageContext,
          builder: (_) => const AlertDialog(title: Text('TransientDialog')),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('TransientDialog'), findsOneWidget);

      // Completing while the dialog overlays the screen must settle once.
      firstDetailCompleter.complete(
        _chapterDetail(
          chapterId: 701,
          thumbnails: const <site.ComicPreviewThumbnail>[
            site.ComicPreviewThumbnail(
              photoId: 7011,
              url: 'https://t1.wnacg.buzz/data/t/701/01.webp',
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();
      expect(detailCalls, 1);

      Navigator.of(pageContext).pop();
      await tester.pumpAndSettle();
      expect(detailCalls, 1);
      expect(
        find.byKey(const ValueKey<String>('DETAIL_PREVIEW_TILE_7011')),
        findsOneWidget,
      );

      // A later dialog open/close cycle must not refetch metadata either.
      unawaited(
        showDialog<void>(
          context: pageContext,
          builder: (_) => const AlertDialog(title: Text('SecondDialog')),
        ),
      );
      await tester.pumpAndSettle();
      Navigator.of(pageContext).pop();
      await tester.pumpAndSettle();
      expect(detailCalls, 1);
      expect(opened, isEmpty);

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'blocks metadata and image loads when offstage or ticker-disabled, then loads once revealed',
    (tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final ready = await _createTinyImageResult(tester);
      final cover = ValueNotifier<bool>(true);
      addTearDown(cover.dispose);

      var detailCalls = 0;
      final imageRequests = <String>[];

      Widget buildHiddenTree({
        required bool offstage,
        required bool tickerEnabled,
      }) {
        return MaterialApp(
          home: Scaffold(
            body: Offstage(
              offstage: offstage,
              child: TickerMode(
                enabled: tickerEnabled,
                child: SingleChildScrollView(
                  child: SeriesDetailPreview(
                    key: const ValueKey<String>('series-preview-0-1-401'),
                    chapterId: 401,
                    coverSettled: cover,
                    enabled: true,
                    onOpen: (_, _) {},
                    loadChapterDetailForTest: (id) async {
                      detailCalls++;
                      return _chapterDetail(
                        chapterId: id,
                        thumbnails: const <site.ComicPreviewThumbnail>[
                          site.ComicPreviewThumbnail(
                            photoId: 4011,
                            url: 'https://t1.wnacg.buzz/data/t/401/01.webp',
                          ),
                        ],
                      );
                    },
                    imageLoaderForTest: (url, _) {
                      imageRequests.add(url);
                      return Future<CacheImageResult>.value(ready);
                    },
                  ),
                ),
              ),
            ),
          ),
        );
      }

      // Offstage=true blocks metadata fetch completely.
      await tester.pumpWidget(
        buildHiddenTree(offstage: true, tickerEnabled: true),
      );
      await tester.pumpAndSettle();
      expect(detailCalls, 0);
      expect(imageRequests, isEmpty);

      // TickerMode disabled also blocks metadata fetch.
      await tester.pumpWidget(
        buildHiddenTree(offstage: false, tickerEnabled: false),
      );
      await tester.pumpAndSettle();
      expect(detailCalls, 0);
      expect(imageRequests, isEmpty);

      // Revealing widget triggers a single metadata load and thumbnail load.
      await tester.pumpWidget(
        buildHiddenTree(offstage: false, tickerEnabled: true),
      );
      await tester.pumpAndSettle();
      expect(detailCalls, 1);
      expect(
        imageRequests,
        equals(<String>['https://t1.wnacg.buzz/data/t/401/01.webp']),
      );

      // Direct DetailPreview inside Offstage cancels in-flight image requests.
      final cancelTokenBox = <ImageRequestCancelToken>[];
      final pendingImage = Completer<CacheImageResult>();
      final directPreview = site.ComicPreviewResult(
        comicId: 402,
        thumbnails: const <site.ComicPreviewThumbnail>[
          site.ComicPreviewThumbnail(
            photoId: 4021,
            url: 'https://t1.wnacg.buzz/data/t/402/01.webp',
          ),
        ],
      );
      Widget buildDirectDetailPreview(bool offstage) {
        return MaterialApp(
          home: Scaffold(
            body: Offstage(
              offstage: offstage,
              child: SingleChildScrollView(
                child: DetailPreview(
                  preview: directPreview,
                  coverSettled: cover,
                  onOpenPage: (_) {},
                  imageLoaderForTest: (_, token) {
                    cancelTokenBox.add(token);
                    return pendingImage.future;
                  },
                ),
              ),
            ),
          ),
        );
      }

      await tester.pumpWidget(buildDirectDetailPreview(false));
      await tester.pump();
      await tester.pump();
      expect(cancelTokenBox, hasLength(1));
      expect(cancelTokenBox.single.isCancelled, isFalse);

      await tester.pumpWidget(buildDirectDetailPreview(true));
      await tester.pump();
      expect(cancelTokenBox.single.isCancelled, isTrue);
      pendingImage.complete(ready);
      await tester.pumpAndSettle();

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'never recurses into nested series and uses bounded manual original fallback when no thumbnails exist',
    (tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final ready = await _createTinyImageResult(tester);
      final cover = ValueNotifier<bool>(true);
      addTearDown(cover.dispose);

      // 1. Non-positive chapterId issues zero requests.
      var invalidCalls = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SeriesDetailPreview(
              chapterId: 0,
              coverSettled: cover,
              enabled: true,
              onOpen: (_, _) => fail('Invalid chapter must not open'),
              loadChapterDetailForTest: (_) async {
                invalidCalls++;
                return _chapterDetail(chapterId: 0);
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(invalidCalls, 0);
      expect(find.byKey(detailPreviewGridKey), findsNothing);
      expect(find.byKey(detailPreviewOriginalButtonKey), findsNothing);

      // 2. Nested series child settles to graceful empty without recursion.
      var nestedDetailCalls = 0;
      var nestedPageCalls = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SeriesDetailPreview(
              key: const ValueKey<String>('series-preview-0-1-501'),
              chapterId: 501,
              coverSettled: cover,
              enabled: true,
              onOpen: (_, _) => fail('Nested series must not open'),
              loadChapterDetailForTest: (id) async {
                nestedDetailCalls++;
                return _chapterDetail(
                  chapterId: id,
                  isSeries: true,
                  chapters: const <ComicSimple>[
                    ComicSimple(
                      id: 502,
                      cover: '',
                      title: '子章节',
                      favouriteId: 0,
                    ),
                  ],
                );
              },
              loadChapterPagesForTest: (_) async {
                nestedPageCalls++;
                return const ComicPagesResult(pages: <ComicPage>[]);
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(nestedDetailCalls, 1);
      expect(nestedPageCalls, 0);
      expect(find.byKey(detailPreviewGridKey), findsNothing);
      expect(find.byKey(detailPreviewOriginalButtonKey), findsNothing);
      expect(find.byKey(seriesDetailPreviewRetryButtonKey), findsNothing);

      // 3. Standalone first chapter without thumbnails uses bounded manual original preview.
      var fallbackDetailCalls = 0;
      var fallbackPageCalls = 0;
      final opened = <(ComicPagesResult, int)>[];
      const syntheticPages = ComicPagesResult(
        pages: <ComicPage>[
          ComicPage(
            caption: '1',
            url: 'https://img4.wnimg2.cfd/data/503/01.webp',
          ),
          ComicPage(
            caption: '2',
            url: 'https://img4.wnimg2.cfd/data/503/02.webp',
          ),
          ComicPage(
            caption: '3',
            url: 'https://img4.wnimg2.cfd/data/503/03.webp',
          ),
          ComicPage(
            caption: '4',
            url: 'https://img4.wnimg2.cfd/data/503/04.webp',
          ),
          ComicPage(
            caption: '5',
            url: 'https://img4.wnimg2.cfd/data/503/05.webp',
          ),
        ],
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: SeriesDetailPreview(
                key: const ValueKey<String>('series-preview-0-1-503'),
                chapterId: 503,
                coverSettled: cover,
                enabled: true,
                onOpen: (pages, index) => opened.add((pages, index)),
                loadChapterDetailForTest: (id) async {
                  fallbackDetailCalls++;
                  return _chapterDetail(
                    chapterId: id,
                    coverUrl: 'https://t1.wnacg.buzz/data/t/503/01.webp',
                    thumbnails: const <site.ComicPreviewThumbnail>[],
                  );
                },
                loadChapterPagesForTest: (_) async {
                  fallbackPageCalls++;
                  return syntheticPages;
                },
                imageLoaderForTest: (_, _) =>
                    Future<CacheImageResult>.value(ready),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // No speculative page fetch before explicit user choice.
      expect(fallbackDetailCalls, 1);
      expect(fallbackPageCalls, 0);
      expect(find.byKey(detailPreviewOriginalButtonKey), findsOneWidget);
      expect(find.text('加载预览图'), findsOneWidget);

      // Reveal first non-cover page (page 2, index 1).
      await tester.tap(find.byKey(detailPreviewOriginalButtonKey));
      await tester.pumpAndSettle();
      expect(fallbackPageCalls, 1);
      expect(find.text('第 2 页'), findsOneWidget);
      expect(find.text('加载第 3 页'), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey<String>('DETAIL_PREVIEW_TILE_original-1')),
      );
      await tester.pumpAndSettle();
      expect(opened, hasLength(1));
      expect(opened.single.$1, same(syntheticPages));
      expect(opened.single.$2, 1);

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'shows graceful retry on metadata error without raw exception leak and recovers on retry',
    (tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final ready = await _createTinyImageResult(tester);
      final cover = ValueNotifier<bool>(true);
      addTearDown(cover.dispose);

      var detailCalls = 0;
      final retryCompleter = Completer<site.ComicDetailResult>();
      final opened = <int>[];

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: SeriesDetailPreview(
                key: const ValueKey<String>('series-preview-0-1-601'),
                chapterId: 601,
                coverSettled: cover,
                enabled: true,
                onOpen: (_, index) => opened.add(index),
                loadChapterDetailForTest: (id) {
                  detailCalls++;
                  if (detailCalls == 1) {
                    return Future<site.ComicDetailResult>.error(
                      StateError('secret-metadata-boom'),
                    );
                  }
                  return retryCompleter.future;
                },
                loadChapterPagesForTest: (_) async => const ComicPagesResult(
                  pages: <ComicPage>[
                    ComicPage(
                      caption: '1',
                      url: 'https://img4.wnimg2.cfd/data/601/01.webp',
                    ),
                    ComicPage(
                      caption: '2',
                      url: 'https://img4.wnimg2.cfd/data/601/02.webp',
                    ),
                  ],
                ),
                imageLoaderForTest: (_, _) =>
                    Future<CacheImageResult>.value(ready),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(detailCalls, 1);
      expect(find.byKey(seriesDetailPreviewRetryButtonKey), findsOneWidget);
      expect(find.text('重试预览'), findsOneWidget);
      expect(find.textContaining('secret-metadata-boom'), findsNothing);

      // Tap retry -> shows disabled loading label and issues a single retry.
      await tester.tap(find.byKey(seriesDetailPreviewRetryButtonKey));
      await tester.pump();
      expect(detailCalls, 2);
      expect(find.text('加载中…'), findsOneWidget);

      retryCompleter.complete(
        _chapterDetail(
          chapterId: 601,
          thumbnails: const <site.ComicPreviewThumbnail>[
            site.ComicPreviewThumbnail(
              photoId: 6011,
              url: 'https://t1.wnacg.buzz/data/t/601/02.webp',
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(seriesDetailPreviewRetryButtonKey), findsNothing);
      expect(
        find.byKey(const ValueKey<String>('DETAIL_PREVIEW_TILE_6011')),
        findsOneWidget,
      );

      await tester.tap(
        find.byKey(const ValueKey<String>('DETAIL_PREVIEW_TILE_6011')),
      );
      await tester.pumpAndSettle();
      expect(opened, equals(<int>[1]));

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'resolves live divergent 17-digit thumbnail stems with //// cover dedup shift and RTL directionality',
    (tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final ready = await _createTinyImageResult(tester);
      final cover = ValueNotifier<bool>(true);
      addTearDown(cover.dispose);

      const chapterId = 801;
      final requests = <String>[];
      final client = MockClient((request) async {
        requests.add('${request.url.origin}${request.url.path}');
        if (request.url.origin == _originA &&
            request.url.path == '/photos-index-aid-$chapterId.html') {
          const exts = <String>[
            'webp',
            'webp',
            'jpg',
            'jpg',
            'webp',
            'webp',
            'webp',
            'webp',
          ];
          final cards = StringBuffer();
          for (var i = 0; i < exts.length; i++) {
            final stem = 17654321098765430 + i;
            final label = i == 0 ? '封面1' : (i + 1).toString().padLeft(4, '0');
            cards.write('''
<li class="gallary_item">
  <div class="pic_box"><a href="/photos-view-id-${81000 + i}.html"><img src="//t1.wnimg2.cfd/data/t/2026/05/$stem.${exts[i]}" /></a></div>
  <div class="info"><div class="title"><span class="name">$label</span></div></div>
</li>
''');
          }
          return _utf8Html('''
<html><body>
  <div class="uwconn"><label>頁數：8P</label></div>
  <div class="uwuinfo"><p>上传者</p></div>
  <div class="uwthumb"><img src="////t1.wnimg2.cfd/data/t/2026/05/17654321098765430.webp" /></div>
  <div class="gallary_wrap"><ul class="cc">$cards</ul></div>
</body></html>
''');
        }
        if (request.url.origin == _originA &&
            request.url.path == '/photos-item-aid-$chapterId.html') {
          final payload = jsonEncode(<String, Object>{
            'aid': chapterId,
            'page_url': const <String>[
              'http://img4.wnimg2.cfd/data/2026/05/0001.webp?verify=v0',
              'http://img4.wnimg2.cfd/data/2026/05/0002.webp?verify=v1',
              'http://img4.wnimg2.cfd/data/2026/05/0003.jpg?verify=v2',
              'http://img4.wnimg2.cfd/data/2026/05/0004.jpg?verify=v3',
              'http://img4.wnimg2.cfd/data/2026/05/0005.webp?verify=v4',
              'http://img4.wnimg2.cfd/data/2026/05/0006.webp?verify=v5',
              'http://img4.wnimg2.cfd/data/2026/05/0007.webp?verify=v6',
              'http://img4.wnimg2.cfd/data/2026/05/0008.webp?verify=v7',
            ],
          });
          return _utf8Html(
            '<!doctype html><html><body><script>mReader.initData($payload);</script></body></html>',
          );
        }
        fail('Unexpected synthetic request: ${request.url}');
      });
      site.setSiteHttpClient(client);
      addTearDown(client.close);

      final opened = <(ComicPagesResult, int)>[];
      final feedbacks = <String>[];

      await tester.pumpWidget(
        MaterialApp(
          home: Directionality(
            textDirection: TextDirection.rtl,
            child: Scaffold(
              body: SingleChildScrollView(
                child: SeriesDetailPreview(
                  key: const ValueKey<String>('series-preview-0-1-801'),
                  chapterId: chapterId,
                  coverSettled: cover,
                  enabled: true,
                  onOpen: (pages, index) => opened.add((pages, index)),
                  imageLoaderForTest: (_, _) =>
                      Future<CacheImageResult>.value(ready),
                  onFeedbackForTest: feedbacks.add,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Quadruple-slash cover deduped dom[0] (81000); visible tiles are dom[1..6] (81001..81006).
      expect(
        find.byKey(const ValueKey<String>('DETAIL_PREVIEW_TILE_81000')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey<String>('DETAIL_PREVIEW_TILE_81001')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('DETAIL_PREVIEW_TILE_81006')),
        findsOneWidget,
      );

      // Tap tile for dom[1] -> page index 1 (0002.webp), NOT 0.
      await tester.tap(
        find.byKey(const ValueKey<String>('DETAIL_PREVIEW_TILE_81001')),
      );
      await tester.pumpAndSettle();
      // Tap tile for dom[3] (.jpg) -> page index 3 (0004.jpg).
      await tester.tap(
        find.byKey(const ValueKey<String>('DETAIL_PREVIEW_TILE_81003')),
      );
      await tester.pumpAndSettle();

      expect(feedbacks, isEmpty);
      expect(opened.map((entry) => entry.$2).toList(), equals(<int>[1, 3]));
      expect(
        requests,
        equals(<String>[
          '$_originA/photos-index-aid-$chapterId.html',
          '$_originA/photos-item-aid-$chapterId.html',
          '$_originA/photos-item-aid-$chapterId.html',
        ]),
      );

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
