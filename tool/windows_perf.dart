// ignore_for_file: invalid_use_of_visible_for_testing_member

import 'dart:async';
import 'dart:convert';
import 'dart:io' hide BytesBuilder;
import 'dart:typed_data';

import 'package:another_xlider/another_xlider.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/downloads.dart' as downloads;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/configs/login_state.dart' as login_state;
import 'package:wnacg/main.dart' as app;
import 'package:wnacg/screens/browser_screen.dart';
import 'package:wnacg/screens/comic_reader_screen.dart';
import 'package:wnacg/screens/components/images.dart';

const String _perfHost = 'www.wnacg.buzz';
const String _emptyAlbumListHtml =
    '<!doctype html><html><body><div class="gallary_wrap">'
    '<ul class="cc"></ul></div></body></html>';

const int _pageCount = 20;
const int _pngWidth = 1024;
const int _pngHeight = 1440;
const Duration _idleDuration = Duration(seconds: 5);
const Duration _globalTimeout = Duration(seconds: 90);
const Duration _watchdogTimeout = Duration(seconds: 105);

Future<void> main() async {
  final totalWatch = Stopwatch()..start();
  final result = <String, Object?>{
    'ok': false,
    'timedOut': false,
    'stage': 'init',
    'error': null,
    'platform': Platform.operatingSystem,
    'mode': kReleaseMode
        ? 'release'
        : kProfileMode
            ? 'profile'
            : 'debug',
    'timestamp': DateTime.now().toUtc().toIso8601String(),
    'untested': <String>[],
  };

  final outputPath = p.join(
    Directory.systemTemp.path,
    'wnacg-tools',
    'perf-result.json',
  );

  Directory? runDir;
  HttpOverrides? previousOverrides;
  MockClient? siteClient;
  MockClient? accountClient;

  final rawHttpRequests = <String>[];
  final siteRequests = <Uri>[];
  final accountRequests = <Uri>[];
  final unexpectedImageRequests = <Uri>[];
  var fixtureImageFetches = 0;

  var finished = false;
  final watchdog = Timer(_watchdogTimeout, () {
    if (finished) return;
    finished = true;
    result['ok'] = false;
    result['timedOut'] = true;
    result['error'] = 'Watchdog timeout after ${_watchdogTimeout.inSeconds}s';
    _markUntested(result);
    var cleaned = true;
    if (runDir != null && runDir!.existsSync()) {
      try {
        runDir!.deleteSync(recursive: true);
      } catch (_) {
        cleaned = false;
      }
    }
    result['cleanup'] = <String, Object?>{'tempDirDeleted': cleaned};
    result['totalElapsedMs'] = totalWatch.elapsedMilliseconds;
    _writeResultSync(outputPath, result);
    exit(2);
  });

  try {
    await () async {
      previousOverrides = HttpOverrides.current;
      HttpOverrides.global = _OfflineHttpOverrides((method, uri) {
        rawHttpRequests.add('$method $uri');
      });

      siteClient = MockClient((request) async {
        siteRequests.add(request.url);
        if (request.url.host.toLowerCase() == _perfHost &&
            request.url.path == '/albums.html') {
          return http.Response(
            _emptyAlbumListHtml,
            200,
            headers: const <String, String>{
              'content-type': 'text/html; charset=utf-8',
            },
          );
        }
        throw _offlineDnsException(request.url);
      });
      site.setSiteHttpClient(siteClient);

      accountClient = MockClient((request) async {
        accountRequests.add(request.url);
        throw _offlineDnsException(request.url);
      });
      account.configureAccountServiceForTest(
        account.AccountService(
          store: _InMemorySessionStore(),
          client: accountClient,
        ),
      );
      downloads.resetDownloadManagerConfig();
      cache.resetImageCacheForTest();
      login_state.resetLoginStateForTest();

      runDir = await Directory.systemTemp.createTemp('wnacg-perf-run-');
      final storageRoot = Directory(p.join(runDir!.path, 'storage'));
      await storageRoot.create(recursive: true);

      // 1. Real startup via bootstrapApp -> first operable BrowserScreen frame.
      result['stage'] = 'startup';
      WidgetsFlutterBinding.ensureInitialized();
      final browserFirstFrame = Completer<int>();
      WidgetsBinding.instance.addPersistentFrameCallback((_) {
        if (browserFirstFrame.isCompleted) return;
        final browserEl = _findElement<BrowserScreen>(
          WidgetsBinding.instance.rootElement,
        );
        if (browserEl == null || !browserEl.mounted) return;
        final box = browserEl.renderObject;
        if (box is RenderBox &&
            box.attached &&
            box.hasSize &&
            box.size.width > 0 &&
            box.size.height > 0 &&
            _findElement<AppBar>(browserEl) != null) {
          browserFirstFrame.complete(totalWatch.elapsedMilliseconds);
        }
      });

      await app.bootstrapApp(
        storageRoot: storageRoot.path,
        manageDesktopWindow: false,
        appKey: UniqueKey(),
      );

      final browserFirstFrameMs = await browserFirstFrame.future.timeout(
        const Duration(seconds: 20),
      );

      if (!p.isWithin(storageRoot.path, dataDir.path)) {
        throw StateError('Active dataDir escaped temp storageRoot.');
      }

      final pendingLogin = login_state.activeLoginCheckFuture;
      if (pendingLogin != null) {
        await pendingLogin.timeout(const Duration(seconds: 5));
      }
      await _waitUntil(
        () => siteRequests.isNotEmpty,
        timeout: const Duration(seconds: 10),
        reason: 'initial album list request did not complete',
      );
      await _waitFrame();
      final browserInteractiveMs = totalWatch.elapsedMilliseconds;

      result['startup'] = <String, Object?>{
        'browserFirstFrameMs': browserFirstFrameMs,
        'browserInteractiveMs': browserInteractiveMs,
        'siteRequests': siteRequests.length,
        'accountRequests': accountRequests.length,
        'rawHttpRequests': rawHttpRequests.length,
        'loginState': login_state.loginState.name,
        'rssBytes': ProcessInfo.currentRss,
        'processMaxRssBytes': ProcessInfo.maxRss,
      };

      // 2. Idle 5s: verify network requests and RSS stability.
      result['stage'] = 'idle';
      final idleSite0 = siteRequests.length;
      final idleAccount0 = accountRequests.length;
      final idleRaw0 = rawHttpRequests.length;
      final idleRssStart = ProcessInfo.currentRss;
      var idlePeakRss = idleRssStart;
      final idleWatch = Stopwatch()..start();
      while (idleWatch.elapsed < _idleDuration) {
        final remaining = _idleDuration - idleWatch.elapsed;
        await Future<void>.delayed(
          remaining < const Duration(milliseconds: 500)
              ? remaining
              : const Duration(milliseconds: 500),
        );
        final rss = ProcessInfo.currentRss;
        if (rss > idlePeakRss) idlePeakRss = rss;
      }
      final idleSiteDelta = siteRequests.length - idleSite0;
      final idleAccountDelta = accountRequests.length - idleAccount0;
      final idleRawDelta = rawHttpRequests.length - idleRaw0;
      final idleRssEnd = ProcessInfo.currentRss;
      if (idleRssEnd > idlePeakRss) idlePeakRss = idleRssEnd;

      result['idle'] = <String, Object?>{
        'durationMs': idleWatch.elapsedMilliseconds,
        'networkRequests': idleSiteDelta + idleAccountDelta + idleRawDelta,
        'siteRequests': idleSiteDelta,
        'accountRequests': idleAccountDelta,
        'rawHttpRequests': idleRawDelta,
        'rssStartBytes': idleRssStart,
        'rssEndBytes': idleRssEnd,
        'peakRssBytes': idlePeakRss,
        'processMaxRssBytes': ProcessInfo.maxRss,
      };

      // 3. Real ComicReaderScreen with fixed 20 local synthesized larger PNGs.
      result['stage'] = 'reader_setup';
      final fixtureDir = Directory(p.join(runDir!.path, 'fixtures'));
      await fixtureDir.create(recursive: true);

      final fixtureFiles = <String, File>{};
      final pages = <ComicPage>[];
      var fixtureTotalBytes = 0;
      for (var i = 0; i < _pageCount; i++) {
        final name = 'page_${i.toString().padLeft(2, '0')}.png';
        final pathKey = '/perf/$name';
        final file = File(p.join(fixtureDir.path, name));
        final pngBytes = _generateDeterministicPng(i, _pngWidth, _pngHeight);
        await file.writeAsBytes(pngBytes, flush: true);
        fixtureTotalBytes += pngBytes.length;
        fixtureFiles[pathKey] = file;
        pages.add(
          ComicPage(
            caption: 'page_${i + 1}',
            url: 'https://$_perfHost$pathKey',
          ),
        );
      }

      cache.configureImageCacheForTest(
        httpClientFactory: () => _LocalFixtureImageHttpClient(
          host: _perfHost,
          fixtureFiles: fixtureFiles,
          onFixtureRequest: (_) => fixtureImageFetches++,
          onUnexpectedRequest: unexpectedImageRequests.add,
        ),
      );

      result['stage'] = 'reader';
      final browserEl = _findElement<BrowserScreen>(
        WidgetsBinding.instance.rootElement,
      );
      if (browserEl == null) {
        throw StateError('BrowserScreen element not found before opening reader.');
      }

      final readerRawBefore = rawHttpRequests.length;
      final readerSiteBefore = siteRequests.length;
      final readerAccountBefore = accountRequests.length;
      final readerWatch = Stopwatch()..start();

      unawaited(
        Navigator.of(browserEl).push(
          MaterialPageRoute<void>(
            builder: (_) => ComicReaderScreen(
              comic: const ComicSimple(
                id: 990001,
                cover: '',
                title: 'M5 Perf Local Comic',
                favouriteId: 0,
              ),
              initRank: 0,
              fullScreenOnInit: false,
              loadResult: () async => ComicPagesResult(pages: pages),
            ),
          ),
        ),
      );

      await _waitUntil(
        () {
          final readerEl = _findElement<ComicReaderScreen>(
            WidgetsBinding.instance.rootElement,
          );
          return readerEl != null && _findElement<FlutterSlider>(readerEl) != null;
        },
        timeout: const Duration(seconds: 10),
        reason: 'ComicReaderScreen did not mount slider',
      );

      var readerPeakRss = ProcessInfo.currentRss;
      var renderedPages = 0;
      var renderErrors = 0;
      final renderedDimensions = <String>{};

      for (var i = 0; i < pages.length; i++) {
        final readerEl = _findElement<ComicReaderScreen>(
          WidgetsBinding.instance.rootElement,
        );
        if (readerEl == null) {
          throw StateError('ComicReaderScreen unmounted at page $i.');
        }

        if (i > 0) {
          final sliderEl = _findElement<FlutterSlider>(readerEl);
          final slider = sliderEl?.widget as FlutterSlider?;
          final onDragCompleted = slider?.onDragCompleted;
          if (onDragCompleted == null) {
            throw StateError('FlutterSlider.onDragCompleted unavailable at page $i.');
          }
          onDragCompleted(0, i.toDouble(), i.toDouble());
        }

        final targetUrl = pages[i].url;
        Size? decodedSize;
        await _waitUntil(
          () {
            final currentReader = _findElement<ComicReaderScreen>(
              WidgetsBinding.instance.rootElement,
            );
            if (currentReader == null) return false;
            final check = _inspectComicImageRender(currentReader, targetUrl);
            if (check.hasError) {
              renderErrors++;
              throw StateError('ComicImage rendered error state for $targetUrl.');
            }
            if (check.rendered &&
                check.imageWidth == _pngWidth &&
                check.imageHeight == _pngHeight) {
              decodedSize = Size(
                check.imageWidth.toDouble(),
                check.imageHeight.toDouble(),
              );
              return true;
            }
            return false;
          },
          timeout: const Duration(seconds: 10),
          reason: 'page $i ($targetUrl) did not render',
        );

        await _waitFrame();
        renderedPages++;
        renderedDimensions.add(
          '${decodedSize!.width.toInt()}x${decodedSize!.height.toInt()}',
        );
        final rss = ProcessInfo.currentRss;
        if (rss > readerPeakRss) readerPeakRss = rss;
      }

      final readerDurationMs = readerWatch.elapsedMilliseconds;
      final unexpectedReaderNet = (rawHttpRequests.length - readerRawBefore) +
          (siteRequests.length - readerSiteBefore) +
          (accountRequests.length - readerAccountBefore) +
          unexpectedImageRequests.length;

      result['reader'] = <String, Object?>{
        'tested': true,
        'pageCount': _pageCount,
        'pngWidth': _pngWidth,
        'pngHeight': _pngHeight,
        'fixtureTotalBytes': fixtureTotalBytes,
        'renderedPages': renderedPages,
        'renderErrors': renderErrors,
        'verifiedDimensions': renderedDimensions.toList()..sort(),
        'verifiedAllPagesRendered':
            renderedPages == _pageCount && renderErrors == 0,
        'fixtureCacheFetches': fixtureImageFetches,
        'unexpectedNetworkRequests': unexpectedReaderNet,
        'durationMs': readerDurationMs,
        'peakRssBytes': readerPeakRss,
        'processMaxRssBytes': ProcessInfo.maxRss,
      };

      if (renderedPages != _pageCount || renderErrors != 0) {
        throw StateError(
          'Reader rendering incomplete: $renderedPages/$_pageCount, errors=$renderErrors',
        );
      }
      if (unexpectedReaderNet != 0) {
        throw StateError(
          'Unexpected network requests during reader test: $unexpectedReaderNet',
        );
      }

      // 4. Close reader and measure disk/image cache before & after cleanup.
      result['stage'] = 'cache_cleanup';
      final navEl = _findElement<ComicReaderScreen>(
        WidgetsBinding.instance.rootElement,
      );
      if (navEl != null && Navigator.of(navEl).canPop()) {
        Navigator.of(navEl).pop();
        await _waitUntil(
          () =>
              _findElement<ComicReaderScreen>(
                WidgetsBinding.instance.rootElement,
              ) ==
              null,
          timeout: const Duration(seconds: 5),
          reason: 'ComicReaderScreen did not pop',
        );
      }
      await _waitFrame();
      await _waitFrame();

      final cacheDir = Directory(p.join(dataDir.path, cache.imageCacheDirName));
      final beforeDisk = await _measureDiskCache(cacheDir);
      final beforeImgCache = PaintingBinding.instance.imageCache;
      final beforeSnapshot = <String, Object?>{
        'diskFileCount': beforeDisk.fileCount,
        'diskImageFileCount': beforeDisk.imageFileCount,
        'diskBytes': beforeDisk.totalBytes,
        'flutterImageCacheCount': beforeImgCache.currentSize,
        'flutterImageCacheBytes': beforeImgCache.currentSizeBytes,
        'flutterLiveImageCount': beforeImgCache.liveImageCount,
        'rssBytes': ProcessInfo.currentRss,
      };

      await methods.cleanAllCache();
      beforeImgCache.clear();
      beforeImgCache.clearLiveImages();
      await _waitFrame();
      await _waitFrame();

      final afterDisk = await _measureDiskCache(cacheDir);
      final afterImgCache = PaintingBinding.instance.imageCache;
      final afterSnapshot = <String, Object?>{
        'diskFileCount': afterDisk.fileCount,
        'diskImageFileCount': afterDisk.imageFileCount,
        'diskBytes': afterDisk.totalBytes,
        'flutterImageCacheCount': afterImgCache.currentSize,
        'flutterImageCacheBytes': afterImgCache.currentSizeBytes,
        'flutterLiveImageCount': afterImgCache.liveImageCount,
        'rssBytes': ProcessInfo.currentRss,
      };

      final cleanVerified = beforeDisk.imageFileCount >= _pageCount &&
          beforeDisk.totalBytes > 0 &&
          afterDisk.fileCount == 0 &&
          afterDisk.totalBytes == 0;

      result['cache'] = <String, Object?>{
        'beforeClean': beforeSnapshot,
        'afterClean': afterSnapshot,
        'cleanedDiskBytes': beforeDisk.totalBytes - afterDisk.totalBytes,
        'cleanVerified': cleanVerified,
      };

      if (!cleanVerified) {
        throw StateError(
          'Cache cleanup verification failed: before=${beforeDisk.imageFileCount} images '
          '(${beforeDisk.totalBytes}B), after=${afterDisk.fileCount} files (${afterDisk.totalBytes}B)',
        );
      }

      result['stage'] = 'completed';
      result['ok'] = true;
    }().timeout(_globalTimeout);
  } on TimeoutException catch (e) {
    result['ok'] = false;
    result['timedOut'] = true;
    result['error'] = '$e';
    _markUntested(result);
  } catch (e, st) {
    result['ok'] = false;
    result['error'] = '$e';
    result['stackTrace'] = st.toString().split('\n').take(10).join('\n');
    _markUntested(result);
  } finally {
    final cleanedTemp = await _cleanupAll(
      runDir: runDir,
      previousOverrides: previousOverrides,
      siteClient: siteClient,
      accountClient: accountClient,
    );
    result['cleanup'] = <String, Object?>{'tempDirDeleted': cleanedTemp};
    result['totalElapsedMs'] = totalWatch.elapsedMilliseconds;
    if (!finished) {
      finished = true;
      watchdog.cancel();
      _writeResultSync(outputPath, result);
      exit(result['ok'] == true ? 0 : 1);
    }
  }
}

void _markUntested(Map<String, Object?> result) {
  final untested = <String>[];
  if (!result.containsKey('startup')) untested.add('startup');
  if (!result.containsKey('idle')) untested.add('idle');
  if (!result.containsKey('reader')) untested.add('reader');
  if (!result.containsKey('cache')) untested.add('cache');
  result['untested'] = untested;
}

void _writeResultSync(String outputPath, Map<String, Object?> result) {
  try {
    final file = File(outputPath);
    file.parent.createSync(recursive: true);
    const encoder = JsonEncoder.withIndent('  ');
    file.writeAsStringSync('${encoder.convert(result)}\n', flush: true);
  } catch (_) {}
}

Future<bool> _cleanupAll({
  required Directory? runDir,
  required HttpOverrides? previousOverrides,
  required MockClient? siteClient,
  required MockClient? accountClient,
}) async {
  try {
    final pendingLogin = login_state.activeLoginCheckFuture;
    if (pendingLogin != null) {
      await pendingLogin.timeout(const Duration(seconds: 2));
    }
  } catch (_) {}
  try {
    await downloads.stopDownloads().timeout(const Duration(seconds: 3));
  } catch (_) {}
  try {
    await Future<void>.delayed(const Duration(milliseconds: 100));
  } catch (_) {}

  downloads.resetDownloadManagerConfig();
  cache.resetImageCacheForTest();
  login_state.resetLoginStateForTest();
  account.resetAccountServiceForTest();
  site.setSiteHttpClient(null);
  site.closeSiteHttpClient();
  try {
    siteClient?.close();
  } catch (_) {}
  try {
    accountClient?.close();
  } catch (_) {}
  try {
    await closeStorage().timeout(const Duration(seconds: 5));
  } catch (_) {}
  HttpOverrides.global = previousOverrides;

  if (runDir == null) return true;
  for (var attempt = 0; attempt < 4; attempt++) {
    if (!await runDir.exists()) return true;
    try {
      await runDir.delete(recursive: true);
      return true;
    } catch (_) {
      await Future<void>.delayed(const Duration(milliseconds: 150));
    }
  }
  return !(await runDir.exists());
}

Future<void> _waitFrame() async {
  final binding = WidgetsBinding.instance;
  if (!binding.hasScheduledFrame) {
    binding.scheduleFrame();
  }
  await binding.endOfFrame.timeout(const Duration(seconds: 5));
}

Future<void> _waitUntil(
  bool Function() predicate, {
  required Duration timeout,
  required String reason,
}) async {
  final sw = Stopwatch()..start();
  while (sw.elapsed < timeout) {
    if (predicate()) return;
    await Future<void>.delayed(const Duration(milliseconds: 30));
    await _waitFrame();
  }
  if (predicate()) return;
  throw TimeoutException('Timed out after ${timeout.inMilliseconds}ms: $reason');
}

Element? _findElement<T extends Widget>(Element? root) {
  if (root == null) return null;
  Element? match;
  void visit(Element el) {
    if (match != null) return;
    if (el.widget is T) {
      match = el;
      return;
    }
    el.visitChildren(visit);
  }

  visit(root);
  return match;
}

class _ImageRenderCheck {
  final bool rendered;
  final bool hasError;
  final int imageWidth;
  final int imageHeight;

  const _ImageRenderCheck({
    this.rendered = false,
    this.hasError = false,
    this.imageWidth = 0,
    this.imageHeight = 0,
  });
}

_ImageRenderCheck _inspectComicImageRender(Element readerRoot, String url) {
  Element? imageEl;
  void findTarget(Element el) {
    if (imageEl != null) return;
    final widget = el.widget;
    if (widget is ComicImage && widget.url == url) {
      imageEl = el;
      return;
    }
    el.visitChildren(findTarget);
  }

  findTarget(readerRoot);
  final target = imageEl;
  if (target == null) return const _ImageRenderCheck();

  var hasError = false;
  RawImage? rawImage;
  Element? rawImageEl;

  void inspect(Element el) {
    final w = el.widget;
    if (w is Icon && w.icon == Icons.error_outline) {
      hasError = true;
    } else if (w is RawImage && rawImage == null) {
      rawImage = w;
      rawImageEl = el;
    }
    el.visitChildren(inspect);
  }

  inspect(target);
  if (hasError) return const _ImageRenderCheck(hasError: true);

  final img = rawImage?.image;
  final box = rawImageEl?.renderObject;
  if (img != null &&
      box is RenderBox &&
      box.attached &&
      box.hasSize &&
      box.size.width > 0 &&
      box.size.height > 0) {
    return _ImageRenderCheck(
      rendered: true,
      imageWidth: img.width,
      imageHeight: img.height,
    );
  }
  return const _ImageRenderCheck();
}

Future<({int fileCount, int imageFileCount, int totalBytes})> _measureDiskCache(
  Directory dir,
) async {
  if (!await dir.exists()) {
    return (fileCount: 0, imageFileCount: 0, totalBytes: 0);
  }
  var fileCount = 0;
  var imageFileCount = 0;
  var totalBytes = 0;
  await for (final entity in dir.list(recursive: false, followLinks: false)) {
    if (entity is! File) continue;
    final stat = await entity.stat();
    if (stat.type != FileSystemEntityType.file) continue;
    fileCount++;
    totalBytes += stat.size;
    if (!entity.path.endsWith('.meta.json')) {
      imageFileCount++;
    }
  }
  return (
    fileCount: fileCount,
    imageFileCount: imageFileCount,
    totalBytes: totalBytes,
  );
}

// Deterministic larger 8-bit RGB PNG generator (identical across runs).
Uint8List _generateDeterministicPng(int pageIndex, int width, int height) {
  final rowStride = 1 + width * 3;
  final raw = Uint8List(height * rowStride);
  var state = (0x9E3779B9 ^ ((pageIndex + 1) * 0x85EBCA6B)) & 0xFFFFFFFF;
  for (var y = 0; y < height; y++) {
    final rowBase = y * rowStride;
    raw[rowBase] = 0; // filter: None
    var pos = rowBase + 1;
    final yBand = (y >> 4) + pageIndex * 11;
    for (var x = 0; x < width; x += 4) {
      state ^= (state << 13) & 0xFFFFFFFF;
      state ^= state >>> 17;
      state ^= (state << 5) & 0xFFFFFFFF;
      final r = (state ^ yBand) & 0xFF;
      final g = ((state >>> 8) ^ (x >> 3)) & 0xFF;
      final b = ((state >>> 16) ^ (pageIndex * 19 + (y & 0x3F))) & 0xFF;
      for (var k = 0; k < 4 && (x + k) < width; k++) {
        raw[pos++] = (r + k * 3) & 0xFF;
        raw[pos++] = (g + k * 5) & 0xFF;
        raw[pos++] = (b + k * 7) & 0xFF;
      }
    }
  }

  final compressed = ZLibCodec(level: 1).encode(raw);
  final out = BytesBuilder(copy: false);
  out.add(const <int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);

  final ihdr = Uint8List(13);
  final ihdrBd = ByteData.sublistView(ihdr);
  ihdrBd.setUint32(0, width, Endian.big);
  ihdrBd.setUint32(4, height, Endian.big);
  ihdr[8] = 8; // bit depth
  ihdr[9] = 2; // RGB
  _writePngChunk(out, 'IHDR', ihdr);
  _writePngChunk(out, 'IDAT', compressed);
  _writePngChunk(out, 'IEND', const <int>[]);
  return out.takeBytes();
}

void _writePngChunk(BytesBuilder out, String type, List<int> data) {
  final header = Uint8List(8);
  ByteData.sublistView(header).setUint32(0, data.length, Endian.big);
  final typeBytes = ascii.encode(type);
  header.setRange(4, 8, typeBytes);
  out.add(header);
  out.add(data);
  final crc = _crc32(typeBytes, data);
  final crcBytes = Uint8List(4);
  ByteData.sublistView(crcBytes).setUint32(0, crc, Endian.big);
  out.add(crcBytes);
}

final Uint32List _crcTable = _buildCrcTable();

Uint32List _buildCrcTable() {
  final table = Uint32List(256);
  for (var n = 0; n < 256; n++) {
    var c = n;
    for (var k = 0; k < 8; k++) {
      c = (c & 1) != 0 ? (0xEDB88320 ^ (c >>> 1)) : (c >>> 1);
    }
    table[n] = c;
  }
  return table;
}

int _crc32(List<int> typeBytes, List<int> data) {
  var c = 0xFFFFFFFF;
  for (var i = 0; i < typeBytes.length; i++) {
    c = _crcTable[(c ^ typeBytes[i]) & 0xFF] ^ (c >>> 8);
  }
  for (var i = 0; i < data.length; i++) {
    c = _crcTable[(c ^ data[i]) & 0xFF] ^ (c >>> 8);
  }
  return (c ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}

SocketException _offlineDnsException(Uri uri) {
  final host = uri.host.isEmpty ? _perfHost : uri.host;
  return SocketException(
    "Failed host lookup: '$host'",
    osError: const OSError('No such host is known.', 11001),
  );
}

class _InMemorySessionStore implements account.SessionStore {
  final Map<String, String> _entries = <String, String>{};

  @override
  Future<String?> readCookie(String origin) async {
    return _entries[account.normalizeHttpsOrigin(origin)];
  }

  @override
  Future<void> writeCookie(String origin, String cookieHeader) async {
    _entries[account.normalizeHttpsOrigin(origin)] =
        account.sanitizeCookieHeader(cookieHeader);
  }

  @override
  Future<void> deleteCookie(String origin) async {
    _entries.remove(account.normalizeHttpsOrigin(origin));
  }
}

class _OfflineHttpOverrides extends HttpOverrides {
  final void Function(String method, Uri uri) onRequest;

  _OfflineHttpOverrides(this.onRequest);

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    return _OfflineHttpClient(onRequest);
  }
}

class _OfflineHttpClient implements HttpClient {
  final void Function(String method, Uri uri) onRequest;

  _OfflineHttpClient(this.onRequest);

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
  Future<HttpClientRequest> openUrl(String method, Uri url) {
    onRequest(method, url);
    return Future<HttpClientRequest>.error(_offlineDnsException(url));
  }

  @override
  Future<HttpClientRequest> open(
    String method,
    String host,
    int port,
    String path,
  ) =>
      openUrl(method, Uri(scheme: 'http', host: host, port: port, path: path));

  @override
  Future<HttpClientRequest> getUrl(Uri url) => openUrl('GET', url);

  @override
  Future<HttpClientRequest> postUrl(Uri url) => openUrl('POST', url);

  @override
  Future<HttpClientRequest> headUrl(Uri url) => openUrl('HEAD', url);

  @override
  Future<HttpClientRequest> putUrl(Uri url) => openUrl('PUT', url);

  @override
  Future<HttpClientRequest> deleteUrl(Uri url) => openUrl('DELETE', url);

  @override
  Future<HttpClientRequest> patchUrl(Uri url) => openUrl('PATCH', url);

  @override
  Future<HttpClientRequest> get(String host, int port, String path) =>
      open('GET', host, port, path);

  @override
  Future<HttpClientRequest> post(String host, int port, String path) =>
      open('POST', host, port, path);

  @override
  Future<HttpClientRequest> head(String host, int port, String path) =>
      open('HEAD', host, port, path);

  @override
  Future<HttpClientRequest> put(String host, int port, String path) =>
      open('PUT', host, port, path);

  @override
  Future<HttpClientRequest> delete(String host, int port, String path) =>
      open('DELETE', host, port, path);

  @override
  Future<HttpClientRequest> patch(String host, int port, String path) =>
      open('PATCH', host, port, path);

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) {
    throw UnsupportedError(
      'Offline HttpClient does not support ${invocation.memberName}',
    );
  }
}

class _LocalFixtureImageHttpClient implements HttpClient {
  final String host;
  final Map<String, File> fixtureFiles;
  final void Function(Uri uri) onFixtureRequest;
  final void Function(Uri uri) onUnexpectedRequest;

  _LocalFixtureImageHttpClient({
    required this.host,
    required this.fixtureFiles,
    required this.onFixtureRequest,
    required this.onUnexpectedRequest,
  });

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
  Future<HttpClientRequest> getUrl(Uri url) => openUrl('GET', url);

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) {
    final file = (method == 'GET' &&
            url.scheme == 'https' &&
            url.host.toLowerCase() == host)
        ? fixtureFiles[url.path]
        : null;
    if (file == null) {
      onUnexpectedRequest(url);
      return Future<HttpClientRequest>.error(_offlineDnsException(url));
    }
    onFixtureRequest(url);
    return Future<HttpClientRequest>.value(_LocalFixtureRequest(file));
  }

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) {
    throw UnsupportedError(
      'LocalFixtureImageHttpClient does not support ${invocation.memberName}',
    );
  }
}

class _LocalFixtureRequest implements HttpClientRequest {
  final File _file;

  _LocalFixtureRequest(this._file);

  @override
  bool followRedirects = true;

  @override
  int maxRedirects = 5;

  @override
  final HttpHeaders headers = _MemoryHttpHeaders();

  @override
  Future<HttpClientResponse> close() async {
    final bytes = await _file.readAsBytes();
    return _LocalFixtureResponse(bytes);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) {
    throw UnsupportedError(
      'LocalFixtureRequest does not support ${invocation.memberName}',
    );
  }
}

class _LocalFixtureResponse extends Stream<List<int>>
    implements HttpClientResponse {
  final Uint8List _bytes;

  _LocalFixtureResponse(this._bytes);

  @override
  int get statusCode => HttpStatus.ok;

  @override
  int get contentLength => _bytes.length;

  @override
  final HttpHeaders headers = _MemoryHttpHeaders(<String, List<String>>{
    HttpHeaders.contentTypeHeader: const <String>['image/png'],
  });

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    return Stream<List<int>>.value(_bytes).listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) {
    throw UnsupportedError(
      'LocalFixtureResponse does not support ${invocation.memberName}',
    );
  }
}

class _MemoryHttpHeaders implements HttpHeaders {
  final Map<String, List<String>> _values;

  _MemoryHttpHeaders([Map<String, List<String>>? initial])
      : _values = <String, List<String>>{
          if (initial != null)
            for (final entry in initial.entries)
              entry.key.toLowerCase(): List<String>.from(entry.value),
        };

  @override
  List<String>? operator [](String name) => _values[name.toLowerCase()];

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    _values[name.toLowerCase()] = <String>['$value'];
  }

  @override
  void add(String name, Object value, {bool preserveHeaderCase = false}) {
    (_values[name.toLowerCase()] ??= <String>[]).add('$value');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) {
    throw UnsupportedError(
      'MemoryHttpHeaders does not support ${invocation.memberName}',
    );
  }
}
