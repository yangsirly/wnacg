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
          const ComicSimple(
            id: 10,
            cover: '',
            title: '',
            favouriteId: 88,
          ),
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
        expect(
          (await fetchHistory(1)).comics.map((e) => e.id).toList(),
          <int>[10],
        );

        // Later opening online info for comic 20 promotes it into history
        // while preserving last_page = 6.
        await saveViewInfo(makeComic(20, title: 'Downloaded Comic'));
        expect(await loadViewLog(20), 6);
        expect(
          (await fetchHistory(1)).comics.map((e) => e.id).toSet(),
          <int>{10, 20},
        );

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
        expect(
          history2.comics,
          <ComicSimple>[series, standaloneChapter],
        );

        // Opening chapter 102 directly later promotes it into history while
        // preserving its previously saved progress (last_page = 12).
        final promotedChapter = makeComic(102, title: 'Chapter 2 Standalone');
        await saveViewInfo(promotedChapter);
        expect(await loadViewLog(102), 12);
        final history3 = await fetchHistory(1);
        expect(
          history3.comics.map((e) => e.id).toSet(),
          <int>{100, 102, 201},
        );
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
        expect(
          (await fetchHistory(1)).comics.map((e) => e.id).toList(),
          <int>[2],
        );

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
          expect(
            await hasViewLog(sampleId),
            result[sampleId.toString()],
          );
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
        expect(
          (await fetchHistory(1)).comics.map((e) => e.id).toList(),
          <int>[2],
        );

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
  });
}
