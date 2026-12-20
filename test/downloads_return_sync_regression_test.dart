import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/downloads.dart' as downloads_backend;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/commons.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/download_thread_count.dart';
import 'package:wnacg/screens/downloads_screen.dart';

ComicDownloadDto _dto({
  required int id,
  required String title,
  required int status,
  required int pageCount,
  required int pageDown,
}) {
  return ComicDownloadDto(
    host: 'https://offline.invalid',
    id: id,
    cover: '',
    title: title,
    status: status,
    coverDownload: false,
    fetchedInfo: true,
    fetchPage: true,
    pageCount: pageCount,
    pageDown: pageDown,
    deleting: false,
    coverPath: '',
  );
}

Future<void> _drainDbBarrier(WidgetTester tester, {int passes = 2}) async {
  // Drive a real SQLite read from the fake-async zone (never inside runAsync)
  // so it queues behind in-flight cover/sync queries on sqflite's _rawLock and
  // lets their 10s lock-warning FakeTimers cancel cleanly before disposal.
  for (var pass = 0; pass < passes; pass++) {
    await tester.pump();
    var done = false;
    Object? error;
    StackTrace? stackTrace;
    unawaited(
      db
          .rawQuery('SELECT 1')
          .then<void>(
            (_) {
              done = true;
            },
            onError: (Object e, StackTrace s) {
              error = e;
              stackTrace = s;
              done = true;
            },
          ),
    );
    final sw = Stopwatch()..start();
    while (!done) {
      if (sw.elapsed > const Duration(seconds: 5)) {
        fail('Timed out draining pending SQLite queries');
      }
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    if (error != null) {
      Error.throwWithStackTrace(error!, stackTrace!);
    }
    await tester.pump();
  }
}

Future<void> _unmountAndDrainDb(WidgetTester tester) async {
  await _drainDbBarrier(tester);
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump();
  await _drainDbBarrier(tester, passes: 1);
}

Future<void> _settle(WidgetTester tester, {int rounds = 4}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
  }
  await _drainDbBarrier(tester);
}

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = Directory.systemTemp.createTempSync('wnacg_dl_return_sync_');
    await initStorage(root: tempDir.path);
    await initDownloadThreadCount();
  });

  tearDown(() async {
    await downloads_backend.stopDownloads();
    downloads_backend.resetDownloadManagerConfig();
    await closeStorage();
    if (tempDir.existsSync()) {
      try {
        tempDir.deleteSync(recursive: true);
      } catch (_) {}
    }
  });

  testWidgets(
    'uses light active progress ticks while busy and removes deleted completed item upon route return',
    (tester) async {
      await tester.runAsync(() async {
        await db.insert('downloads', <String, Object?>{
          'id': 91001,
          'host': 'https://offline.invalid',
          'cover': '',
          'title': 'Completed Comic To Delete',
          'status': downloads_backend.downloadStatusSuccess,
          'cover_download': 0,
          'fetched_info': 1,
          'fetch_page': 1,
          'page_count': 10,
          'page_down': 10,
          'deleting': 0,
          'cover_path': '',
          'labels_json': '[]',
          'tags_json': '[]',
          'description': '',
          'created_at': 1000,
          'updated_at': 1000,
        });
        await db.insert('downloads', <String, Object?>{
          'id': 91002,
          'host': 'https://offline.invalid',
          'cover': '',
          'title': 'Active Downloading Comic',
          'status': downloads_backend.downloadStatusPending,
          'cover_download': 0,
          'fetched_info': 1,
          'fetch_page': 1,
          'page_count': 10,
          'page_down': 2,
          'deleting': 0,
          'cover_path': '',
          'labels_json': '[]',
          'tags_json': '[]',
          'description': '',
          'created_at': 2000,
          'updated_at': 2000,
        });
      });

      final busy = ValueNotifier<bool>(true);
      addTearDown(busy.dispose);
      final navKey = GlobalKey<NavigatorState>();

      // No loadDownloadsForTest: exercises real SQLite initial load,
      // _runActiveProgressSync() light ticks, and full sync on return.
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navKey,
          navigatorObservers: <NavigatorObserver>[routeObserver],
          home: DownloadsScreen(
            downloadBusyForTest: busy,
            progressThrottleForTest: const Duration(milliseconds: 50),
          ),
        ),
      );
      await _settle(tester);

      expect(find.text('Active Downloading Comic'), findsOneWidget);
      expect(find.text('2 / 10'), findsOneWidget);
      expect(find.text('Completed Comic To Delete'), findsOneWidget);
      expect(find.text('下载成功'), findsOneWidget);

      // Ordinary light tick updates active comic progress via activeDownloads().
      await tester.runAsync(() async {
        await db.update(
          'downloads',
          <String, Object?>{'page_down': 6},
          where: 'id = ?',
          whereArgs: <Object?>[91002],
        );
      });
      await tester.pump(const Duration(milliseconds: 60));
      await _settle(tester);
      expect(find.text('6 / 10'), findsOneWidget);
      expect(find.text('Completed Comic To Delete'), findsOneWidget);

      // Navigate away, delete the completed comic while queue stays busy, then return.
      unawaited(
        navKey.currentState!.push(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Text('Detail Route')),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      await tester.runAsync(() async {
        await downloads_backend.deleteDownloadById(id: 91001);
        await db.update(
          'downloads',
          <String, Object?>{'page_down': 8},
          where: 'id = ?',
          whereArgs: <Object?>[91002],
        );
      });

      navKey.currentState!.pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await _settle(tester);

      expect(
        find.text('Completed Comic To Delete'),
        findsNothing,
        reason:
            'Returning while queue is busy must run a full sync and drop removed completed items',
      );
      expect(find.text('Active Downloading Comic'), findsOneWidget);
      expect(find.text('8 / 10'), findsOneWidget);

      // Light ticks resume after full return sync and settle cleanly when idle.
      await tester.runAsync(() async {
        await db.update(
          'downloads',
          <String, Object?>{'page_down': 9},
          where: 'id = ?',
          whereArgs: <Object?>[91002],
        );
      });
      await tester.pump(const Duration(milliseconds: 60));
      await _settle(tester);
      expect(find.text('9 / 10'), findsOneWidget);

      await tester.runAsync(() async {
        await db.update(
          'downloads',
          <String, Object?>{
            'status': downloads_backend.downloadStatusSuccess,
            'page_down': 10,
          },
          where: 'id = ?',
          whereArgs: <Object?>[91002],
        );
      });
      busy.value = false;
      await _settle(tester);
      expect(find.text('10 / 10'), findsOneWidget);
      expect(find.text('下载成功'), findsOneWidget);

      await _unmountAndDrainDb(tester);
    },
  );

  testWidgets(
    'does not swallow return refresh when a sync is already in flight',
    (tester) async {
      final busy = ValueNotifier<bool>(true);
      addTearDown(busy.dispose);
      final navKey = GlobalKey<NavigatorState>();

      final initialRes = ComicDownloadsRes(
        downloads: <ComicDownloadDto>[
          _dto(
            id: 92001,
            title: 'Active Comic A',
            status: downloads_backend.downloadStatusPending,
            pageCount: 10,
            pageDown: 2,
          ),
          _dto(
            id: 92002,
            title: 'Completed Comic B',
            status: downloads_backend.downloadStatusSuccess,
            pageCount: 10,
            pageDown: 10,
          ),
        ],
      );
      final staleInFlightRes = ComicDownloadsRes(
        downloads: <ComicDownloadDto>[
          _dto(
            id: 92001,
            title: 'Active Comic A',
            status: downloads_backend.downloadStatusPending,
            pageCount: 10,
            pageDown: 4,
          ),
          _dto(
            id: 92002,
            title: 'Completed Comic B',
            status: downloads_backend.downloadStatusSuccess,
            pageCount: 10,
            pageDown: 10,
          ),
        ],
      );
      final postReturnRes = ComicDownloadsRes(
        downloads: <ComicDownloadDto>[
          _dto(
            id: 92001,
            title: 'Active Comic A',
            status: downloads_backend.downloadStatusPending,
            pageCount: 10,
            pageDown: 4,
          ),
        ],
      );

      final inFlightSync = Completer<ComicDownloadsRes>();
      var loads = 0;

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navKey,
          navigatorObservers: <NavigatorObserver>[routeObserver],
          home: DownloadsScreen(
            downloadBusyForTest: busy,
            progressThrottleForTest: const Duration(milliseconds: 50),
            loadDownloadsForTest: () {
              loads++;
              if (loads == 1) return Future.value(initialRes);
              if (loads == 2) return inFlightSync.future;
              return Future.value(postReturnRes);
            },
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(loads, 1);
      expect(find.text('Completed Comic B'), findsOneWidget);

      // Start sync #2 and keep it in flight.
      await tester.pump(const Duration(milliseconds: 60));
      expect(loads, 2);

      // Navigate away and return while sync #2 is still in flight.
      unawaited(
        navKey.currentState!.push(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Text('Detail Route')),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      navKey.currentState!.pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(loads, 2, reason: 'In-flight sync must not overlap');

      // Completing stale sync #2 must immediately drain the pending full sync #3.
      inFlightSync.complete(staleInFlightRes);
      await tester.pump();
      await tester.pump();
      expect(loads, 3);
      expect(find.text('Completed Comic B'), findsNothing);
      expect(find.text('4 / 10'), findsOneWidget);

      await _unmountAndDrainDb(tester);
    },
  );

  testWidgets(
    'coalesces duplicate return and idle invalidations during an in-flight sync into one full refresh',
    (tester) async {
      final busy = ValueNotifier<bool>(true);
      addTearDown(busy.dispose);
      final navKey = GlobalKey<NavigatorState>();

      final initialRes = ComicDownloadsRes(
        downloads: <ComicDownloadDto>[
          _dto(
            id: 93001,
            title: 'Active Comic C',
            status: downloads_backend.downloadStatusPending,
            pageCount: 10,
            pageDown: 2,
          ),
          _dto(
            id: 93002,
            title: 'Completed Comic D',
            status: downloads_backend.downloadStatusSuccess,
            pageCount: 10,
            pageDown: 10,
          ),
        ],
      );
      final finalRes = ComicDownloadsRes(
        downloads: <ComicDownloadDto>[
          _dto(
            id: 93001,
            title: 'Active Comic C',
            status: downloads_backend.downloadStatusSuccess,
            pageCount: 10,
            pageDown: 10,
          ),
        ],
      );

      final inFlightSync = Completer<ComicDownloadsRes>();
      var loads = 0;

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navKey,
          navigatorObservers: <NavigatorObserver>[routeObserver],
          home: DownloadsScreen(
            downloadBusyForTest: busy,
            progressThrottleForTest: const Duration(milliseconds: 50),
            loadDownloadsForTest: () {
              loads++;
              if (loads == 1) return Future.value(initialRes);
              if (loads == 2) return inFlightSync.future;
              return Future.value(finalRes);
            },
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(loads, 1);

      // Start sync #2 and keep it in flight.
      await tester.pump(const Duration(milliseconds: 60));
      expect(loads, 2);

      // Fire BOTH a route return invalidation and a busy->idle invalidation while sync #2 is in flight.
      unawaited(
        navKey.currentState!.push(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Text('Detail Route')),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      busy.value = false;
      await tester.pump();

      navKey.currentState!.pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(loads, 2);

      // Completing sync #2 drains exactly one coalesced full sync #3, then stops polling.
      inFlightSync.complete(initialRes);
      await tester.pump();
      await tester.pump();
      expect(loads, 3);
      expect(find.text('Completed Comic D'), findsNothing);
      expect(find.text('10 / 10'), findsOneWidget);
      expect(find.text('下载成功'), findsOneWidget);

      await tester.pump(const Duration(seconds: 2));
      expect(
        loads,
        3,
        reason: 'Idle screen must not poll after coalesced sync',
      );
      await _unmountAndDrainDb(tester);
    },
  );
}
