import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/recommend/discovery_screen.dart';
import 'package:wnacg/lab/recommend/discovery_state_store.dart';
import 'package:wnacg/lab/recommend/recommend_controller.dart';
import 'package:wnacg/lab/recommend/recommend_models.dart';
import 'package:wnacg/lab/recommend/recommend_repository.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';

class _MemoryKv implements RecommendKvStore {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String> read(String key) async => values[key] ?? '';

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }
}

class _DummyLocalSource implements RecommendLocalDataSource {
  @override
  Future<RecommendLocalDataset> loadTaggedLocalData({
    int historyLimit = defaultRecommendHistoryLimit,
  }) async {
    return RecommendLocalDataset(
      taggedWorks: const <RecommendLocalWork>[],
      untaggedLocalCount: 0,
      taggedHistoryCount: 0,
      untaggedHistoryCount: 0,
    );
  }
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
  Future<FetchComicResult> fetchFolderPage(int folderId, int page) {
    throw UnsupportedError('offline');
  }
}

ComicSimple _comic(int id, String title) =>
    ComicSimple(id: id, cover: '', title: title, favouriteId: 0);

Future<TagRecommendController> _createController() async {
  final fixedTime = DateTime(2026, 12, 20, 12);
  final controller = TagRecommendController(
    store: RecommendStore(
      kv: _MemoryKv(),
      nowMs: () => fixedTime.millisecondsSinceEpoch,
    ),
    localDataSource: _DummyLocalSource(),
    folderSource: _DummyFolderSource(),
    now: () => fixedTime,
  );
  await controller.setEnabled(true);
  await controller.applyImportedTags(
    orderedTags: const <String>['alpha'],
    excludedTags: const <String>[],
  );
  await controller.loadView();
  return controller;
}

void main() {
  testWidgets('loads persisted dismissed/seen state, persists dismiss + undo, and records seen on open', (
    tester,
  ) async {
    final kv = _MemoryKv();
    final seededStore = DiscoveryStateStore(kv: kv);
    await seededStore.dismiss(const <int>[101]);
    await seededStore.recordSeen(const <int>[102]);

    final controller = await _createController();
    final screenStore = DiscoveryStateStore(kv: kv);
    final openedIds = <int>[];

    await tester.pumpWidget(
      MaterialApp(
        home: RecommendDiscoveryScreen(
          controller: controller,
          stateStoreForTest: screenStore,
          currentSiteOriginForTest: () => 'https://example.invalid',
          onOpenComicForTest: (_, comic) => openedIds.add(comic.id),
          tagPageLoaderForTest: (tag, page) async => FetchComicResult(
            comics: <ComicSimple>[
              _comic(101, 'Dismissed Work'),
              _comic(102, 'Prior Seen Work'),
              _comic(103, 'Fresh Work'),
            ],
            currentPage: page,
            maxPage: 1,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Switch to 综合发现 where priorSeenIds soft-deprioritization runs.
    await tester.tap(find.byKey(discoveryModeWideChipKey));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(wideDiscoverySearchButtonKey));
    await tester.pumpAndSettle();

    // 101 was persisted as dismissed and must stay hidden.
    expect(find.byKey(discoveryItemKey(101)), findsNothing);
    // 102 (prior seen) and 103 (fresh unseen) are both visible, with 103 first.
    expect(find.byKey(discoveryItemKey(102)), findsOneWidget);
    expect(find.byKey(discoveryItemKey(103)), findsOneWidget);
    final y103 = tester.getTopLeft(find.byKey(discoveryItemKey(103))).dy;
    final y102 = tester.getTopLeft(find.byKey(discoveryItemKey(102))).dy;
    expect(y103, lessThan(y102));

    // Dismiss 103 and verify it disappears and is persisted across reloads.
    await tester.tap(find.byKey(discoveryDismissKey(103)));
    await tester.pumpAndSettle();
    expect(find.byKey(discoveryItemKey(103)), findsNothing);
    final afterDismiss = await DiscoveryStateStore(kv: kv).load();
    expect(afterDismiss.dismissedIds, contains(103));
    expect(afterDismiss.seenIds, containsAll(const <int>[102, 103]));

    // Undo dismiss via SnackBar.
    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    final afterUndo = await DiscoveryStateStore(kv: kv).load();
    expect(afterUndo.dismissedIds, isNot(contains(103)));

    // Opening 102 records it as seen and calls opener.
    await tester.tap(find.byKey(discoveryItemKey(102)));
    await tester.pumpAndSettle();
    expect(openedIds, const <int>[102]);
  });

  testWidgets('renders sanitized Retry-After stop notice on HTTP 429 during quality scan', (
    tester,
  ) async {
    final controller = await _createController();
    final kv = _MemoryKv();

    await tester.pumpWidget(
      MaterialApp(
        home: RecommendDiscoveryScreen(
          controller: controller,
          stateStoreForTest: DiscoveryStateStore(kv: kv),
          currentSiteOriginForTest: () => 'https://example.invalid',
          tagPageLoaderForTest: (tag, page) async => throw const site.SiteHttpException(
            'Too Many Requests',
            statusCode: 429,
            retryAfter: Duration(seconds: 60),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(discoveryModeWideChipKey));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(wideDiscoveryQualityScanButtonKey));
    await tester.pumpAndSettle();

    expect(find.byKey(wideDiscoveryNoticeBannerKey), findsOneWidget);
    expect(find.textContaining('HTTP 429'), findsOneWidget);
    expect(find.textContaining('8 秒'), findsOneWidget);
    expect(find.textContaining('60'), findsNothing);
  });
}
