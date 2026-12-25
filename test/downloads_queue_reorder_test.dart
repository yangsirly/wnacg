import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:wnacg/backend/downloads.dart';
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/basic/methods.dart';

final List<int> _jpegBytes = <int>[
  0xFF,
  0xD8,
  0xFF,
  0xE0,
  0x00,
  0x10,
  0x4A,
  0x46,
  0x49,
  0x46,
  0x00,
  0x01,
  0x11,
  0x22,
  0x33,
];

class _QueueFakeComic {
  _QueueFakeComic({
    required this.id,
    required this.title,
    required this.pageCount,
  });

  final int id;
  final String title;
  final int pageCount;

  String get coverUrl => 'https://img.test/q_$id/cover.jpg';
  String pageUrl(int index) => 'https://img.test/q_$id/page_$index.jpg';

  ComicSimple toSimple() =>
      ComicSimple(id: id, cover: coverUrl, title: title, favouriteId: 0);

  ComicInfoResult toInfo() => ComicInfoResult(
    comicInfo: ComicInfo(
      labels: const <String>[],
      tags: const <String>[],
      description: 'Queue $id',
    ),
    uploader: const Uploader(name: 'Uploader'),
  );

  ComicPagesResult toPages() => ComicPagesResult(
    pages: List<ComicPage>.generate(
      pageCount,
      (i) => ComicPage(caption: 'P$i', url: pageUrl(i)),
    ),
  );
}

void main() {
  late Directory tempDir;
  late Directory cacheDir;
  late Map<int, _QueueFakeComic> comics;
  late List<String> fetchedUrls;
  Future<void> Function(String url)? onImageRequest;
  var seq = 0;

  setUp(() async {
    tempDir = Directory.systemTemp.createTempSync('wnacg_dl_reorder_');
    cacheDir = Directory(p.join(tempDir.path, 'fake_cache'))..createSync();
    await initStorage(root: tempDir.path);
    comics = <int, _QueueFakeComic>{};
    fetchedUrls = <String>[];
    onImageRequest = null;
    seq = 0;

    configureDownloadManager(
      dataSource: DownloadDataSource(
        fetchComicInfo: ({required String host, required int id}) async =>
            comics[id]!.toInfo(),
        fetchComicPages: ({required String host, required int id}) async =>
            comics[id]!.toPages(),
        cacheImage: ({required String host, required String url}) async {
          fetchedUrls.add(url);
          if (onImageRequest != null) {
            await onImageRequest!(url);
          }
          final file = File(p.join(cacheDir.path, 'q_${seq++}.jpg'));
          await file.writeAsBytes(_jpegBytes, flush: true);
          return CacheImageResult(
            localPath: file.path,
            width: 800,
            height: 1200,
          );
        },
      ),
      maxRetryAttempts: 1,
      retryBaseDelay: Duration.zero,
    );
    await setDownloadThread(count: 1);
  });

  tearDown(() async {
    await stopDownloads();
    resetDownloadManagerConfig();
    await closeStorage();
    if (tempDir.existsSync()) {
      try {
        tempDir.deleteSync(recursive: true);
      } catch (_) {}
    }
  });

  test(
    'reorderDownloadQueue, moveDownloadToTop, and moveDownloadToBottom persist queue_order and survive restart',
    () async {
      for (var id = 1; id <= 3; id++) {
        comics[id] = _QueueFakeComic(id: id, title: 'Comic $id', pageCount: 1);
      }

      final gate = Completer<void>();
      final firstStarted = Completer<void>();
      onImageRequest = (url) async {
        if (!firstStarted.isCompleted) {
          firstStarted.complete();
        }
        await gate.future;
      };

      await pushToDownloads(
        host: 'https://example.test',
        comics: <ComicSimple>[
          comics[1]!.toSimple(),
          comics[2]!.toSimple(),
          comics[3]!.toSimple(),
        ],
      );
      await firstStarted.future;
      await methods.pauseAllDownloads();
      gate.complete();
      await waitForDownloadsIdle();

      Future<List<int>> currentQueueOrder() async {
        final rows = await db.query(
          'downloads',
          columns: const <String>['id', 'queue_order'],
          orderBy: 'queue_order ASC, id ASC',
        );
        return rows.map((r) => r['id']! as int).toList();
      }

      expect(await currentQueueOrder(), equals(<int>[1, 2, 3]));

      await methods.reorderDownloadQueue(<int>[3, 1, 2]);
      expect(await currentQueueOrder(), equals(<int>[3, 1, 2]));

      await methods.moveDownloadToTop(2);
      expect(await currentQueueOrder(), equals(<int>[2, 3, 1]));

      await methods.moveDownloadToBottom(2);
      expect(await currentQueueOrder(), equals(<int>[3, 1, 2]));

      // Simulate restart: order persists in SQLite and DTOs carry queueOrder.
      await stopDownloads();
      await resumeDownloads();
      await waitForDownloadsIdle();

      final list = (await downloads()).downloads;
      final sorted = List<ComicDownloadDto>.of(list)
        ..sort((a, b) => a.queueOrder.compareTo(b.queueOrder));
      expect(sorted.map((e) => e.id).toList(), equals(<int>[3, 1, 2]));
    },
  );

  test(
    'strict queue priority dispatches reordered comic next without aborting in-flight page',
    () async {
      final c1 = _QueueFakeComic(id: 11, title: 'Vol 1', pageCount: 2);
      final c2 = _QueueFakeComic(id: 12, title: 'Vol 2', pageCount: 1);
      final c3 = _QueueFakeComic(id: 13, title: 'Vol 3', pageCount: 1);
      comics[11] = c1;
      comics[12] = c2;
      comics[13] = c3;

      final c1Page0Started = Completer<void>();
      final c1Page0Gate = Completer<void>();
      onImageRequest = (url) async {
        if (url == c1.pageUrl(0)) {
          if (!c1Page0Started.isCompleted) {
            c1Page0Started.complete();
          }
          await c1Page0Gate.future;
        }
      };

      await pushToDownloads(
        host: 'https://example.test',
        comics: <ComicSimple>[c1.toSimple(), c2.toSimple(), c3.toSimple()],
      );

      // Wait until Vol 1 page 0 is in flight.
      await c1Page0Started.future;

      // Move Vol 3 to top while Vol 1 page 0 is in flight.
      await methods.moveDownloadToTop(13);

      // Release Vol 1 page 0; it must finish without abort, then Vol 3 must
      // acquire the next free slot before Vol 1 page 1 or Vol 2!
      c1Page0Gate.complete();
      await waitForDownloadsIdle();

      final c1Page0Idx = fetchedUrls.indexOf(c1.pageUrl(0));
      final c3CoverIdx = fetchedUrls.indexOf(c3.coverUrl);
      final c3Page0Idx = fetchedUrls.indexOf(c3.pageUrl(0));
      final c1Page1Idx = fetchedUrls.indexOf(c1.pageUrl(1));
      final c2Page0Idx = fetchedUrls.indexOf(c2.pageUrl(0));

      expect(c1Page0Idx, greaterThanOrEqualTo(0));
      expect(c3CoverIdx, greaterThan(c1Page0Idx));
      expect(c3Page0Idx, greaterThan(c1Page0Idx));
      // Vol 3 finishes before Vol 1 page 1 and Vol 2 page 0 (strict priority).
      expect(c3Page0Idx, lessThan(c1Page1Idx));
      expect(c1Page1Idx, lessThan(c2Page0Idx));

      // All 3 comics completed successfully.
      final res = await downloads();
      expect(
        res.downloads.every((d) => d.status == downloadStatusSuccess),
        isTrue,
      );
    },
  );
}
