import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/history.dart';
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/basic/translation_visibility.dart';
import 'package:wnacg/lab/recommend/comic_tag_cache.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';

class _CountingKvStore implements RecommendKvStore {
  final Map<String, String> values = <String, String>{};
  int writeCount = 0;

  @override
  Future<String> read(String key) async => values[key] ?? '';

  @override
  Future<void> write(String key, String value) async {
    writeCount++;
    values[key] = value;
  }
}

void main() {
  final tempDirs = <Directory>[];

  Future<Directory> createTempRoot(String prefix) async {
    final dir = await Directory.systemTemp.createTemp('wnacg_batch_$prefix');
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
    resetComicTranslationStatusMemoryCache();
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

  group('Batched history writes and cache cleanup', () {
    test('throws StateError when storage is not initialized', () async {
      await expectLater(
        saveChapterProgressBatch(<int>[1, 2], 0),
        throwsStateError,
      );
      await expectLater(saveChapterProgressBatch(<int>[], 0), throwsStateError);
      await expectLater(clearHistoryByIds(<int>[1, 2]), throwsStateError);
      await expectLater(clearHistoryByIds(<int>[]), throwsStateError);
    });

    test(
      'saveChapterProgressBatch preserves semantics, deduplicates, clamps rank, and emits one event',
      () async {
        final root = await createTempRoot('progress_semantics_');
        await initStorage(root: root.path);

        // Seed 1) a series entry, 2) a standalone comic with metadata & older
        // viewed_at, and 3) an existing progress-only chapter with old viewed_at.
        final series = makeComic(100, title: 'Series Alpha');
        final standalone = makeComic(
          201,
          title: 'Standalone Chapter',
          cover: 'https://img.example.test/standalone.jpg',
          favouriteId: 42,
        );
        await saveViewInfo(series);
        await saveViewInfo(standalone);
        await saveChapterProgress(202, 3);

        final nowMs = DateTime.now().millisecondsSinceEpoch;
        final oldStandaloneViewedAt = nowMs - 50000;
        final oldProgressViewedAt = nowMs - 40000;
        final newerSeriesViewedAt = nowMs - 1000;

        await db.update(
          'view_log',
          <String, Object?>{'viewed_at': oldStandaloneViewedAt},
          where: 'comic_id = ?',
          whereArgs: <Object?>[201],
        );
        await db.update(
          'view_log',
          <String, Object?>{'viewed_at': oldProgressViewedAt},
          where: 'comic_id = ?',
          whereArgs: <Object?>[202],
        );
        await db.update(
          'view_log',
          <String, Object?>{'viewed_at': newerSeriesViewedAt},
          where: 'comic_id = ?',
          whereArgs: <Object?>[100],
        );

        var eventCount = 0;
        final sub = historyChanges.listen((_) => eventCount++);
        addTearDown(sub.cancel);

        // Empty batch is a no-op with 0 events.
        await methods.saveChapterProgressBatch(const <int>[], 5);
        await Future<void>.delayed(Duration.zero);
        expect(eventCount, 0);

        // Batch with duplicates, missing IDs (203, 204), progress-only (202),
        // and standalone metadata-bearing row (201).
        await methods.saveChapterProgressBatch(<int>[
          201,
          202,
          203,
          204,
          203,
          201,
        ], 15);
        await Future<void>.delayed(Duration.zero);
        expect(eventCount, 1);

        expect(await loadViewLog(201), 15);
        expect(await loadViewLog(202), 15);
        expect(await loadViewLog(203), 15);
        expect(await loadViewLog(204), 15);
        expect(await hasViewLog(203), isTrue);
        expect(await hasViewLog(204), isTrue);

        // Standalone row kept its metadata and viewed_at (history order intact).
        final historyPage = await fetchHistory(1);
        expect(historyPage.comics, <ComicSimple>[series, standalone]);

        final standaloneRows = await db.query(
          'view_log',
          where: 'comic_id = ?',
          whereArgs: <Object?>[201],
        );
        expect(standaloneRows.single['viewed_at'], oldStandaloneViewedAt);
        expect(standaloneRows.single['title'], 'Standalone Chapter');
        expect(
          standaloneRows.single['cover'],
          'https://img.example.test/standalone.jpg',
        );
        expect(standaloneRows.single['favourite_id'], 42);

        // Progress-only row updated both last_page and viewed_at.
        final progressRows = await db.query(
          'view_log',
          where: 'comic_id = ?',
          whereArgs: <Object?>[202],
        );
        expect(progressRows.single['last_page'], 15);
        expect(
          (progressRows.single['viewed_at'] as int) > oldProgressViewedAt,
          isTrue,
        );

        // Negative rank clamps to 0 and still emits 1 event.
        await saveChapterProgressBatch(<int>[203, 204], -9);
        await Future<void>.delayed(Duration.zero);
        expect(eventCount, 2);
        expect(await loadViewLog(203), 0);
        expect(await loadViewLog(204), 0);
      },
    );

    test(
      'saveChapterProgressBatch and clearHistoryByIds chunk cleanly above historyBatchQueryChunkSize',
      () async {
        final root = await createTempRoot('chunking_');
        await initStorage(root: root.path);

        // 650 IDs spans 2 chunks (500 + 150).
        final totalCount = historyBatchQueryChunkSize + 150;
        final ids = List<int>.generate(totalCount, (i) => 10000 + i);

        var eventCount = 0;
        final sub = historyChanges.listen((_) => eventCount++);
        addTearDown(sub.cancel);

        await saveChapterProgressBatch(ids, 4);
        await Future<void>.delayed(Duration.zero);
        expect(eventCount, 1);

        final flagsAfterInsert = await hasViewLogs(ids);
        expect(flagsAfterInsert.length, totalCount);
        expect(flagsAfterInsert.values.every((v) => v), isTrue);
        expect(await loadViewLog(ids.first), 4);
        expect(await loadViewLog(ids.last), 4);

        // Second batch updates all 650 existing rows in one transaction.
        await saveChapterProgressBatch(ids, 9);
        await Future<void>.delayed(Duration.zero);
        expect(eventCount, 2);
        expect(await loadViewLog(ids.first), 9);
        expect(await loadViewLog(ids.last), 9);

        // Clear all 650 IDs in one chunked batch transaction.
        await clearHistoryByIds(ids);
        await Future<void>.delayed(Duration.zero);
        expect(eventCount, 3);

        final flagsAfterDelete = await hasViewLogs(ids);
        expect(flagsAfterDelete.values.every((v) => !v), isTrue);
      },
    );

    test(
      'clearHistoryByIds deletes view_log, syncs reader_position properties cache, and evicts translation & tag caches in one pass',
      () async {
        final root = await createTempRoot('clear_batch_caches_');
        await initStorage(root: root.path);
        resetComicTranslationStatusMemoryCache();

        const targetIds = <int>[301, 302, 303];
        const keepId = 304;
        for (final id in <int>[...targetIds, keepId]) {
          await saveViewInfo(makeComic(id), initialRank: 5);
          await saveReaderPosition(id, 5, 'webtoon', 'topToBottom', 'pos_$id');
          await saveCachedComicTranslationStatus(
            id,
            ComicTranslationStatus.chineseTranslated,
          );
        }
        await writeProperty('unrelated_key', 'keep_me');

        // Seed tag cache across multiple origins for targetIds and keepId.
        const originA = 'https://origin-a.example.test';
        const originB = 'https://origin-b.example.test';
        await sharedComicTagCache.load(force: true);
        await sharedComicTagCache.putMetadataBatch(originA, <int, ({List<String> tags, int? pageCount, int? favoriteCount})>{
          301: (tags: <String>['tag_a'], pageCount: null, favoriteCount: null),
          302: (tags: <String>['tag_b'], pageCount: null, favoriteCount: null),
          303: (tags: <String>['tag_c'], pageCount: null, favoriteCount: null),
          keepId: (tags: <String>['tag_keep'], pageCount: null, favoriteCount: null),
        });
        await sharedComicTagCache.putMetadataBatch(originB, <int, ({List<String> tags, int? pageCount, int? favoriteCount})>{
          301: (tags: <String>['tag_a2'], pageCount: null, favoriteCount: null),
          303: (tags: <String>['tag_c2'], pageCount: null, favoriteCount: null),
          keepId: (tags: <String>['tag_keep2'], pageCount: null, favoriteCount: null),
        });

        final epochBeforeDelete = comicTranslationCacheEpoch;
        var eventCount = 0;
        final sub = historyChanges.listen((_) => eventCount++);
        addTearDown(sub.cancel);

        // Empty batch is a no-op with 0 events.
        await methods.clearHistoryByIds(const <int>[]);
        await Future<void>.delayed(Duration.zero);
        expect(eventCount, 0);

        // Delete targetIds (with duplicates) in a single batched call.
        await methods.clearHistoryByIds(<int>[301, 302, 303, 301]);
        await Future<void>.delayed(Duration.zero);
        expect(eventCount, 1);

        // view_log rows removed for targetIds, preserved for keepId.
        for (final id in targetIds) {
          expect(await hasViewLog(id), isFalse);
          expect(
            await readProperty('reader_position52:$id:webtoon:topToBottom'),
            isEmpty,
          );
          expect(await loadCachedComicTranslationStatus(id), isNull);
          expect(sharedComicTagCache.lookup(originA, id), isNull);
          expect(sharedComicTagCache.lookup(originB, id), isNull);
        }
        expect(await hasViewLog(keepId), isTrue);
        expect(
          await readProperty('reader_position52:$keepId:webtoon:topToBottom'),
          'pos_$keepId',
        );
        expect(await readProperty('unrelated_key'), 'keep_me');
        expect(
          await loadCachedComicTranslationStatus(keepId),
          ComicTranslationStatus.chineseTranslated,
        );
        expect(sharedComicTagCache.lookup(originA, keepId), const <String>[
          'tag_keep',
        ]);
        expect(sharedComicTagCache.lookup(originB, keepId), const <String>[
          'tag_keep2',
        ]);

        // Verify SQLite table also has only keepId rows remaining.
        final remainingRows = await db.query(recommendTagCacheTable);
        expect(remainingRows.map((r) => r['work_id']).toSet(), const <int>{
          keepId,
        });

        // Epoch was bumped, so a stale save using epochBeforeDelete is dropped.
        expect(comicTranslationCacheEpoch, greaterThan(epochBeforeDelete));
        await saveCachedComicTranslationStatus(
          301,
          ComicTranslationStatus.chineseTranslated,
          expectedEpoch: epochBeforeDelete,
        );
        expect(await loadCachedComicTranslationStatus(301), isNull);
      },
    );

    test(
      'ComicTagCache.removeWorks persists KV once and deleteRecommendTagCacheByWorkIds chunks above 500',
      () async {
        // 1) KV mode: removing 5 works performs only 1 KV write.
        final kv = _CountingKvStore();
        final kvCache = ComicTagCache(kv: kv);
        const kvOrigin = 'https://kv.example.test';
        await kvCache.putMetadataBatch(kvOrigin, <int, ({List<String> tags, int? pageCount, int? favoriteCount})>{
          1: (tags: <String>['a'], pageCount: null, favoriteCount: null),
          2: (tags: <String>['b'], pageCount: null, favoriteCount: null),
          3: (tags: <String>['c'], pageCount: null, favoriteCount: null),
          4: (tags: <String>['d'], pageCount: null, favoriteCount: null),
          5: (tags: <String>['e'], pageCount: null, favoriteCount: null),
          6: (tags: <String>['keep'], pageCount: null, favoriteCount: null),
        });
        final writesBefore = kv.writeCount;
        await kvCache.removeWorks(<int>[1, 2, 3, 4, 5, 0, -1, 3]);
        expect(kv.writeCount - writesBefore, 1);
        for (var id = 1; id <= 5; id++) {
          expect(kvCache.lookup(kvOrigin, id), isNull);
        }
        expect(kvCache.lookup(kvOrigin, 6), const <String>['keep']);

        // 2) SQLite chunking above 500 IDs.
        final root = await createTempRoot('tag_cache_chunk_');
        await initStorage(root: root.path);
        const total = 620;
        final now = DateTime.now().millisecondsSinceEpoch;
        final rows = <RecommendTagCacheRow>[
          for (var i = 1; i <= total; i++)
            RecommendTagCacheRow(
              origin: 'https://sql.example.test',
              workId: i,
              tagsJson: '["tag_$i"]',
              fetchedAt: now,
              lastAccessAt: now,
              byteSize: 32,
            ),
        ];
        await upsertRecommendTagCacheRows(
          rows,
          maxEntries: 2000,
          maxBytes: 1024 * 1024,
        );
        Future<int> countRows() async {
          final res = await db.rawQuery(
            'SELECT COUNT(*) AS cnt FROM $recommendTagCacheTable',
          );
          return (res.single['cnt'] as num).toInt();
        }

        expect(await countRows(), total);

        // Delete 600 works in one chunked transaction, leaving 20.
        final idsToDelete = List<int>.generate(600, (i) => i + 1);
        await deleteRecommendTagCacheByWorkIds(<int>[0, -5, ...idsToDelete]);
        expect(await countRows(), 20);
      },
    );

    test(
      'before-and-after 200-chapter benchmark shows single-event emission and faster batched execution',
      () async {
        final root = await createTempRoot('benchmark_200_');
        await initStorage(root: root.path);

        const count = 200;
        final perItemIds = List<int>.generate(count, (i) => 50000 + i);
        final batchedIds = List<int>.generate(count, (i) => 60000 + i);

        var events = 0;
        final sub = historyChanges.listen((_) => events++);
        addTearDown(sub.cancel);

        // Baseline: per-item loop.
        events = 0;
        final perItemWatch = Stopwatch()..start();
        for (final id in perItemIds) {
          await saveChapterProgress(id, 0);
        }
        perItemWatch.stop();
        await Future<void>.delayed(Duration.zero);
        final perItemWriteEvents = events;
        events = 0;
        perItemWatch.start();
        for (final id in perItemIds) {
          await clearHistoryById(id);
        }
        perItemWatch.stop();
        await Future<void>.delayed(Duration.zero);
        final perItemDeleteEvents = events;

        // Batched: single transaction per bulk action.
        events = 0;
        final batchWatch = Stopwatch()..start();
        await saveChapterProgressBatch(batchedIds, 0);
        batchWatch.stop();
        await Future<void>.delayed(Duration.zero);
        final batchWriteEvents = events;
        events = 0;
        batchWatch.start();
        await clearHistoryByIds(batchedIds);
        batchWatch.stop();
        await Future<void>.delayed(Duration.zero);
        final batchDeleteEvents = events;

        expect(perItemWriteEvents, count);
        expect(perItemDeleteEvents, count);
        expect(batchWriteEvents, 1);
        expect(batchDeleteEvents, 1);
        expect(
          batchWatch.elapsedMicroseconds,
          lessThan(perItemWatch.elapsedMicroseconds),
          reason:
              'Expected batched 200-chapter write+delete '
              '(${batchWatch.elapsedMilliseconds}ms) to be faster than '
              'per-item (${perItemWatch.elapsedMilliseconds}ms)',
        );
        // ignore: avoid_print
        print(
          '200-chapter benchmark: per-item=${perItemWatch.elapsedMilliseconds}ms '
          '($perItemWriteEvents+$perItemDeleteEvents events) vs '
          'batched=${batchWatch.elapsedMilliseconds}ms '
          '($batchWriteEvents+$batchDeleteEvents events)',
        );
      },
    );
  });
}
