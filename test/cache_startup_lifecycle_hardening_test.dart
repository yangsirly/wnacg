import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/storage.dart' as storage;
import 'package:wnacg/configs/auto_clean.dart';

const String _siteHost = 'https://www.wnacg.buzz';
const int _sevenDaysMs = 1000 * 3600 * 24 * 7;
const int _oneYearMs = 1000 * 3600 * 24 * 30 * 12;

// Valid 1x1 RGB PNG (68 bytes).
final Uint8List _png1x1 = Uint8List.fromList(
  base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4z8AAAAMBAQDJ/pLvAAAAAElFTkSuQmCC',
  ),
);

// Valid 2x2 RGB PNG (distinct dimensions and byte length from _png1x1).
final Uint8List _png2x2 = Uint8List.fromList(
  base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAEElEQVR4nGP4z8AARAwQCgAf7gP9i18U1AAAAABJRU5ErkJggg==',
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final tempDirs = <Directory>[];
  HttpOverrides? previousHttpOverrides;
  late DateTime fakeNow;
  late List<Uri> imageRequests;
  late FutureOr<_FakeResponse> Function(Uri uri) imageHandler;

  Future<Directory> createTempRoot(String suffix) async {
    final dir = await Directory.systemTemp.createTemp('wnacg_clh_$suffix');
    tempDirs.add(dir);
    return dir;
  }

  Future<({String url, String key, File dataFile, File metaFile})>
  seedCacheEntry({
    required Directory cacheDir,
    required String name,
    required DateTime timestamp,
    Uint8List? bytes,
    int width = 1,
    int height = 1,
  }) async {
    final payload = bytes ?? _png1x1;
    final url = 'https://img4.wnimg2.cfd/clh/$name.png';
    final key = sha256.convert(utf8.encode(url)).toString();
    final fileName = '$key.png';
    final dataFile = File(p.join(cacheDir.path, fileName));
    final metaFile = File(p.join(cacheDir.path, '$key.meta.json'));

    await dataFile.writeAsBytes(payload, flush: true);
    await dataFile.setLastModified(timestamp);
    final stat = await dataFile.stat();
    final tsMs = timestamp.millisecondsSinceEpoch;
    final meta = <String, Object>{
      'file': fileName,
      'width': width,
      'height': height,
      'size': payload.length,
      'updatedAt': tsMs,
      'accessedAt': tsMs,
      'fileMtime': stat.modified.millisecondsSinceEpoch,
    };
    await metaFile.writeAsString(jsonEncode(meta), flush: true);
    return (url: url, key: key, dataFile: dataFile, metaFile: metaFile);
  }

  setUpAll(() {
    previousHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = _RejectAllNetworkOverrides();
  });

  tearDownAll(() {
    HttpOverrides.global = previousHttpOverrides;
  });

  setUp(() {
    fakeNow = DateTime.utc(2026, 6, 20, 12, 0, 0);
    imageRequests = <Uri>[];
    imageHandler = (uri) {
      imageRequests.add(uri);
      return _FakeResponse(bytes: _png1x1);
    };
    cache.resetImageCacheForTest();
    cache.configureImageCacheForTest(
      clock: () => fakeNow,
      httpClientFactory: () => _FakeHttpClient((uri) => imageHandler(uri)),
    );
  });

  tearDown(() async {
    cache.resetImageCacheForTest();
    final pending = activeStartupAutoCleanFuture;
    if (pending != null) {
      await pending;
    }
    await storage.closeStorage();
    for (final dir in List<Directory>.from(tempDirs)) {
      if (await dir.exists()) {
        try {
          await dir.delete(recursive: true);
        } catch (_) {}
      }
    }
    tempDirs.clear();
  });

  test(
    'non-deferred stale touch rejects overwrite after concurrent replacement or deletion',
    () async {
      final root = await createTempRoot('stale_touch_');
      await storage.initStorage(root: root.path);
      final cacheDir = Directory(
        p.join(storage.dataDir.path, cache.imageCacheDirName),
      );
      await cacheDir.create(recursive: true);

      // Seed v1 (1x1) at t0, then advance past 1s touch window so read takes
      // the non-deferred _writeTouchUnlocked(deferred: false) path.
      final t0 = fakeNow;
      final seeded = await seedCacheEntry(
        cacheDir: cacheDir,
        name: 'race_target',
        timestamp: t0,
        bytes: _png1x1,
        width: 1,
        height: 1,
      );
      fakeNow = t0.add(const Duration(seconds: 5));

      final statReached = Completer<void>();
      final resumeStat = Completer<void>();
      var interceptedOnce = false;
      final outer = Zone.current;

      late Future<void> readerFuture;
      await IOOverrides.runZoned(
        () async {
          readerFuture = cache
              .cacheImage(host: _siteHost, url: seeded.url)
              .then<void>((_) {});
          await statReached.future;

          // Replace disk files with v2 (2x2, larger byte length, newer updatedAt)
          // while Reader A is paused after reading v1 metadata.
          final t1 = fakeNow.add(const Duration(seconds: 1));
          await outer.run(
            () => seedCacheEntry(
              cacheDir: cacheDir,
              name: 'race_target',
              timestamp: t1,
              bytes: _png2x2,
              width: 2,
              height: 2,
            ),
          );

          resumeStat.complete();
          await readerFuture;
        },
        createFile: (path) {
          final real = outer.run(() => File(path));
          if (!interceptedOnce && p.normalize(path) == seeded.dataFile.path) {
            return _PausedStatFile(
              real,
              shouldPause: () {
                if (interceptedOnce) return false;
                interceptedOnce = true;
                return true;
              },
              onReached: () => statReached.complete(),
              gate: resumeStat.future,
            );
          }
          return real;
        },
      );

      // Stale touch must have been rejected: v2 metadata & bytes stay intact.
      final metaAfter =
          jsonDecode(await seeded.metaFile.readAsString())
              as Map<String, dynamic>;
      expect(metaAfter['size'], _png2x2.length);
      expect(metaAfter['width'], 2);
      expect(metaAfter['height'], 2);
      expect(await seeded.dataFile.readAsBytes(), _png2x2);

      // Subsequent read must hit v2 on disk without deleting or re-fetching it.
      final nextRead = await cache.cacheImage(host: _siteHost, url: seeded.url);
      expect(nextRead.width, 2);
      expect(nextRead.height, 2);
      expect(imageRequests, isEmpty);
    },
  );

  test(
    'cleanAllCache reuses zero budget only after genuinely complete clear',
    () async {
      final root = await createTempRoot('clean_all_budget_');
      await storage.initStorage(root: root.path);
      cache.configureImageCacheForTest(maxCacheBytes: 3 * _png1x1.length);

      final cacheDir = Directory(
        p.join(storage.dataDir.path, cache.imageCacheDirName),
      );
      await cacheDir.create(recursive: true);

      await cache.cacheImage(
        host: _siteHost,
        url: 'https://img4.wnimg2.cfd/clh/a.png',
      );
      await cache.cacheImage(
        host: _siteHost,
        url: 'https://img4.wnimg2.cfd/clh/b.png',
      );

      var blockDeletePath = '';
      final counted = _CountedDirectory(
        cacheDir,
        onListFile: (file) {
          if (blockDeletePath.isNotEmpty &&
              p.normalize(file.path) == blockDeletePath) {
            return _FailingDeleteFile(file);
          }
          return file;
        },
      );
      final outer = Zone.current;

      await IOOverrides.runZoned(
        () async {
          // 1. Genuinely complete clear sets budget to 0: next 2 writes skip scan.
          await cache.cleanAllCache();
          final listingsAfterCompleteClear = counted.listings;

          final c = await cache.cacheImage(
            host: _siteHost,
            url: 'https://img4.wnimg2.cfd/clh/c.png',
          );
          final d = await cache.cacheImage(
            host: _siteHost,
            url: 'https://img4.wnimg2.cfd/clh/d.png',
          );
          expect(counted.listings, listingsAfterCompleteClear);
          expect(await File(c.localPath).exists(), isTrue);
          expect(await File(d.localPath).exists(), isTrue);

          // 2. Incomplete clear (one file delete fails) must NOT reset budget
          // to 0; next write reconciles from disk instead.
          blockDeletePath = p.normalize(c.localPath);
          await cache.cleanAllCache();
          blockDeletePath = '';
          final listingsAfterPartialClear = counted.listings;

          await cache.cacheImage(
            host: _siteHost,
            url: 'https://img4.wnimg2.cfd/clh/e.png',
          );
          expect(counted.listings, listingsAfterPartialClear + 1);
        },
        createDirectory: (path) => p.normalize(path) == cacheDir.path
            ? counted
            : outer.run(() => Directory(path)),
      );
    },
  );

  test(
    'uninterrupted autoCleanStartupBounded reuses retained budget and concurrent write stays safe',
    () async {
      final root = await createTempRoot('bounded_budget_');
      await storage.initStorage(root: root.path);
      cache.configureImageCacheForTest(maxCacheBytes: 3 * _png1x1.length);

      final cacheDir = Directory(
        p.join(storage.dataDir.path, cache.imageCacheDirName),
      );
      await cacheDir.create(recursive: true);

      final kept = await seedCacheEntry(
        cacheDir: cacheDir,
        name: 'keep_1',
        timestamp: fakeNow.subtract(const Duration(hours: 1)),
      );
      await seedCacheEntry(
        cacheDir: cacheDir,
        name: 'exp_1',
        timestamp: fakeNow.subtract(const Duration(days: 10)),
      );
      await seedCacheEntry(
        cacheDir: cacheDir,
        name: 'exp_2',
        timestamp: fakeNow.subtract(const Duration(days: 9)),
      );

      final counted = _CountedDirectory(cacheDir);
      final outer = Zone.current;
      await IOOverrides.runZoned(
        () async {
          expect(
            await cache.autoCleanStartupBounded(
              expire: _sevenDaysMs,
              batchSize: 1,
            ),
            isTrue,
          );
          final listingsAfterSweep = counted.listings;

          // Retained budget is 1x _png1x1.length -> 2 new writes fit with 0 scans.
          fakeNow = fakeNow.add(const Duration(seconds: 2));
          final w1 = await cache.cacheImage(
            host: _siteHost,
            url: 'https://img4.wnimg2.cfd/clh/w1.png',
          );
          fakeNow = fakeNow.add(const Duration(seconds: 2));
          final w2 = await cache.cacheImage(
            host: _siteHost,
            url: 'https://img4.wnimg2.cfd/clh/w2.png',
          );
          expect(counted.listings, listingsAfterSweep);
          expect(await kept.dataFile.exists(), isTrue);
          expect(await File(w1.localPath).exists(), isTrue);
          expect(await File(w2.localPath).exists(), isTrue);

          // 4th entry exceeds 3x limit -> indexed eviction removes oldest (keep_1) with 0 extra scans.
          fakeNow = fakeNow.add(const Duration(seconds: 2));
          final w3 = await cache.cacheImage(
            host: _siteHost,
            url: 'https://img4.wnimg2.cfd/clh/w3.png',
          );
          expect(counted.listings, listingsAfterSweep);
          expect(await kept.dataFile.exists(), isFalse);
          expect(await File(w3.localPath).exists(), isTrue);
        },
        createDirectory: (path) => p.normalize(path) == cacheDir.path
            ? counted
            : outer.run(() => Directory(path)),
      );
    },
  );

  test(
    'shortening auto_clean while an older startup sweep is in flight prevents stale cooldown overwrite across restart',
    () async {
      final root = await createTempRoot('shorten_race_');
      await storage.initStorage(root: root.path);
      await storage.writeProperty('auto_clean', '$_oneYearMs');

      final cacheDir = Directory(
        p.join(storage.dataDir.path, cache.imageCacheDirName),
      );
      await cacheDir.create(recursive: true);

      final aged10d = await seedCacheEntry(
        cacheDir: cacheDir,
        name: 'aged_10d',
        timestamp: fakeNow.subtract(const Duration(days: 10)),
      );
      await seedCacheEntry(
        cacheDir: cacheDir,
        name: 'very_old_1',
        timestamp: fakeNow.subtract(const Duration(days: 400)),
      );
      await seedCacheEntry(
        cacheDir: cacheDir,
        name: 'very_old_2',
        timestamp: fakeNow.subtract(const Duration(days: 401)),
      );

      final reachBatch1 = Completer<void>();
      final releaseOldSweep = Completer<void>();
      cache.configureImageCacheForTest(
        onStartupCleanBatchForTest: (batchIndex) async {
          if (batchIndex == 1 && !reachBatch1.isCompleted) {
            reachBatch1.complete();
            await releaseOldSweep.future;
          }
        },
      );

      await initAutoCleanConfig();
      final oldSweep = runStartupAutoCleanIfDue(batchSize: 1);
      expect(activeStartupAutoCleanFuture, isNotNull);
      await reachBatch1.future;

      // User shortens retention from 1 year -> 7 days while old sweep is paused.
      await applyAutoCleanSetting(
        '$_sevenDaysMs',
        triggerCleanupIfShortened: false,
      );
      expect(await storage.readProperty('auto_clean_last_at'), isEmpty);

      // Release old sweep: it must abort and NOT re-stamp auto_clean_last_at.
      releaseOldSweep.complete();
      expect(await oldSweep, isFalse);
      expect(await storage.readProperty('auto_clean_last_at'), isEmpty);

      // Simulate shutdown + cold restart before any 7-day sweep completed.
      await storage.closeStorage();
      cache.resetImageCacheForTest();
      cache.configureImageCacheForTest(
        clock: () => fakeNow,
        httpClientFactory: () => _FakeHttpClient((uri) => imageHandler(uri)),
      );

      await storage.initStorage(root: root.path);
      await initAutoCleanConfig();

      // Immediately after restart, 10-day-old file is still rejected on read
      // and non-forced startup sweep runs (cooldown was preserved empty).
      imageHandler = (uri) {
        imageRequests.add(uri);
        throw SocketException('Offline: $uri');
      };
      await expectLater(
        cache.cacheImage(host: _siteHost, url: aged10d.url),
        throwsA(isA<cache.ImageCacheException>()),
      );
      expect(await runStartupAutoCleanIfDue(), isTrue);
      expect(await aged10d.dataFile.exists(), isFalse);
      expect(await storage.readProperty('auto_clean_last_at'), isNotEmpty);
    },
  );

  test(
    'initAutoCleanConfig arms default read-time expiry before storage read and activeStartupAutoCleanFuture settles cleanly on shutdown',
    () async {
      // Closed storage throws StateError, yet default 7-day read-time expiry
      // is already armed before the failing property read.
      await expectLater(initAutoCleanConfig(), throwsStateError);

      final root = await createTempRoot('shutdown_handle_');
      await storage.initStorage(root: root.path);
      final cacheDir = Directory(
        p.join(storage.dataDir.path, cache.imageCacheDirName),
      );
      await cacheDir.create(recursive: true);

      final expired = await seedCacheEntry(
        cacheDir: cacheDir,
        name: 'armed_default_old',
        timestamp: fakeNow.subtract(const Duration(days: 10)),
      );
      await seedCacheEntry(
        cacheDir: cacheDir,
        name: 'armed_default_old_2',
        timestamp: fakeNow.subtract(const Duration(days: 11)),
      );

      // Even without calling initAutoCleanConfig() again, the pre-armed 7-day
      // guard blocks reading the 10-day-old entry offline.
      imageHandler = (uri) {
        imageRequests.add(uri);
        throw SocketException('Offline: $uri');
      };
      await expectLater(
        cache.cacheImage(host: _siteHost, url: expired.url),
        throwsA(isA<cache.ImageCacheException>()),
      );

      final reached = Completer<void>();
      final release = Completer<void>();
      cache.configureImageCacheForTest(
        onStartupCleanBatchForTest: (batchIndex) async {
          if (batchIndex == 1 && !reached.isCompleted) {
            reached.complete();
            await release.future;
          }
        },
      );

      final sweep = runStartupAutoCleanIfDue(batchSize: 1);
      final tracked = activeStartupAutoCleanFuture;
      expect(tracked, isNotNull);
      await reached.future;

      // Simulate teardown sequence: reset cache epoch + close storage, then
      // await tracked handle cleanly.
      cache.resetImageCacheForTest();
      release.complete();
      expect(await tracked, isFalse);
      expect(await sweep, isFalse);
      expect(activeStartupAutoCleanFuture, isNull);
    },
  );
}

class _RejectAllNetworkOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw StateError('Real network access is forbidden in offline tests.');
  }
}

class _PausedStatFile extends Fake implements File {
  _PausedStatFile(
    this.real, {
    required this.shouldPause,
    required this.onReached,
    required this.gate,
  });

  final File real;
  final bool Function() shouldPause;
  final void Function() onReached;
  final Future<void> gate;

  @override
  String get path => real.path;

  @override
  Future<FileStat> stat() async {
    final snapshot = await real.stat();
    if (shouldPause()) {
      onReached();
      await gate;
    }
    return snapshot;
  }

  @override
  Future<bool> exists() => real.exists();

  @override
  Future<Uint8List> readAsBytes() => real.readAsBytes();

  @override
  Future<void> setLastModified(DateTime time) => real.setLastModified(time);
}

class _FailingDeleteFile extends Fake implements File {
  _FailingDeleteFile(this.real);

  final File real;

  @override
  String get path => real.path;

  @override
  Future<bool> exists() => real.exists();

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) {
    return Future<FileSystemEntity>.error(
      FileSystemException('Simulated locked file', real.path),
    );
  }
}

class _CountedDirectory extends Fake implements Directory {
  _CountedDirectory(this.real, {this.onListFile});

  final Directory real;
  final File Function(File file)? onListFile;
  int listings = 0;

  @override
  String get path => real.path;

  @override
  Future<bool> exists() => real.exists();

  @override
  Future<Directory> create({bool recursive = false}) =>
      real.create(recursive: recursive);

  @override
  Stream<FileSystemEntity> list({
    bool recursive = false,
    bool followLinks = true,
  }) {
    listings++;
    return real.list(recursive: recursive, followLinks: followLinks).map((e) {
      if (e is File && onListFile != null) {
        return onListFile!(e);
      }
      return e;
    });
  }
}

class _FakeHttpClient extends Fake implements HttpClient {
  _FakeHttpClient(this._respond);

  final FutureOr<_FakeResponse> Function(Uri uri) _respond;

  @override
  Duration? connectionTimeout;

  @override
  Duration idleTimeout = Duration.zero;

  @override
  bool autoUncompress = true;

  @override
  Future<HttpClientRequest> getUrl(Uri url) async =>
      _FakeRequest(() => _respond(url));

  @override
  void close({bool force = false}) {}
}

class _FakeRequest extends Fake implements HttpClientRequest {
  _FakeRequest(this._openResponse);

  final FutureOr<_FakeResponse> Function() _openResponse;

  @override
  final HttpHeaders headers = _FakeHeaders();

  @override
  bool followRedirects = true;

  @override
  int maxRedirects = 0;

  @override
  Future<HttpClientResponse> close() async => await _openResponse();
}

class _FakeHeaders extends Fake implements HttpHeaders {
  final Map<String, List<String>> _values = <String, List<String>>{};

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    _values[name.toLowerCase()] = <String>[value.toString()];
  }

  @override
  List<String>? operator [](String name) => _values[name.toLowerCase()];
}

class _FakeResponse extends Stream<List<int>> implements HttpClientResponse {
  _FakeResponse({required this.bytes});

  final Uint8List bytes;

  @override
  final int statusCode = HttpStatus.ok;

  @override
  int get contentLength => bytes.length;

  @override
  final HttpHeaders headers = _FakeHeaders()
    ..set(HttpHeaders.contentTypeHeader, 'image/png');

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int>)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    return Stream<List<int>>.value(bytes).listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
