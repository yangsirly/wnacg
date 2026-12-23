import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/recommend/folder_analysis_task.dart';
import 'package:wnacg/lab/recommend/folder_tag_checkpoint.dart';
import 'package:wnacg/lab/recommend/recommend_controller.dart';
import 'package:wnacg/lab/recommend/recommend_models.dart';
import 'package:wnacg/lab/recommend/recommend_repository.dart';
import 'package:wnacg/lab/recommend/recommend_request_governor.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';

class _MemoryKv implements RecommendKvStore {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String> read(String key) async => values[key] ?? '';

  @override
  Future<void> write(String key, String value) async {
    if (value.isEmpty) {
      values.remove(key);
    } else {
      values[key] = value;
    }
  }
}

class _EmptyLocalSource implements RecommendLocalDataSource {
  @override
  Future<RecommendLocalDataset> loadTaggedLocalData({
    int historyLimit = 200,
  }) async =>
      RecommendLocalDataset(
        taggedWorks: const <RecommendLocalWork>[],
        untaggedLocalCount: 0,
        taggedHistoryCount: 0,
        untaggedHistoryCount: 0,
      );
}

class _PagedFolderSource
    implements OfficialFolderSource, FolderTagCheckpointScopeSource {
  final Map<int, int> pageReads = <int, int>{};
  final Map<int, FetchComicResult> pages;
  final String scope = 'test-scope-1';

  _PagedFolderSource({required this.pages});

  @override
  bool get isLoggedIn => true;

  @override
  String get sessionScopeKey => scope;

  @override
  String? get verifiedFolderTagCheckpointScope =>
      'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';

  @override
  Future<List<FavoritesPartitionDto>> listFolders() async =>
      const <FavoritesPartitionDto>[];

  @override
  Future<FetchComicResult> fetchFolderPage(int folderId, int page) async {
    pageReads[page] = (pageReads[page] ?? 0) + 1;
    final res = pages[page];
    if (res == null) {
      throw const FormatException('missing test page');
    }
    return res;
  }
}

FetchComicResult _makePage(int page, int maxPage, List<int> ids) {
  return FetchComicResult(
    currentPage: page,
    maxPage: maxPage,
    comics: ids
        .map(
          (id) => ComicSimple(
            id: id,
            title: 'Book $id',
            cover: 'https://example.com/$id.jpg',
            favouriteId: id,
          ),
        )
        .toList(growable: false),
  );
}

Future<void> _waitUntilIdle(TagRecommendController controller) async {
  for (var i = 0; i < 200; i++) {
    if (!controller.isFolderAnalysisRunning) return;
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  fail('Folder analysis task did not settle in time.');
}

void main() {
  group('RecommendRequestGovernor end-to-start spacing', () {
    test(
      'waits full minInterval after slow request completes instead of firing immediately',
      () async {
        var virtualNow = DateTime.utc(2026, 1, 1, 0, 0, 0);
        final recordedSleeps = <Duration>[];
        final governor = RecommendRequestGovernor(
          now: () => virtualNow,
          sleep: (d) async {
            recordedSleeps.add(d);
            virtualNow = virtualNow.add(d);
          },
        );

        expect(
          governor.minInterval,
          greaterThanOrEqualTo(const Duration(milliseconds: 500)),
        );

        // Request 1 takes 800ms (> 500ms minInterval).
        await governor.run(
          origin: 'https://www.wnacg.buzz',
          action: () async {
            virtualNow = virtualNow.add(const Duration(milliseconds: 800));
            return 1;
          },
        );
        // Request 2 must STILL sleep full 500ms after Request 1 finished.
        await governor.run(
          origin: 'https://www.wnacg.buzz',
          action: () async => 2,
        );

        expect(recordedSleeps, <Duration>[const Duration(milliseconds: 500)]);
      },
    );
  });

  group('Folder analysis 429 auto-retry & checkpoint resume', () {
    test(
      'auto-retries HTTP 429 with countdown, skips already-fetched pages & tags, and clears page cache on completion',
      () async {
        final kv = _MemoryKv();
        final store = RecommendStore(kv: kv);
        await store.setEnabled(true);
        final taskStore = FolderAnalysisTaskStore(kv: kv);
        final checkpointStore = FolderTagCheckpointStore(kv: kv);

        final source = _PagedFolderSource(
          pages: <int, FetchComicResult>{
            1: _makePage(1, 2, <int>[1, 2]),
            2: _makePage(2, 2, <int>[3, 4]),
          },
        );
        final tagReads = <int, int>{};
        var failed429Once = false;
        final countdowns = <String>[];
        final sleepCalls = <Duration>[];

        final controller = TagRecommendController(
          store: store,
          localDataSource: _EmptyLocalSource(),
          folderSource: source,
          folderTaskStore: taskStore,
          checkpointStore: checkpointStore,
          retryBaseDelay: Duration.zero,
          rateLimitAutoRetryBaseDelay: const Duration(milliseconds: 300),
          maxRateLimitAutoRetries: 3,
          sleep: (d) async => sleepCalls.add(d),
          folderTagLoader: (id) async {
            tagReads[id] = (tagReads[id] ?? 0) + 1;
            if (id == 2 && !failed429Once) {
              failed429Once = true;
              throw const site.SiteHttpException(
                'Too Many Requests',
                statusCode: 429,
                retryAfter: Duration(milliseconds: 400),
              );
            }
            return <String>['tag_$id'];
          },
        );
        controller.addListener(() {
          final reason = controller.folderAnalysisTask?.failureReason ?? '';
          if (reason.contains('自动续传')) {
            countdowns.add(reason);
          }
        });

        await controller.startFolderAnalysisTask(
          folderId: 7,
          folderName: 'My Folder',
          mode: FolderAnalysisScopeMode.wholeFolder,
          fetchMissingTags: true,
        );
        await _waitUntilIdle(controller);

        final task = controller.folderAnalysisTask;
        expect(task?.stage, FolderAnalysisStage.completed);
        expect(failed429Once, isTrue);
        expect(countdowns, isNotEmpty);
        expect(sleepCalls, isNotEmpty);

        // Pages 1 and 2 must each have been fetched ONLY ONCE across the retry.
        expect(source.pageReads[1], 1);
        expect(source.pageReads[2], 1);
        // Comic 1 already completed before 429, so it must NOT be re-fetched.
        expect(tagReads[1], 1);
        expect(tagReads[2], 2);
        expect(tagReads[3], 1);
        expect(tagReads[4], 1);

        // After completion, page cache is cleared so a fresh scan reads pages again.
        await controller.startFolderAnalysisTask(
          folderId: 7,
          folderName: 'My Folder',
          mode: FolderAnalysisScopeMode.wholeFolder,
          fetchMissingTags: true,
        );
        await _waitUntilIdle(controller);
        expect(source.pageReads[1], 2);
        expect(source.pageReads[2], 2);
      },
    );

    test(
      'stops cleanly as failed once max 429 auto-retries are exhausted',
      () async {
        final kv = _MemoryKv();
        final store = RecommendStore(kv: kv);
        await store.setEnabled(true);
        final taskStore = FolderAnalysisTaskStore(kv: kv);

        final source = _PagedFolderSource(
          pages: <int, FetchComicResult>{1: _makePage(1, 1, <int>[10])},
        );
        var attempts = 0;

        final controller = TagRecommendController(
          store: store,
          localDataSource: _EmptyLocalSource(),
          folderSource: source,
          folderTaskStore: taskStore,
          retryBaseDelay: Duration.zero,
          rateLimitAutoRetryBaseDelay: const Duration(milliseconds: 100),
          maxRateLimitAutoRetries: 2,
          sleep: (_) async {},
          folderTagLoader: (id) async {
            attempts++;
            throw const site.SiteHttpException('429', statusCode: 429);
          },
        );

        await controller.startFolderAnalysisTask(
          folderId: 1,
          folderName: 'F',
          mode: FolderAnalysisScopeMode.wholeFolder,
          fetchMissingTags: true,
        );
        await _waitUntilIdle(controller);

        expect(controller.folderAnalysisTask?.stage, FolderAnalysisStage.failed);
        expect(
          controller.folderAnalysisTask?.failureKind,
          FolderAnalysisFailureKind.network,
        );
        // 1 initial attempt + 2 auto-retries = 3 total.
        expect(attempts, 3);
        // Page 1 was cached and only fetched once!
        expect(source.pageReads[1], 1);
      },
    );

    test(
      'cancel during 429 cooldown aborts immediately without retrying',
      () async {
        final kv = _MemoryKv();
        final store = RecommendStore(kv: kv);
        await store.setEnabled(true);
        final taskStore = FolderAnalysisTaskStore(kv: kv);
        final source = _PagedFolderSource(
          pages: <int, FetchComicResult>{1: _makePage(1, 1, <int>[20])},
        );
        final enteredSleep = Completer<void>();
        final releaseSleep = Completer<void>();
        var attempts = 0;

        final controller = TagRecommendController(
          store: store,
          localDataSource: _EmptyLocalSource(),
          folderSource: source,
          folderTaskStore: taskStore,
          retryBaseDelay: Duration.zero,
          rateLimitAutoRetryBaseDelay: const Duration(seconds: 10),
          maxRateLimitAutoRetries: 3,
          sleep: (_) async {
            if (!enteredSleep.isCompleted) enteredSleep.complete();
            await releaseSleep.future;
          },
          folderTagLoader: (id) async {
            attempts++;
            throw const site.SiteHttpException('429', statusCode: 429);
          },
        );

        await controller.startFolderAnalysisTask(
          folderId: 2,
          folderName: 'F2',
          mode: FolderAnalysisScopeMode.wholeFolder,
          fetchMissingTags: true,
        );
        await enteredSleep.future;
        await controller.cancelFolderAnalysisTask();
        releaseSleep.complete();
        await _waitUntilIdle(controller);

        expect(
          controller.folderAnalysisTask?.stage,
          FolderAnalysisStage.cancelled,
        );
        expect(attempts, 1);
      },
    );
  });
}
