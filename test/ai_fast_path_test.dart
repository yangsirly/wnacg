import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/ai.dart';
import 'package:wnacg/backend/cache.dart';
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/host.dart';
import 'package:wnacg/screens/components/ai_reader.dart';
import 'package:wnacg/screens/components/images.dart';

class _FakeAiClient implements AiReaderClient {
  Future<Map<String, dynamic>> Function(AiKind kind)? onStatus;
  Future<Map<String, dynamic>> Function(AiKind kind)? onResult;

  @override
  Future<Map<String, dynamic>> status(AiKind kind) {
    final handler = onStatus;
    if (handler != null) {
      return handler(kind);
    }
    return Future<Map<String, dynamic>>.value(const <String, dynamic>{
      'state': 'none',
    });
  }

  @override
  Future<Map<String, dynamic>> request(
    AiKind kind, {
    String? style = 'default',
    bool pool = false,
  }) {
    return Future<Map<String, dynamic>>.value(const <String, dynamic>{
      'state': 'queued',
    });
  }

  @override
  Future<Map<String, dynamic>> result(AiKind kind) {
    final handler = onResult;
    if (handler != null) {
      return handler(kind);
    }
    return Future<Map<String, dynamic>>.value(const <String, dynamic>{
      'pages': <dynamic>[],
    });
  }

  @override
  void close() {}
}

class _RejectAllNetworkOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw StateError('Real network access is forbidden in unit tests.');
  }
}

class _FakeImageNetwork {
  final List<String> requestedUrls = <String>[];
  final Map<String, Uint8List> responses = <String, Uint8List>{};
  final List<String> errors = <String>[];

  HttpClient createClient() => _FakeHttpClient(this);

  void _recordError(String message) {
    errors.add(message);
  }

  HttpClientResponse _responseFor(Uri uri) {
    final url = uri.toString();
    requestedUrls.add(url);
    final bytes = responses[url];
    if (bytes == null) {
      _recordError('Unexpected request for unstubbed URL: $url');
      return _FakeHttpClientResponse(
        this,
        statusCode: HttpStatus.notFound,
        bytes: Uint8List(0),
      );
    }
    return _FakeHttpClientResponse(
      this,
      statusCode: HttpStatus.ok,
      bytes: bytes,
    );
  }
}

class _FakeHttpClient implements HttpClient {
  final _FakeImageNetwork _network;

  _FakeHttpClient(this._network);

  @override
  Duration? connectionTimeout;

  @override
  Duration idleTimeout = const Duration(seconds: 15);

  @override
  bool autoUncompress = true;

  @override
  Future<HttpClientRequest> getUrl(Uri url) async {
    return _FakeHttpClientRequest(_network, url);
  }

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) => getUrl(url);

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) {
    _network._recordError(
      'Unimplemented $runtimeType.${invocation.memberName}',
    );
    return super.noSuchMethod(invocation);
  }
}

class _FakeHttpClientRequest implements HttpClientRequest {
  final _FakeImageNetwork _network;

  _FakeHttpClientRequest(_FakeImageNetwork network, this.uri)
      : _network = network,
        headers = _FakeHttpHeaders(network);

  @override
  final Uri uri;

  @override
  final HttpHeaders headers;

  @override
  bool followRedirects = false;

  @override
  int maxRedirects = 0;

  @override
  Future<HttpClientResponse> close() async => _network._responseFor(uri);

  @override
  void abort([Object? exception, StackTrace? stackTrace]) {}

  @override
  dynamic noSuchMethod(Invocation invocation) {
    _network._recordError(
      'Unimplemented $runtimeType.${invocation.memberName}',
    );
    return super.noSuchMethod(invocation);
  }
}

class _FakeHttpClientResponse extends Stream<List<int>>
    implements HttpClientResponse {
  final _FakeImageNetwork _network;
  final Uint8List _bytes;

  _FakeHttpClientResponse(
    _FakeImageNetwork network, {
    required this.statusCode,
    required Uint8List bytes,
  })  : _network = network,
        _bytes = bytes,
        headers = _FakeHttpHeaders(network)
          ..set(HttpHeaders.contentTypeHeader, 'image/png');

  @override
  final int statusCode;

  @override
  final HttpHeaders headers;

  @override
  int get contentLength => _bytes.length;

  @override
  String get reasonPhrase => '';

  @override
  bool get isRedirect => statusCode >= 300 && statusCode < 400;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    final stream = _bytes.isEmpty
        ? const Stream<List<int>>.empty()
        : Stream<List<int>>.value(_bytes);
    return stream.listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) {
    _network._recordError(
      'Unimplemented $runtimeType.${invocation.memberName}',
    );
    return super.noSuchMethod(invocation);
  }
}

class _FakeHttpHeaders implements HttpHeaders {
  final _FakeImageNetwork _network;
  final Map<String, List<String>> _values = <String, List<String>>{};

  _FakeHttpHeaders(this._network);

  @override
  List<String>? operator [](String name) => _values[name.toLowerCase()];

  @override
  String? value(String name) {
    final list = _values[name.toLowerCase()];
    if (list == null || list.isEmpty) {
      return null;
    }
    if (list.length > 1) {
      throw HttpException('More than one value for header $name');
    }
    return list.first;
  }

  @override
  void add(String name, Object value, {bool preserveHeaderCase = false}) {
    final key = name.toLowerCase();
    final list = _values.putIfAbsent(key, () => <String>[]);
    list.add(value.toString());
  }

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    _values[name.toLowerCase()] = <String>[value.toString()];
  }

  @override
  void removeAll(String name) {
    _values.remove(name.toLowerCase());
  }

  @override
  void forEach(void Function(String name, List<String> values) action) {
    _values.forEach(action);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) {
    _network._recordError(
      'Unimplemented $runtimeType.${invocation.memberName}',
    );
    return super.noSuchMethod(invocation);
  }
}

Future<Uint8List> _createSolidPngBytes(int width, int height, Color color) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawRect(
    Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    Paint()..color = color,
  );
  final picture = recorder.endRecording();
  ui.Image? image;
  try {
    image = await picture.toImage(width, height);
    final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
    return byteData!.buffer.asUint8List(
      byteData.offsetInBytes,
      byteData.lengthInBytes,
    );
  } finally {
    image?.dispose();
    picture.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const page1Url = 'https://img4.wnimg2.cfd/data/700/01.png';
  const page1ResizedUrl = 'https://img4.wnimg2.cfd/data/700/01.png.w1200.webp?sign=abc';
  const page2GifUrl = 'https://img4.wnimg2.cfd/data/700/02.gif';
  const colorUrl1 = 'https://color.wnimg2.cfd/c/700/01.png';
  const offlineUrl = '${offlineDownloadUrlPrefix}700/0';
  const sampleBoxes = <Map<String, dynamic>>[
    <String, dynamic>{
      'x': 0.1,
      'y': 0.2,
      'w': 0.3,
      'h': 0.1,
      'v': false,
      'skip': false,
      'zh': '測試',
      'zs': '测试',
      'c': '#000000',
    },
  ];

  group('shouldUseAiPageImageProvider', () {
    test('returns false when AI is null, off, offline, or current page has no valid data', () {
      expect(shouldUseAiPageImageProvider(null, page1Url), isFalse);

      // AI off even with cached pages.
      const disabledWithData = AiReaderState(
        aid: 700,
        colorEnabled: false,
        translationEnabled: false,
        colorPages: <String, String>{'data/700/01.png': colorUrl1},
        translationPages: <String, List<Map<String, dynamic>>>{
          'data/700/01.png': sampleBoxes,
        },
      );
      expect(shouldUseAiPageImageProvider(disabledWithData, page1Url), isFalse);

      // AI on, unauthenticated / waiting / empty pages.
      const unauthState = AiReaderState(
        aid: 700,
        colorEnabled: true,
        translationEnabled: true,
        loggedIn: false,
        colorStatus: AiFeatureStatus(kind: AiKind.color, state: AiTaskState.login),
        translationStatus: AiFeatureStatus(
          kind: AiKind.translation,
          state: AiTaskState.queued,
          loading: true,
        ),
      );
      expect(shouldUseAiPageImageProvider(unauthState, page1Url), isFalse);
      expect(shouldUseAiPageImageProvider(unauthState, page2GifUrl), isFalse);

      // Blank color URL and empty translation boxes do not qualify.
      const blankDataState = AiReaderState(
        aid: 700,
        colorEnabled: true,
        translationEnabled: true,
        colorPages: <String, String>{'data/700/01.png': '   '},
        translationPages: <String, List<Map<String, dynamic>>>{
          'data/700/01.png': <Map<String, dynamic>>[],
        },
      );
      expect(shouldUseAiPageImageProvider(blankDataState, page1Url), isFalse);

      // Mismatched feature enabled vs available data.
      const mismatchedState = AiReaderState(
        aid: 700,
        colorEnabled: true,
        translationEnabled: false,
        translationPages: <String, List<Map<String, dynamic>>>{
          'data/700/01.png': sampleBoxes,
        },
      );
      expect(shouldUseAiPageImageProvider(mismatchedState, page1Url), isFalse);

      // Missing current page (only another page has data) and offline URL.
      const partialState = AiReaderState(
        aid: 700,
        colorEnabled: true,
        translationEnabled: true,
        colorPages: <String, String>{'data/700/01.png': colorUrl1},
        translationPages: <String, List<Map<String, dynamic>>>{
          'data/700/01.png': sampleBoxes,
        },
      );
      expect(shouldUseAiPageImageProvider(partialState, page2GifUrl), isFalse);
      expect(shouldUseAiPageImageProvider(partialState, offlineUrl), isFalse);
    });

    test('returns true only when current page has valid color URL or translation boxes', () {
      const colorOnly = AiReaderState(
        aid: 700,
        colorEnabled: true,
        colorPages: <String, String>{'data/700/01.png': colorUrl1},
      );
      expect(shouldUseAiPageImageProvider(colorOnly, page1Url), isTrue);
      expect(shouldUseAiPageImageProvider(colorOnly, page1ResizedUrl), isTrue);
      expect(shouldUseAiPageImageProvider(colorOnly, page2GifUrl), isFalse);

      const translationOnly = AiReaderState(
        aid: 700,
        translationEnabled: true,
        translationPages: <String, List<Map<String, dynamic>>>{
          'data/700/01.png': sampleBoxes,
        },
      );
      expect(shouldUseAiPageImageProvider(translationOnly, page1Url), isTrue);
      expect(shouldUseAiPageImageProvider(translationOnly, page1ResizedUrl), isTrue);
      expect(shouldUseAiPageImageProvider(translationOnly, page2GifUrl), isFalse);
    });
  });

  group('Gallery fast path (comicPageImageProvider)', () {
    testWidgets(
      'keeps ComicImageProvider when AI is on without page data and switches only for ready pages',
      (WidgetTester tester) async {
        var colorPhase = 'login';
        final client = _FakeAiClient()
          ..onStatus = (AiKind kind) async {
            if (kind == AiKind.color) {
              if (colorPhase == 'login') {
                return const <String, dynamic>{'state': 'login'};
              }
              if (colorPhase == 'waiting') {
                return const <String, dynamic>{
                  'state': 'running',
                  'pages': 2,
                  'done_pages': 0,
                };
              }
              return const <String, dynamic>{
                'state': 'done',
                'pages': 2,
                'done_pages': 1,
              };
            }
            return const <String, dynamic>{'state': 'done', 'pages': 2};
          }
          ..onResult = (AiKind kind) async {
            if (kind == AiKind.color) {
              return const <String, dynamic>{
                'pages': <String, dynamic>{
                  'data/700/01.png': <String, dynamic>{'url': colorUrl1},
                },
              };
            }
            return const <String, dynamic>{
              'pages': <Map<String, dynamic>>[
                <String, dynamic>{
                  'path': 'data/700/01.png',
                  'boxes': sampleBoxes,
                },
                <String, dynamic>{
                  'path': 'data/700/02.gif',
                  'boxes': <Map<String, dynamic>>[],
                },
              ],
            };
          };

        AiReaderState? latestState;
        ImageProvider<Object>? page1Provider;
        ImageProvider<Object>? page2Provider;
        ImageProvider<Object>? offlineProvider;

        await tester.pumpWidget(
          MaterialApp(
            home: AiReaderScope(
              aid: 700,
              pollInterval: const Duration(milliseconds: 120),
              isLoggedIn: () => false,
              clientFactory: (_) => client,
              child: Scaffold(
                appBar: AppBar(actions: const [AiReaderButton()]),
                body: Column(
                  children: [
                    Builder(
                      builder: (BuildContext context) {
                        latestState = AiReaderScope.of(context);
                        page1Provider = comicPageImageProvider(
                          context,
                          url: page1Url,
                          upscale: true,
                        );
                        return const SizedBox.shrink();
                      },
                    ),
                    Builder(
                      builder: (BuildContext context) {
                        page2Provider = comicPageImageProvider(
                          context,
                          url: page2GifUrl,
                          upscale: true,
                        );
                        return const SizedBox.shrink();
                      },
                    ),
                    Builder(
                      builder: (BuildContext context) {
                        offlineProvider = comicPageImageProvider(
                          context,
                          url: offlineUrl,
                          upscale: true,
                        );
                        return const SizedBox.shrink();
                      },
                    ),
                  ],
                ),
              ),
            ),
          ),
        );

        final initialPage1 = page1Provider;
        final initialPage2 = page2Provider;
        expect(initialPage1, isA<ComicImageProvider>());
        expect(initialPage2, isA<ComicImageProvider>());
        expect(offlineProvider, isA<ComicImageProvider>());

        // Open AI sheet and turn on color while unauthenticated.
        await tester.tap(find.byType(AiReaderButton));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        final colorSwitch = find.byKey(const ValueKey<String>('ai_switch_color'));
        await tester.ensureVisible(colorSwitch);
        await tester.tap(colorSwitch);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 20));

        expect(latestState!.colorEnabled, isTrue);
        expect(latestState!.colorStatus.state, AiTaskState.login);
        expect(page1Provider, isA<ComicImageProvider>());
        expect(page1Provider, equals(initialPage1));
        expect(page2Provider, isA<ComicImageProvider>());
        expect(page2Provider, equals(initialPage2));

        // Waiting (running with 0 done pages) -> still keeps ComicImageProvider.
        colorPhase = 'waiting';
        final refreshButton = find.byTooltip('刷新状态');
        await tester.ensureVisible(refreshButton);
        await tester.tap(refreshButton);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 20));

        expect(latestState!.colorStatus.state, AiTaskState.running);
        expect(page1Provider, isA<ComicImageProvider>());
        expect(page1Provider, equals(initialPage1));
        expect(page2Provider, isA<ComicImageProvider>());
        expect(page2Provider, equals(initialPage2));

        // Partial done result: page 1 has color URL, page 2 (GIF) is missing.
        colorPhase = 'done';
        await tester.pump(const Duration(milliseconds: 140));
        await tester.pump();

        expect(latestState!.colorStatus.state, AiTaskState.done);
        expect(page1Provider, isA<AiPageImageProvider>());
        expect(page2Provider, isA<ComicImageProvider>());
        expect(page2Provider, equals(initialPage2));
        expect(offlineProvider, isA<ComicImageProvider>());

        // Turn color off, turn translation on: page 1 has boxes, page 2 has empty boxes.
        await tester.ensureVisible(colorSwitch);
        await tester.tap(colorSwitch);
        await tester.pump();
        expect(page1Provider, isA<ComicImageProvider>());
        expect(page1Provider, equals(initialPage1));

        final trSwitch = find.byKey(const ValueKey<String>('ai_switch_translation'));
        await tester.ensureVisible(trSwitch);
        await tester.tap(trSwitch);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 20));

        expect(latestState!.translationEnabled, isTrue);
        expect(page1Provider, isA<AiPageImageProvider>());
        expect(page2Provider, isA<ComicImageProvider>());
        expect(page2Provider, equals(initialPage2));

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );
  });

  group('ComicImage fast path', () {
    late Directory tempDir;
    late _FakeImageNetwork network;

    setUpAll(() {
      HttpOverrides.global = _RejectAllNetworkOverrides();
    });

    tearDownAll(() {
      HttpOverrides.global = null;
    });

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('wnacg_ai_fast_path_');
      network = _FakeImageNetwork();
      host = 'https://www.wnacg.buzz';
      resetImageCacheForTest();
      configureImageCacheForTest(httpClientFactory: network.createClient);
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
    });

    tearDown(() async {
      resetImageCacheForTest();
      await closeStorage();
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
      if (tempDir.existsSync()) {
        try {
          tempDir.deleteSync(recursive: true);
        } catch (_) {}
      }
    });

    testWidgets(
      'preserves existing original Future/FileImage when AI has no page data and upgrades only ready pages',
      (WidgetTester tester) async {
        await tester.runAsync(() async {
          await initStorage(root: tempDir.path);
          await initHost();
          final origBytes = await _createSolidPngBytes(2, 2, const Color(0xFFFF0000));
          final colorBytes = await _createSolidPngBytes(4, 3, const Color(0xFF0000FF));
          network.responses[page1Url] = origBytes;
          network.responses[page2GifUrl] = origBytes;
          network.responses[colorUrl1] = colorBytes;

          // Pre-warm both original pages through the real cache pipeline and fake
          // network before mounting so cache/fake errors fail directly and
          // FakeAsync does not race serialized disk writes.
          await methods.cacheImage(page1Url);
          await methods.cacheImage(page2GifUrl);
        });
        expect(network.errors, isEmpty);
        expect(network.requestedUrls, equals(<String>[page1Url, page2GifUrl]));

        var colorPhase = 'login';
        final client = _FakeAiClient()
          ..onStatus = (AiKind kind) async {
            if (colorPhase == 'login') {
              return const <String, dynamic>{'state': 'login'};
            }
            if (colorPhase == 'waiting') {
              return const <String, dynamic>{
                'state': 'running',
                'pages': 2,
                'done_pages': 0,
              };
            }
            return const <String, dynamic>{
              'state': 'done',
              'pages': 2,
              'done_pages': 1,
            };
          }
          ..onResult = (AiKind kind) async {
            return const <String, dynamic>{
              'pages': <String, dynamic>{
                'data/700/01.png': <String, dynamic>{'url': colorUrl1},
              },
            };
          };

        AiReaderState? latestState;
        const page1Key = ValueKey<String>('comic_page_1');
        const page2Key = ValueKey<String>('comic_page_2');

        await tester.pumpWidget(
          MaterialApp(
            home: AiReaderScope(
              aid: 700,
              pollInterval: const Duration(milliseconds: 120),
              isLoggedIn: () => false,
              clientFactory: (_) => client,
              child: Scaffold(
                appBar: AppBar(actions: const [AiReaderButton()]),
                body: Builder(
                  builder: (BuildContext context) {
                    latestState = AiReaderScope.of(context);
                    return const Column(
                      children: [
                        ComicImage(
                          key: page1Key,
                          url: page1Url,
                          width: 40,
                          height: 40,
                        ),
                        ComicImage(
                          key: page2Key,
                          url: page2GifUrl,
                          width: 40,
                          height: 40,
                        ),
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
        );

        final page1Finder = find.byKey(page1Key);
        final page2Finder = find.byKey(page2Key);

        Future<void> waitForOriginalImages() async {
          for (var i = 0; i < 100; i++) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 20)),
            );
            await tester.pump();
            if (network.errors.isNotEmpty) {
              fail('Fake image network errors: ${network.errors}');
            }
            final p1Error = find
                .descendant(
                  of: page1Finder,
                  matching: find.byIcon(Icons.error_outline),
                )
                .evaluate()
                .isNotEmpty;
            final p2Error = find
                .descendant(
                  of: page2Finder,
                  matching: find.byIcon(Icons.error_outline),
                )
                .evaluate()
                .isNotEmpty;
            if (p1Error || p2Error) {
              fail(
                'ComicImage rendered error placeholder '
                '(p1Error=$p1Error, p2Error=$p2Error, '
                'requests=${network.requestedUrls}, errors=${network.errors}).',
              );
            }
            final p1Ready = find
                .descendant(of: page1Finder, matching: find.byType(Image))
                .evaluate()
                .isNotEmpty;
            final p2Ready = find
                .descendant(of: page2Finder, matching: find.byType(Image))
                .evaluate()
                .isNotEmpty;
            if (p1Ready && p2Ready) {
              await tester.runAsync(
                () => Future<void>.delayed(const Duration(milliseconds: 20)),
              );
              await tester.pump();
              return;
            }
          }
          final p1Ready = find
              .descendant(of: page1Finder, matching: find.byType(Image))
              .evaluate()
              .isNotEmpty;
          final p2Ready = find
              .descendant(of: page2Finder, matching: find.byType(Image))
              .evaluate()
              .isNotEmpty;
          fail(
            'Timed out waiting for original ComicImage widgets '
            '(p1Ready=$p1Ready, p2Ready=$p2Ready, '
            'requests=${network.requestedUrls}, errors=${network.errors}).',
          );
        }

        await waitForOriginalImages();

        final page1FutureBefore = tester
            .widget<FutureBuilder<CacheImageResult>>(
              find.descendant(
                of: page1Finder,
                matching: find.byType(FutureBuilder<CacheImageResult>),
              ),
            )
            .future;
        final page2FutureBefore = tester
            .widget<FutureBuilder<CacheImageResult>>(
              find.descendant(
                of: page2Finder,
                matching: find.byType(FutureBuilder<CacheImageResult>),
              ),
            )
            .future;
        final page1ImageBefore = tester
            .widget<Image>(
              find.descendant(of: page1Finder, matching: find.byType(Image)),
            )
            .image;
        final page2ImageBefore = tester
            .widget<Image>(
              find.descendant(of: page2Finder, matching: find.byType(Image)),
            )
            .image;

        expect(page1ImageBefore, isA<FileImage>());
        expect(page2ImageBefore, isA<FileImage>());
        expect(network.requestedUrls, hasLength(2));

        // Open AI sheet and turn on color while unauthenticated -> must keep original path.
        await tester.tap(find.byType(AiReaderButton));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        final colorSwitch = find.byKey(const ValueKey<String>('ai_switch_color'));
        await tester.ensureVisible(colorSwitch);
        await tester.tap(colorSwitch);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 20));

        expect(latestState!.colorEnabled, isTrue);
        expect(latestState!.colorStatus.state, AiTaskState.login);
        expect(
          identical(
            tester
                .widget<FutureBuilder<CacheImageResult>>(
                  find.descendant(
                    of: page1Finder,
                    matching: find.byType(FutureBuilder<CacheImageResult>),
                  ),
                )
                .future,
            page1FutureBefore,
          ),
          isTrue,
        );
        expect(
          identical(
            tester
                .widget<FutureBuilder<CacheImageResult>>(
                  find.descendant(
                    of: page2Finder,
                    matching: find.byType(FutureBuilder<CacheImageResult>),
                  ),
                )
                .future,
            page2FutureBefore,
          ),
          isTrue,
        );
        expect(
          tester
              .widget<Image>(
                find.descendant(of: page1Finder, matching: find.byType(Image)),
              )
              .image,
          equals(page1ImageBefore),
        );
        expect(
          tester
              .widget<Image>(
                find.descendant(of: page2Finder, matching: find.byType(Image)),
              )
              .image,
          equals(page2ImageBefore),
        );
        expect(network.requestedUrls, hasLength(2));

        // Waiting (running, 0 done) -> still keeps original Future/FileImage.
        colorPhase = 'waiting';
        final refreshButton = find.byTooltip('刷新状态');
        await tester.ensureVisible(refreshButton);
        await tester.tap(refreshButton);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 20));

        expect(latestState!.colorStatus.state, AiTaskState.running);
        expect(
          identical(
            tester
                .widget<FutureBuilder<CacheImageResult>>(
                  find.descendant(
                    of: page1Finder,
                    matching: find.byType(FutureBuilder<CacheImageResult>),
                  ),
                )
                .future,
            page1FutureBefore,
          ),
          isTrue,
        );
        expect(
          identical(
            tester
                .widget<FutureBuilder<CacheImageResult>>(
                  find.descendant(
                    of: page2Finder,
                    matching: find.byType(FutureBuilder<CacheImageResult>),
                  ),
                )
                .future,
            page2FutureBefore,
          ),
          isTrue,
        );
        expect(network.requestedUrls, hasLength(2));

        // Partial done result: page 1 gets color URL, page 2 (GIF) is missing.
        colorPhase = 'done';
        await tester.pump(const Duration(milliseconds: 140));
        await tester.pump();

        expect(latestState!.colorStatus.state, AiTaskState.done);

        // Wait for page 1 AiPageImageProvider to complete its async cache/decode.
        var colorReady = false;
        for (var i = 0; i < 100; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
          if (network.errors.isNotEmpty) {
            fail('Fake image network errors: ${network.errors}');
          }
          final stillLoading = find
              .descendant(
                of: page1Finder,
                matching: find.byIcon(Icons.downloading),
              )
              .evaluate()
              .isNotEmpty;
          if (!stillLoading && network.requestedUrls.contains(colorUrl1)) {
            colorReady = true;
            break;
          }
        }
        expect(
          colorReady,
          isTrue,
          reason:
              'Timed out waiting for AI color image to finish loading '
              '(requests=${network.requestedUrls}, errors=${network.errors}).',
        );
        expect(network.errors, isEmpty);
        expect(
          network.requestedUrls,
          equals(<String>[page1Url, page2GifUrl, colorUrl1]),
        );

        expect(
          find.descendant(
            of: page1Finder,
            matching: find.byType(FutureBuilder<CacheImageResult>),
          ),
          findsNothing,
        );
        expect(
          tester
              .widget<Image>(
                find.descendant(of: page1Finder, matching: find.byType(Image)),
              )
              .image,
          isA<AiPageImageProvider>(),
        );
        expect(
          find.descendant(
            of: page1Finder,
            matching: find.byIcon(Icons.error_outline),
          ),
          findsNothing,
        );

        // Page 2 (missing page / GIF) must remain on its original Future/FileImage.
        expect(
          identical(
            tester
                .widget<FutureBuilder<CacheImageResult>>(
                  find.descendant(
                    of: page2Finder,
                    matching: find.byType(FutureBuilder<CacheImageResult>),
                  ),
                )
                .future,
            page2FutureBefore,
          ),
          isTrue,
        );
        expect(
          tester
              .widget<Image>(
                find.descendant(of: page2Finder, matching: find.byType(Image)),
              )
              .image,
          equals(page2ImageBefore),
        );

        // Disable color -> page 1 returns to its preserved original Future/FileImage.
        await tester.ensureVisible(colorSwitch);
        await tester.tap(colorSwitch);
        await tester.pump();
        await waitForOriginalImages();

        expect(
          identical(
            tester
                .widget<FutureBuilder<CacheImageResult>>(
                  find.descendant(
                    of: page1Finder,
                    matching: find.byType(FutureBuilder<CacheImageResult>),
                  ),
                )
                .future,
            page1FutureBefore,
          ),
          isTrue,
        );
        expect(
          tester
              .widget<Image>(
                find.descendant(of: page1Finder, matching: find.byType(Image)),
              )
              .image,
          equals(page1ImageBefore),
        );
        expect(network.requestedUrls, hasLength(3));
        expect(network.errors, isEmpty);

        // Changing global ContentConvertMode while AI is off must NOT trigger
        // any extra original image loads or replace preserved Future/FileImage.
        addTearDown(resetContentConvertForTest);
        for (final mode in <ContentConvertMode>[
          ContentConvertMode.s2t,
          ContentConvertMode.t2s,
          ContentConvertMode.off,
        ]) {
          await tester.runAsync(
            () => setContentConvertMode(mode, persist: false),
          );
          await tester.pump();
          expect(latestState!.contentConvertMode, mode);
          expect(
            identical(
              tester
                  .widget<FutureBuilder<CacheImageResult>>(
                    find.descendant(
                      of: page1Finder,
                      matching: find.byType(FutureBuilder<CacheImageResult>),
                    ),
                  )
                  .future,
              page1FutureBefore,
            ),
            isTrue,
          );
          expect(
            identical(
              tester
                  .widget<FutureBuilder<CacheImageResult>>(
                    find.descendant(
                      of: page2Finder,
                      matching: find.byType(FutureBuilder<CacheImageResult>),
                    ),
                  )
                  .future,
              page2FutureBefore,
            ),
            isTrue,
          );
          expect(network.requestedUrls, hasLength(3));
        }

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );
  });
}
