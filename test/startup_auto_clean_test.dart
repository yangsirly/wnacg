import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/downloads.dart' as downloads;
import 'package:wnacg/backend/history.dart' as history;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart' as storage;
import 'package:wnacg/configs/auto_clean.dart';
import 'package:wnacg/configs/login_state.dart' as login_state;
import 'package:wnacg/configs/view_log_clean.dart';
import 'package:wnacg/screens/app_screen.dart';
import 'package:wnacg/screens/components/quick_resume.dart';
import 'package:wnacg/screens/home_screen.dart';
import 'package:wnacg/screens/init_screen.dart';

const String _siteHost = 'https://www.wnacg.buzz';
const int _sevenDaysMs = 1000 * 3600 * 24 * 7;
const int _oneYearMs = 1000 * 3600 * 24 * 30 * 12;

final Uint8List _pngBytes = Uint8List.fromList(
  base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4z8AAAAMBAQDJ/pLvAAAAAElFTkSuQmCC',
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
    final dir = await Directory.systemTemp.createTemp('wnacg_d01_$suffix');
    tempDirs.add(dir);
    return dir;
  }

  Future<({String url, String key, File dataFile, File metaFile})>
  seedCacheEntry({
    required Directory cacheDir,
    required String name,
    required DateTime timestamp,
  }) async {
    final url = 'https://img4.wnimg2.cfd/d01/$name.png';
    final key = sha256.convert(utf8.encode(url)).toString();
    final fileName = '$key.png';
    final dataFile = File(p.join(cacheDir.path, fileName));
    final metaFile = File(p.join(cacheDir.path, '$key.meta.json'));

    await dataFile.writeAsBytes(_pngBytes, flush: true);
    await dataFile.setLastModified(timestamp);
    final stat = await dataFile.stat();
    final tsMs = timestamp.millisecondsSinceEpoch;
    final meta = <String, Object>{
      'file': fileName,
      'width': 1,
      'height': 1,
      'size': _pngBytes.length,
      'updatedAt': tsMs,
      'accessedAt': tsMs,
      'fileMtime': stat.modified.millisecondsSinceEpoch,
    };
    await metaFile.writeAsString(jsonEncode(meta), flush: true);
    return (url: url, key: key, dataFile: dataFile, metaFile: metaFile);
  }

  Future<void> pumpUntil(
    WidgetTester tester,
    FutureOr<bool> Function() predicate, {
    int maxSteps = 200,
  }) async {
    for (var i = 0; i < maxSteps; i++) {
      await tester.pump();
      final matched = await tester.runAsync<bool>(
        () async => await predicate(),
      );
      if (matched == true) {
        return;
      }
      await tester.runAsync<void>(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 10));
    }
    fail('Condition not met within $maxSteps pump cycles.');
  }

  setUpAll(() {
    previousHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = _RejectAllNetworkOverrides();
  });

  tearDownAll(() {
    HttpOverrides.global = previousHttpOverrides;
  });

  setUp(() {
    rootBundle.evict('lib/assets/version.txt');
    fakeNow = DateTime.utc(2026, 6, 15, 12, 0, 0);
    imageRequests = <Uri>[];
    imageHandler = (uri) {
      imageRequests.add(uri);
      return _FakeResponse(bytes: _pngBytes);
    };
    cache.resetImageCacheForTest();
    cache.configureImageCacheForTest(
      clock: () => fakeNow,
      httpClientFactory: () => _FakeHttpClient((uri) => imageHandler(uri)),
    );
    downloads.resetDownloadManagerConfig();
    login_state.resetLoginStateForTest();
  });

  tearDown(() async {
    cache.resetImageCacheForTest();
    downloads.resetDownloadManagerConfig();
    login_state.resetLoginStateForTest();
    account.resetAccountServiceForTest();
    site.setSiteHttpClient(null);
    site.closeSiteHttpClient();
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

  testWidgets(
    'InitScreen opens AppScreen before deferred sweep completes while blocking expired history and expired cache reads',
    (tester) async {
      final siteClient = MockClient(
        (req) async => throw SocketException('Offline: ${req.url}'),
      );
      final accountClient = MockClient(
        (req) async => throw SocketException('Offline: ${req.url}'),
      );
      site.setSiteHttpClient(siteClient);
      account.configureAccountServiceForTest(
        account.AccountService(
          store: _InMemorySessionStore(),
          client: accountClient,
        ),
      );

      final batch0Reached = Completer<void>();
      final allowBatch0 = Completer<void>();

      late Directory root;
      late Directory cacheDir;
      late File downloadFile;
      late ({String url, String key, File dataFile, File metaFile}) expired0;
      late ({String url, String key, File dataFile, File metaFile}) expired1;
      late ({String url, String key, File dataFile, File metaFile}) fresh0;
      late String expired0MetaBefore;
      late int expired0MtimeBefore;

      await tester.runAsync<void>(() async {
        root = await createTempRoot('init_screen_');
        await storage.initStorage(root: root.path);
        await storage.writeProperty('auto_clean', '$_sevenDaysMs');
        await storage.writeProperty(
          'viewLog_clean',
          '${const Duration(days: 30).inMilliseconds}',
        );

        cacheDir = Directory(
          p.join(storage.dataDir.path, cache.imageCacheDirName),
        );
        await cacheDir.create(recursive: true);

        downloadFile = File(
          p.join(storage.dataDir.path, 'downloads', '42', '00001.jpg'),
        );
        await downloadFile.parent.create(recursive: true);
        await downloadFile.writeAsBytes(const <int>[0xFF, 0xD8, 0xFF, 0xD9]);

        expired0 = await seedCacheEntry(
          cacheDir: cacheDir,
          name: 'old_0',
          timestamp: fakeNow.subtract(const Duration(days: 10)),
        );
        expired1 = await seedCacheEntry(
          cacheDir: cacheDir,
          name: 'old_1',
          timestamp: fakeNow.subtract(const Duration(days: 9)),
        );
        fresh0 = await seedCacheEntry(
          cacheDir: cacheDir,
          name: 'fresh_0',
          timestamp: fakeNow.subtract(const Duration(hours: 1)),
        );
        expired0MetaBefore = await expired0.metaFile.readAsString();
        expired0MtimeBefore =
            (await expired0.dataFile.stat()).modified.millisecondsSinceEpoch;

        final realNowMs = DateTime.now().millisecondsSinceEpoch;
        await storage.db.insert('view_log', <String, Object?>{
          'comic_id': 2001,
          'title': 'Expired History',
          'cover': 'https://img4.wnimg2.cfd/d01/old_h.jpg',
          'favourite_id': 0,
          'last_page': 8,
          'viewed_at': realNowMs - const Duration(days: 45).inMilliseconds,
        });
        await storage.db.insert('view_log', <String, Object?>{
          'comic_id': 2002,
          'title': 'Fresh History',
          'cover': 'https://img4.wnimg2.cfd/d01/fresh_h.jpg',
          'favourite_id': 0,
          'last_page': 2,
          'viewed_at': realNowMs - const Duration(hours: 1).inMilliseconds,
        });
      });

      imageHandler = (uri) {
        imageRequests.add(uri);
        throw SocketException('Offline image fetch: $uri');
      };
      cache.configureImageCacheForTest(
        onStartupCleanBatchForTest: (batchIndex) async {
          if (batchIndex == 0 && !batch0Reached.isCompleted) {
            batch0Reached.complete();
            await allowBatch0.future;
          }
        },
      );

      await tester.pumpWidget(
        MaterialApp(
          home: InitScreen(
            ensureStorage: () => storage.initStorage(root: root.path),
          ),
        ),
      );

      await pumpUntil(
        tester,
        () =>
            find.byType(AppScreen).evaluate().isNotEmpty &&
            find.byType(HomeScreen).evaluate().isNotEmpty &&
            batch0Reached.isCompleted,
      );

      // AppScreen is already mounted while batch 0 of cache cleanup is paused.
      expect(allowBatch0.isCompleted, isFalse);
      expect(find.byType(AppScreen), findsOneWidget);
      expect(find.byType(HomeScreen), findsOneWidget);

      await tester.runAsync<void>(() async {
        // Expired history was purged synchronously before AppScreen opened.
        final snapshot = await loadQuickResumeSnapshot();
        expect(snapshot?.history?.comicId, 2002);
        final viewed = await history.hasViewLogs(<int>[2001, 2002]);
        expect(viewed['2001'], isFalse);
        expect(viewed['2002'], isTrue);

        // Expired image is still on disk while sweep is paused, yet reading it
        // must miss (never resurface) and must NOT refresh its timestamps.
        expect(await expired0.dataFile.exists(), isTrue);
        await expectLater(
          cache.cacheImage(host: _siteHost, url: expired0.url),
          throwsA(isA<cache.ImageCacheException>()),
        );
        expect(imageRequests, hasLength(1));
        expect(await expired0.metaFile.readAsString(), expired0MetaBefore);
        expect(
          (await expired0.dataFile.stat()).modified.millisecondsSinceEpoch,
          expired0MtimeBefore,
        );

        // Fresh image still hits disk without network.
        final hit = await cache.cacheImage(host: _siteHost, url: fresh0.url);
        expect(hit.localPath, fresh0.dataFile.path);
        expect(imageRequests, hasLength(1));
      });

      allowBatch0.complete();
      await pumpUntil(
        tester,
        () async =>
            !(await expired0.dataFile.exists()) &&
            !(await expired1.dataFile.exists()) &&
            (await storage.readProperty('auto_clean_last_at')).isNotEmpty,
      );

      await tester.runAsync<void>(() async {
        expect(await fresh0.dataFile.exists(), isTrue);
        expect(await downloadFile.exists(), isTrue);
      });

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await tester.runAsync<void>(() async {
        await login_state.activeLoginCheckFuture;
        await downloads.stopDownloads();
      });
      siteClient.close();
      accountClient.close();
    },
  );

  test(
    'cooldown skips redundant startup scans while read-time gate still blocks newly expired entries',
    () async {
      final root = await createTempRoot('cooldown_');
      await storage.initStorage(root: root.path);
      await storage.writeProperty('auto_clean', '$_sevenDaysMs');

      final cacheDir = Directory(
        p.join(storage.dataDir.path, cache.imageCacheDirName),
      );
      await cacheDir.create(recursive: true);

      final entry = await seedCacheEntry(
        cacheDir: cacheDir,
        name: 'cooldown_target',
        timestamp: fakeNow.subtract(const Duration(days: 1)),
      );

      await initAutoCleanConfig();
      expect(await runStartupAutoCleanIfDue(), isTrue);
      expect(await storage.readProperty('auto_clean_last_at'), isNotEmpty);

      // Within 12h cooldown: zero directory listings.
      fakeNow = fakeNow.add(const Duration(hours: 2));
      final counted = _CountedDirectory(cacheDir);
      final outer = Zone.current;
      await IOOverrides.runZoned(
        () async {
          expect(await runStartupAutoCleanIfDue(), isFalse);
          expect(counted.listings, 0);

          // Even while cooldown skips disk scans, externally aged/expired
          // entries are rejected on read and re-fetched fresh.
          await entry.dataFile.setLastModified(
            fakeNow.subtract(const Duration(days: 10)),
          );
          final refreshed = await cache.cacheImage(
            host: _siteHost,
            url: entry.url,
          );
          expect(refreshed.localPath, entry.dataFile.path);
          expect(imageRequests, hasLength(1));

          // Advance past 12h cooldown with an expired file -> scans once.
          final stale = await seedCacheEntry(
            cacheDir: cacheDir,
            name: 'cooldown_expired',
            timestamp: fakeNow.subtract(const Duration(days: 8)),
          );
          fakeNow = fakeNow.add(const Duration(hours: 13));
          expect(await runStartupAutoCleanIfDue(), isTrue);
          expect(counted.listings, greaterThanOrEqualTo(1));
          expect(await stale.dataFile.exists(), isFalse);
        },
        createDirectory: (path) => p.normalize(path) == cacheDir.path
            ? counted
            : outer.run(() => Directory(path)),
      );
    },
  );

  test(
    'shortening auto_clean enforces privacy immediately on read, clears cooldown, and sweeps newly expired files',
    () async {
      final root = await createTempRoot('privacy_shorten_');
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
      final aged1d = await seedCacheEntry(
        cacheDir: cacheDir,
        name: 'aged_1d',
        timestamp: fakeNow.subtract(const Duration(days: 1)),
      );

      await initAutoCleanConfig();
      expect(await runStartupAutoCleanIfDue(), isTrue);
      expect(await storage.readProperty('auto_clean_last_at'), isNotEmpty);

      // Under 1-year retention, 10-day-old file still hits disk cache.
      final beforeShorten = await cache.cacheImage(
        host: _siteHost,
        url: aged10d.url,
      );
      expect(beforeShorten.localPath, aged10d.dataFile.path);
      expect(imageRequests, isEmpty);

      // Re-age disk timestamps back to 10 days ago after the verified hit,
      // then shorten retention from 1 year to 7 days.
      final tenDaysAgo = fakeNow.subtract(const Duration(days: 10));
      await aged10d.dataFile.setLastModified(tenDaysAgo);
      final metaBefore = await aged10d.metaFile.readAsString();

      await applyAutoCleanSetting(
        '$_sevenDaysMs',
        triggerCleanupIfShortened: false,
      );
      expect(await storage.readProperty('auto_clean_last_at'), isEmpty);

      // Immediately offline: 10-day-old entry is rejected without touching disk.
      imageHandler = (uri) {
        imageRequests.add(uri);
        throw SocketException('Offline: $uri');
      };
      await expectLater(
        cache.cacheImage(host: _siteHost, url: aged10d.url),
        throwsA(isA<cache.ImageCacheException>()),
      );
      expect(imageRequests, hasLength(1));
      expect(await aged10d.metaFile.readAsString(), metaBefore);

      // Cooldown was cleared, so non-forced due check runs and deletes aged10d.
      expect(await runStartupAutoCleanIfDue(), isTrue);
      expect(await aged10d.dataFile.exists(), isFalse);
      expect(await aged1d.dataFile.exists(), isTrue);
    },
  );

  test(
    'bounded cleanup interleaves with fresh writes, honors deferred last access times, and enforces maxCacheBytes',
    () async {
      final root = await createTempRoot('interleave_');
      await storage.initStorage(root: root.path);
      cache.configureImageCacheForTest(maxCacheBytes: 3 * _pngBytes.length);

      final cacheDir = Directory(
        p.join(storage.dataDir.path, cache.imageCacheDirName),
      );
      await cacheDir.create(recursive: true);

      // Create hot entry at t0, then hit within 100ms (< 1s touch window) so
      // its fresher access time lives only in _pendingTouches.
      final start = fakeNow;
      final hotUrl = 'https://img4.wnimg2.cfd/d01/hot.png';
      final hotRes = await cache.cacheImage(host: _siteHost, url: hotUrl);
      final hotFile = File(hotRes.localPath);
      final hotMeta = File(p.setExtension(hotFile.path, '.meta.json'));
      final hotDiskMetaBefore = await hotMeta.readAsString();

      fakeNow = start.add(const Duration(milliseconds: 100));
      await cache.cacheImage(host: _siteHost, url: hotUrl);
      expect(await hotMeta.readAsString(), hotDiskMetaBefore);

      // Seed 4 expired entries plus 1 expired orphan file.
      final expiredEntries =
          <({String url, String key, File dataFile, File metaFile})>[];
      for (var i = 0; i < 4; i++) {
        expiredEntries.add(
          await seedCacheEntry(
            cacheDir: cacheDir,
            name: 'batch_old_$i',
            timestamp: start.subtract(const Duration(days: 1)),
          ),
        );
      }
      final oldOrphan = File(p.join(cacheDir.path, 'stale_orphan.part'));
      await oldOrphan.writeAsBytes(const <int>[1, 2, 3]);
      await oldOrphan.setLastModified(start.subtract(const Duration(days: 1)));

      // Move clock so cutoff = start + 50ms: disk meta of hot (start) <= cutoff,
      // but deferred hit (start + 100ms) > cutoff.
      fakeNow = start.add(const Duration(days: 7, milliseconds: 50));
      cache.configureAutoCleanExpireMs(_sevenDaysMs);

      final batch1Reached = Completer<void>();
      final allowBatch1 = Completer<void>();
      cache.configureImageCacheForTest(
        onStartupCleanBatchForTest: (batchIndex) async {
          if (batchIndex == 1 && !batch1Reached.isCompleted) {
            batch1Reached.complete();
            await allowBatch1.future;
          }
        },
      );

      final sweepFuture = cache.autoCleanStartupBounded(
        expire: _sevenDaysMs,
        batchSize: 2,
      );
      await batch1Reached.future;

      // Pick an expired key still on disk before batch 1 runs, plus a brand-new
      // key, and write both while sweep is paused between batches.
      final revivedTarget = expiredEntries.firstWhere(
        (e) => e.metaFile.existsSync(),
      );
      final revivedRes = await cache.cacheImage(
        host: _siteHost,
        url: revivedTarget.url,
      );
      final midFreshRes = await cache.cacheImage(
        host: _siteHost,
        url: 'https://img4.wnimg2.cfd/d01/mid_fresh.png',
      );
      expect(await File(revivedRes.localPath).exists(), isTrue);
      expect(await File(midFreshRes.localPath).exists(), isTrue);

      allowBatch1.complete();
      expect(await sweepFuture, isTrue);

      // Hot entry (protected by _pendingTouches), mid_fresh, and revivedTarget
      // all survive; remaining expired entries and old orphan are removed.
      expect(await hotFile.exists(), isTrue);
      expect(await File(midFreshRes.localPath).exists(), isTrue);
      expect(await File(revivedRes.localPath).exists(), isTrue);
      expect(await oldOrphan.exists(), isFalse);
      for (final entry in expiredEntries) {
        if (entry.key != revivedTarget.key) {
          expect(await entry.dataFile.exists(), isFalse);
        }
      }

      // Disk limit (3 * _pngBytes.length) is still enforced after sweep: adding
      // a 4th entry evicts the oldest entry (hot).
      fakeNow = fakeNow.add(const Duration(seconds: 2));
      final fourth = await cache.cacheImage(
        host: _siteHost,
        url: 'https://img4.wnimg2.cfd/d01/fourth.png',
      );
      expect(await File(fourth.localPath).exists(), isTrue);
      expect(await hotFile.exists(), isFalse);
    },
  );

  test(
    'bounded cleanup cancels cleanly on cleanAllCache and closeStorage without stamping cooldown',
    () async {
      // Case A: cancelled by cleanAllCache().
      final rootA = await createTempRoot('cancel_cleanall_');
      await storage.initStorage(root: rootA.path);
      final cacheDirA = Directory(
        p.join(storage.dataDir.path, cache.imageCacheDirName),
      );
      await cacheDirA.create(recursive: true);
      for (var i = 0; i < 4; i++) {
        await seedCacheEntry(
          cacheDir: cacheDirA,
          name: 'ca_$i',
          timestamp: fakeNow.subtract(const Duration(days: 10)),
        );
      }

      final reachA = Completer<void>();
      final releaseA = Completer<void>();
      cache.configureImageCacheForTest(
        onStartupCleanBatchForTest: (batchIndex) async {
          if (batchIndex == 1 && !reachA.isCompleted) {
            reachA.complete();
            await releaseA.future;
          }
        },
      );
      await initAutoCleanConfig();
      final sweepA = runStartupAutoCleanIfDue(batchSize: 2);
      await reachA.future;
      await cache.cleanAllCache();
      releaseA.complete();
      expect(await sweepA, isFalse);
      expect(await storage.readProperty('auto_clean_last_at'), isEmpty);

      // Case B: cancelled by closeStorage().
      final rootB = await createTempRoot('cancel_close_');
      await storage.initStorage(root: rootB.path);
      final cacheDirB = Directory(
        p.join(storage.dataDir.path, cache.imageCacheDirName),
      );
      await cacheDirB.create(recursive: true);
      for (var i = 0; i < 4; i++) {
        await seedCacheEntry(
          cacheDir: cacheDirB,
          name: 'cl_$i',
          timestamp: fakeNow.subtract(const Duration(days: 10)),
        );
      }

      final reachB = Completer<void>();
      final releaseB = Completer<void>();
      cache.configureImageCacheForTest(
        onStartupCleanBatchForTest: (batchIndex) async {
          if (batchIndex == 1 && !reachB.isCompleted) {
            reachB.complete();
            await releaseB.future;
          }
        },
      );
      await initAutoCleanConfig();
      final sweepB = runStartupAutoCleanIfDue(batchSize: 2);
      await reachB.future;
      await storage.closeStorage();
      releaseB.complete();
      expect(await sweepB, isFalse);
    },
  );

  test(
    'viewLog_clean = "0" keeps expired view_log rows and reader_position keys while corrupt values fall back to 30 days',
    () async {
      final root = await createTempRoot('view_log_never_');
      await storage.initStorage(root: root.path);
      await storage.writeProperty('viewLog_clean', '0');

      final realNowMs = DateTime.now().millisecondsSinceEpoch;
      await storage.db.insert('view_log', <String, Object?>{
        'comic_id': 3001,
        'title': 'Ancient History',
        'cover': 'https://img4.wnimg2.cfd/d01/ancient.jpg',
        'favourite_id': 0,
        'last_page': 12,
        'viewed_at': realNowMs - const Duration(days: 400).inMilliseconds,
      });
      await storage.writeProperty('reader_position:3001', '12');

      await initViewLogClean();
      expect(viewLogClean, '0');

      final viewed = await history.hasViewLogs(<int>[3001]);
      expect(viewed['3001'], isTrue);
      expect(await storage.readProperty('reader_position:3001'), '12');

      // Reloading corrupt/negative values falls back to 30 days.
      await storage.writeProperty('viewLog_clean', 'invalid');
      await reloadViewLogCleanConfig();
      expect(viewLogClean, '${1000 * 3600 * 24 * 30}');

      await storage.writeProperty('viewLog_clean', '-10');
      await reloadViewLogCleanConfig();
      expect(viewLogClean, '${1000 * 3600 * 24 * 30}');
    },
  );

  test(
    'auto_clean = "0" disables read-time expiry and startup sweeps while keeping LRU maxCacheBytes active, and switching to 7d triggers cleanup',
    () async {
      final root = await createTempRoot('auto_clean_never_');
      await storage.initStorage(root: root.path);
      cache.configureImageCacheForTest(maxCacheBytes: 2 * _pngBytes.length);
      await storage.writeProperty('auto_clean', '0');

      final cacheDir = Directory(
        p.join(storage.dataDir.path, cache.imageCacheDirName),
      );
      await cacheDir.create(recursive: true);

      final veryOld = await seedCacheEntry(
        cacheDir: cacheDir,
        name: 'very_old',
        timestamp: fakeNow.subtract(const Duration(days: 500)),
      );

      await initAutoCleanConfig();
      expect(autoClean, '0');

      // Zero directory listings when startup cleanup runs with Never.
      final counted = _CountedDirectory(cacheDir);
      final outer = Zone.current;
      await IOOverrides.runZoned(
        () async {
          expect(await runStartupAutoCleanIfDue(), isFalse);
          expect(await runStartupAutoCleanIfDue(force: true), isFalse);
          expect(counted.listings, 0);
        },
        createDirectory: (path) => p.normalize(path) == cacheDir.path
            ? counted
            : outer.run(() => Directory(path)),
      );

      // 500-day-old file still hits disk cache offline when Never is active.
      final hit = await cache.cacheImage(host: _siteHost, url: veryOld.url);
      expect(hit.localPath, veryOld.dataFile.path);
      expect(imageRequests, isEmpty);

      // LRU disk limit (2 * _pngBytes.length) still bounds disk usage.
      fakeNow = fakeNow.add(const Duration(seconds: 2));
      final second = await cache.cacheImage(
        host: _siteHost,
        url: 'https://img4.wnimg2.cfd/d01/lru_2.png',
      );
      fakeNow = fakeNow.add(const Duration(seconds: 2));
      final third = await cache.cacheImage(
        host: _siteHost,
        url: 'https://img4.wnimg2.cfd/d01/lru_3.png',
      );
      expect(await File(second.localPath).exists(), isTrue);
      expect(await File(third.localPath).exists(), isTrue);
      expect(await veryOld.dataFile.exists(), isFalse);

      // Seed a 10-day-old file + a fresh cooldown stamp, then switch from Never
      // ("0") to 7 days: cooldown must clear and expired file must be swept.
      final expiredAfterSwitch = await seedCacheEntry(
        cacheDir: cacheDir,
        name: 'switch_target',
        timestamp: fakeNow.subtract(const Duration(days: 10)),
      );
      await storage.writeProperty(
        'auto_clean_last_at',
        '${fakeNow.millisecondsSinceEpoch}',
      );

      await applyAutoCleanSetting(
        '$_sevenDaysMs',
        triggerCleanupIfShortened: false,
      );
      expect(autoClean, '$_sevenDaysMs');
      expect(await storage.readProperty('auto_clean_last_at'), isEmpty);

      // Read-time expiry is active immediately after switching to 7 days.
      imageHandler = (uri) {
        imageRequests.add(uri);
        throw SocketException('Offline: $uri');
      };
      await expectLater(
        cache.cacheImage(host: _siteHost, url: expiredAfterSwitch.url),
        throwsA(isA<cache.ImageCacheException>()),
      );
      expect(await runStartupAutoCleanIfDue(), isTrue);
      expect(await expiredAfterSwitch.dataFile.exists(), isFalse);
    },
  );

  test(
    'switching auto_clean to "0" cancels an in-flight startup sweep',
    () async {
      final root = await createTempRoot('switch_to_never_cancel_');
      await storage.initStorage(root: root.path);
      await storage.writeProperty('auto_clean', '$_sevenDaysMs');

      final cacheDir = Directory(
        p.join(storage.dataDir.path, cache.imageCacheDirName),
      );
      await cacheDir.create(recursive: true);
      for (var i = 0; i < 4; i++) {
        await seedCacheEntry(
          cacheDir: cacheDir,
          name: 'cancel_never_$i',
          timestamp: fakeNow.subtract(const Duration(days: 10)),
        );
      }

      final reach = Completer<void>();
      final release = Completer<void>();
      cache.configureImageCacheForTest(
        onStartupCleanBatchForTest: (batchIndex) async {
          if (batchIndex == 1 && !reach.isCompleted) {
            reach.complete();
            await release.future;
          }
        },
      );

      await initAutoCleanConfig();
      final sweep = runStartupAutoCleanIfDue(batchSize: 2);
      await reach.future;
      await applyAutoCleanSetting('0');
      release.complete();
      expect(await sweep, isFalse);
      expect(autoClean, '0');
    },
  );

  testWidgets(
    'chooseAutoClean dialog displays Never option and cache-limit helper note',
    (tester) async {
      late Directory root;
      await tester.runAsync<void>(() async {
        root = await createTempRoot('choose_auto_clean_ui_');
        await storage.initStorage(root: root.path);
        await storage.writeProperty('auto_clean', '0');
        await initAutoCleanConfig();
      });

      await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: autoCleanSetting())),
      );
      expect(find.text('图片缓存自动清理'), findsOneWidget);
      expect(find.text('永不自动清理'), findsOneWidget);

      await tester.tap(find.text('图片缓存自动清理'));
      await tester.pumpAndSettle();

      expect(find.text('永不自动清理'), findsWidgets);
      expect(find.text('选择“永不自动清理”后，图片缓存仍受上方图片缓存上限控制'), findsOneWidget);

      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
    },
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
    _entries[account.normalizeHttpsOrigin(origin)] = account
        .sanitizeCookieHeader(cookieHeader);
  }

  @override
  Future<void> deleteCookie(String origin) async {
    _entries.remove(account.normalizeHttpsOrigin(origin));
  }
}

class _RejectAllNetworkOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw StateError('Real network access is forbidden in offline tests.');
  }
}

class _CountedDirectory extends Fake implements Directory {
  _CountedDirectory(this.real);

  final Directory real;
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
    return real.list(recursive: recursive, followLinks: followLinks);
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
  int get statusCode => HttpStatus.ok;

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
