import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/recommend/comic_tag_cache.dart';
import 'package:wnacg/lab/recommend/discover_exclusion_bridge.dart';
import 'package:wnacg/lab/recommend/discovery_mixer.dart';
import 'package:wnacg/lab/recommend/discovery_screen.dart';
import 'package:wnacg/lab/recommend/discovery_session_controller.dart';
import 'package:wnacg/lab/recommend/discovery_state_store.dart';
import 'package:wnacg/lab/recommend/recommend_controller.dart';
import 'package:wnacg/lab/recommend/recommend_models.dart';
import 'package:wnacg/lab/recommend/recommend_repository.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';
import 'package:wnacg/lab/recommend/tag_engine.dart';
import 'package:wnacg/lab/recommend/wide_detail_enrichment.dart';

class _MemoryKv implements RecommendKvStore {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String> read(String key) async => values[key] ?? '';

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }
}

class _LocalSource implements RecommendLocalDataSource {
  @override
  Future<RecommendLocalDataset> loadTaggedLocalData({
    int historyLimit = defaultRecommendHistoryLimit,
  }) async => RecommendLocalDataset(
    taggedWorks: const <RecommendLocalWork>[],
    untaggedLocalCount: 0,
    taggedHistoryCount: 0,
    untaggedHistoryCount: 0,
  );
}

class _DummyFolderSource implements OfficialFolderSource {
  @override
  bool get isLoggedIn => false;

  @override
  String get sessionScopeKey => 'offline|none|';

  @override
  Future<List<FavoritesPartitionDto>> listFolders() async =>
      const <FavoritesPartitionDto>[];

  @override
  Future<FetchComicResult> fetchFolderPage(int folderId, int page) async =>
      FetchComicResult(
        comics: const <ComicSimple>[],
        currentPage: page,
        maxPage: page,
      );
}

ComicSimple _comic(int id, {String? title}) =>
    ComicSimple(id: id, cover: '', title: title ?? '测试漫画 #$id', favouriteId: 0);

DiscoverExclusionBridge _disabledExclusionBridge() => DiscoverExclusionBridge(
  discoverEnabledReader: () => false,
  ensureDiscoverEnabledLoaded: () async {},
);

Future<TagRecommendController> _buildController({
  List<String> tags = const <String>['纯爱', '校园'],
}) async {
  final fixedTime = DateTime(2026, 12, 24, 12);
  final controller = TagRecommendController(
    store: RecommendStore(
      kv: _MemoryKv(),
      nowMs: () => fixedTime.millisecondsSinceEpoch,
    ),
    localDataSource: _LocalSource(),
    folderSource: _DummyFolderSource(),
    engine: const TagRecommendationEngine(
      config: TagEngineConfig(maxOrderedTags: 20),
    ),
    now: () => fixedTime,
  );
  await controller.setEnabled(true);
  await controller.applyImportedTags(
    orderedTags: tags,
    excludedTags: const <String>[],
  );
  await controller.loadView();
  return controller;
}

void _useMobileSurface(WidgetTester tester) {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

void main() {
  group('Wide discovery UX polish', () {
    test('DetailEnrichProgress copy uses plain Chinese without jargon', () {
      const forbidden = <String>['HTTP 429', '命中缓存', '确认无标签', '限流退避'];

      const waiting = DetailEnrichProgress(
        budget: 18,
        cacheHits: 0,
        fetchAttempted: 5,
        fetchedCount: 5,
        emptyTagCount: 0,
        excludedCount: 0,
        failedCount: 0,
        rateLimited: true,
        cancelled: false,
        retryCountdownSeconds: 12,
        phase: DetailEnrichPhase.waitingRateLimit,
        stopReason: DetailEnrichStopReason.completed,
        picks: <DiscoveryPick>[],
        enrichedIds: <int>{},
        excludedIds: <int>{},
        resolvedTagsById: <int, List<String>>{},
      );
      expect(waiting.stageLabel, equals('站点请求较忙，12 秒后自动继续'));

      const completed = DetailEnrichProgress(
        budget: 18,
        cacheHits: 6,
        fetchAttempted: 14,
        fetchedCount: 12,
        emptyTagCount: 2,
        excludedCount: 0,
        failedCount: 0,
        rateLimited: false,
        cancelled: false,
        phase: DetailEnrichPhase.finished,
        stopReason: DetailEnrichStopReason.completed,
        picks: <DiscoveryPick>[],
        enrichedIds: <int>{},
        excludedIds: <int>{},
        resolvedTagsById: <int, List<String>>{},
      );
      expect(completed.formatStatusSummary(), equals('已完成精准整理，更新了 18 本作品标签'));

      for (final phase in DetailEnrichPhase.values) {
        for (final reason in DetailEnrichStopReason.values) {
          final progress = DetailEnrichProgress(
            budget: 10,
            cacheHits: 2,
            fetchAttempted: 5,
            fetchedCount: 3,
            emptyTagCount: 1,
            excludedCount: 0,
            failedCount: 1,
            rateLimited: reason == DetailEnrichStopReason.rateLimited,
            cancelled: reason == DetailEnrichStopReason.cancelled,
            retryCountdownSeconds: 8,
            phase: phase,
            stopReason: reason,
            picks: const <DiscoveryPick>[],
            enrichedIds: const <int>{},
            excludedIds: const <int>{},
            resolvedTagsById: const <int, List<String>>{},
          );
          final label = progress.stageLabel;
          final summary = progress.formatStatusSummary();
          for (final term in forbidden) {
            expect(label, isNot(contains(term)));
            expect(summary, isNot(contains(term)));
          }
        }
      }
    });

    testWidgets(
      'AppBar reset button opens confirmation dialog; cancel keeps work and confirm clears',
      (tester) async {
        _useMobileSurface(tester);
        final controller = await _buildController();
        final sessionController = RecommendDiscoverySessionController();
        final gate = Completer<void>();

        await tester.pumpWidget(
          MaterialApp(
            home: RecommendDiscoveryScreen(
              controller: controller,
              sessionControllerForTest: sessionController,
              accountScopeForTest: () => 'confirm-reset',
              currentSiteOriginForTest: () => 'https://example.invalid',
              stateStoreForTest: DiscoveryStateStore(kv: _MemoryKv()),
              tagCacheForTest: ComicTagCache(kv: _MemoryKv()),
              autoFirstStageEnrichForTest: false,
              detailEnrichDelayForTest: Duration.zero,
              discoverExclusionBridgeForTest: _disabledExclusionBridge(),
              tagPageLoaderForTest: (tag, page) async => FetchComicResult(
                comics: <ComicSimple>[_comic(101), _comic(102)],
                currentPage: page,
                maxPage: 2,
              ),
              comicTagLoaderForTest: (id) async {
                await gate.future;
                return const <String>['纯爱'];
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(discoveryModeWideChipKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(wideDiscoverySearchButtonKey));
        await tester.pumpAndSettle();

        expect(find.byKey(discoveryItemKey(101)), findsOneWidget);

        // Start enrichment so active work is also reported in the dialog.
        await tester.tap(find.byKey(wideDiscoveryMoreActionsButtonKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(wideDiscoveryEnrichAllButtonKey));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.byKey(wideDiscoveryEnrichProgressKey), findsOneWidget);

        // Tap AppBar reset button: dialog opens, nothing cleared yet.
        await tester.tap(find.byKey(discoveryClearAndResetButtonKey));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.byKey(discoveryClearResetDialogKey), findsOneWidget);
        expect(find.textContaining('精准整理'), findsWidgets);
        expect(find.textContaining('2 本结果'), findsOneWidget);

        // Cancel keeps active enrichment and results intact.
        await tester.tap(find.byKey(discoveryClearResetCancelButtonKey));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.byKey(discoveryClearResetDialogKey), findsNothing);
        expect(find.byKey(discoveryItemKey(101)), findsOneWidget);
        expect(find.byKey(wideDiscoveryEnrichProgressKey), findsOneWidget);

        // Confirm clears session and stops enrichment.
        await tester.tap(find.byKey(discoveryClearAndResetButtonKey));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        await tester.tap(find.byKey(discoveryClearResetConfirmButtonKey));
        gate.complete();
        await tester.pumpAndSettle();

        expect(find.byKey(discoveryItemKey(101)), findsNothing);
        expect(find.byKey(wideDiscoveryEnrichProgressKey), findsNothing);
        expect(find.byKey(wideDiscoverySearchButtonKey), findsOneWidget);
      },
    );

    testWidgets(
      'control card uses primary + overflow menu, single status strip, and 48dp header targets',
      (tester) async {
        _useMobileSurface(tester);
        final controller = await _buildController();

        await tester.pumpWidget(
          MaterialApp(
            home: RecommendDiscoveryScreen(
              controller: controller,
              currentSiteOriginForTest: () => 'https://example.invalid',
              stateStoreForTest: DiscoveryStateStore(kv: _MemoryKv()),
              tagCacheForTest: ComicTagCache(kv: _MemoryKv()),
              autoFirstStageEnrichForTest: true,
              detailEnrichDelayForTest: Duration.zero,
              discoverExclusionBridgeForTest: _disabledExclusionBridge(),
              tagPageLoaderForTest: (tag, page) async => FetchComicResult(
                comics: <ComicSimple>[
                  _comic(page * 100 + 1, title: '放学后的晴空日记'),
                  _comic(page * 100 + 2, title: '微风吹过的教室'),
                ],
                currentPage: page,
                maxPage: 2,
              ),
              comicTagLoaderForTest: (id) async => const <String>['纯爱', '校园'],
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(discoveryModeWideChipKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(wideDiscoverySearchButtonKey));
        await tester.pumpAndSettle();

        // Primary button is 下一批 + 更多操作 overflow menu; advanced actions are hidden in menu.
        expect(find.byKey(wideDiscoveryNextButtonKey), findsOneWidget);
        expect(find.byKey(wideDiscoveryMoreActionsButtonKey), findsOneWidget);
        expect(find.byKey(wideDiscoveryQualityScanButtonKey), findsNothing);
        expect(find.byKey(wideDiscoveryEnrichButtonKey), findsNothing);
        expect(find.byKey(wideDiscoveryEnrichAllButtonKey), findsNothing);

        // Single status strip shows completion summary without internal telemetry.
        expect(find.byKey(wideDiscoveryStatusStripKey), findsOneWidget);
        expect(find.byKey(wideDiscoveryEnrichStatusKey), findsOneWidget);
        expect(find.textContaining('已完成精准整理'), findsOneWidget);
        expect(find.textContaining('命中缓存'), findsNothing);
        expect(find.textContaining('HTTP 429'), findsNothing);

        // Both save and share header buttons use 48dp minimum height and padded tap target.
        final saveBtnFinder = find.byKey(wideDiscoverySaveToListButtonKey);
        final shareBtnFinder = find.byKey(wideDiscoveryShareCopyButtonKey);
        expect(saveBtnFinder, findsOneWidget);
        expect(shareBtnFinder, findsOneWidget);
        expect(tester.getSize(saveBtnFinder).height, greaterThanOrEqualTo(48));
        expect(tester.getSize(shareBtnFinder).height, greaterThanOrEqualTo(48));
        final saveBtn = tester.widget<TextButton>(saveBtnFinder);
        final shareBtn = tester.widget<TextButton>(shareBtnFinder);
        expect(saveBtn.style?.tapTargetSize, MaterialTapTargetSize.padded);
        expect(shareBtn.style?.tapTargetSize, MaterialTapTargetSize.padded);

        // Trigger stale preferences while completion summary exists: only 1 status strip renders,
        // and higher-priority stale banner replaces completion summary instead of stacking.
        await controller.applyImportedTags(
          orderedTags: const <String>['校园', '纯爱', '治愈'],
          excludedTags: const <String>[],
        );
        await tester.pumpAndSettle();
        expect(find.byKey(wideDiscoveryStatusStripKey), findsOneWidget);
        expect(find.byKey(wideDiscoveryStaleBannerKey), findsOneWidget);
        expect(find.byKey(wideDiscoveryEnrichStatusKey), findsNothing);

        // Open overflow menu and verify all three advanced actions appear.
        await tester.tap(find.byKey(wideDiscoveryMoreActionsButtonKey));
        await tester.pumpAndSettle();
        expect(find.byKey(wideDiscoveryQualityScanButtonKey), findsOneWidget);
        expect(find.byKey(wideDiscoveryEnrichButtonKey), findsOneWidget);
        expect(find.byKey(wideDiscoveryEnrichAllButtonKey), findsOneWidget);
        // Close menu.
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();

        // Exhaust remaining pages: primary button becomes 精准重排.
        await tester.tap(find.byKey(wideDiscoveryNextButtonKey));
        await tester.pumpAndSettle();
        expect(find.byKey(wideDiscoveryNextButtonKey), findsNothing);
        expect(find.byKey(wideDiscoveryEnrichButtonKey), findsOneWidget);
        expect(find.byKey(wideDiscoveryMoreActionsButtonKey), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'control card renders cleanly without overflow across light and dark themes',
      (tester) async {
        _useMobileSurface(tester);
        for (final brightness in <Brightness>[
          Brightness.light,
          Brightness.dark,
        ]) {
          final controller = await _buildController();
          await tester.pumpWidget(
            MaterialApp(
              theme: ThemeData(
                useMaterial3: false,
                brightness: brightness,
                colorScheme: ColorScheme.fromSeed(
                  seedColor: const Color(0xFF777777),
                  brightness: brightness,
                ),
              ),
              home: RecommendDiscoveryScreen(
                controller: controller,
                currentSiteOriginForTest: () => 'https://example.invalid',
                stateStoreForTest: DiscoveryStateStore(kv: _MemoryKv()),
                tagCacheForTest: ComicTagCache(kv: _MemoryKv()),
                autoFirstStageEnrichForTest: false,
                discoverExclusionBridgeForTest: _disabledExclusionBridge(),
                tagPageLoaderForTest: (tag, page) async {
                  if (tag == '校园') {
                    throw StateError('transient failure');
                  }
                  return FetchComicResult(
                    comics: <ComicSimple>[_comic(501)],
                    currentPage: page,
                    maxPage: 2,
                  );
                },
              ),
            ),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(discoveryModeWideChipKey));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(wideDiscoverySearchButtonKey));
          await tester.pumpAndSettle();

          // Failure triggers conditional secondary 重试 button alongside 下一批 and 更多操作.
          expect(find.byKey(wideDiscoveryNextButtonKey), findsOneWidget);
          expect(find.byKey(wideDiscoveryRetryButtonKey), findsOneWidget);
          expect(find.byKey(wideDiscoveryMoreActionsButtonKey), findsOneWidget);
          expect(find.byKey(wideDiscoveryFailureBannerKey), findsOneWidget);
          expect(find.byKey(wideDiscoveryStatusStripKey), findsOneWidget);
          expect(tester.takeException(), isNull);
        }
      },
    );
  });
}
