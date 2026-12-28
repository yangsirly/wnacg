import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/history.dart';
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/entities.dart';

void main() {
  final tempDirs = <Directory>[];

  Future<Directory> createTempRoot(String prefix) async {
    final dir = await Directory.systemTemp.createTemp('wnacg_history_$prefix');
    tempDirs.add(dir);
    return dir;
  }

  ComicSimple makeComic(
    int id, {
    String? title,
    String? cover,
    int favouriteId = 0,
  }) {
    return ComicSimple(
      id: id,
      cover: cover ?? 'https://img.example.test/cover_$id.jpg',
      title: title ?? 'Comic $id',
      favouriteId: favouriteId,
    );
  }

  tearDown(() async {
    await closeStorage();
    for (final dir in tempDirs) {
      if (await dir.exists()) {
        try {
          await dir.delete(recursive: true);
        } catch (_) {
          // Best-effort cleanup for temporary test directories.
        }
      }
    }
    tempDirs.clear();
  });

  group('M2 history', () {
    test('throws StateError when storage is not initialized', () async {
      await expectLater(saveViewInfo(makeComic(1)), throwsStateError);
      await expectLater(updateViewLog(1, 3), throwsStateError);
      await expectLater(saveChapterProgress(2, 4), throwsStateError);
      await expectLater(loadViewLog(1), throwsStateError);
      await expectLater(hasViewLog(1), throwsStateError);
      await expectLater(hasViewLogs(<int>[1, 2]), throwsStateError);
      await expectLater(hasViewLogs(<int>[]), throwsStateError);
      await expectLater(autoClearViewLog(time: 1000), throwsStateError);
      await expectLater(autoClearViewLog(time: 0), throwsStateError);
      await expectLater(fetchHistory(1), throwsStateError);
      await expectLater(clearHistory(), throwsStateError);
      await expectLater(clearHistoryById(1), throwsStateError);
    });

    test(
      'saves metadata, preserves progress across re-saves and restarts, and handles download-reader flow',
      () async {
        final root = await createTempRoot('basic_');
        await initStorage(root: root.path);

        expect(await loadViewLog(10), 0);
        expect(await hasViewLog(10), isFalse);

        final initial = makeComic(10, title: 'Original Title', favouriteId: 77);
        await saveViewInfo(initial);

        expect(await hasViewLog(10), isTrue);
        expect(await loadViewLog(10), 0);

        await updateViewLog(10, 14);
        expect(await loadViewLog(10), 14);

        // Re-opening ComicInfoScreen calls saveViewInfo again: progress MUST
        // NOT be reset, while updated metadata is persisted.
        await saveViewInfo(
          const ComicSimple(
            id: 10,
            cover: 'https://img.example.test/cover_10_v2.jpg',
            title: 'Updated Title',
            favouriteId: 88,
          ),
        );
        expect(await loadViewLog(10), 14);

        // Empty incoming title/cover should preserve existing stored metadata.
        await saveViewInfo(
          const ComicSimple(id: 10, cover: '', title: '', favouriteId: 88),
        );
        final pageBeforeRestart = await fetchHistory(1);
        expect(pageBeforeRestart.comics, hasLength(1));
        expect(
          pageBeforeRestart.comics.single,
          const ComicSimple(
            id: 10,
            cover: 'https://img.example.test/cover_10_v2.jpg',
            title: 'Updated Title',
            favouriteId: 88,
          ),
        );

        // Negative page rank clamps to 0.
        await updateViewLog(10, -5);
        expect(await loadViewLog(10), 0);
        await updateViewLog(10, 9);
        expect(await loadViewLog(10), 9);

        // Offline/downloaded reader may call updateViewLog before saveViewInfo:
        // progress and viewed flag persist without polluting fetchHistory.
        await updateViewLog(20, 6);
        expect(await loadViewLog(20), 6);
        expect(await hasViewLog(20), isTrue);
        expect((await fetchHistory(1)).comics.map((e) => e.id).toList(), <int>[
          10,
        ]);

        // Later opening online info for comic 20 promotes it into history
        // while preserving last_page = 6.
        await saveViewInfo(makeComic(20, title: 'Downloaded Comic'));
        expect(await loadViewLog(20), 6);
        expect((await fetchHistory(1)).comics.map((e) => e.id).toSet(), <int>{
          10,
          20,
        });

        // Verify persistence across close and reopen.
        await closeStorage();
        await initStorage(root: root.path);

        expect(await loadViewLog(10), 9);
        expect(await loadViewLog(20), 6);
        expect(await hasViewLog(10), isTrue);
        expect(await hasViewLog(20), isTrue);
        final pageAfterRestart = await fetchHistory(1);
        expect(pageAfterRestart.comics, hasLength(2));
      },
    );

    test(
      'distinguishes chapter progress from series history without losing progress or polluting history',
      () async {
        final root = await createTempRoot('chapters_');
        await initStorage(root: root.path);

        final series = makeComic(100, title: 'Series Alpha');
        await saveViewInfo(series);
        await saveChapterProgress(101, 5);
        await saveChapterProgress(102, 12);

        // Chapters store independent reading progress, while series remains
        // the only history item.
        expect(await loadViewLog(100), 0);
        expect(await loadViewLog(101), 5);
        expect(await loadViewLog(102), 12);
        expect(await hasViewLog(100), isTrue);
        expect(await hasViewLog(101), isTrue);
        expect(await hasViewLog(102), isTrue);
        expect(await hasViewLog(103), isFalse);

        final history1 = await fetchHistory(1);
        expect(history1.maxPage, 1);
        expect(history1.comics, <ComicSimple>[series]);

        // Updating chapter progress again keeps it out of fetchHistory.
        await saveChapterProgress(101, 18);
        expect(await loadViewLog(101), 18);
        expect((await fetchHistory(1)).comics, <ComicSimple>[series]);

        // Negative chapter progress clamps to 0.
        await saveChapterProgress(101, -3);
        expect(await loadViewLog(101), 0);
        await saveChapterProgress(101, 18);

        // If a chapter was already in history as a standalone comic, updating
        // its chapter progress must keep its metadata and must not reorder it
        // ahead of the newer series entry.
        final standaloneChapter = makeComic(201, title: 'Standalone Ch 1');
        await saveViewInfo(standaloneChapter);
        final nowMs = DateTime.now().millisecondsSinceEpoch;
        await db.update(
          'view_log',
          <String, Object?>{'viewed_at': nowMs - 20000},
          where: 'comic_id = ?',
          whereArgs: <Object?>[201],
        );
        await db.update(
          'view_log',
          <String, Object?>{'viewed_at': nowMs - 1000},
          where: 'comic_id = ?',
          whereArgs: <Object?>[100],
        );

        await saveChapterProgress(201, 25);
        expect(await loadViewLog(201), 25);
        final history2 = await fetchHistory(1);
        expect(history2.comics, <ComicSimple>[series, standaloneChapter]);

        // Opening chapter 102 directly later promotes it into history while
        // preserving its previously saved progress (last_page = 12).
        final promotedChapter = makeComic(102, title: 'Chapter 2 Standalone');
        await saveViewInfo(promotedChapter);
        expect(await loadViewLog(102), 12);
        final history3 = await fetchHistory(1);
        expect(history3.comics.map((e) => e.id).toSet(), <int>{100, 102, 201});
      },
    );

    test(
      'paginates history stably across identical timestamps, boundaries, and re-views',
      () async {
        final root = await createTempRoot('pagination_');
        await initStorage(root: root.path);

        // Empty state returns maxPage = 1 and empty comics.
        final empty = await fetchHistory(1);
        expect(empty.comics, isEmpty);
        expect(empty.currentPage, 1);
        expect(empty.maxPage, 1);

        // Non-positive page numbers normalize to page 1.
        final zeroPage = await fetchHistory(0);
        expect(zeroPage.currentPage, 1);
        expect(zeroPage.maxPage, 1);
        final negPage = await fetchHistory(-7);
        expect(negPage.currentPage, 1);
        expect(negPage.maxPage, 1);

        // Add chapter-progress-only rows that must not affect history counts.
        for (var chId = 9001; chId <= 9015; chId++) {
          await saveChapterProgress(chId, chId % 10);
        }

        // Exact 1-page boundary (historyPageSize = 20).
        final tiedTimestamp = DateTime.now().millisecondsSinceEpoch - 50000;
        for (var id = 1; id <= historyPageSize; id++) {
          await saveViewInfo(makeComic(id));
        }
        await db.update(
          'view_log',
          <String, Object?>{'viewed_at': tiedTimestamp},
          where: 'comic_id <= ?',
          whereArgs: <Object?>[historyPageSize],
        );

        final exactBoundary = await fetchHistory(1);
        expect(exactBoundary.maxPage, 1);
        expect(exactBoundary.comics, hasLength(historyPageSize));

        // Expand to 45 items all sharing the exact same viewed_at timestamp to
        // verify deterministic tie-breaking (comic_id DESC) across pages.
        const totalHistory = 45;
        for (var id = historyPageSize + 1; id <= totalHistory; id++) {
          await saveViewInfo(makeComic(id));
        }
        await db.update(
          'view_log',
          <String, Object?>{'viewed_at': tiedTimestamp},
          where: 'comic_id <= ?',
          whereArgs: <Object?>[totalHistory],
        );

        final page1 = await fetchHistory(1);
        final page2 = await fetchHistory(2);
        final page3 = await fetchHistory(3);
        final page4 = await fetchHistory(4);

        expect(page1.currentPage, 1);
        expect(page1.maxPage, 3);
        expect(page1.comics, hasLength(20));

        expect(page2.currentPage, 2);
        expect(page2.maxPage, 3);
        expect(page2.comics, hasLength(20));

        expect(page3.currentPage, 3);
        expect(page3.maxPage, 3);
        expect(page3.comics, hasLength(5));

        expect(page4.currentPage, 4);
        expect(page4.maxPage, 3);
        expect(page4.comics, isEmpty);

        final combinedIds = <int>[
          ...page1.comics.map((e) => e.id),
          ...page2.comics.map((e) => e.id),
          ...page3.comics.map((e) => e.id),
        ];
        final expectedDescIds = List<int>.generate(
          totalHistory,
          (i) => totalHistory - i,
        );
        expect(combinedIds, expectedDescIds);
        expect(combinedIds.toSet(), hasLength(totalHistory));

        // Repeating the query returns identical ordering.
        final page2Again = await fetchHistory(2);
        expect(page2Again.comics, page2.comics);

        // Updating progress on an older comic moves it to the top of page 1.
        await updateViewLog(1, 33);
        final afterBump = await fetchHistory(1);
        expect(afterBump.comics.first.id, 1);
        expect(await loadViewLog(1), 33);
      },
    );

    test(
      'expires old history and chapter progress using millisecond retention duration',
      () async {
        final root = await createTempRoot('expire_');
        await initStorage(root: root.path);

        await saveViewInfo(makeComic(1, title: 'Expired Comic'));
        await updateViewLog(1, 4);
        await saveViewInfo(makeComic(2, title: 'Fresh Comic'));
        await updateViewLog(2, 11);
        await saveChapterProgress(3, 7); // will be marked expired
        await saveChapterProgress(4, 15); // will remain fresh

        final nowMs = DateTime.now().millisecondsSinceEpoch;
        await db.update(
          'view_log',
          <String, Object?>{'viewed_at': nowMs - 15000},
          where: 'comic_id IN (?, ?)',
          whereArgs: <Object?>[1, 3],
        );
        await db.update(
          'view_log',
          <String, Object?>{'viewed_at': nowMs - 5000},
          where: 'comic_id IN (?, ?)',
          whereArgs: <Object?>[2, 4],
        );

        // Non-positive durations are no-ops and preserve all entries.
        await autoClearViewLog(time: 0);
        await autoClearViewLog(time: -5000);
        expect(await hasViewLog(1), isTrue);
        expect(await hasViewLog(3), isTrue);

        // 10,000 ms (10 seconds): 15s-old rows expire, 5s-old rows stay.
        // If `time` were mistakenly interpreted in seconds (10,000s), the
        // 15s-old rows would not be deleted.
        await autoClearViewLog(time: 10000);

        expect(await hasViewLog(1), isFalse);
        expect(await loadViewLog(1), 0);
        expect(await hasViewLog(3), isFalse);
        expect(await loadViewLog(3), 0);

        expect(await hasViewLog(2), isTrue);
        expect(await loadViewLog(2), 11);
        expect(await hasViewLog(4), isTrue);
        expect(await loadViewLog(4), 15);
        expect((await fetchHistory(1)).comics.map((e) => e.id).toList(), <int>[
          2,
        ]);

        // Verify real UI retention option: 1 week in milliseconds.
        const oneWeekMs = 1000 * 3600 * 24 * 7;
        await saveViewInfo(makeComic(5, title: 'Eight Days Old'));
        await saveViewInfo(makeComic(6, title: 'Six Days Old'));
        final now2 = DateTime.now().millisecondsSinceEpoch;
        await db.update(
          'view_log',
          <String, Object?>{'viewed_at': now2 - (oneWeekMs + 86400000)},
          where: 'comic_id = ?',
          whereArgs: <Object?>[5],
        );
        await db.update(
          'view_log',
          <String, Object?>{'viewed_at': now2 - (oneWeekMs - 86400000)},
          where: 'comic_id = ?',
          whereArgs: <Object?>[6],
        );

        await autoClearViewLog(time: oneWeekMs);
        expect(await hasViewLog(5), isFalse);
        expect(await hasViewLog(6), isTrue);
      },
    );

    test(
      'autoClearViewLog removes expired reader positions while preserving unexpired, non-reader, malformed, and orphan keys',
      () async {
        final root = await createTempRoot('expire_reader_positions_');
        await initStorage(root: root.path);

        // Expired comic (id 10) with multiple reader modes/directions.
        await saveViewInfo(makeComic(10, title: 'Expired With Positions'));
        await updateViewLog(10, 5);
        await saveReaderPosition(10, 5, 'webtoon', 'vertical', 'p5:0.4');
        await saveReaderPosition(
          10,
          5,
          'webToonFreeZoom',
          'vertical',
          'p5:0.7',
        );
        await saveReaderPosition(10, 5, 'webtoon', 'horizontal', 'p5:0.9');

        // Unexpired comic (id 20) with reader positions.
        await saveViewInfo(makeComic(20, title: 'Fresh With Positions'));
        await updateViewLog(20, 8);
        await saveReaderPosition(20, 8, 'webtoon', 'vertical', 'p8:0.2');
        await saveReaderPosition(
          20,
          8,
          'webToonFreeZoom',
          'vertical',
          'p8:0.5',
        );

        final nowMs = DateTime.now().millisecondsSinceEpoch;
        await db.update(
          'view_log',
          <String, Object?>{'viewed_at': nowMs - 20000},
          where: 'comic_id = ?',
          whereArgs: <Object?>[10],
        );
        await db.update(
          'view_log',
          <String, Object?>{'viewed_at': nowMs - 2000},
          where: 'comic_id = ?',
          whereArgs: <Object?>[20],
        );

        // Insert non-reader properties, range-boundary keys, malformed reader
        // keys, and an orphan reader key (no matching view_log row).
        const preservedKeys = <String>[
          'viewLog_clean',
          'reader_position52',
          'reader_position52;10:webtoon:vertical',
          'reader_position53:10:webtoon:vertical',
          'reader_position52:',
          'reader_position52::webtoon:vertical',
          'reader_position52:10',
          'reader_position52:010:webtoon:vertical',
          'reader_position52:+10:webtoon:vertical',
          'reader_position52:-0:webtoon:vertical',
          'reader_position52:abc:webtoon:vertical',
          'reader_position52:99999:webtoon:vertical',
        ];
        await db.transaction((txn) async {
          for (final key in preservedKeys) {
            await txn.rawInsert(
              'INSERT OR REPLACE INTO properties (k, v) VALUES (?, ?)',
              <Object?>[key, 'keep'],
            );
          }
        });

        await autoClearViewLog(time: 10000);

        expect(await hasViewLog(10), isFalse);
        expect(await hasViewLog(20), isTrue);

        // All reader-position modes for expired comic 10 must be deleted.
        final remainingRows = await db.query(
          'properties',
          columns: const <String>['k'],
        );
        final remainingKeys = remainingRows
            .map((row) => row['k'] as String)
            .toSet();

        expect(
          remainingKeys.contains('reader_position52:10:webtoon:vertical'),
          isFalse,
        );
        expect(
          remainingKeys.contains(
            'reader_position52:10:webToonFreeZoom:vertical',
          ),
          isFalse,
        );
        expect(
          remainingKeys.contains('reader_position52:10:webtoon:horizontal'),
          isFalse,
        );

        // Unexpired comic 20 positions must be preserved and readable.
        expect(
          await loadReaderPosition(20, 8, 'webtoon', 'vertical'),
          'p8:0.2',
        );
        expect(
          await loadReaderPosition(20, 8, 'webToonFreeZoom', 'vertical'),
          'p8:0.5',
        );

        // Non-reader, boundary, malformed, and orphan keys must remain intact.
        for (final key in preservedKeys) {
          expect(remainingKeys.contains(key), isTrue, reason: 'Missing $key');
        }
      },
    );

    test(
      'autoClearViewLog chunks more than 500 reader-position keys across multiple batches',
      () async {
        final root = await createTempRoot('expire_reader_chunks_');
        await initStorage(root: root.path);

        const expiredCount = 620;
        const freshCount = 30;
        final nowMs = DateTime.now().millisecondsSinceEpoch;
        final expiredAt = nowMs - 60000;
        final freshAt = nowMs - 2000;

        await db.transaction((txn) async {
          final batch = txn.batch();
          for (var id = 1; id <= expiredCount; id++) {
            batch.insert('view_log', <String, Object?>{
              'comic_id': id,
              'title': 'Expired $id',
              'cover': '',
              'favourite_id': 0,
              'last_page': 2,
              'viewed_at': expiredAt,
            });
            // Two modes per expired comic => 1,240 keys (> 2 * 500 chunks).
            batch.rawInsert(
              'INSERT OR REPLACE INTO properties (k, v) VALUES (?, ?)',
              <Object?>['reader_position52:$id:webtoon:vertical', 'v1'],
            );
            batch.rawInsert(
              'INSERT OR REPLACE INTO properties (k, v) VALUES (?, ?)',
              <Object?>['reader_position52:$id:webToonFreeZoom:vertical', 'v2'],
            );
          }
          for (
            var id = expiredCount + 1;
            id <= expiredCount + freshCount;
            id++
          ) {
            batch.insert('view_log', <String, Object?>{
              'comic_id': id,
              'title': 'Fresh $id',
              'cover': '',
              'favourite_id': 0,
              'last_page': 3,
              'viewed_at': freshAt,
            });
            batch.rawInsert(
              'INSERT OR REPLACE INTO properties (k, v) VALUES (?, ?)',
              <Object?>['reader_position52:$id:webtoon:vertical', 'fresh'],
            );
          }
          // Add an orphan and a malformed key alongside the large dataset.
          batch.rawInsert(
            'INSERT OR REPLACE INTO properties (k, v) VALUES (?, ?)',
            <Object?>['reader_position52:999999:webtoon:vertical', 'orphan'],
          );
          batch.rawInsert(
            'INSERT OR REPLACE INTO properties (k, v) VALUES (?, ?)',
            <Object?>['reader_position52:0001:webtoon:vertical', 'leading0'],
          );
          await batch.commit(noResult: true);
        });

        await autoClearViewLog(time: 10000);

        final remainingViewLogs = await db.rawQuery(
          'SELECT COUNT(*) AS cnt FROM view_log',
        );
        expect(remainingViewLogs.first['cnt'], freshCount);

        final remainingProps = await db.query(
          'properties',
          columns: const <String>['k'],
          where: 'k >= ? AND k < ?',
          whereArgs: const <Object?>[
            'reader_position52:',
            'reader_position52;',
          ],
        );
        final remainingKeys = remainingProps
            .map((row) => row['k'] as String)
            .toSet();

        // Only the 30 fresh keys + 1 orphan + 1 malformed key should remain.
        expect(remainingKeys, hasLength(freshCount + 2));
        expect(
          remainingKeys.contains('reader_position52:1:webtoon:vertical'),
          isFalse,
        );
        expect(
          remainingKeys.contains(
            'reader_position52:$expiredCount:webToonFreeZoom:vertical',
          ),
          isFalse,
        );
        expect(
          remainingKeys.contains(
            'reader_position52:${expiredCount + 1}:webtoon:vertical',
          ),
          isTrue,
        );
        expect(
          remainingKeys.contains('reader_position52:999999:webtoon:vertical'),
          isTrue,
        );
        expect(
          remainingKeys.contains('reader_position52:0001:webtoon:vertical'),
          isTrue,
        );
      },
    );

    test(
      'chunks large hasViewLogs batch queries across SQLite parameter limits',
      () async {
        final root = await createTempRoot('batch_');
        await initStorage(root: root.path);

        expect(await hasViewLogs(<int>[]), isEmpty);

        // Pick IDs spanning 3 chunks (historyBatchQueryChunkSize = 500) and
        // exceeding SQLite's historical 999 variable limit.
        const totalUnique = 1250;
        final viewedHistoryIds = <int>{1, 499, 500, 501, 999, 1000, 1250};
        final viewedChapterIds = <int>{250, 750, 1200};

        for (final id in viewedHistoryIds) {
          await saveViewInfo(makeComic(id));
        }
        for (final id in viewedChapterIds) {
          await saveChapterProgress(id, 3);
        }

        final allExpectedViewed = <int>{
          ...viewedHistoryIds,
          ...viewedChapterIds,
        };

        // Include duplicate IDs in the request list to verify deduplication.
        final queryIds = <int>[
          ...List<int>.generate(totalUnique, (i) => i + 1),
          1,
          500,
          1000,
          1250,
        ];

        final result = await hasViewLogs(queryIds);
        expect(result, hasLength(totalUnique));

        for (var id = 1; id <= totalUnique; id++) {
          final key = id.toString();
          expect(result.containsKey(key), isTrue);
          expect(result[key], allExpectedViewed.contains(id));
        }

        // Spot-check single-item hasViewLog consistency.
        for (final sampleId in <int>[1, 2, 250, 500, 750, 999, 1000, 1250]) {
          expect(await hasViewLog(sampleId), result[sampleId.toString()]);
        }
      },
    );

    test(
      'supports clearHistoryById, clearHistory, and concurrent writes reliably',
      () async {
        final root = await createTempRoot('clear_concurrent_');
        await initStorage(root: root.path);

        await saveViewInfo(makeComic(1));
        await updateViewLog(1, 5);
        await saveViewInfo(makeComic(2));
        await updateViewLog(2, 8);
        await saveChapterProgress(3, 12);

        // Deleting a missing ID is a safe no-op.
        await clearHistoryById(9999);
        expect((await fetchHistory(1)).comics, hasLength(2));

        // Deleting by ID removes only that entry.
        await clearHistoryById(1);
        expect(await hasViewLog(1), isFalse);
        expect(await loadViewLog(1), 0);
        expect(await hasViewLog(2), isTrue);
        expect(await loadViewLog(2), 8);
        expect(await hasViewLog(3), isTrue);
        expect(await loadViewLog(3), 12);
        expect((await fetchHistory(1)).comics.map((e) => e.id).toList(), <int>[
          2,
        ]);

        // Clearing all history removes both history and chapter progress.
        await clearHistory();
        expect(await hasViewLog(2), isFalse);
        expect(await hasViewLog(3), isFalse);
        expect(await loadViewLog(2), 0);
        expect(await loadViewLog(3), 0);
        final afterClear = await fetchHistory(1);
        expect(afterClear.comics, isEmpty);
        expect(afterClear.maxPage, 1);

        // Concurrent mixed writes must not lose progress or throw lock errors.
        const count = 30;
        final writes = <Future<void>>[
          for (var i = 1; i <= count; i++) ...<Future<void>>[
            saveViewInfo(makeComic(i, title: 'Concurrent $i')),
            updateViewLog(i, i * 2),
            saveChapterProgress(1000 + i, i),
          ],
        ];
        await Future.wait(writes);

        for (var i = 1; i <= count; i++) {
          expect(await loadViewLog(i), i * 2);
          expect(await loadViewLog(1000 + i), i);
        }
        final page1 = await fetchHistory(1);
        final page2 = await fetchHistory(2);
        expect(page1.maxPage, 2);
        expect(page1.comics.length + page2.comics.length, count);
      },
    );

    test(
      'clearHistoryInRange deletes only entries in the requested time window and cleans reader positions',
      () async {
        await expectLater(
          clearHistoryInRange(newerThanMs: 1),
          throwsStateError,
        );

        final root = await createTempRoot('clear_range_');
        await initStorage(root: root.path);

        final nowMs = DateTime.now().millisecondsSinceEpoch;
        final hourMs = const Duration(hours: 1).inMilliseconds;
        final dayMs = const Duration(days: 1).inMilliseconds;

        await saveViewInfo(makeComic(1, title: 'Within 24h'));
        await updateViewLog(1, 3);
        await saveReaderPosition(1, 3, 'webtoon', 'topToBottom', '0.25');

        await saveViewInfo(makeComic(2, title: '3 days ago'));
        await updateViewLog(2, 5);
        await saveReaderPosition(2, 5, 'webtoon', 'topToBottom', '0.50');

        await saveViewInfo(makeComic(3, title: '15 days ago'));
        await updateViewLog(3, 7);
        await saveReaderPosition(3, 7, 'webtoon', 'topToBottom', '0.75');

        await saveViewInfo(makeComic(4, title: '45 days ago'));
        await updateViewLog(4, 9);
        await saveReaderPosition(4, 9, 'webtoon', 'topToBottom', '0.90');

        await db.update(
          'view_log',
          <String, Object?>{'viewed_at': nowMs - 2 * hourMs},
          where: 'comic_id = ?',
          whereArgs: <Object?>[1],
        );
        await db.update(
          'view_log',
          <String, Object?>{'viewed_at': nowMs - 3 * dayMs},
          where: 'comic_id = ?',
          whereArgs: <Object?>[2],
        );
        await db.update(
          'view_log',
          <String, Object?>{'viewed_at': nowMs - 15 * dayMs},
          where: 'comic_id = ?',
          whereArgs: <Object?>[3],
        );
        await db.update(
          'view_log',
          <String, Object?>{'viewed_at': nowMs - 45 * dayMs},
          where: 'comic_id = ?',
          whereArgs: <Object?>[4],
        );

        // Inverted window is a safe no-op.
        expect(
          await clearHistoryInRange(newerThanMs: nowMs, olderThanMs: nowMs),
          0,
        );

        // Delete last 24 hours -> removes comic #1 and its reader position only.
        final deleted24h = await clearHistoryInRange(
          newerThanMs: nowMs - 24 * hourMs,
        );
        expect(deleted24h, 1);
        expect(await hasViewLog(1), isFalse);
        expect(
          await loadReaderPosition(1, 3, 'webtoon', 'topToBottom'),
          isEmpty,
        );
        expect(await hasViewLog(2), isTrue);
        expect(await hasViewLog(3), isTrue);
        expect(await hasViewLog(4), isTrue);

        // Delete older than 30 days -> removes comic #4 and its reader position only.
        final deleted30d = await clearHistoryInRange(
          olderThanMs: nowMs - 30 * dayMs,
        );
        expect(deleted30d, 1);
        expect(await hasViewLog(4), isFalse);
        expect(
          await loadReaderPosition(4, 9, 'webtoon', 'topToBottom'),
          isEmpty,
        );
        expect(await hasViewLog(2), isTrue);
        expect(await hasViewLog(3), isTrue);
        expect(
          await loadReaderPosition(2, 5, 'webtoon', 'topToBottom'),
          '0.50',
        );

        // Delete last 7 days -> removes comic #2, keeps comic #3.
        final deleted7d = await clearHistoryInRange(
          newerThanMs: nowMs - 7 * dayMs,
        );
        expect(deleted7d, 1);
        expect(await hasViewLog(2), isFalse);
        expect(await hasViewLog(3), isTrue);
        expect(
          await loadReaderPosition(3, 7, 'webtoon', 'topToBottom'),
          '0.75',
        );

        // Unbounded range clears remaining entries.
        final deletedAll = await clearHistoryInRange();
        expect(deletedAll, 1);
        expect(await hasViewLog(3), isFalse);
      },
    );

    test(
      'loadHistoryEntrySnapshot and restoreHistoryEntrySnapshot restore deleted row and guard against overwriting newer sessions',
      () async {
        final root = await createTempRoot('snapshot_restore_');
        await initStorage(root: root.path);

        await saveViewInfo(
          makeComic(77, title: 'Snapshot Comic', favouriteId: 9),
        );
        await updateViewLog(77, 12);
        await saveReaderPosition(77, 12, 'webtoon', 'topToBottom', '0.42');

        final snapshot = await loadHistoryEntrySnapshot(77);
        expect(snapshot, isNotNull);
        expect(snapshot!.comicId, 77);
        expect(snapshot.title, 'Snapshot Comic');
        expect(snapshot.favouriteId, 9);
        expect(snapshot.lastPage, 12);
        expect(snapshot.readerPositions, isNotEmpty);

        // Delete and restore -> row and reader position return intact.
        await clearHistoryById(77);
        expect(await hasViewLog(77), isFalse);
        expect(
          await loadReaderPosition(77, 12, 'webtoon', 'topToBottom'),
          isEmpty,
        );

        final restored = await restoreHistoryEntrySnapshot(snapshot);
        expect(restored, isTrue);
        expect(await hasViewLog(77), isTrue);
        expect(await loadViewLog(77), 12);
        expect(
          await loadReaderPosition(77, 12, 'webtoon', 'topToBottom'),
          '0.42',
        );

        // Delete again, then simulate user opening the comic in a newer session
        // before tapping Undo -> restore must NOT overwrite the newer session.
        await clearHistoryById(77);
        await saveViewInfo(makeComic(77, title: 'Newer Session Title'));
        await updateViewLog(77, 25);

        final skipped = await restoreHistoryEntrySnapshot(snapshot);
        expect(skipped, isFalse);
        expect(await loadViewLog(77), 25);
        final page = await fetchHistory(1);
        expect(page.comics.single.title, 'Newer Session Title');
      },
    );
  });
}
