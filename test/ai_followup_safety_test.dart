import 'dart:async';
import 'dart:convert' show ascii;
import 'dart:io' hide BytesBuilder;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/ai.dart';
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/host.dart';
import 'package:wnacg/screens/components/ai_reader.dart';
import 'package:wnacg/screens/components/images.dart';

class _StubAiClient implements AiReaderClient {
  int statusCalls = 0;
  int requestCalls = 0;
  int resultCalls = 0;

  Future<Map<String, dynamic>> Function(AiKind kind)? onStatus;
  Future<Map<String, dynamic>> Function(AiKind kind)? onResult;

  @override
  Future<Map<String, dynamic>> status(AiKind kind) {
    statusCalls++;
    final handler = onStatus;
    if (handler != null) {
      return handler(kind);
    }
    return Future<Map<String, dynamic>>.value(const <String, dynamic>{
      'ok': 1,
      'state': 'none',
    });
  }

  @override
  Future<Map<String, dynamic>> request(
    AiKind kind, {
    String? style = 'default',
    bool pool = false,
  }) {
    requestCalls++;
    return Future<Map<String, dynamic>>.value(const <String, dynamic>{
      'ok': 1,
      'state': 'queued',
    });
  }

  @override
  Future<Map<String, dynamic>> result(AiKind kind) {
    resultCalls++;
    final handler = onResult;
    if (handler != null) {
      return handler(kind);
    }
    return Future<Map<String, dynamic>>.value(const <String, dynamic>{
      'ok': 1,
      'pages': <String, dynamic>{},
    });
  }

  @override
  void close() {}
}

class _RejectRealNetworkOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw StateError('Real network access is forbidden in offline tests.');
  }
}

class _FakeRedirectNetwork {
  final List<Uri> requestedUris = <Uri>[];
  final Map<String, Uint8List> pngResponses = <String, Uint8List>{};
  final Map<String, String> redirectLocations = <String, String>{};

  HttpClient createClient() => _FakeHttpClient(this);
}

class _FakeHttpClient implements HttpClient {
  final _FakeRedirectNetwork _network;

  _FakeHttpClient(this._network);

  @override
  Duration? connectionTimeout;

  @override
  Duration idleTimeout = const Duration(seconds: 15);

  @override
  bool autoUncompress = true;

  @override
  Future<HttpClientRequest> getUrl(Uri url) async =>
      _FakeHttpClientRequest(_network, url);

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) => getUrl(url);

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHttpClientRequest implements HttpClientRequest {
  final _FakeRedirectNetwork _network;

  _FakeHttpClientRequest(this._network, this.uri) : headers = _FakeHttpHeaders();

  @override
  final Uri uri;

  @override
  final HttpHeaders headers;

  @override
  bool followRedirects = false;

  @override
  int maxRedirects = 0;

  @override
  Future<HttpClientResponse> close() async {
    _network.requestedUris.add(uri);
    final url = uri.toString();
    final location = _network.redirectLocations[url];
    if (location != null) {
      final respHeaders = _FakeHttpHeaders()
        ..set(HttpHeaders.locationHeader, location);
      return _FakeHttpClientResponse(
        statusCode: HttpStatus.found,
        bytes: Uint8List(0),
        headers: respHeaders,
      );
    }
    final png = _network.pngResponses[url];
    if (png != null) {
      final respHeaders = _FakeHttpHeaders()
        ..set(HttpHeaders.contentTypeHeader, 'image/png');
      return _FakeHttpClientResponse(
        statusCode: HttpStatus.ok,
        bytes: png,
        headers: respHeaders,
      );
    }
    return _FakeHttpClientResponse(
      statusCode: HttpStatus.notFound,
      bytes: Uint8List(0),
      headers: _FakeHttpHeaders(),
    );
  }

  @override
  void abort([Object? exception, StackTrace? stackTrace]) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHttpClientResponse extends Stream<List<int>>
    implements HttpClientResponse {
  final Uint8List _bytes;

  _FakeHttpClientResponse({
    required this.statusCode,
    required Uint8List bytes,
    required this.headers,
  }) : _bytes = bytes;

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
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHttpHeaders implements HttpHeaders {
  final Map<String, List<String>> _values = <String, List<String>>{};

  @override
  List<String>? operator [](String name) => _values[name.toLowerCase()];

  @override
  String? value(String name) {
    final list = _values[name.toLowerCase()];
    if (list == null || list.isEmpty) return null;
    return list.first;
  }

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    _values[name.toLowerCase()] = <String>[value.toString()];
  }

  @override
  void add(String name, Object value, {bool preserveHeaderCase = false}) {
    final list = _values.putIfAbsent(name.toLowerCase(), () => <String>[]);
    list.add(value.toString());
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _RectFill {
  final double x;
  final double y;
  final double w;
  final double h;
  final int r;
  final int g;
  final int b;

  const _RectFill({
    required this.x,
    required this.y,
    required this.w,
    required this.h,
    required this.r,
    required this.g,
    required this.b,
  });
}

/// Encodes an RGB PNG directly in Dart without allocating an uncompressed GPU
/// texture first, allowing oversized (e.g. 6000x3000 or 1200x8000) test PNGs
/// to be created fast and compactly via zlib compression.
Uint8List _encodeSyntheticRgbPng({
  required int width,
  required int height,
  int bgR = 255,
  int bgG = 255,
  int bgB = 255,
  List<_RectFill> rects = const <_RectFill>[],
}) {
  final rowStride = 1 + width * 3;
  final raw = Uint8List(rowStride * height);

  final baseRow = Uint8List(rowStride);
  baseRow[0] = 0; // Filter type 0 (None)
  for (var x = 0; x < width; x++) {
    final off = 1 + x * 3;
    baseRow[off] = bgR;
    baseRow[off + 1] = bgG;
    baseRow[off + 2] = bgB;
  }
  for (var y = 0; y < height; y++) {
    raw.setRange(y * rowStride, (y + 1) * rowStride, baseRow);
  }

  for (final rect in rects) {
    final x0 = (rect.x * width).floor().clamp(0, width);
    final x1 = ((rect.x + rect.w) * width).ceil().clamp(0, width);
    final y0 = (rect.y * height).floor().clamp(0, height);
    final y1 = ((rect.y + rect.h) * height).ceil().clamp(0, height);
    for (var y = y0; y < y1; y++) {
      final rowOff = y * rowStride;
      for (var x = x0; x < x1; x++) {
        final off = rowOff + 1 + x * 3;
        raw[off] = rect.r;
        raw[off + 1] = rect.g;
        raw[off + 2] = rect.b;
      }
    }
  }

  final compressed = Uint8List.fromList(zlib.encode(raw));
  final out = BytesBuilder(copy: false);
  out.add(const <int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);

  final ihdr = ByteData(13)
    ..setUint32(0, width, Endian.big)
    ..setUint32(4, height, Endian.big)
    ..setUint8(8, 8) // bit depth
    ..setUint8(9, 2) // color type: Truecolor RGB
    ..setUint8(10, 0)
    ..setUint8(11, 0)
    ..setUint8(12, 0);
  _writePngChunk(out, 'IHDR', ihdr.buffer.asUint8List());
  _writePngChunk(out, 'IDAT', compressed);
  _writePngChunk(out, 'IEND', Uint8List(0));
  return out.takeBytes();
}

void _writePngChunk(BytesBuilder out, String type, Uint8List data) {
  final typeBytes = ascii.encode(type);
  final lenBuf = ByteData(4)..setUint32(0, data.length, Endian.big);
  out.add(lenBuf.buffer.asUint8List());
  out.add(typeBytes);
  out.add(data);
  final crcInput = Uint8List(4 + data.length)
    ..setRange(0, 4, typeBytes)
    ..setRange(4, 4 + data.length, data);
  final crcBuf = ByteData(4)..setUint32(0, _crc32(crcInput), Endian.big);
  out.add(crcBuf.buffer.asUint8List());
}

final List<int> _crcTable = List<int>.generate(256, (int n) {
  var c = n;
  for (var k = 0; k < 8; k++) {
    c = (c & 1) != 0 ? (0xEDB88320 ^ (c >>> 1)) : (c >>> 1);
  }
  return c;
});

int _crc32(Uint8List bytes) {
  var c = 0xFFFFFFFF;
  for (var i = 0; i < bytes.length; i++) {
    c = _crcTable[(c ^ bytes[i]) & 0xFF] ^ (c >>> 8);
  }
  return (c ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}

Future<ImageInfo> _resolveProvider(ImageProvider provider) {
  final completer = Completer<ImageInfo>();
  final stream = provider.resolve(ImageConfiguration.empty);
  late final ImageStreamListener listener;
  listener = ImageStreamListener(
    (ImageInfo info, bool _) {
      stream.removeListener(listener);
      if (!completer.isCompleted) {
        completer.complete(info);
      }
    },
    onError: (Object error, StackTrace? stack) {
      stream.removeListener(listener);
      if (!completer.isCompleted) {
        completer.completeError(error, stack);
      }
    },
  );
  stream.addListener(listener);
  return completer.future;
}

(int r, int g, int b, int a) _readPixel(
  ByteData rgba,
  int width,
  int x,
  int y,
) {
  final off = (y * width + x) * 4;
  return (
    rgba.getUint8(off),
    rgba.getUint8(off + 1),
    rgba.getUint8(off + 2),
    rgba.getUint8(off + 3),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Item 5: AI large image decode safety, aspect ratio & translation alignment', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('wnacg_ai_decode_bounds_');
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
    });

    tearDown(() {
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
      if (tempDir.existsSync()) {
        try {
          tempDir.deleteSync(recursive: true);
        } catch (_) {}
      }
    });

    testWidgets(
      'reuses targetGalleryDecodeSize for ultra-long strips and oversized scans while keeping native quality under 4K',
      (WidgetTester tester) async {
        await tester.runAsync(() async {
          final normalFile = File('${tempDir.path}${Platform.pathSeparator}normal.png')
            ..writeAsBytesSync(
              _encodeSyntheticRgbPng(width: 800, height: 1200, bgR: 240, bgG: 240, bgB: 240),
              flush: true,
            );
          final stripFile = File('${tempDir.path}${Platform.pathSeparator}strip.png')
            ..writeAsBytesSync(
              _encodeSyntheticRgbPng(width: 1200, height: 8000, bgR: 255, bgG: 255, bgB: 255),
              flush: true,
            );
          final hugeScanFile = File('${tempDir.path}${Platform.pathSeparator}huge.png')
            ..writeAsBytesSync(
              _encodeSyntheticRgbPng(width: 6000, height: 4500, bgR: 255, bgG: 255, bgB: 255),
              flush: true,
            );

          const normalUrl = 'https://img4.wnimg2.cfd/data/501/normal.png';
          const stripUrl = 'https://img4.wnimg2.cfd/data/501/strip.png';
          const hugeUrl = 'https://img4.wnimg2.cfd/data/501/huge.png';

          Future<CacheImageResult> fakeCache(String url) async {
            if (url == normalUrl) {
              return CacheImageResult(localPath: normalFile.path, width: 800, height: 1200);
            }
            if (url == stripUrl) {
              return CacheImageResult(localPath: stripFile.path, width: 1200, height: 8000);
            }
            if (url == hugeUrl) {
              return CacheImageResult(localPath: hugeScanFile.path, width: 6000, height: 4500);
            }
            throw StateError('Unexpected URL $url');
          }

          // 1. Normal page (800x1200) decodes at 100% native resolution.
          final normalInfo = await _resolveProvider(
            AiPageImageProvider(
              url: normalUrl,
              state: const AiReaderState(aid: 501),
              cacheImageFn: fakeCache,
            ),
          );
          try {
            expect(normalInfo.image.width, 800);
            expect(normalInfo.image.height, 1200);
          } finally {
            normalInfo.dispose();
          }

          // 2. Ultra-long webtoon strip (1200x8000) is proportionally capped to targetGalleryDecodeSize.
          final expectedStrip = targetGalleryDecodeSize(1200, 8000);
          final stripInfo = await _resolveProvider(
            AiPageImageProvider(
              url: stripUrl,
              state: const AiReaderState(aid: 501),
              cacheImageFn: fakeCache,
            ),
          );
          try {
            expect(stripInfo.image.width, expectedStrip.width);
            expect(stripInfo.image.height, expectedStrip.height);
            expect(stripInfo.image.width, lessThanOrEqualTo(maxGalleryDecodeDimension));
            expect(stripInfo.image.height, lessThanOrEqualTo(maxGalleryDecodeDimension));
            expect(
              stripInfo.image.width * stripInfo.image.height,
              lessThanOrEqualTo(maxGalleryDecodePixels),
            );
            final origRatio = 1200 / 8000;
            final decodedRatio = stripInfo.image.width / stripInfo.image.height;
            expect((decodedRatio - origRatio).abs(), lessThan(0.005));
          } finally {
            stripInfo.dispose();
          }

          // 3. Oversized scan (6000x4500 = 27MP) is proportionally capped <= 4096 and <= 16MP.
          final expectedHuge = targetGalleryDecodeSize(6000, 4500);
          final hugeInfo = await _resolveProvider(
            AiPageImageProvider(
              url: hugeUrl,
              state: const AiReaderState(aid: 501),
              cacheImageFn: fakeCache,
            ),
          );
          try {
            expect(hugeInfo.image.width, expectedHuge.width);
            expect(hugeInfo.image.height, expectedHuge.height);
            expect(hugeInfo.image.width, lessThanOrEqualTo(maxGalleryDecodeDimension));
            expect(hugeInfo.image.height, lessThanOrEqualTo(maxGalleryDecodeDimension));
            expect(
              hugeInfo.image.width * hugeInfo.image.height,
              lessThanOrEqualTo(maxGalleryDecodePixels),
            );
            final origRatio = 6000 / 4500;
            final decodedRatio = hugeInfo.image.width / hugeInfo.image.height;
            expect((decodedRatio - origRatio).abs(), lessThan(0.005));
          } finally {
            hugeInfo.dispose();
          }
        });
      },
    );

    testWidgets(
      'keeps translation coordinates aligned and bounds offscreen render on oversized colored/original images',
      (WidgetTester tester) async {
        await tester.runAsync(() async {
          // 6000x3000 (2:1, 18MP) -> targetGalleryDecodeSize = 4096x2048 (exact 2:1, 8.39MP).
          // Place a red marker strictly inside box (x:0.25, y:0.50, w:0.30, h:0.20)
          // and a blue reference marker strictly outside at (x:0.05, y:0.05, w:0.08, h:0.08).
          final hugeColorFile = File(
            '${tempDir.path}${Platform.pathSeparator}huge_color_6000x3000.png',
          )..writeAsBytesSync(
              _encodeSyntheticRgbPng(
                width: 6000,
                height: 3000,
                bgR: 255,
                bgG: 255,
                bgB: 255,
                rects: const <_RectFill>[
                  _RectFill(
                    x: 0.28,
                    y: 0.54,
                    w: 0.24,
                    h: 0.12,
                    r: 230,
                    g: 20,
                    b: 20,
                  ),
                  _RectFill(
                    x: 0.05,
                    y: 0.05,
                    w: 0.08,
                    h: 0.08,
                    r: 20,
                    g: 60,
                    b: 240,
                  ),
                ],
              ),
              flush: true,
            );

          const origUrl = 'https://img4.wnimg2.cfd/data/502/01.png';
          const colorUrl = 'https://color.wnimg2.cfd/c/502/01.png';

          const boxes = <Map<String, dynamic>>[
            <String, dynamic>{
              'x': 0.25,
              'y': 0.50,
              'w': 0.30,
              'h': 0.20,
              'v': false,
              'skip': false,
              'zs': '译文对齐测试',
              'zh': '譯文對齊測試',
              'c': '#000000',
            },
          ];

          final state = const AiReaderState(
            aid: 502,
            colorEnabled: true,
            translationEnabled: true,
            simplified: true,
            colorPages: <String, String>{
              'data/502/01.png': colorUrl,
            },
            translationPages: <String, List<Map<String, dynamic>>>{
              'data/502/01.png': boxes,
            },
          );

          final info = await _resolveProvider(
            AiPageImageProvider(
              url: origUrl,
              state: state,
              siteHost: 'https://www.wnacg.buzz',
              cacheImageFn: (String url) async => CacheImageResult(
                localPath: hugeColorFile.path,
                width: 6000,
                height: 3000,
              ),
            ),
          );
          try {
            final expected = targetGalleryDecodeSize(6000, 3000);
            expect(info.image.width, expected.width);
            expect(info.image.height, expected.height);
            expect(info.image.width, 4096);
            expect(info.image.height, 2048);
            expect(
              (info.image.width / info.image.height - 6000 / 3000).abs(),
              lessThan(0.001),
            );

            final rgba = await info.image.toByteData(
              format: ui.ImageByteFormat.rawRgba,
            );
            expect(rgba, isNotNull);

            // Outside reference patch at normalized (0.09, 0.09) must remain blue.
            final outsidePixel = _readPixel(
              rgba!,
              info.image.width,
              (0.09 * info.image.width).round(),
              (0.09 * info.image.height).round(),
            );
            expect(outsidePixel.$3, greaterThan(200));
            expect(outsidePixel.$1, lessThan(60));

            // Inside translation box (x:0.25..0.55, y:0.50..0.70), the red marker
            // must be completely covered by the sampled white fill + dark text,
            // and dark translated text pixels must appear inside the scaled box.
            final boxLeft = (0.26 * info.image.width).round();
            final boxRight = (0.54 * info.image.width).round();
            final boxTop = (0.51 * info.image.height).round();
            final boxBottom = (0.69 * info.image.height).round();
            var redPixelsInsideBox = 0;
            var darkTextPixelsInsideBox = 0;
            for (var y = boxTop; y <= boxBottom; y += 4) {
              for (var x = boxLeft; x <= boxRight; x += 4) {
                final (r, g, b, _) = _readPixel(rgba, info.image.width, x, y);
                if (r > 180 && g < 80 && b < 80) {
                  redPixelsInsideBox++;
                }
                if (r < 90 && g < 90 && b < 90) {
                  darkTextPixelsInsideBox++;
                }
              }
            }
            expect(redPixelsInsideBox, 0);
            expect(darkTextPixelsInsideBox, greaterThan(20));
          } finally {
            info.dispose();
          }
        });
      },
    );
  });

  group('Item 4: Public HTTPS AI color sources, safe fallback & user-visible reason', () {
    test('validateAiColorImageUrl accepts public HTTPS providers and rejects unsafe URLs', () {
      const site = 'https://www.wnacg.buzz';

      // Public HTTPS hosts, relative URLs, and protocol-relative URLs are valid.
      expect(
        validateAiColorImageUrl('https://www.wnacg.buzz/color/01.webp', siteHost: site).allowed,
        isTrue,
      );
      expect(
        validateAiColorImageUrl('https://wnacg.buzz/color/01.webp', siteHost: site).allowed,
        isTrue,
      );
      expect(
        validateAiColorImageUrl('https://cdn.wnacg.buzz/color/01.webp', siteHost: site).allowed,
        isTrue,
      );
      expect(
        validateAiColorImageUrl('/data/color/01.webp', siteHost: site).allowed,
        isTrue,
      );
      expect(
        validateAiColorImageUrl('//img4.wnimg2.cfd/data/color/01.webp', siteHost: site).allowed,
        isTrue,
      );
      expect(
        validateAiColorImageUrl('https://color.wnimg2.cfd/c/01.webp?sign=abc', siteHost: site)
            .allowed,
        isTrue,
      );

      // A newly encountered public HTTPS provider and former mirrors are allowed.
      final newProvider = validateAiColorImageUrl(
        'https://ai-cdn.unknown.example/c/01.webp?token=SECRET_TOKEN_123',
        siteHost: site,
      );
      expect(newProvider.allowed, isTrue);
      expect(newProvider.normalizedUrl, contains('token=SECRET_TOKEN_123'));
      expect(
        validateAiColorImageUrl('https://wnimg2.cfd/c/01.webp', siteHost: site).allowed,
        isTrue,
      );
      expect(
        validateAiColorImageUrl('https://evilwnimg2.cfd/c/01.webp', siteHost: site).allowed,
        isTrue,
      );
      expect(
        validateAiColorImageUrl('https://www.wnacg.site/color/01.webp', siteHost: site).allowed,
        isTrue,
      );

      // Rejected inputs are intrinsically unsafe, not merely unlisted hosts.
      for (final unsafeUrl in const <String>[
        'http://img4.wnimg2.cfd/c/01.webp',
        'https://user:secret@img4.wnimg2.cfd/c/01.webp',
        'https://img4.wnimg2.cfd:8443/c/01.webp',
        'https://127.0.0.1/c/01.webp',
        'https://localhost/c/01.webp',
        'https://img4.wnimg2.cfd/c/01.webp\r\nX-Injected: 1',
      ]) {
        final check = validateAiColorImageUrl(unsafeUrl, siteHost: site);
        expect(check.allowed, isFalse, reason: 'Must reject $unsafeUrl');
        expect(
          check.blockReason,
          AiColorImageBlockReason.invalidOrNonHttpsUrl,
          reason: 'Expected invalidOrNonHttpsUrl for $unsafeUrl',
        );
        expect(check.host, isNull);
      }
    });

    testWidgets(
      'unsafe HTTP AI source falls back while a new public HTTPS provider loads without generation',
      (WidgetTester tester) async {
        final tempDir = Directory.systemTemp.createTempSync('wnacg_ai_cdn_direct_');
        addTearDown(() {
          PaintingBinding.instance.imageCache.clear();
          PaintingBinding.instance.imageCache.clearLiveImages();
          if (tempDir.existsSync()) {
            try {
              tempDir.deleteSync(recursive: true);
            } catch (_) {}
          }
        });

        final origFile = File('${tempDir.path}${Platform.pathSeparator}orig.png')
          ..writeAsBytesSync(
            _encodeSyntheticRgbPng(width: 24, height: 16, bgR: 255, bgG: 255, bgB: 255),
            flush: true,
          );
        final trustedColorFile = File(
          '${tempDir.path}${Platform.pathSeparator}trusted_color.png',
        )..writeAsBytesSync(
            _encodeSyntheticRgbPng(width: 30, height: 20, bgR: 10, bgG: 200, bgB: 80),
            flush: true,
          );

        const origPage1 = 'https://img4.wnimg2.cfd/data/601/01.png';
        const origPage2 = 'https://img4.wnimg2.cfd/data/601/02.png';
        const unsafeHttpPage1 =
            'http://ai-cdn.unknown.example/c/601/01.webp?token=SECRET_COLOR_TOKEN';
        const newPublicColorPage2 =
            'https://new-ai-cdn.example/c/601/02.webp?sig=PUBLIC_SIGNED_VALUE';

        final client = _StubAiClient()
          ..onStatus = (AiKind kind) async {
            if (kind == AiKind.color) {
              return const <String, dynamic>{
                'ok': 1,
                'state': 'done',
                'pages': 2,
                'done_pages': 2,
                'total': 50,
              };
            }
            return const <String, dynamic>{
              'ok': 1,
              'state': 'done',
              'pages': 2,
              'quota': 50,
            };
          }
          ..onResult = (AiKind kind) async {
            if (kind == AiKind.color) {
              return const <String, dynamic>{
                'ok': 1,
                'pages': <String, dynamic>{
                  'data/601/01.png': <String, dynamic>{'url': unsafeHttpPage1},
                  'data/601/02.png': <String, dynamic>{'url': newPublicColorPage2},
                },
              };
            }
            return const <String, dynamic>{
              'ok': 1,
              'pages': <Map<String, dynamic>>[
                <String, dynamic>{
                  'path': 'data/601/01.png',
                  'boxes': <Map<String, dynamic>>[
                    <String, dynamic>{
                      'x': 0.1,
                      'y': 0.1,
                      'w': 0.8,
                      'h': 0.8,
                      'zs': '回退译文',
                    },
                  ],
                },
              ],
            };
          };

        tester.view.physicalSize = const Size(320, 568);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        AiReaderState? latestState;
        await tester.pumpWidget(
          MaterialApp(
            home: AiReaderScope(
              aid: 601,
              siteHost: 'https://www.wnacg.buzz',
              isLoggedIn: () => true,
              clientFactory: (_) => client,
              child: Scaffold(
                appBar: AppBar(actions: const <Widget>[AiReaderButton()]),
                body: Builder(
                  builder: (BuildContext context) {
                    latestState = AiReaderScope.of(context);
                    return const SizedBox.shrink();
                  },
                ),
              ),
            ),
          ),
        );

        // Open AI panel and enable AI Color + AI Translation.
        await tester.tap(find.byType(AiReaderButton));
        await tester.pumpAndSettle();

        final colorSwitch = find.byKey(const ValueKey<String>('ai_switch_color'));
        await tester.ensureVisible(colorSwitch);
        await tester.tap(colorSwitch);
        await tester.pumpAndSettle();

        final trSwitch = find.byKey(const ValueKey<String>('ai_switch_translation'));
        await tester.ensureVisible(trSwitch);
        await tester.tap(trSwitch);
        await tester.pumpAndSettle();

        // Must never issue generation requests.
        expect(client.requestCalls, 0);
        expect(latestState!.colorCdnFallback, isNotNull);
        expect(latestState!.colorCdnFallback!.untrustedHosts, isEmpty);
        expect(latestState!.colorCdnFallback!.hasUnsafeUrl, isTrue);
        expect(latestState!.colorCdnFallback!.blockedPages, 1);
        expect(latestState!.colorCdnFallback!.totalColorPages, 2);

        // Unsafe HTTP URL is reported without exposing its signed query.
        final noticeFinder = find.byKey(
          const ValueKey<String>('ai_color_cdn_fallback_notice'),
        );
        await tester.ensureVisible(noticeFinder);
        expect(noticeFinder, findsOneWidget);
        final noticeText = tester
            .widget<Text>(
              find.descendant(of: noticeFinder, matching: find.byType(Text)),
            )
            .data!;
        expect(noticeText, contains('公开 HTTPS'));
        expect(noticeText, contains('1/2 页'));
        expect(noticeText, contains('安全回退原图'));
        expect(noticeText, isNot(contains('SECRET_COLOR_TOKEN')));
        expect(tester.takeException(), isNull);

        // Toolbar AiReaderButton also exposes fallback warning tooltip.
        final aiButton = tester.widget<IconButton>(
          find.descendant(
            of: find.byType(AiReaderButton),
            matching: find.byType(IconButton),
          ),
        );
        expect(aiButton.tooltip, contains('回退原图'));

        // Resolve page 1 (unsafe HTTP + translation): the color URL must not reach
        // cacheImageFn; fall back to original (24x16) and still overlay translation.
        final requestedCacheUrls = <String>[];
        await tester.runAsync(() async {
          Future<CacheImageResult> spyCache(String url) async {
            requestedCacheUrls.add(url);
            if (url == origPage1 || url == origPage2) {
              return CacheImageResult(localPath: origFile.path, width: 24, height: 16);
            }
            if (url == newPublicColorPage2) {
              return CacheImageResult(
                localPath: trustedColorFile.path,
                width: 30,
                height: 20,
              );
            }
            throw StateError('Untrusted URL should never reach cacheImageFn: $url');
          }

          var renderedOnFallback = false;
          final page1Info = await _resolveProvider(
            AiPageImageProvider(
              url: origPage1,
              state: latestState!,
              cacheImageFn: spyCache,
              renderTranslationFn: (
                ui.Image source,
                List<Map<String, dynamic>> boxes, {
                required bool simplified,
                required double scale,
              }) async {
                renderedOnFallback = true;
                expect(source.width, 24);
                expect(source.height, 16);
                return source;
              },
            ),
          );
          try {
            expect(page1Info.image.width, 24);
            expect(page1Info.image.height, 16);
            expect(renderedOnFallback, isTrue);
          } finally {
            page1Info.dispose();
          }

          // Unsafe HTTP URL was never contacted.
          expect(requestedCacheUrls, equals(<String>[origPage1]));

          // New public HTTPS provider loads its AI-colored image normally (30x20).
          final page2Info = await _resolveProvider(
            AiPageImageProvider(
              url: origPage2,
              state: latestState!,
              cacheImageFn: spyCache,
            ),
          );
          try {
            expect(page2Info.image.width, 30);
            expect(page2Info.image.height, 20);
          } finally {
            page2Info.dispose();
          }
          expect(
            requestedCacheUrls,
            equals(<String>[origPage1, newPublicColorPage2]),
          );
        });

        // Disabling AI color clears the fallback warning cleanly.
        await tester.ensureVisible(colorSwitch);
        await tester.tap(colorSwitch);
        await tester.pumpAndSettle();
        expect(latestState!.colorCdnFallback, isNull);
        expect(noticeFinder, findsNothing);
      },
    );

    testWidgets(
      'runtime 302 redirect to loopback is blocked, falls back to original, and surfaces reason in UI',
      (WidgetTester tester) async {
        final previousOverrides = HttpOverrides.current;
        HttpOverrides.global = _RejectRealNetworkOverrides();
        final tempRoot = Directory.systemTemp.createTempSync('wnacg_ai_cdn_redirect_');

        addTearDown(() async {
          cache.resetImageCacheForTest();
          await closeStorage();
          HttpOverrides.global = previousOverrides;
          PaintingBinding.instance.imageCache.clear();
          PaintingBinding.instance.imageCache.clearLiveImages();
          if (tempRoot.existsSync()) {
            try {
              tempRoot.deleteSync(recursive: true);
            } catch (_) {}
          }
        });

        final origPng = _encodeSyntheticRgbPng(
          width: 40,
          height: 30,
          bgR: 200,
          bgG: 220,
          bgB: 255,
        );
        const origUrl = 'https://img4.wnimg2.cfd/data/702/01.png';
        const sameOriginColorUrl = 'https://www.wnacg.buzz/color/702/01.png';
        const redirectedLoopback =
            'https://127.0.0.1/c/702/01.webp?sig=REDIRECT_SECRET_777';

        final fakeNet = _FakeRedirectNetwork()
          ..pngResponses[origUrl] = origPng
          ..redirectLocations[sameOriginColorUrl] = redirectedLoopback;

        await tester.runAsync(() async {
          await initStorage(root: tempRoot.path);
          await initHost();
          host = 'https://www.wnacg.buzz';
          cache.resetImageCacheForTest();
          cache.configureImageCacheForTest(
            httpClientFactory: fakeNet.createClient,
          );
        });

        final client = _StubAiClient()
          ..onStatus = (AiKind kind) async {
            return const <String, dynamic>{
              'ok': 1,
              'state': 'done',
              'pages': 1,
              'done_pages': 1,
              'total': 20,
            };
          }
          ..onResult = (AiKind kind) async {
            return const <String, dynamic>{
              'ok': 1,
              'pages': <String, dynamic>{
                'data/702/01.png': <String, dynamic>{'url': sameOriginColorUrl},
              },
            };
          };

        AiReaderState? latestState;
        await tester.pumpWidget(
          MaterialApp(
            home: AiReaderScope(
              aid: 702,
              siteHost: 'https://www.wnacg.buzz',
              isLoggedIn: () => true,
              clientFactory: (_) => client,
              child: Scaffold(
                appBar: AppBar(actions: const <Widget>[AiReaderButton()]),
                body: Builder(
                  builder: (BuildContext context) {
                    latestState = AiReaderScope.of(context);
                    return const SizedBox.shrink();
                  },
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.byType(AiReaderButton));
        await tester.pumpAndSettle();
        final colorSwitch = find.byKey(const ValueKey<String>('ai_switch_color'));
        await tester.ensureVisible(colorSwitch);
        await tester.tap(colorSwitch);
        await tester.pumpAndSettle();

        // Before downloading image, same-origin URL passed static check.
        expect(latestState!.colorCdnFallback, isNull);
        expect(client.requestCalls, 0);

        // Resolving page through real methods.cacheImage -> cache.dart rejects the
        // redirect to loopback before connecting to that destination.
        await tester.runAsync(() async {
          final info = await _resolveProvider(
            AiPageImageProvider(
              url: origUrl,
              state: latestState!,
            ),
          );
          try {
            expect(info.image.width, 40);
            expect(info.image.height, 30);
          } finally {
            info.dispose();
          }
          await Future<void>.delayed(const Duration(milliseconds: 20));
        });
        await tester.pumpAndSettle();

        // Zero requests were sent to the loopback redirect destination.
        expect(
          fakeNet.requestedUris.any((Uri u) => u.host == '127.0.0.1'),
          isFalse,
        );
        expect(
          fakeNet.requestedUris.map((Uri u) => u.toString()),
          containsAll(<String>[sameOriginColorUrl, origUrl]),
        );

        // Runtime block surfaced cleanly in state and UI without leaking query signature.
        expect(latestState!.colorCdnFallback, isNotNull);
        expect(latestState!.colorCdnFallback!.untrustedHosts, isEmpty);
        expect(latestState!.colorCdnFallback!.hasUnsafeUrl, isTrue);
        final noticeFinder = find.byKey(
          const ValueKey<String>('ai_color_cdn_fallback_notice'),
        );
        await tester.ensureVisible(noticeFinder);
        expect(noticeFinder, findsOneWidget);
        final noticeText = tester
            .widget<Text>(
              find.descendant(of: noticeFinder, matching: find.byType(Text)),
            )
            .data!;
        expect(noticeText, contains('公开 HTTPS'));
        expect(noticeText, contains('安全回退原图'));
        expect(noticeText, isNot(contains('REDIRECT_SECRET_777')));
        expect(client.requestCalls, 0);
      },
    );
  });
}
