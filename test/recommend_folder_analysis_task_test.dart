import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/recommend/folder_analysis_task.dart';
import 'package:wnacg/lab/recommend/recommend_controller.dart';
import 'package:wnacg/lab/recommend/recommend_models.dart';
import 'package:wnacg/lab/recommend/recommend_repository.dart';
import 'package:wnacg/lab/recommend/recommend_screen.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';
import 'package:wnacg/lab/shelf/shelf_models.dart';

class _MemoryKv implements RecommendKvStore {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String> read(String key) async => values[key] ?? '';

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }
}

class _FakeLocalDataSource implements RecommendLocalDataSource {
  final RecommendLocalDataset dataset;

  _FakeLocalDataSource(this.dataset);

  @override
  Future<RecommendLocalDataset> loadTaggedLocalData({
    int historyLimit = defaultRecommendHistoryLimit,
  }) async => dataset;
}

class _FakeFolderSource implements OfficialFolderSource {
  @override
  bool isLoggedIn = true;
  @override
  String sessionScopeKey = 'test-scope-1';
  final Map<int, FetchComicResult> pages;
  final List<int> pageCalls = <int>[];
  Object? errorOnPage;

  _FakeFolderSource({
    this.pages = const <int, FetchComicResult>{},
    this.errorOnPage,
  });

  @override
  Future<List<FavoritesPartitionDto>> listFolders() async =>
      const <FavoritesPartitionDto>[
        FavoritesPartitionDto(id: 7, name: '测试收藏夹'),
      ];

  @override
  Future<FetchComicResult> fetchFolderPage(int folderId, int page) async {
    pageCalls.add(page);
    if (errorOnPage != null) {
      throw errorOnPage!;
    }
    return pages[page] ??
        FetchComicResult(
          comics: const <ComicSimple>[],
          currentPage: page,
          maxPage: page,
        );
  }
}

ComicSimple _comic(int id) =>
    ComicSimple(id: id, cover: '', title: 'work-$id', favouriteId: id);

FetchComicResult _page(int current, int max, List<int> ids) => FetchComicResult(
  comics: <ComicSimple>[for (final id in ids) _comic(id)],
  currentPage: current,
  maxPage: max,
);

RecommendLocalDataset _emptyDataset() =>
    buildRecommendLocalDataset(const <ShelfItem>[]);

void main() {
  group('FolderAnalysisTaskState persistence & sanitization', () {
    test('round-trips required fields without sensitive data', () async {
      final kv = _MemoryKv();
      final store = FolderAnalysisTaskStore(kv: kv);
      final state = FolderAnalysisTaskState(
        taskId: 'fa_1000_1',
        styleId: 'default',
        folderId: 7,
        folderName: '我的收藏',
        mode: FolderAnalysisScopeMode.wholeFolder,
        fetchMissingTags: true,
        stage: FolderAnalysisStage.fetchingTags,
        completedCount: 12,
        totalCount: 40,
        pagesDone: 2,
        maxPage: 2,
        tagsDone: 12,
        tagsTotal: 40,
        cancelled: false,
        failureKind: FolderAnalysisFailureKind.none,
        failureReason: '',
        startedAtMs: 1000,
        updatedAtMs: 2500,
      );

      await store.save(state);
      final loaded = await store.load();
      expect(loaded, isNotNull);
      expect(loaded!.taskId, 'fa_1000_1');
      expect(loaded.folderId, 7);
      expect(loaded.folderName, '我的收藏');
      expect(loaded.stage, FolderAnalysisStage.fetchingTags);
      expect(loaded.completedCount, 12);
      expect(loaded.totalCount, 40);
      expect(loaded.cancelled, isFalse);
      expect(loaded.failureKind, FolderAnalysisFailureKind.none);
      expect(loaded.updatedAtMs, 2500);
      expect(loaded.fetchMissingTags, isTrue);
    });

    test('strips URLs, cookies, tokens, and HTML from failure reasons', () {
      expect(
        sanitizeFolderAnalysisFailureReason('https://example.com/secret'),
        '分析过程中发生异常，请重试',
      );
      expect(
        sanitizeFolderAnalysisFailureReason('cookie=abc123; token=xyz'),
        '分析过程中发生异常，请重试',
      );
      expect(
        sanitizeFolderAnalysisFailureReason('<html>502 Bad Gateway</html>'),
        '分析过程中发生异常，请重试',
      );
      expect(sanitizeFolderAnalysisFailureReason('网络连接异常，可重试'), '网络连接异常，可重试');
    });

    test('classifies loginExpired, network, and unrecoverable errors', () {
      expect(
        classifyFolderAnalysisFailure(
          const RecommendFolderNotLoggedInException(),
        ).kind,
        FolderAnalysisFailureKind.loginExpired,
      );
      expect(
        classifyFolderAnalysisFailure(
          const site.SiteHttpException('unauthorized', statusCode: 401),
        ).kind,
        FolderAnalysisFailureKind.loginExpired,
      );
      expect(
        classifyFolderAnalysisFailure(const SocketException('offline')).kind,
        FolderAnalysisFailureKind.network,
      );
      expect(
        classifyFolderAnalysisFailure(TimeoutException('timeout')).kind,
        FolderAnalysisFailureKind.network,
      );
      expect(
        classifyFolderAnalysisFailure(const FormatException('bad data')).kind,
        FolderAnalysisFailureKind.unrecoverable,
      );
    });
  });

  group(
    'TagRecommendController async folder task & default tag enrichment',
    () {
      test('whole-folder capture enriches missing tags by default', () async {
        final kv = _MemoryKv();
        final tagCalls = <int>[];
        final controller = TagRecommendController(
          store: RecommendStore(kv: kv),
          localDataSource: _FakeLocalDataSource(_emptyDataset()),
          folderSource: _FakeFolderSource(
            pages: <int, FetchComicResult>{
              1: _page(1, 1, <int>[101, 102]),
            },
          ),
          folderTagLoader: (id) async {
            tagCalls.add(id);
            return <String>['标签$id'];
          },
          folderTaskStore: FolderAnalysisTaskStore(kv: kv),
        );
        await controller.setEnabled(true);
        final snapshot = await controller.captureEntireOfficialFolder(
          folderId: 7,
          folderName: '测试夹',
        );
        expect(tagCalls, <int>[101, 102]);
        expect(snapshot.fetchedTags[101], <String>['标签101']);
        expect(snapshot.fetchedTags[102], <String>['标签102']);
        expect(snapshot.missingTagCount, 0);
      });

      test(
        'page-based batch capture enriches missing tags when enabled',
        () async {
          final kv = _MemoryKv();
          final tagCalls = <int>[];
          final controller = TagRecommendController(
            store: RecommendStore(kv: kv),
            localDataSource: _FakeLocalDataSource(_emptyDataset()),
            folderSource: _FakeFolderSource(
              pages: <int, FetchComicResult>{
                1: _page(1, 2, <int>[201, 202]),
              },
            ),
            folderTagLoader: (id) async {
              tagCalls.add(id);
              return <String>['详情标签$id'];
            },
            folderTaskStore: FolderAnalysisTaskStore(kv: kv),
          );
          await controller.setEnabled(true);
          final snapshot = await controller.captureOfficialFolderBatch(
            folderId: 7,
            folderName: '按页夹',
            startPage: 1,
            appendToExisting: false,
            maxPages: 1,
            fetchMissingTags: true,
          );
          expect(tagCalls, <int>[201, 202]);
          expect(snapshot.taggedWorkIds, <int>[201, 202]);
          expect(snapshot.fetchedTags[201], <String>['详情标签201']);
          expect(snapshot.missingTagCount, 0);
        },
      );

      test(
        'async task persists failure state visibly for loginExpired & network',
        () async {
          final kv = _MemoryKv();
          final folder = _FakeFolderSource(
            errorOnPage: const SocketException('network down'),
          );
          final controller = TagRecommendController(
            store: RecommendStore(kv: kv),
            localDataSource: _FakeLocalDataSource(_emptyDataset()),
            folderSource: folder,
            folderTaskStore: FolderAnalysisTaskStore(kv: kv),
          );
          await controller.setEnabled(true);
          await controller.startFolderAnalysisTask(
            folderId: 7,
            folderName: '测试夹',
          );
          await Future<void>.delayed(const Duration(milliseconds: 50));

          expect(
            controller.folderAnalysisTask?.stage,
            FolderAnalysisStage.failed,
          );
          expect(
            controller.folderAnalysisTask?.failureKind,
            FolderAnalysisFailureKind.network,
          );

          // Simulate login expired on retry.
          folder.errorOnPage = const RecommendFolderNotLoggedInException();
          await controller.resumeFolderAnalysisTask();
          await Future<void>.delayed(const Duration(milliseconds: 50));
          expect(
            controller.folderAnalysisTask?.stage,
            FolderAnalysisStage.failed,
          );
          expect(
            controller.folderAnalysisTask?.failureKind,
            FolderAnalysisFailureKind.loginExpired,
          );
        },
      );

      test(
        'persisted unfinished task is surfaced for resume in RecommendScreen',
        () async {
          final kv = _MemoryKv();
          final taskStore = FolderAnalysisTaskStore(kv: kv);
          await taskStore.save(
            FolderAnalysisTaskState(
              taskId: 'fa_saved_1',
              styleId: 'default',
              folderId: 7,
              folderName: '待继续收藏夹',
              stage: FolderAnalysisStage.fetchingTags,
              completedCount: 5,
              totalCount: 20,
              pagesDone: 2,
              maxPage: 2,
              tagsDone: 5,
              tagsTotal: 20,
              startedAtMs: 1000,
              updatedAtMs: 2000,
            ),
          );
          final controller = TagRecommendController(
            store: RecommendStore(kv: kv),
            localDataSource: _FakeLocalDataSource(_emptyDataset()),
            folderSource: _FakeFolderSource(
              pages: <int, FetchComicResult>{
                1: _page(1, 1, <int>[301]),
              },
            ),
            folderTagLoader: (id) async => <String>['恢复标签$id'],
            folderTaskStore: taskStore,
          );
          await controller.setEnabled(true);

          await controller.loadFolderAnalysisTask(forceReload: true);
          expect(
            controller.folderAnalysisTask?.stage,
            FolderAnalysisStage.fetchingTags,
          );
          expect(controller.isFolderAnalysisRunning, isFalse);

          await controller.resumeFolderAnalysisTask();
          await Future<void>.delayed(const Duration(milliseconds: 50));
          expect(
            controller.folderAnalysisTask?.stage,
            FolderAnalysisStage.completed,
          );
          expect(controller.folderAnalysisTask?.matchedTaggedCount, 1);
        },
      );

      testWidgets(
        'RecommendScreen shows task card for unfinished & cancel states',
        (tester) async {
          final kv = _MemoryKv();
          final taskStore = FolderAnalysisTaskStore(kv: kv);
          await taskStore.save(
            FolderAnalysisTaskState(
              taskId: 'fa_ui_1',
              styleId: 'default',
              folderId: 7,
              folderName: '未完成夹',
              stage: FolderAnalysisStage.scanningPages,
              completedCount: 2,
              totalCount: 5,
              pagesDone: 2,
              maxPage: 5,
              startedAtMs: 1000,
              updatedAtMs: 2000,
            ),
          );
          final controller = TagRecommendController(
            store: RecommendStore(kv: kv),
            localDataSource: _FakeLocalDataSource(_emptyDataset()),
            folderSource: _FakeFolderSource(
              pages: <int, FetchComicResult>{
                1: _page(1, 1, <int>[401]),
              },
            ),
            folderTagLoader: (id) async => <String>['t$id'],
            folderTaskStore: taskStore,
          );
          await controller.setEnabled(true);

          await tester.pumpWidget(
            MaterialApp(home: RecommendScreen(controllerForTest: controller)),
          );
          await tester.pumpAndSettle();

          expect(find.byKey(recommendFolderTaskCardKey), findsOneWidget);
          expect(find.textContaining('发现未完成分析任务'), findsOneWidget);
          expect(find.byKey(recommendFolderTaskResumeKey), findsOneWidget);
        },
      );
    },
  );
}
