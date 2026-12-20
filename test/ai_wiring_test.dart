import 'dart:async';
import 'dart:io';

import 'package:another_xlider/another_xlider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photo_view/photo_view_gallery.dart';
import 'package:wnacg/backend/cache.dart';
import 'package:wnacg/backend/storage.dart';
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
import 'package:zoomable_positioned_list/zoomable_positioned_list.dart'
    as zoomable;

class _RecordingBlockHttpOverrides extends HttpOverrides {
  final List<Uri> attemptedUris = <Uri>[];

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    return _RecordingBlockingHttpClient(attemptedUris);
  }
}

class _RecordingBlockingHttpClient implements HttpClient {
  _RecordingBlockingHttpClient(this._attemptedUris);

  final List<Uri> _attemptedUris;

  @override
  Duration? connectionTimeout;

  @override
  Duration idleTimeout = const Duration(seconds: 15);

  @override
  bool autoUncompress = true;

  @override
  String? userAgent;

  @override
  int? maxConnectionsPerHost;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) {
    _attemptedUris.add(url);
    return Future<HttpClientRequest>.error(
      const SocketException('Network disabled in ai_wiring_test'),
    );
  }

  @override
  Future<HttpClientRequest> getUrl(Uri url) => openUrl('GET', url);

  @override
  Future<HttpClientRequest> postUrl(Uri url) => openUrl('POST', url);

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _initReaderConfigs() async {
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
  await initContentConvert();
}

Future<void> _setReaderType(ReaderType type) async {
  await methods.saveProperty(k: 'readerType', v: type.toString());
  await initReaderType();
}

Future<void> _setReaderSliderPosition(ReaderSliderPosition position) async {
  await methods.saveProperty(
    k: 'reader_slider_position',
    v: position.toString(),
  );
  await initReaderSliderPosition();
}

Future<void> _waitForCondition(
  WidgetTester tester,
  bool Function() predicate, {
  required String description,
  int maxAttempts = 200,
  Duration step = const Duration(milliseconds: 10),
}) async {
  for (var i = 0; i < maxAttempts; i++) {
    await tester.pump();
    if (predicate()) {
      return;
    }
    await tester.runAsync(() => Future<void>.delayed(step));
  }
  await tester.pump();
  if (!predicate()) {
    fail('Timed out waiting for $description');
  }
}

Future<void> _drainPendingStorageAndIo(WidgetTester tester) async {
  var historyDone = false;
  var propertyDone = false;
  await tester.runAsync(() async {
    unawaited(() async {
      try {
        await methods.clearHistoryById(-1);
      } catch (_) {
      } finally {
        historyDone = true;
      }
    }());
    unawaited(() async {
      try {
        await methods.saveProperty(k: '__ai_wiring_drain__', v: '1');
      } catch (_) {
      } finally {
        propertyDone = true;
      }
    }());
  });

  for (var i = 0; i < 200; i++) {
    await tester.pump();
    if (historyDone && propertyDone && i >= 1) {
      break;
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
  }
  await tester.pump();
}

Future<void> _disposeAndDrainAsync(WidgetTester tester) async {
  await _drainPendingStorageAndIo(tester);
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump();
  await _drainPendingStorageAndIo(tester);
  PaintingBinding.instance.imageCache.clear();
  PaintingBinding.instance.imageCache.clearLiveImages();
}

ComicSimple _sampleChapter({
  int id = 4202,
  String cover = 'https://img4.wnimg2.cfd/data/cover.jpg',
}) {
  return ComicSimple(
    id: id,
    cover: cover,
    title: 'Chapter $id',
    favouriteId: 0,
  );
}

ComicSimple _sampleSeries({int id = 9001}) {
  return ComicSimple(
    id: id,
    cover: 'https://img4.wnimg2.cfd/data/series.jpg',
    title: 'Series $id',
    favouriteId: 0,
  );
}

ComicPagesResult _onlinePages({int count = 5}) {
  return ComicPagesResult(
    pages: List<ComicPage>.generate(
      count,
      (i) => ComicPage(
        caption: 'Page ${i + 1}',
        url: 'https://img4.wnimg2.cfd/data/2889/45/00${i + 1}.jpg',
      ),
    ),
  );
}

ComicPagesResult _offlinePages({int count = 5}) {
  return ComicPagesResult(
    pages: List<ComicPage>.generate(
      count,
      (i) => ComicPage(
        caption: 'Page ${i + 1}',
        url: 'wnacg-download://4202/$i',
      ),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Directory? tempRoot;
  HttpOverrides? previousHttpOverrides;
  late _RecordingBlockHttpOverrides httpOverrides;

  setUp(() async {
    previousHttpOverrides = HttpOverrides.current;
    httpOverrides = _RecordingBlockHttpOverrides();
    HttpOverrides.global = httpOverrides;
    resetImageCacheForTest();
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    tempRoot = await Directory.systemTemp.createTemp('wnacg_ai_wiring_');
    await initStorage(root: tempRoot!.path);
    await _initReaderConfigs();
    await _setReaderSliderPosition(ReaderSliderPosition.bottom);
  });

  tearDown(() async {
    try {
      await closeStorage();
    } finally {
      resetImageCacheForTest();
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
      HttpOverrides.global = previousHttpOverrides;
      previousHttpOverrides = null;
      final root = tempRoot;
      tempRoot = null;
      if (root != null && await root.exists()) {
        try {
          await root.delete(recursive: true);
        } catch (_) {}
      }
    }
  });

  group('offline detection helpers', () {
    test('recognizes wnacg-download:// URLs case-insensitively', () {
      expect(isOfflineDownloadUrl('wnacg-download://123/0'), isTrue);
      expect(isOfflineDownloadUrl('  WNACG-DOWNLOAD://123/0'), isTrue);
      expect(
        isOfflineDownloadUrl('https://img4.wnimg2.cfd/data/001.jpg'),
        isFalse,
      );
      expect(isOfflineDownloadUrl('//img4.wnimg2.cfd/data/001.jpg'), isFalse);
      expect(isOfflineDownloadUrl('/data/001.jpg'), isFalse);
      expect(isOfflineDownloadUrl(''), isFalse);
    });

    test('detects offline pages and offline cover in ComicPagesResult', () {
      expect(
        isOfflineComicPages(_sampleChapter(), _offlinePages()),
        isTrue,
      );
      expect(
        isOfflineComicPages(
          _sampleChapter(cover: 'wnacg-download://4202/cover'),
          _onlinePages(),
        ),
        isTrue,
      );
      expect(
        isOfflineComicPages(_sampleChapter(), _onlinePages()),
        isFalse,
      );
    });
  });

  group('online reader AI scope and button wiring', () {
    for (final readerType in ReaderType.values) {
      testWidgets(
        'mounts AiReaderScope with chapter aid and AiReaderButton in $readerType',
        (WidgetTester tester) async {
          await tester.runAsync(() => _setReaderType(readerType));
          try {
            final chapter = _sampleChapter(id: 4202);
            final series = _sampleSeries(id: 9001);

            await tester.pumpWidget(
              MaterialApp(
                home: ComicReaderScreen(
                  comic: chapter,
                  series: series,
                  chapters: [chapter],
                  chapterIndex: 0,
                  loadResult: () async => _onlinePages(),
                ),
              ),
            );
            await tester.pump();
            await tester.pump();

            final scopeFinder = find.byType(AiReaderScope);
            expect(scopeFinder, findsOneWidget);
            final scopeWidget = tester.widget<AiReaderScope>(scopeFinder);
            expect(scopeWidget.aid, equals(4202));

            final buttonFinder = find.descendant(
              of: scopeFinder,
              matching: find.byType(AiReaderButton),
            );
            expect(buttonFinder, findsOneWidget);

            final buttonContext = tester.element(buttonFinder);
            final aiState = AiReaderScope.of(buttonContext);
            expect(aiState, isNotNull);

            final resolvedProvider = comicPageImageProvider(
              buttonContext,
              url: 'https://img4.wnimg2.cfd/data/2889/45/001.jpg',
              upscale: true,
            );
            if (aiState!.enabled) {
              expect(resolvedProvider, isA<AiPageImageProvider>());
            } else {
              expect(resolvedProvider, isA<ComicImageProvider>());
            }
          } finally {
            await _disposeAndDrainAsync(tester);
          }
        },
      );
    }
  });

  group('offline wnacg-download:// reader isolation', () {
    for (final readerType in ReaderType.values) {
      testWidgets(
        'omits AiReaderScope, hides AiReaderButton, and avoids network in $readerType',
        (WidgetTester tester) async {
          await tester.runAsync(() => _setReaderType(readerType));
          try {
            await tester.pumpWidget(
              MaterialApp(
                home: ComicReaderScreen(
                  comic: _sampleChapter(id: 777),
                  loadResult: () async => _offlinePages(),
                ),
              ),
            );
            await tester.pump();
            await tester.pump();
            await _drainPendingStorageAndIo(tester);

            expect(find.byType(AiReaderScope), findsNothing);
            expect(find.byType(AiReaderButton), findsNothing);
            expect(httpOverrides.attemptedUris, isEmpty);
          } finally {
            await _disposeAndDrainAsync(tester);
          }
        },
      );
    }

    testWidgets(
      'comicPageImageProvider always returns original provider for wnacg-download:// even inside AiReaderScope',
      (WidgetTester tester) async {
        try {
          late ImageProvider<Object> provider;
          await tester.pumpWidget(
            MaterialApp(
              home: AiReaderScope(
                aid: 100,
                child: Builder(
                  builder: (BuildContext context) {
                    provider = comicPageImageProvider(
                      context,
                      url: 'wnacg-download://100/0',
                      upscale: true,
                    );
                    return const SizedBox.shrink();
                  },
                ),
              ),
            ),
          );

          expect(provider, isA<ComicImageProvider>());
        } finally {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
        }
      },
    );
  });

  group('reader mode switching preserves AI scope and reading progress', () {
    testWidgets(
      'switching gallery -> webtoon -> twoPageGallery -> webToonFreeZoom keeps AiReaderScope alive and retains page index',
      (WidgetTester tester) async {
        await tester.runAsync(() => _setReaderType(ReaderType.gallery));
        try {
          var loadCalls = 0;
          await tester.pumpWidget(
            MaterialApp(
              home: ComicReaderScreen(
                comic: _sampleChapter(id: 5505),
                initRank: 2,
                loadResult: () async {
                  loadCalls++;
                  return _onlinePages(count: 5);
                },
              ),
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 100));
          await _drainPendingStorageAndIo(tester);

          expect(loadCalls, equals(1));
          expect(find.byType(PhotoViewGallery), findsOneWidget);
          final initialScopeElement = tester.element(
            find.byType(AiReaderScope),
          );
          final initialSlider = tester.widget<FlutterSlider>(
            find.byType(FlutterSlider),
          );
          expect(initialSlider.values.first, equals(2.0));

          Future<void> switchReaderMode(
            String optionLabel,
            ReaderType expectedType,
          ) async {
            await tester.tap(find.byIcon(Icons.more_horiz));
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 500));
            await tester.tap(find.text('阅读模式'));
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 500));
            await tester.tap(
              find.descendant(
                of: find.byType(SimpleDialog),
                matching: find.text(optionLabel),
              ),
            );
            await _waitForCondition(
              tester,
              () => currentReaderType == expectedType,
              description: 'readerType persistence for $expectedType',
            );
            await tester.pump(const Duration(milliseconds: 500));
            Navigator.of(tester.element(find.text('阅读模式'))).pop();
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 500));
            await _drainPendingStorageAndIo(tester);
          }

          await switchReaderMode('连续滚动', ReaderType.webtoon);
          expect(loadCalls, equals(1));
          expect(find.byType(zoomable.ZoomablePositionedList), findsOneWidget);
          expect(
            identical(
              initialScopeElement,
              tester.element(find.byType(AiReaderScope)),
            ),
            isTrue,
          );
          expect(
            tester.widget<FlutterSlider>(find.byType(FlutterSlider)).values.first,
            equals(2.0),
          );

          await switchReaderMode('双页翻页', ReaderType.twoPageGallery);
          expect(loadCalls, equals(1));
          expect(find.byType(PhotoViewGallery), findsOneWidget);
          expect(
            identical(
              initialScopeElement,
              tester.element(find.byType(AiReaderScope)),
            ),
            isTrue,
          );
          expect(
            tester.widget<FlutterSlider>(find.byType(FlutterSlider)).values.first,
            equals(2.0),
          );

          await switchReaderMode(
            '连续滚动（自由缩放）',
            ReaderType.webToonFreeZoom,
          );
          expect(loadCalls, equals(1));
          expect(find.byType(zoomable.ZoomablePositionedList), findsOneWidget);
          expect(
            identical(
              initialScopeElement,
              tester.element(find.byType(AiReaderScope)),
            ),
            isTrue,
          );
        } finally {
          await _disposeAndDrainAsync(tester);
        }
      },
    );
  });
}
