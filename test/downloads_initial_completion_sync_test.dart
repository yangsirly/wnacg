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

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = Directory.systemTemp.createTempSync('wnacg_m11_dl_');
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
    'refreshes once without idle polling when downloads finish during initial load',
    (tester) async {
      final busy = ValueNotifier<bool>(true);
      addTearDown(busy.dispose);
      const empty = ComicDownloadsRes(downloads: <ComicDownloadDto>[]);
      final initial = Completer<ComicDownloadsRes>();
      var loads = 0;
      var unexpectedHttp = 0;

      await HttpOverrides.runZoned(
        () async {
          await tester.pumpWidget(
            MaterialApp(
              home: DownloadsScreen(
                loadDownloadsForTest: () {
                  loads++;
                  return loads == 1 ? initial.future : Future.value(empty);
                },
                downloadBusyForTest: busy,
                progressThrottleForTest: const Duration(milliseconds: 20),
              ),
            ),
          );
          expect(loads, 1);
          expect(find.byKey(downloadsEmptyStateKey), findsNothing);

          busy.value = false;
          await tester.pump();
          expect(loads, 1, reason: 'Initial load is still in flight');

          initial.complete(empty);
          await tester.pump();
          await tester.pump();
          expect(tester.takeException(), isNull);
          expect(find.byKey(downloadsEmptyStateKey), findsOneWidget);
          expect(loads, 2, reason: 'Deferred idle refresh must run once');

          await tester.pump(const Duration(seconds: 2));
          expect(loads, 2, reason: 'Idle screen must not poll');
          await tester.pumpWidget(const SizedBox.shrink());
        },
        createHttpClient: (_) {
          unexpectedHttp++;
          throw StateError('Test fixture must not create an HTTP client');
        },
      );
      expect(unexpectedHttp, 0);
    },
  );

  testWidgets(
    'updates stale card state once after visible initial-load completion',
    (tester) async {
      final pendingRes = ComicDownloadsRes(
        downloads: <ComicDownloadDto>[
          _dto(
            id: 71,
            title: 'Deferred Sync Comic',
            status: downloads_backend.downloadStatusPending,
            pageCount: 10,
            pageDown: 2,
          ),
        ],
      );
      final doneRes = ComicDownloadsRes(
        downloads: <ComicDownloadDto>[
          _dto(
            id: 71,
            title: 'Deferred Sync Comic',
            status: downloads_backend.downloadStatusSuccess,
            pageCount: 10,
            pageDown: 10,
          ),
        ],
      );

      final busy = ValueNotifier<bool>(true);
      addTearDown(busy.dispose);
      final initial = Completer<ComicDownloadsRes>();
      var loads = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: DownloadsScreen(
            loadDownloadsForTest: () {
              loads++;
              return loads == 1 ? initial.future : Future.value(doneRes);
            },
            downloadBusyForTest: busy,
            progressThrottleForTest: const Duration(milliseconds: 20),
          ),
        ),
      );
      expect(loads, 1);

      busy.value = false;
      await tester.pump();
      expect(loads, 1);

      initial.complete(pendingRes);
      await tester.pump();
      await tester.pump();
      expect(loads, 2);
      expect(find.text('10 / 10'), findsOneWidget);
      expect(find.text('下载成功'), findsOneWidget);

      await tester.pump(const Duration(seconds: 2));
      expect(loads, 2);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );

  testWidgets(
    'keeps initial-load completion refresh deferred while hidden until route returns',
    (tester) async {
      final pendingRes = ComicDownloadsRes(
        downloads: <ComicDownloadDto>[
          _dto(
            id: 72,
            title: 'Hidden Deferred Sync Comic',
            status: downloads_backend.downloadStatusPending,
            pageCount: 10,
            pageDown: 2,
          ),
        ],
      );
      final doneRes = ComicDownloadsRes(
        downloads: <ComicDownloadDto>[
          _dto(
            id: 72,
            title: 'Hidden Deferred Sync Comic',
            status: downloads_backend.downloadStatusSuccess,
            pageCount: 10,
            pageDown: 10,
          ),
        ],
      );

      final busy = ValueNotifier<bool>(true);
      addTearDown(busy.dispose);
      final initial = Completer<ComicDownloadsRes>();
      var loads = 0;
      final navKey = GlobalKey<NavigatorState>();

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navKey,
          navigatorObservers: <NavigatorObserver>[routeObserver],
          home: DownloadsScreen(
            loadDownloadsForTest: () {
              loads++;
              return loads == 1 ? initial.future : Future.value(doneRes);
            },
            downloadBusyForTest: busy,
            progressThrottleForTest: const Duration(milliseconds: 20),
          ),
        ),
      );
      expect(loads, 1);

      unawaited(
        navKey.currentState!.push(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Text('Cover Route')),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      busy.value = false;
      await tester.pump();
      initial.complete(pendingRes);
      await tester.pump();
      await tester.pump();
      expect(loads, 1, reason: 'Hidden page must defer refresh');

      navKey.currentState!.pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();
      expect(loads, 2);
      expect(find.text('10 / 10'), findsOneWidget);
      expect(find.text('下载成功'), findsOneWidget);

      await tester.pump(const Duration(seconds: 2));
      expect(loads, 2);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );

  testWidgets(
    'preserves throttled sync when downloads become busy during initial load',
    (tester) async {
      final busy = ValueNotifier<bool>(false);
      addTearDown(busy.dispose);
      const empty = ComicDownloadsRes(downloads: <ComicDownloadDto>[]);
      final initial = Completer<ComicDownloadsRes>();
      var loads = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: DownloadsScreen(
            loadDownloadsForTest: () {
              loads++;
              return loads == 1 ? initial.future : Future.value(empty);
            },
            downloadBusyForTest: busy,
            progressThrottleForTest: const Duration(milliseconds: 50),
          ),
        ),
      );
      expect(loads, 1);

      busy.value = true;
      await tester.pump();
      initial.complete(empty);
      await tester.pump();
      await tester.pump();
      expect(
        loads,
        1,
        reason: 'Active busy state should use throttled tick instead of double-load',
      );

      await tester.pump(const Duration(milliseconds: 60));
      await tester.pump();
      expect(loads, 2);

      busy.value = false;
      await tester.pump();
      await tester.pump();
      expect(loads, 3);

      await tester.pump(const Duration(seconds: 2));
      expect(loads, 3);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
