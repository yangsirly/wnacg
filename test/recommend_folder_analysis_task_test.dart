import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' show ClientException;
import 'package:sqflite/sqflite.dart' show DatabaseException;
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/recommend/folder_analysis_task.dart';
import 'package:wnacg/lab/recommend/recommend_controller.dart';
import 'package:wnacg/lab/recommend/recommend_models.dart';
import 'package:wnacg/lab/recommend/recommend_repository.dart';
import 'package:wnacg/lab/recommend/recommend_request_governor.dart';
import 'package:wnacg/lab/recommend/recommend_screen.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';
import 'package:wnacg/lab/recommend/whole_folder_scan.dart'
    show WholeFolderTagLookupCancelledException;
import 'package:wnacg/lab/shelf/shelf_models.dart';

class _ObfNotLoggedIn extends RecommendFolderNotLoggedInException {
  const _ObfNotLoggedIn();
}

class _ObfSessionChanged extends RecommendFolderSessionChangedException {
  const _ObfSessionChanged();
}

class _ObfTagCancelled extends WholeFolderTagLookupCancelledException {
  const _ObfTagCancelled();
}

class _ObfStorage extends RecommendStorageException {
  const _ObfStorage()
    : super(kind: RecommendStorageErrorKind.corruptJson, detail: 'corrupt');
}

class _ObfClient extends ClientException {
  _ObfClient(super.message);
}

class _SpoofedSocketText implements Exception {
  final String message;
  const _SpoofedSocketText(this.message);

  @override
  String toString() => message;
}

class _FakeDatabaseException extends DatabaseException {
  _FakeDatabaseException(super.message);

  @override
  int? getResultCode() => 1;

  @override
  Object? get result => null;
}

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
      expect(
        classifyFolderAnalysisFailure(
          const site.SiteParseException('missing .uwconn'),
        ).kind,
        FolderAnalysisFailureKind.network,
      );
      expect(
        classifyFolderAnalysisFailure(
          const site.SiteChallengeException('challenge'),
        ).kind,
        FolderAnalysisFailureKind.network,
      );
      expect(
        classifyFolderAnalysisFailure(
          site.SiteCrossOriginException(
            'cross-origin',
            targetUri: Uri.parse('https://other.invalid'),
          ),
        ).kind,
        FolderAnalysisFailureKind.network,
      );
      final tagStageFallback = classifyFolderAnalysisFailure(
        Exception('unexpected tag runtime error'),
        stage: FolderAnalysisStage.fetchingTags,
      );
      expect(tagStageFallback.kind, FolderAnalysisFailureKind.network);
      expect(tagStageFallback.reason, isNot(contains('不可恢复错误')));
      final dbDuringTags = classifyFolderAnalysisFailure(
        _FakeDatabaseException('disk I/O error'),
        stage: FolderAnalysisStage.fetchingTags,
      );
      expect(dbDuringTags.kind, FolderAnalysisFailureKind.unrecoverable);
      expect(dbDuringTags.reason, contains('本地存储数据异常'));
    });
  });

  group('TagRecommendController async folder task & default tag enrichment', () {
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
          retryBaseDelay: const Duration(milliseconds: 1),
        );
        Future<void> waitForTask() async {
          for (var i = 0; i < 200 && controller.isFolderAnalysisRunning; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
          expect(controller.isFolderAnalysisRunning, isFalse);
        }

        await controller.setEnabled(true);
        await controller.startFolderAnalysisTask(
          folderId: 7,
          folderName: '测试夹',
        );
        await waitForTask();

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
        await waitForTask();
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

    testWidgets(
      'task card keeps tag enrichment progress after terminal failure or cancel',
      (tester) async {
        Future<void> pumpTask(FolderAnalysisTaskState task) async {
          final kv = _MemoryKv();
          final taskStore = FolderAnalysisTaskStore(kv: kv);
          await taskStore.save(task);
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
            MaterialApp(
              home: RecommendScreen(
                key: ValueKey(task.taskId),
                controllerForTest: controller,
              ),
            ),
          );
          await tester.pumpAndSettle();
        }

        await pumpTask(
          FolderAnalysisTaskState(
            taskId: 'fa_ui_failed_tags',
            styleId: 'default',
            folderId: 7,
            folderName: '网络失败夹',
            stage: FolderAnalysisStage.failed,
            failureKind: FolderAnalysisFailureKind.network,
            failureReason: '网络请求超时，请检查网络后重试',
            completedCount: 12,
            totalCount: 40,
            pagesDone: 18,
            maxPage: 18,
            tagsDone: 12,
            tagsTotal: 40,
            startedAtMs: 1000,
            updatedAtMs: 2000,
          ),
        );
        expect(find.byKey(recommendFolderTaskCardKey), findsOneWidget);
        expect(find.textContaining('已补充 12/40 本'), findsOneWidget);
        expect(find.textContaining('已完成 18/18 页'), findsNothing);

        await pumpTask(
          FolderAnalysisTaskState(
            taskId: 'fa_ui_cancelled_tags',
            styleId: 'default',
            folderId: 7,
            folderName: '已取消夹',
            stage: FolderAnalysisStage.cancelled,
            failureReason: '已手动取消分析',
            completedCount: 9,
            totalCount: 40,
            pagesDone: 18,
            maxPage: 18,
            tagsDone: 9,
            tagsTotal: 40,
            startedAtMs: 1000,
            updatedAtMs: 3000,
          ),
        );
        expect(find.byKey(recommendFolderTaskCardKey), findsOneWidget);
        expect(find.textContaining('已补充 9/40 本'), findsOneWidget);
        expect(find.textContaining('已完成 18/18 页'), findsNothing);
        expect(find.byKey(recommendFolderTaskRateLimitNoticeKey), findsNothing);
      },
    );

    testWidgets(
      'task card shows inline rate-limit countdown while running and hides when cleared',
      (tester) async {
        final kv = _MemoryKv();
        final taskStore = FolderAnalysisTaskStore(kv: kv);
        final sleepGates = <Completer<void>>[];
        final secondTagGate = Completer<void>();
        var tagCalls = 0;

        final controller = TagRecommendController(
          store: RecommendStore(kv: kv),
          localDataSource: _FakeLocalDataSource(_emptyDataset()),
          folderSource: _FakeFolderSource(
            pages: <int, FetchComicResult>{
              1: _page(1, 1, <int>[401, 402]),
            },
          ),
          folderTagLoader: (id) async {
            tagCalls++;
            if (id == 401 && tagCalls == 1) {
              throw const site.SiteHttpException(
                'Too Many Requests',
                statusCode: 429,
                retryAfter: Duration(milliseconds: 400),
              );
            }
            if (id == 402) {
              await secondTagGate.future;
            }
            return <String>['t$id'];
          },
          folderTaskStore: taskStore,
          retryBaseDelay: Duration.zero,
          rateLimitAutoRetryBaseDelay: const Duration(milliseconds: 300),
          maxRateLimitAutoRetries: 3,
          sleep: (_) {
            final gate = Completer<void>();
            sleepGates.add(gate);
            return gate.future;
          },
        );
        await controller.setEnabled(true);

        await tester.pumpWidget(
          MaterialApp(home: RecommendScreen(controllerForTest: controller)),
        );
        await tester.pump();

        await controller.startFolderAnalysisTask(
          folderId: 7,
          folderName: '限流测试夹',
          mode: FolderAnalysisScopeMode.wholeFolder,
          fetchMissingTags: true,
        );

        // Wait until the controller enters the 429 countdown sleep.
        for (var i = 0; i < 20 && sleepGates.isEmpty; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 5)),
          );
          await tester.pump();
        }

        expect(sleepGates, isNotEmpty);
        expect(controller.isFolderAnalysisRunning, isTrue);
        expect(
          controller.folderAnalysisTask?.failureKind,
          FolderAnalysisFailureKind.none,
        );
        expect(
          controller.folderAnalysisTask?.failureReason,
          contains('HTTP 429'),
        );

        await tester.pump();
        final noticeFinder = find.byKey(recommendFolderTaskRateLimitNoticeKey);
        expect(find.byKey(recommendFolderTaskCardKey), findsOneWidget);
        expect(noticeFinder, findsOneWidget);
        expect(
          find.descendant(
            of: noticeFinder,
            matching: find.byIcon(Icons.schedule),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: noticeFinder,
            matching: find.textContaining('触发限流（HTTP 429）'),
          ),
          findsOneWidget,
        );

        // Release countdown ticks until retry resumes and blocks on comic 402.
        for (var i = 0; i < 10; i++) {
          for (final gate in List<Completer<void>>.of(sleepGates)) {
            if (!gate.isCompleted) {
              gate.complete();
            }
          }
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
          if ((controller.folderAnalysisTask?.failureReason ?? '').isEmpty &&
              controller.isFolderAnalysisRunning) {
            break;
          }
        }

        // While still running after cooldown clears, the inline notice hides.
        expect(controller.isFolderAnalysisRunning, isTrue);
        expect(controller.folderAnalysisTask?.failureReason, isEmpty);
        expect(noticeFinder, findsNothing);

        // Finish remaining work cleanly.
        secondTagGate.complete();
        for (var i = 0; i < 20 && controller.isFolderAnalysisRunning; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
        }
        expect(
          controller.folderAnalysisTask?.stage,
          FolderAnalysisStage.completed,
        );
        expect(noticeFinder, findsNothing);
      },
    );

    test(
      'single detail parse or runtime error completes scan as missing tag',
      () async {
        final kv = _MemoryKv();
        final tagCalls = <int>[];
        final controller = TagRecommendController(
          store: RecommendStore(kv: kv),
          localDataSource: _FakeLocalDataSource(_emptyDataset()),
          folderSource: _FakeFolderSource(
            pages: <int, FetchComicResult>{
              1: _page(1, 2, <int>[501, 502]),
              2: _page(2, 2, <int>[503]),
            },
          ),
          folderTagLoader: (id) async {
            tagCalls.add(id);
            if (id == 502) {
              throw const site.SiteParseException('missing .uwconn');
            }
            if (id == 503) {
              throw const FormatException('malformed tag text');
            }
            return <String>['正常标签$id'];
          },
          folderTaskStore: FolderAnalysisTaskStore(kv: kv),
        );
        await controller.setEnabled(true);
        final snapshot = await controller.captureEntireOfficialFolder(
          folderId: 7,
          folderName: '容错夹',
        );
        expect(tagCalls, <int>[501, 502, 503]);
        expect(snapshot.fetchedTags[501], <String>['正常标签501']);
        expect(snapshot.fetchedTags.containsKey(502), isFalse);
        expect(snapshot.fetchedTags.containsKey(503), isFalse);
        expect(snapshot.missingTagCount, 2);
        expect(snapshot.fetchedPages, 2);
        expect(snapshot.maxPage, 2);
      },
    );

    test(
      'network, auth, and session failures during tag lookup still fail and remain retryable',
      () async {
        final kv = _MemoryKv();
        Object? tagError = const SocketException('offline');
        final controller = TagRecommendController(
          store: RecommendStore(kv: kv),
          localDataSource: _FakeLocalDataSource(_emptyDataset()),
          folderSource: _FakeFolderSource(
            pages: <int, FetchComicResult>{
              1: _page(1, 1, <int>[601, 602]),
            },
          ),
          folderTagLoader: (id) async {
            if (tagError != null && id == 602) {
              throw tagError;
            }
            return <String>['标签$id'];
          },
          folderTaskStore: FolderAnalysisTaskStore(kv: kv),
          retryBaseDelay: const Duration(milliseconds: 1),
        );
        await controller.setEnabled(true);

        await controller.startFolderAnalysisTask(
          folderId: 7,
          folderName: '重试夹',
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

        tagError = const site.SiteHttpException('unauth', statusCode: 401);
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

        tagError = const RecommendFolderSessionChangedException();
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

        tagError = null;
        await controller.resumeFolderAnalysisTask();
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(
          controller.folderAnalysisTask?.stage,
          FolderAnalysisStage.completed,
        );
        expect(controller.folderAnalysisTask?.missingTagCount, 0);
      },
    );
  });

  group('Folder analysis retry/backoff classification & cancellation', () {
    test('classifies retryable vs non-retryable errors strictly', () {
      // Retryable: transient transport, timeout, 429, 5xx.
      expect(
        isRetryableFolderAnalysisError(const SocketException('reset')),
        isTrue,
      );
      expect(
        isRetryableFolderAnalysisError(const HttpException('closed')),
        isTrue,
      );
      expect(
        isRetryableFolderAnalysisError(const HandshakeException('tls')),
        isTrue,
      );
      expect(
        isRetryableFolderAnalysisError(TimeoutException('timeout')),
        isTrue,
      );
      expect(
        isRetryableFolderAnalysisError(
          const site.SiteHttpException('rate limited', statusCode: 429),
        ),
        isFalse,
      );
      expect(
        isRetryableFolderAnalysisError(
          const site.SiteHttpException('bad gateway', statusCode: 502),
        ),
        isTrue,
      );
      expect(
        isRetryableFolderAnalysisError(
          account.AccountException.network(
            'Rate limited HTTP 429',
            statusCode: 429,
          ),
        ),
        isFalse,
      );
      expect(
        isRetryableFolderAnalysisError(
          account.AccountException.network(
            'Server error HTTP 503',
            statusCode: 503,
          ),
        ),
        isTrue,
      );
      expect(
        isRetryableFolderAnalysisError(
          account.AccountException.network('Request timeout'),
        ),
        isTrue,
      );

      // Non-retryable: auth, session, anti-bot, cross-origin, parse, storage,
      // cancel, state errors, and 4xx other than 429.
      expect(
        isRetryableFolderAnalysisError(
          const site.SiteHttpException('bad request', statusCode: 400),
        ),
        isFalse,
      );
      expect(
        isRetryableFolderAnalysisError(
          const site.SiteHttpException('unauth', statusCode: 401),
        ),
        isFalse,
      );
      expect(
        isRetryableFolderAnalysisError(
          const site.SiteHttpException('forbidden', statusCode: 403),
        ),
        isFalse,
      );
      expect(
        isRetryableFolderAnalysisError(
          const site.SiteHttpException('not found', statusCode: 404),
        ),
        isFalse,
      );
      expect(
        isRetryableFolderAnalysisError(
          const site.SiteChallengeException('challenge'),
        ),
        isFalse,
      );
      expect(
        isRetryableFolderAnalysisError(
          site.SiteCrossOriginException(
            'cross',
            targetUri: Uri.parse('https://other.invalid'),
          ),
        ),
        isFalse,
      );
      expect(
        isRetryableFolderAnalysisError(
          const site.SiteParseException('parse fail'),
        ),
        isFalse,
      );
      expect(
        isRetryableFolderAnalysisError(const FormatException('bad format')),
        isFalse,
      );
      expect(
        isRetryableFolderAnalysisError(_FakeDatabaseException('disk full')),
        isFalse,
      );
      expect(
        isRetryableFolderAnalysisError(
          const RecommendFolderNotLoggedInException(),
        ),
        isFalse,
      );
      expect(
        isRetryableFolderAnalysisError(
          const RecommendFolderSessionChangedException(),
        ),
        isFalse,
      );
      expect(
        isRetryableFolderAnalysisError(
          const account.AccountSessionChangedException(),
        ),
        isFalse,
      );
      expect(
        isRetryableFolderAnalysisError(const account.AccountStorageException()),
        isFalse,
      );
      expect(
        isRetryableFolderAnalysisError(
          const account.AccountRequestCancelledException(),
        ),
        isFalse,
      );
      expect(
        isRetryableFolderAnalysisError(
          account.AccountException.network(
            'challenge',
            stage: account.AccountFailureStage.challengeOrBlocked,
          ),
        ),
        isFalse,
      );
      expect(
        isRetryableFolderAnalysisError(StateError('style changed')),
        isFalse,
      );
    });

    test('computes exponential backoff honoring capped Retry-After', () {
      expect(
        computeFolderAnalysisRetryDelay(attempt: 1),
        const Duration(milliseconds: 500),
      );
      expect(
        computeFolderAnalysisRetryDelay(attempt: 2),
        const Duration(milliseconds: 1000),
      );
      expect(
        computeFolderAnalysisRetryDelay(
          attempt: 1,
          retryAfter: const Duration(seconds: 3),
        ),
        const Duration(seconds: 3),
      );
      expect(
        computeFolderAnalysisRetryDelay(
          attempt: 1,
          retryAfter: const Duration(seconds: 120),
        ),
        folderAnalysisMaxRetryDelay,
      );
      expect(
        computeFolderAnalysisRetryDelay(
          attempt: 2,
          retryAfter: const Duration(milliseconds: 200),
        ),
        const Duration(milliseconds: 1000),
      );
    });

    test('classifies AccountException 429/5xx/auth/storage accurately', () {
      expect(
        classifyFolderAnalysisFailure(
          account.AccountException.network(
            'Rate limited HTTP 429',
            statusCode: 429,
          ),
          stage: FolderAnalysisStage.scanningPages,
        ).kind,
        FolderAnalysisFailureKind.network,
      );
      expect(
        classifyFolderAnalysisFailure(
          account.AccountException.network(
            'Server error HTTP 502',
            statusCode: 502,
          ),
          stage: FolderAnalysisStage.scanningPages,
        ).kind,
        FolderAnalysisFailureKind.network,
      );
      expect(
        classifyFolderAnalysisFailure(
          account.AccountException.noLogin('NO_LOGIN: HTTP 401'),
        ).kind,
        FolderAnalysisFailureKind.loginExpired,
      );
      expect(
        classifyFolderAnalysisFailure(
          const account.AccountSessionChangedException(),
        ).kind,
        FolderAnalysisFailureKind.loginExpired,
      );
      expect(
        classifyFolderAnalysisFailure(
          const account.AccountStorageException(),
        ).kind,
        FolderAnalysisFailureKind.unrecoverable,
      );
      expect(
        classifyFolderAnalysisFailure(
          const account.AccountRequestCancelledException(),
        ).kind,
        FolderAnalysisFailureKind.cancelled,
      );
    });

    test(
      'retries transient errors up to cap and respects Retry-After',
      () async {
        var attempts = 0;
        final recordedDelays = <Duration>[];

        final value = await runWithFolderAnalysisRetry<String>(
          () async {
            attempts++;
            if (attempts == 1) {
              throw const site.SiteHttpException(
                'service unavailable',
                statusCode: 503,
                retryAfter: Duration(seconds: 2),
              );
            }
            if (attempts == 2) {
              throw const SocketException('transient reset');
            }
            return 'ok';
          },
          isCancelled: () => false,
          sleep: (delay, _) async => recordedDelays.add(delay),
        );

        expect(value, 'ok');
        expect(attempts, 3);
        expect(recordedDelays, <Duration>[
          const Duration(seconds: 2),
          const Duration(milliseconds: 1000),
        ]);

        // Exhausts cap cleanly and rethrows last transient error.
        var failAttempts = 0;
        await expectLater(
          runWithFolderAnalysisRetry<void>(
            () async {
              failAttempts++;
              throw const SocketException('still offline');
            },
            isCancelled: () => false,
            sleep: (_, _) async {},
          ),
          throwsA(isA<SocketException>()),
        );
        expect(failAttempts, folderAnalysisMaxRequestAttempts);

        // Does not retry non-retryable errors.
        var nonRetryAttempts = 0;
        await expectLater(
          runWithFolderAnalysisRetry<void>(
            () async {
              nonRetryAttempts++;
              throw const site.SiteHttpException('forbidden', statusCode: 403);
            },
            isCancelled: () => false,
            sleep: (_, _) async {},
          ),
          throwsA(isA<site.SiteHttpException>()),
        );
        expect(nonRetryAttempts, 1);
      },
    );

    test('cancels immediately during backoff without extra attempt', () async {
      var attempts = 0;
      var cancelled = false;
      var onCancelledCalled = false;

      await expectLater(
        runWithFolderAnalysisRetry<void>(
          () async {
            attempts++;
            throw const site.SiteHttpException('temp', statusCode: 503);
          },
          isCancelled: () => cancelled,
          onCancelled: () {
            onCancelledCalled = true;
            throw const RecommendFolderSessionChangedException();
          },
          sleep: (delay, isCancelled) async {
            cancelled = true;
            expect(isCancelled(), isTrue);
          },
        ),
        throwsA(isA<RecommendFolderSessionChangedException>()),
      );

      expect(attempts, 1);
      expect(onCancelledCalled, isTrue);
    });
  });

  group('obfuscation-safe strong-type error classification', () {
    test(
      'matches typed exceptions even when runtimeType is renamed/subclassed',
      () {
        expect(
          classifyFolderAnalysisFailure(const _ObfNotLoggedIn()).kind,
          FolderAnalysisFailureKind.loginExpired,
        );
        expect(
          classifyFolderAnalysisFailure(const _ObfSessionChanged()).kind,
          FolderAnalysisFailureKind.loginExpired,
        );
        expect(
          classifyFolderAnalysisFailure(const _ObfTagCancelled()).kind,
          FolderAnalysisFailureKind.cancelled,
        );
        expect(
          classifyFolderAnalysisFailure(
            const _ObfStorage(),
            stage: FolderAnalysisStage.fetchingTags,
          ).kind,
          FolderAnalysisFailureKind.unrecoverable,
        );
        expect(
          classifyFolderAnalysisFailure(_ObfClient('reset by peer')).kind,
          FolderAnalysisFailureKind.network,
        );

        expect(isRetryableFolderAnalysisError(const _ObfNotLoggedIn()), isFalse);
        expect(
          isRetryableFolderAnalysisError(const _ObfSessionChanged()),
          isFalse,
        );
        expect(
          isRetryableFolderAnalysisError(const _ObfTagCancelled()),
          isFalse,
        );
        expect(isRetryableFolderAnalysisError(const _ObfStorage()), isFalse);
        expect(
          isRetryableFolderAnalysisError(_ObfClient('reset by peer')),
          isTrue,
        );
      },
    );

    test(
      'still maps generic socket semantics without depending on class name',
      () {
        expect(
          classifyFolderAnalysisFailure(
            const _SpoofedSocketText('low-level socket reset'),
          ).kind,
          FolderAnalysisFailureKind.network,
        );
        expect(
          sanitizeWideSiteError(
            TimeoutException('timed out'),
            retryAfterCap: const Duration(seconds: 30),
            challengeMessage: 'challenge',
            crossOriginMessage: 'cross',
            parseMessage: 'parse',
            timeoutMessage: 'timeout',
            fallbackMessage: 'fallback',
          ),
          'timeout',
        );
      },
    );
  });
}
