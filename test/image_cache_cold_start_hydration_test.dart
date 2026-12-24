import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:wnacg/backend/cache.dart';
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/entities.dart';

const String _testHost = 'https://www.cloudwn.shop';

final Uint8List _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8A'
  'AQUBAScY42YAAAAASUVORK5CYII=',
);

Uint8List _corruptSameSizePng() {
  final copy = Uint8List.fromList(_png);
  for (var i = 41; i < copy.length - 12; i++) {
    copy[i] = 0xFF;
  }
  return copy;
}

Future<({String url, String key, File dataFile, File metaFile})> _seedEntry({
  required Directory cacheDir,
  required String name,
  required DateTime timestamp,
  Uint8List? bytes,
}) async {
  final payload = bytes ?? _png;
  final url = '$_testHost/$name.png';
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
    'width': 1,
    'height': 1,
    'size': payload.length,
    'updatedAt': tsMs,
    'accessedAt': tsMs,
    'fileMtime': stat.modified.millisecondsSinceEpoch,
  };
  await metaFile.writeAsString(jsonEncode(meta), flush: true);
  return (url: url, key: key, dataFile: dataFile, metaFile: metaFile);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final tempDirs = <Directory>[];
  late DateTime fakeNow;
  late List<Uri> networkRequests;

  Future<Directory> createTempRoot(String prefix) async {
    final dir = await Directory.systemTemp.createTemp('wnacg_hyd_$prefix');
    tempDirs.add(dir);
    return dir;
  }

  setUpAll(() {
    HttpOverrides.global = _RejectAllNetworkOverrides();
  });

  tearDownAll(() {
    HttpOverrides.global = null;
  });

  setUp(() {
    fakeNow = DateTime.utc(2026, 6, 20, 12, 0, 0);
    networkRequests = <Uri>[];
    resetImageCacheForTest();
    configureImageCacheForTest(
      clock: () => fakeNow,
      maxConcurrentDownloads: 4,
      httpClientFactory: () => _FakeHttpClient((uri) {
        networkRequests.add(uri);
        return _png;
      }),
    );
  });

  tearDown(() async {
    resetImageCacheForTest();
    final pending = activeCacheIndexHydrationForTest;
    if (pending != null) {
      await pending;
    }
    await closeStorage();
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
    'cold-start miss does not stall concurrent disk hit or 5th download, reconciles touches, and evicts oldest LRU after hydration',
    () async {
      final root = await createTempRoot('concurrent_');
      await initStorage(root: root.path);
      final cacheDir = await Directory(
        p.normalize(p.join(dataDir.path, imageCacheDirName)),
      ).create(recursive: true);

      // Seed 6 prior-session entries (timestamps 1 hour ago, outside 1s touch window).
      final priorBase = fakeNow.subtract(const Duration(hours: 1));
      final seeded =
          <({String url, String key, File dataFile, File metaFile})>[];
      for (var i = 0; i < 6; i++) {
        seeded.add(
          await _seedEntry(
            cacheDir: cacheDir,
            name: 'seed_$i',
            timestamp: priorBase.add(Duration(seconds: i * 10)),
          ),
        );
      }

      // Allow 7 total entries so 6 cold-start misses + concurrently touched seed_0
      // survive while the 5 untouched oldest prior entries (seed_1..seed_5) are evicted.
      configureImageCacheForTest(maxCacheBytes: 7 * _png.length);

      final scanEntered = Completer<void>();
      final releaseScan = Completer<void>();
      final counted = _GatedListDirectory(
        cacheDir,
        onList: () {
          if (!scanEntered.isCompleted) {
            scanEntered.complete();
          }
          return releaseScan.future;
        },
      );
      final outer = Zone.current;

      await IOOverrides.runZoned(
        () async {
          // 1. Trigger cold-start miss #1: must complete immediately while scan is paused.
          final miss1 = await cacheImage(
            host: _testHost,
            url: '/cold_miss_1.png',
          );
          expect(await File(miss1.localPath).exists(), isTrue);
          await scanEntered.future;
          expect(counted.listings, 1);

          // 2. Concurrent prior-session disk cache hit (non-deferred _touchEntrySafe)
          //    on the oldest entry (seed_0) must complete immediately while scan is paused.
          fakeNow = fakeNow.add(const Duration(seconds: 1));
          final hit0 = await cacheImage(host: _testHost, url: seeded[0].url);
          expect(hit0.localPath, seeded[0].dataFile.path);

          // 3. 5 concurrent cold-start downloads (exceeding 4 permits) must all
          //    complete without waiting on the paused hydration scan.
          fakeNow = fakeNow.add(const Duration(seconds: 1));
          final batchResults =
              await Future.wait<CacheImageResult>(<Future<CacheImageResult>>[
                for (var i = 2; i <= 6; i++)
                  cacheImage(host: _testHost, url: '/cold_miss_$i.png'),
              ]);
          expect(batchResults, hasLength(5));
          // Single coalesced hydration scan across all cold-start misses.
          expect(counted.listings, 1);

          // 4. Release background hydration and await completion.
          releaseScan.complete();
          final hydration = activeCacheIndexHydrationForTest;
          expect(hydration, isNotNull);
          await hydration;

          // All 6 cold-start misses are protected and touched seed_0 moved to MRU,
          // so all 7 survive while untouched oldest seed_1..seed_5 are evicted.
          expect(await File(miss1.localPath).exists(), isTrue);
          for (final res in batchResults) {
            expect(await File(res.localPath).exists(), isTrue);
          }
          expect(await seeded[0].dataFile.exists(), isTrue);
          for (var i = 1; i < 6; i++) {
            expect(await seeded[i].dataFile.exists(), isFalse);
          }
        },
        createDirectory: (path) => p.normalize(path) == cacheDir.path
            ? counted
            : outer.run(() => Directory(path)),
      );
    },
  );

  test(
    'hydration delta reconciliation preserves concurrent touch order and evictUnusableCachedImage removals',
    () async {
      final root = await createTempRoot('delta_reconcile_');
      await initStorage(root: root.path);
      final cacheDir = await Directory(
        p.normalize(p.join(dataDir.path, imageCacheDirName)),
      ).create(recursive: true);

      final priorBase = fakeNow.subtract(const Duration(hours: 1));
      final old0 = await _seedEntry(
        cacheDir: cacheDir,
        name: 'old_0',
        timestamp: priorBase,
      );
      final old1 = await _seedEntry(
        cacheDir: cacheDir,
        name: 'old_1',
        timestamp: priorBase.add(const Duration(seconds: 10)),
      );
      final corrupt2 = await _seedEntry(
        cacheDir: cacheDir,
        name: 'corrupt_2',
        timestamp: priorBase.add(const Duration(seconds: 20)),
      );

      // Budget holds 2 entries.
      configureImageCacheForTest(maxCacheBytes: 2 * _png.length);

      final scanEntered = Completer<void>();
      final releaseScan = Completer<void>();
      final counted = _GatedListDirectory(
        cacheDir,
        onList: () {
          if (!scanEntered.isCompleted) {
            scanEntered.complete();
          }
          return releaseScan.future;
        },
      );
      final outer = Zone.current;

      await IOOverrides.runZoned(
        () async {
          // Cold miss starts hydration (paused).
          final newEntry = await cacheImage(
            host: _testHost,
            url: '/new_entry.png',
          );
          await scanEntered.future;

          // Touch old_0 so it becomes newer than old_1.
          fakeNow = fakeNow.add(const Duration(seconds: 2));
          await cacheImage(host: _testHost, url: old0.url);

          // Corrupt and evict corrupt_2 during the hydration window.
          await corrupt2.dataFile.writeAsBytes(
            _corruptSameSizePng(),
            flush: true,
          );
          expect(
            await evictUnusableCachedImage(
              host: _testHost,
              url: corrupt2.url,
              expectedLocalPath: corrupt2.dataFile.path,
            ),
            isTrue,
          );

          releaseScan.complete();
          final hydration = activeCacheIndexHydrationForTest;
          if (hydration != null) {
            await hydration;
          }

          // Surviving 2 entries must be new_entry and touched old_0; old_1 evicted, corrupt_2 gone.
          expect(await File(newEntry.localPath).exists(), isTrue);
          expect(await old0.dataFile.exists(), isTrue);
          expect(await old1.dataFile.exists(), isFalse);
          expect(await corrupt2.dataFile.exists(), isFalse);

          // Subsequent write uses warm index with 0 extra scans.
          final listingsAfterHydration = counted.listings;
          fakeNow = fakeNow.add(const Duration(seconds: 2));
          final another = await cacheImage(
            host: _testHost,
            url: '/another_entry.png',
          );
          expect(counted.listings, listingsAfterHydration);
          expect(await File(another.localPath).exists(), isTrue);
        },
        createDirectory: (path) => p.normalize(path) == cacheDir.path
            ? counted
            : outer.run(() => Directory(path)),
      );
    },
  );

  test(
    'autoCleanStartupBounded reconciles concurrent writes via delta log and publishes index',
    () async {
      final root = await createTempRoot('startup_delta_');
      await initStorage(root: root.path);
      final cacheDir = await Directory(
        p.normalize(p.join(dataDir.path, imageCacheDirName)),
      ).create(recursive: true);

      const sevenDaysMs = 1000 * 3600 * 24 * 7;
      final kept = await _seedEntry(
        cacheDir: cacheDir,
        name: 'kept_valid',
        timestamp: fakeNow.subtract(const Duration(hours: 2)),
      );
      final expired1 = await _seedEntry(
        cacheDir: cacheDir,
        name: 'expired_1',
        timestamp: fakeNow.subtract(const Duration(days: 10)),
      );
      final expired2 = await _seedEntry(
        cacheDir: cacheDir,
        name: 'expired_2',
        timestamp: fakeNow.subtract(const Duration(days: 9)),
      );

      configureImageCacheForTest(maxCacheBytes: 3 * _png.length);

      final reachedBatch1 = Completer<void>();
      final releaseBatch1 = Completer<void>();
      configureImageCacheForTest(
        onStartupCleanBatchForTest: (batchIndex) async {
          if (batchIndex == 1 && !reachedBatch1.isCompleted) {
            reachedBatch1.complete();
            await releaseBatch1.future;
          }
        },
      );

      final counted = _GatedListDirectory(cacheDir);
      final outer = Zone.current;
      await IOOverrides.runZoned(
        () async {
          final sweepFuture = autoCleanStartupBounded(
            expire: sevenDaysMs,
            batchSize: 1,
          );
          await reachedBatch1.future;

          // Concurrent cold-start write during startup cleanup!
          fakeNow = fakeNow.add(const Duration(seconds: 2));
          final concurrentWrite = await cacheImage(
            host: _testHost,
            url: '/concurrent_during_sweep.png',
          );
          // Let any background hydration from the write settle before resuming sweep.
          final bgHydration = activeCacheIndexHydrationForTest;
          if (bgHydration != null) {
            await bgHydration;
          }

          releaseBatch1.complete();
          expect(await sweepFuture, isTrue);
          expect(await expired1.dataFile.exists(), isFalse);
          expect(await expired2.dataFile.exists(), isFalse);
          expect(await kept.dataFile.exists(), isTrue);
          expect(await File(concurrentWrite.localPath).exists(), isTrue);

          // Index is warm with [kept, concurrentWrite] (2 entries).
          // Next write fits (3 entries), 4th evicts oldest (kept) with 0 extra scans!
          final listingsAfterSweep = counted.listings;
          fakeNow = fakeNow.add(const Duration(seconds: 2));
          final w3 = await cacheImage(
            host: _testHost,
            url: '/post_sweep_3.png',
          );
          fakeNow = fakeNow.add(const Duration(seconds: 2));
          final w4 = await cacheImage(
            host: _testHost,
            url: '/post_sweep_4.png',
          );

          expect(counted.listings, listingsAfterSweep);
          expect(await kept.dataFile.exists(), isFalse);
          expect(await File(concurrentWrite.localPath).exists(), isTrue);
          expect(await File(w3.localPath).exists(), isTrue);
          expect(await File(w4.localPath).exists(), isTrue);
        },
        createDirectory: (path) => p.normalize(path) == cacheDir.path
            ? counted
            : outer.run(() => Directory(path)),
      );
    },
  );

  test(
    'imageCacheSizeBytes scans outside _maintenanceLock without blocking concurrent hits and preserves scope',
    () async {
      final root = await createTempRoot('size_lockfree_');
      await initStorage(root: root.path);
      final cacheDir = await Directory(
        p.normalize(p.join(dataDir.path, imageCacheDirName)),
      ).create(recursive: true);

      final priorBase = fakeNow.subtract(const Duration(hours: 1));
      final entryA = await _seedEntry(
        cacheDir: cacheDir,
        name: 'size_a',
        timestamp: priorBase,
      );
      final entryB = await _seedEntry(
        cacheDir: cacheDir,
        name: 'size_b',
        timestamp: priorBase.add(const Duration(seconds: 5)),
      );
      final orphan = File(p.join(cacheDir.path, 'orphan.tmp'));
      await orphan.writeAsBytes(Uint8List(123), flush: true);

      // Foreign subdirectory inside image_cache and downloads outside image_cache must be excluded.
      final foreignSubdir = await Directory(
        p.join(cacheDir.path, 'nested'),
      ).create();
      await File(
        p.join(foreignSubdir.path, 'ignored.bin'),
      ).writeAsBytes(Uint8List(999), flush: true);
      final downloadsFile = File(p.join(dataDir.path, 'downloads', 'ch1.jpg'));
      await downloadsFile.parent.create(recursive: true);
      await downloadsFile.writeAsBytes(Uint8List(555), flush: true);

      final expectedSize =
          await entryA.dataFile.length() +
          await entryA.metaFile.length() +
          await entryB.dataFile.length() +
          await entryB.metaFile.length() +
          123;

      final statReached = Completer<void>();
      final releaseStat = Completer<void>();
      var pausedOnce = false;
      final outer = Zone.current;

      await IOOverrides.runZoned(
        () async {
          final sizeFuture = imageCacheSizeBytes();
          await statReached.future;

          // While imageCacheSizeBytes is paused mid-stat, a non-deferred disk hit
          // (which acquires _maintenanceLock) must complete immediately!
          final hit = await cacheImage(host: _testHost, url: entryB.url);
          expect(hit.localPath, entryB.dataFile.path);

          releaseStat.complete();
          final measured = await sizeFuture;
          expect(measured, expectedSize);
        },
        createDirectory: (path) {
          final real = outer.run(() => Directory(path));
          if (p.normalize(path) == cacheDir.path) {
            return _GatedListDirectory(
              real,
              wrapFile: (file) {
                if (!pausedOnce &&
                    p.normalize(file.path) == p.normalize(orphan.path)) {
                  pausedOnce = true;
                  return _PausedStatFile(
                    file,
                    onStat: () {
                      if (!statReached.isCompleted) {
                        statReached.complete();
                      }
                      return releaseStat.future;
                    },
                  );
                }
                return file;
              },
            );
          }
          return real;
        },
      );
    },
  );

  test(
    'storage root switch and resetImageCacheForTest prevent stale hydration from publishing',
    () async {
      final root1 = await createTempRoot('root1_');
      final root2 = await createTempRoot('root2_');
      await initStorage(root: root1.path);
      final cacheDir1 = await Directory(
        p.normalize(p.join(dataDir.path, imageCacheDirName)),
      ).create(recursive: true);

      final scanEntered = Completer<void>();
      final releaseScan = Completer<void>();
      final counted1 = _GatedListDirectory(
        cacheDir1,
        onList: () {
          if (!scanEntered.isCompleted) {
            scanEntered.complete();
          }
          return releaseScan.future;
        },
      );
      final outer = Zone.current;

      late Future<void> staleHydration;
      await IOOverrides.runZoned(
        () async {
          await cacheImage(host: _testHost, url: '/root1_img.png');
          await scanEntered.future;
          staleHydration = activeCacheIndexHydrationForTest!;
        },
        createDirectory: (path) => p.normalize(path) == cacheDir1.path
            ? counted1
            : outer.run(() => Directory(path)),
      );

      // Switch storage root while root1 hydration is still paused.
      await closeStorage();
      await initStorage(root: root2.path);
      final cacheDir2 = await Directory(
        p.normalize(p.join(dataDir.path, imageCacheDirName)),
      ).create(recursive: true);

      releaseScan.complete();
      await staleHydration;

      // root2 must still hydrate itself on its first cold write.
      final counted2 = _GatedListDirectory(cacheDir2);
      await IOOverrides.runZoned(
        () async {
          await cacheImage(host: _testHost, url: '/root2_img.png');
          expect(counted2.listings, 1);
          final h2 = activeCacheIndexHydrationForTest;
          if (h2 != null) {
            await h2;
          }
        },
        createDirectory: (path) => p.normalize(path) == cacheDir2.path
            ? counted2
            : outer.run(() => Directory(path)),
      );
    },
  );
}

class _RejectAllNetworkOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw StateError('Real network access is forbidden in unit tests.');
  }
}

class _GatedListDirectory extends Fake implements Directory {
  _GatedListDirectory(this.real, {this.onList, this.wrapFile});

  final Directory real;
  final Future<void> Function()? onList;
  final File Function(File file)? wrapFile;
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
    return _listStream(recursive: recursive, followLinks: followLinks);
  }

  Stream<FileSystemEntity> _listStream({
    required bool recursive,
    required bool followLinks,
  }) async* {
    if (onList != null) {
      await onList!();
    }
    await for (final entity in real.list(
      recursive: recursive,
      followLinks: followLinks,
    )) {
      if (entity is File && wrapFile != null) {
        yield wrapFile!(entity);
      } else {
        yield entity;
      }
    }
  }
}

class _PausedStatFile extends Fake implements File {
  _PausedStatFile(this.real, {required this.onStat});

  final File real;
  final Future<void> Function() onStat;

  @override
  String get path => real.path;

  @override
  Future<FileStat> stat() async {
    await onStat();
    return real.stat();
  }
}

class _FakeHttpClient extends Fake implements HttpClient {
  _FakeHttpClient(this._handler);
  final Uint8List Function(Uri uri) _handler;

  @override
  Duration? connectionTimeout;
  @override
  Duration idleTimeout = const Duration(seconds: 15);
  @override
  bool autoUncompress = true;

  @override
  Future<HttpClientRequest> getUrl(Uri url) async {
    return _FakeHttpRequest(url, _handler);
  }

  @override
  void close({bool force = false}) {}
}

class _FakeHttpRequest extends Fake implements HttpClientRequest {
  _FakeHttpRequest(this.uri, this._handler);
  @override
  final Uri uri;
  final Uint8List Function(Uri uri) _handler;
  @override
  bool followRedirects = false;
  @override
  int maxRedirects = 0;
  @override
  final HttpHeaders headers = _FakeHttpHeaders();

  @override
  Future<HttpClientResponse> close() async {
    return _FakeHttpResponse(_handler(uri));
  }
}

class _FakeHttpResponse extends Stream<List<int>>
    implements HttpClientResponse {
  _FakeHttpResponse(this._bytes);
  final Uint8List _bytes;

  @override
  int get statusCode => HttpStatus.ok;
  @override
  int get contentLength => _bytes.length;
  @override
  HttpHeaders get headers => _FakeHttpHeaders();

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
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHttpHeaders extends Fake implements HttpHeaders {
  final Map<String, List<String>> _map = <String, List<String>>{};

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    _map[name.toLowerCase()] = <String>[value.toString()];
  }

  @override
  List<String>? operator [](String name) => _map[name.toLowerCase()];
}
