import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/downloads.dart' show downloadStatusSuccess;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/configs/login_state.dart' as login_config;
import 'package:wnacg/lab/recommend/discovery_screen.dart';
import 'package:wnacg/lab/recommend/discovery_session.dart';
import 'package:wnacg/lab/recommend/discovery_state_store.dart';
import 'package:wnacg/lab/recommend/recommend_controller.dart';
import 'package:wnacg/lab/recommend/recommend_models.dart';
import 'package:wnacg/lab/recommend/recommend_repository.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';
import 'package:wnacg/lab/recommend/tag_engine.dart';
import 'package:wnacg/lab/share/reading_list_store.dart';
import 'package:wnacg/lab/shelf/shelf_models.dart';

class _RejectHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw const SocketException('Direct network calls disabled in test');
  }
}

class _MemoryRecommendKv implements RecommendKvStore {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String> read(String key) async => values[key] ?? '';

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }
}

class _DelayedRecommendKv implements RecommendKvStore {
  final Completer<String> readCompleter;
  int readCalls = 0;

  _DelayedRecommendKv(this.readCompleter);

  @override
  Future<String> read(String key) {
    readCalls++;
    return readCompleter.future;
  }

  @override
  Future<void> write(String key, String value) async {}
}

class _SpyLocalDataSource implements RecommendLocalDataSource {
  final RecommendLocalDataset dataset;
  int loadCalls = 0;

  _SpyLocalDataSource(this.dataset);

  @override
  Future<RecommendLocalDataset> loadTaggedLocalData({
    int historyLimit = defaultRecommendHistoryLimit,
  }) async {
    loadCalls++;
    return dataset;
  }
}

class _MutableLocalDataSource implements RecommendLocalDataSource {
  RecommendLocalDataset dataset;
  int loadCalls = 0;

  _MutableLocalDataSource(this.dataset);

  @override
  Future<RecommendLocalDataset> loadTaggedLocalData({
    int historyLimit = defaultRecommendHistoryLimit,
  }) async {
    loadCalls++;
    return dataset;
  }
}

class _DummyOfficialFolderSource implements OfficialFolderSource {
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

ShelfItem _makeShelfItem({
  required int id,
  required String title,
  List<String> tags = const <String>[],
}) {
  final history = ShelfHistoryRecord(
    comicId: id,
    title: title,
    cover: '',
    lastPage: 10,
    viewedAt: DateTime(2026, 12, 15, 12).millisecondsSinceEpoch,
  );
  final marker = ShelfMarker(tags: tags, updatedAt: 1000);
  final cls = classifyShelfSignals(history: history, download: null);
  return ShelfItem(
    comicId: id,
    title: title,
    coverUrl: '',
    localCoverPath: '',
    hasLocalCover: false,
    history: history,
    download: null,
    marker: marker,
    readingState: cls.readingState,
    downloadState: cls.downloadState,
    classificationBasis: cls.basis,
  );
}

RecommendLocalWork _makeLocalWork({
  required int id,
  required String title,
  required List<String> tags,
}) {
  final item = _makeShelfItem(id: id, title: title, tags: tags);
  return RecommendLocalWork(workId: id, shelfItem: item, tags: tags);
}

ShelfItem _makeDownloadedShelfItem({
  required int id,
  required String title,
  required List<String> downloadTags,
}) {
  final download = ShelfDownloadRecord(
    id: id,
    host: host_config.defaultSiteHost,
    cover: '',
    title: title,
    status: downloadStatusSuccess,
    coverDownload: false,
    fetchedInfo: true,
    fetchPage: true,
    pageCount: 20,
    pageDown: 20,
    deleting: false,
    coverPath: '',
    tags: downloadTags,
  );
  const marker = ShelfMarker(tags: <String>[], updatedAt: 1000);
  final cls = classifyShelfSignals(history: null, download: download);
  return ShelfItem(
    comicId: id,
    title: title,
    coverUrl: '',
    localCoverPath: '',
    hasLocalCover: false,
    history: null,
    download: download,
    marker: marker,
    readingState: cls.readingState,
    downloadState: cls.downloadState,
    classificationBasis: cls.basis,
  );
}

ReadingListStore _emptyReadingListStore() {
  final kv = <String, String>{};
  return ReadingListStore(
    read: (key) async => kv[key],
    write: (key, value) async {
      kv[key] = value;
    },
  );
}

ComicSimple _comic(int id, String title) {
  return ComicSimple(id: id, cover: '', title: title, favouriteId: 0);
}

Future<TagRecommendController> _buildController({
  List<RecommendLocalWork> localWorks = const <RecommendLocalWork>[],
  List<String> importedOrdered = const <String>[],
  List<String> importedExcluded = const <String>[],
  Map<int, ({TagFeedbackVote vote, List<String> tags})> feedback =
      const <int, ({TagFeedbackVote vote, List<String> tags})>{},
  RecommendLocalDataSource? localSource,
  Future<TagCanonicalizer> Function()? tagCanonicalizerLoader,
  bool enabled = true,
}) async {
  final fixedTime = DateTime(2026, 12, 16, 12);
  final store = RecommendStore(
    kv: _MemoryRecommendKv(),
    nowMs: () => fixedTime.millisecondsSinceEpoch,
  );
  final dataSource =
      localSource ??
      _SpyLocalDataSource(
        RecommendLocalDataset(
          taggedWorks: localWorks,
          untaggedLocalCount: 0,
          taggedHistoryCount: localWorks.length,
          untaggedHistoryCount: 0,
        ),
      );
  final controller = TagRecommendController(
    store: store,
    localDataSource: dataSource,
    folderSource: _DummyOfficialFolderSource(),
    tagCanonicalizerLoader: tagCanonicalizerLoader,
    now: () => fixedTime,
  );
  if (enabled) {
    await controller.setEnabled(true);
    if (importedOrdered.isNotEmpty || importedExcluded.isNotEmpty) {
      await controller.applyImportedTags(
        orderedTags: importedOrdered,
        excludedTags: importedExcluded,
      );
    }
    for (final entry in feedback.entries) {
      await controller.setFeedback(
        workId: entry.key,
        vote: entry.value.vote,
        tags: entry.value.tags,
      );
    }
  }
  return controller;
}

Widget _wrapScreen(Widget screen) {
  return MaterialApp(home: screen);
}

Future<void> _scrollAndTapDiscoveryControl(
  WidgetTester tester,
  Key key, {
  double scrollDelta = 200,
}) async {
  final target = find.byKey(key);
  final listScrollable = find.descendant(
    of: find.byKey(discoveryListKey),
    matching: find.byType(Scrollable),
  );
  if (target.evaluate().isEmpty) {
    // Lazy footer (or header) not built yet: scroll in the direction given by
    // the caller's signed scrollDelta (positive scrolls down toward the end).
    await tester.scrollUntilVisible(
      target,
      scrollDelta,
      scrollable: listScrollable,
    );
    await tester.pumpAndSettle();
  } else {
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    if (target.hitTestable().evaluate().isEmpty) {
      // Built but still clipped: the retry toolbar lives above the picks and
      // the end footer below, so scroll toward the target's side.
      final viewport = tester.getRect(listScrollable.first);
      final targetCenter = tester.getCenter(target);
      final delta = targetCenter.dy < viewport.center.dy
          ? -scrollDelta.abs()
          : scrollDelta.abs();
      await tester.scrollUntilVisible(
        target,
        delta,
        scrollable: listScrollable,
      );
      await tester.pumpAndSettle();
    }
  }
  await tester.tap(target.hitTestable());
  await tester.pumpAndSettle();
}

void main() {
  HttpOverrides? previousOverrides;

  setUpAll(() {
    previousOverrides = HttpOverrides.current;
    HttpOverrides.global = _RejectHttpOverrides();
  });

  tearDownAll(() {
    HttpOverrides.global = previousOverrides;
  });

  setUp(() async {
    host_config.host = host_config.defaultSiteHost;
    // This suite specifically tests Manual discovery mode flows.
    final modeKv = _MemoryRecommendKv()
      ..values[labDiscoveryWideModePropertyKey] = 'manual';
    configureDiscoveryModePreferenceForTest(kv: modeKv);
    await discoveryModePreferenceStore.load();
  });

  tearDown(resetDiscoveryModePreferenceForTest);

  testWidgets('disabled preference blocks local reads and tag requests', (
    tester,
  ) async {
    final spyLocal = _SpyLocalDataSource(RecommendLocalDataset.empty);
    final controller = await _buildController(
      localSource: spyLocal,
      enabled: false,
    );
    var loaderCalls = 0;

    await tester.pumpWidget(
      _wrapScreen(
        RecommendDiscoveryScreen(
          controller: controller,
          tagPageLoaderForTest: (tag, page) async {
            loaderCalls++;
            return FetchComicResult(
              comics: const <ComicSimple>[],
              currentPage: page,
              maxPage: page,
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(discoveryDisabledCardKey), findsOneWidget);
    expect(find.byKey(discoverySearchButtonKey), findsNothing);
    expect(spyLocal.loadCalls, 0);
    expect(loaderCalls, 0);
  });

  testWidgets(
    'opt-in open and chip edits make zero requests, show disclosure and cap 3 tags',
    (tester) async {
      final controller = await _buildController(
        importedOrdered: const <String>['Alpha', 'Beta', 'Gamma', 'Delta'],
        importedExcluded: const <String>['Forbidden'],
      );
      var loaderCalls = 0;

      await tester.pumpWidget(
        _wrapScreen(
          RecommendDiscoveryScreen(
            controller: controller,
            tagPageLoaderForTest: (tag, page) async {
              loaderCalls++;
              return FetchComicResult(
                comics: const <ComicSimple>[],
                currentPage: page,
                maxPage: page,
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(loaderCalls, 0);
      expect(find.byKey(discoveryScreenControlCardKey), findsOneWidget);
      expect(find.byKey(discoveryTagChipKey('Forbidden')), findsNothing);

      final disclosure = tester.widget<Text>(
        find.byKey(discoveryDisclosureTextKey),
      );
      expect(disclosure.data, contains('ACGBUZZ'));
      expect(disclosure.data, contains('仅在你点击「按标签查找」时'));
      expect(disclosure.data, contains('将所选标签发送至当前站点'));
      expect(disclosure.data, '仅在你点击「按标签查找」时，将所选标签发送至当前站点（ACGBUZZ）。');

      // Up to 3 suggested tags pre-selected; 4th chip cannot exceed max 3.
      expect(find.textContaining('已选 3/3'), findsOneWidget);
      final fourthChip = tester.widget<FilterChip>(
        find.byKey(discoveryTagChipKey('Delta')),
      );
      expect(fourthChip.selected, isFalse);
      expect(fourthChip.onSelected, isNull);

      // Deselect one tag, then select the 4th tag — still zero network calls.
      await tester.tap(find.byKey(discoveryTagChipKey('Gamma')));
      await tester.pump();
      expect(find.textContaining('已选 2/3'), findsOneWidget);

      await tester.tap(find.byKey(discoveryTagChipKey('Delta')));
      await tester.pump();
      expect(find.textContaining('已选 3/3'), findsOneWidget);
      expect(loaderCalls, 0);
    },
  );

  testWidgets(
    'explicit search dedups, excludes local/negative IDs, and avoids invented tags',
    (tester) async {
      final controller = await _buildController(
        localWorks: <RecommendLocalWork>[
          _makeLocalWork(id: 10, title: 'Known Local', tags: const ['Alpha']),
        ],
        importedOrdered: const <String>['Alpha', 'Beta'],
        importedExcluded: const <String>['Forbidden'],
        feedback: const <int, ({TagFeedbackVote vote, List<String> tags})>{
          20: (vote: TagFeedbackVote.dislike, tags: <String>['Unwanted']),
        },
      );

      final calls = <(String, int)>[];
      ComicSimple? openedComic;

      await tester.pumpWidget(
        _wrapScreen(
          RecommendDiscoveryScreen(
            controller: controller,
            readingListStoreForTest: _emptyReadingListStore(),
            onOpenComicForTest: (_, comic) => openedComic = comic,
            tagPageLoaderForTest: (tag, page) async {
              calls.add((tag, page));
              if (tag == 'Alpha') {
                return FetchComicResult(
                  comics: <ComicSimple>[
                    _comic(10, 'Known Local Work'),
                    _comic(20, 'Known Disliked Work'),
                    _comic(101, 'SecretKeyword Shared Pick'),
                    _comic(102, 'Only Alpha Pick'),
                  ],
                  currentPage: 1,
                  maxPage: 1,
                );
              }
              return FetchComicResult(
                comics: <ComicSimple>[
                  _comic(101, 'SecretKeyword Shared Pick'),
                  _comic(103, 'Only Beta Pick'),
                ],
                currentPage: 1,
                maxPage: 1,
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(calls, isEmpty);
      await tester.tap(find.byKey(discoverySearchButtonKey));
      await tester.pumpAndSettle();

      expect(
        calls,
        unorderedEquals(const <(String, int)>[('Alpha', 1), ('Beta', 1)]),
      );
      expect(find.byKey(discoveryItemKey(10)), findsNothing);
      expect(find.byKey(discoveryItemKey(20)), findsNothing);
      expect(find.byKey(discoveryItemKey(101)), findsOneWidget);
      expect(find.byKey(discoveryItemKey(102)), findsOneWidget);
      expect(find.byKey(discoveryItemKey(103)), findsOneWidget);
      expect(find.text('点击查看详情'), findsNothing);

      final sharedReason = tester
          .widget<Text>(find.byKey(discoveryReasonKey(101)))
          .data!;
      expect(sharedReason, contains('Alpha'));
      expect(sharedReason, contains('Beta'));
      expect(sharedReason, isNot(contains('SecretKeyword')));
      expect(sharedReason, isNot(contains('Forbidden')));

      final alphaOnlyReason = tester
          .widget<Text>(find.byKey(discoveryReasonKey(102)))
          .data!;
      expect(alphaOnlyReason, contains('Alpha'));
      expect(alphaOnlyReason, isNot(contains('Beta')));

      await tester.tap(find.byKey(discoveryItemKey(101)));
      await tester.pump();
      expect(openedComic?.id, 101);
    },
  );

  testWidgets(
    'next batch is strictly on demand, deduplicates shown IDs, and shows end state',
    (tester) async {
      final controller = await _buildController(
        importedOrdered: const <String>['Alpha'],
      );
      final calls = <(String, int)>[];

      await tester.pumpWidget(
        _wrapScreen(
          RecommendDiscoveryScreen(
            controller: controller,
            readingListStoreForTest: _emptyReadingListStore(),
            tagPageLoaderForTest: (tag, page) async {
              calls.add((tag, page));
              if (page == 1) {
                return FetchComicResult(
                  comics: <ComicSimple>[
                    _comic(201, 'Batch One A'),
                    _comic(202, 'Batch One B'),
                  ],
                  currentPage: 1,
                  maxPage: 2,
                );
              }
              return FetchComicResult(
                comics: <ComicSimple>[
                  _comic(201, 'Duplicate From Batch One'),
                  _comic(203, 'Batch Two New'),
                ],
                currentPage: 2,
                maxPage: 2,
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(discoverySearchButtonKey));
      await tester.pumpAndSettle();

      expect(calls, const <(String, int)>[('Alpha', 1)]);
      expect(find.byKey(discoveryItemKey(201)), findsOneWidget);
      expect(find.byKey(discoveryItemKey(202)), findsOneWidget);
      expect(find.byKey(discoveryItemKey(203)), findsNothing);
      expect(find.byKey(discoveryLoadMoreButtonKey), findsOneWidget);

      await _scrollAndTapDiscoveryControl(
        tester,
        discoveryLoadMoreButtonKey,
      );

      expect(calls, const <(String, int)>[('Alpha', 1), ('Alpha', 2)]);
      expect(find.byKey(discoveryItemKey(201)), findsOneWidget);
      expect(find.byKey(discoveryItemKey(202)), findsOneWidget);
      expect(find.byKey(discoveryItemKey(203)), findsOneWidget);
      expect(find.byKey(discoveryLoadMoreButtonKey), findsNothing);

      final listScrollable = find.descendant(
        of: find.byKey(discoveryListKey),
        matching: find.byType(Scrollable),
      );
      await tester.scrollUntilVisible(
        find.textContaining('已加载全部可用页'),
        120,
        scrollable: listScrollable,
      );
      expect(find.byKey(discoveryLoadMoreButtonKey), findsNothing);
      expect(find.textContaining('已加载全部可用页'), findsOneWidget);
    },
  );

  testWidgets(
    'partial failure retries only failed tag and keeps previous results on failure',
    (tester) async {
      final controller = await _buildController(
        importedOrdered: const <String>['Alpha', 'Beta'],
      );
      final calls = <(String, int)>[];
      var failBetaPage1 = true;
      var failNextBatch = true;

      await tester.pumpWidget(
        _wrapScreen(
          RecommendDiscoveryScreen(
            controller: controller,
            tagPageLoaderForTest: (tag, page) async {
              calls.add((tag, page));
              if (tag == 'Alpha' && page == 1) {
                return FetchComicResult(
                  comics: <ComicSimple>[_comic(301, 'Alpha Page 1')],
                  currentPage: 1,
                  maxPage: 2,
                );
              }
              if (tag == 'Beta' && page == 1) {
                if (failBetaPage1) {
                  throw StateError('simulated tag error');
                }
                return FetchComicResult(
                  comics: <ComicSimple>[
                    _comic(301, 'Alpha Page 1 Duplicate'),
                    _comic(302, 'Beta Recovered'),
                  ],
                  currentPage: 1,
                  maxPage: 2,
                );
              }
              if (page == 2 && failNextBatch) {
                throw StateError('simulated page 2 error');
              }
              return FetchComicResult(
                comics: <ComicSimple>[_comic(303, 'Page 2 Recovered')],
                currentPage: 2,
                maxPage: 2,
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(discoverySearchButtonKey));
      await tester.pumpAndSettle();

      expect(find.byKey(discoveryItemKey(301)), findsOneWidget);
      expect(find.byKey(discoveryFailureBannerKey), findsOneWidget);
      expect(find.byKey(discoveryRetryTagKey('Beta')), findsOneWidget);
      expect(find.byKey(discoveryRetryTagKey('Alpha')), findsNothing);

      // Retry only Beta; Alpha must not be re-requested.
      calls.clear();
      failBetaPage1 = false;
      await tester.tap(find.byKey(discoveryRetryTagKey('Beta')));
      await tester.pumpAndSettle();

      expect(calls, const <(String, int)>[('Beta', 1)]);
      expect(find.byKey(discoveryFailureBannerKey), findsNothing);
      expect(find.byKey(discoveryItemKey(301)), findsOneWidget);
      expect(find.byKey(discoveryItemKey(302)), findsOneWidget);

      // Next batch fails completely: previous results stay intact.
      await _scrollAndTapDiscoveryControl(
        tester,
        discoveryLoadMoreButtonKey,
      );

      expect(find.byKey(discoveryItemKey(301)), findsOneWidget);
      expect(find.byKey(discoveryItemKey(302)), findsOneWidget);
      expect(find.byKey(discoveryFailureBannerKey), findsOneWidget);

      // Recover failed page 2 via retry-all action.
      failNextBatch = false;
      await _scrollAndTapDiscoveryControl(tester, discoveryRetryAllButtonKey);

      expect(find.byKey(discoveryFailureBannerKey), findsNothing);
      expect(find.byKey(discoveryItemKey(303)), findsOneWidget);
    },
  );

  testWidgets(
    'all-filtered batch does not auto-fetch next page and allows explicit advance',
    (tester) async {
      final controller = await _buildController(
        localWorks: <RecommendLocalWork>[
          _makeLocalWork(id: 10, title: 'Known', tags: const ['Alpha']),
        ],
        importedOrdered: const <String>['Alpha'],
      );
      final calls = <(String, int)>[];

      await tester.pumpWidget(
        _wrapScreen(
          RecommendDiscoveryScreen(
            controller: controller,
            tagPageLoaderForTest: (tag, page) async {
              calls.add((tag, page));
              if (page == 1) {
                return FetchComicResult(
                  comics: <ComicSimple>[_comic(10, 'Known')],
                  currentPage: 1,
                  maxPage: 2,
                );
              }
              return FetchComicResult(
                comics: <ComicSimple>[_comic(401, 'Fresh Page 2')],
                currentPage: 2,
                maxPage: 2,
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(discoverySearchButtonKey));
      await tester.pumpAndSettle();

      expect(calls, const <(String, int)>[('Alpha', 1)]);
      expect(find.byKey(discoveryEmptyResultCardKey), findsOneWidget);
      expect(find.byKey(discoveryLoadMoreButtonKey), findsOneWidget);

      await tester.tap(find.byKey(discoveryLoadMoreButtonKey));
      await tester.pumpAndSettle();

      expect(calls, const <(String, int)>[('Alpha', 1), ('Alpha', 2)]);
      expect(find.byKey(discoveryItemKey(401)), findsOneWidget);
    },
  );

  testWidgets(
    'site change discards in-flight stale response and clears previous results',
    (tester) async {
      final controller = await _buildController(
        importedOrdered: const <String>['Alpha'],
      );
      final pending = Completer<FetchComicResult>();
      var calls = 0;

      await tester.pumpWidget(
        _wrapScreen(
          RecommendDiscoveryScreen(
            controller: controller,
            tagPageLoaderForTest: (tag, page) {
              calls++;
              return pending.future;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(discoverySearchButtonKey));
      await tester.pump();
      expect(calls, 1);

      host_config.host = 'https://www.wnacg.site';
      host_config.hostEvent.broadcast();
      await tester.pump();

      pending.complete(
        FetchComicResult(
          comics: <ComicSimple>[_comic(901, 'Stale Buzz Result')],
          currentPage: 1,
          maxPage: 1,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(discoveryItemKey(901)), findsNothing);
      expect(find.byKey(discoveryNoticeBannerKey), findsOneWidget);
      expect(find.textContaining('ACGSITE'), findsOneWidget);
      expect(calls, 1);
    },
  );

  testWidgets(
    'profile change discards in-flight stale response without auto refetch',
    (tester) async {
      final controller = await _buildController(
        importedOrdered: const <String>['Alpha'],
      );
      final pending = Completer<FetchComicResult>();
      var calls = 0;

      await tester.pumpWidget(
        _wrapScreen(
          RecommendDiscoveryScreen(
            controller: controller,
            tagPageLoaderForTest: (tag, page) {
              calls++;
              return pending.future;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(discoverySearchButtonKey));
      await tester.pump();
      expect(calls, 1);

      await controller.applyImportedTags(
        orderedTags: const <String>['NewTag'],
        excludedTags: const <String>['Alpha'],
      );
      await tester.pump();

      pending.complete(
        FetchComicResult(
          comics: <ComicSimple>[_comic(902, 'Stale Old Profile Result')],
          currentPage: 1,
          maxPage: 1,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(discoveryItemKey(902)), findsNothing);
      expect(find.byKey(discoveryTagChipKey('NewTag')), findsOneWidget);
      expect(find.byKey(discoveryTagChipKey('Alpha')), findsNothing);
      expect(calls, 1);
    },
  );

  testWidgets(
    'disabling preference or disposing screen ignores late responses cleanly',
    (tester) async {
      final controller = await _buildController(
        importedOrdered: const <String>['Alpha'],
      );
      final disableCompleter = Completer<FetchComicResult>();

      await tester.pumpWidget(
        _wrapScreen(
          RecommendDiscoveryScreen(
            controller: controller,
            tagPageLoaderForTest: (tag, page) => disableCompleter.future,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(discoverySearchButtonKey));
      await tester.pump();

      await controller.setEnabled(false);
      await tester.pump();

      disableCompleter.complete(
        FetchComicResult(
          comics: <ComicSimple>[_comic(903, 'Stale After Disable')],
          currentPage: 1,
          maxPage: 1,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(discoveryDisabledCardKey), findsOneWidget);
      expect(find.byKey(discoveryItemKey(903)), findsNothing);

      // Re-enable and verify dispose while request is in flight does not throw.
      await controller.setEnabled(true);
      await controller.applyImportedTags(
        orderedTags: const <String>['Alpha'],
        excludedTags: const <String>[],
      );
      final disposeCompleter = Completer<FetchComicResult>();

      await tester.pumpWidget(
        _wrapScreen(
          RecommendDiscoveryScreen(
            controller: controller,
            tagPageLoaderForTest: (tag, page) => disposeCompleter.future,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(discoverySearchButtonKey));
      await tester.pump();

      await tester.pumpWidget(const SizedBox.shrink());
      disposeCompleter.complete(
        FetchComicResult(
          comics: <ComicSimple>[_comic(904, 'Stale After Dispose')],
          currentPage: 1,
          maxPage: 1,
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'empty and clamped pages stop cleanly without repeating earlier pages',
    (tester) async {
      final controller = await _buildController(
        importedOrdered: const <String>['Alpha', 'Beta'],
      );
      final calls = <(String, int)>[];

      await tester.pumpWidget(
        _wrapScreen(
          RecommendDiscoveryScreen(
            controller: controller,
            tagPageLoaderForTest: (tag, page) async {
              calls.add((tag, page));
              if (tag == 'Alpha' && page == 1) {
                return FetchComicResult(
                  comics: <ComicSimple>[_comic(501, 'Alpha Page 1')],
                  currentPage: 1,
                  maxPage: 3,
                );
              }
              if (tag == 'Beta' && page == 1) {
                return FetchComicResult(
                  comics: <ComicSimple>[_comic(502, 'Beta Page 1')],
                  currentPage: 1,
                  maxPage: 3,
                );
              }
              if (tag == 'Alpha' && page == 2) {
                // Site clamps page 2 back to page 1: must mark exhausted.
                return FetchComicResult(
                  comics: <ComicSimple>[
                    _comic(501, 'Alpha Page 1'),
                    _comic(599, 'Clamped Page 1 Extra'),
                  ],
                  currentPage: 1,
                  maxPage: 3,
                );
              }
              // Beta page 2 is empty despite higher maxPage: must mark exhausted.
              return const FetchComicResult(
                comics: <ComicSimple>[],
                currentPage: 2,
                maxPage: 3,
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(discoverySearchButtonKey));
      await tester.pumpAndSettle();

      expect(
        calls,
        unorderedEquals(const <(String, int)>[('Alpha', 1), ('Beta', 1)]),
      );

      await _scrollAndTapDiscoveryControl(
        tester,
        discoveryLoadMoreButtonKey,
      );

      expect(calls.length, 4);
      expect(calls.toSet().length, 4);
      expect(find.byKey(discoveryItemKey(501)), findsOneWidget);
      expect(find.byKey(discoveryItemKey(502)), findsOneWidget);
      expect(find.byKey(discoveryItemKey(599)), findsNothing);

      final listScrollable = find.descendant(
        of: find.byKey(discoveryListKey),
        matching: find.byType(Scrollable),
      );
      await tester.scrollUntilVisible(
        find.textContaining('已加载全部可用页'),
        120,
        scrollable: listScrollable,
      );
      expect(find.byKey(discoveryLoadMoreButtonKey), findsNothing);
      expect(find.textContaining('已加载全部可用页'), findsOneWidget);
    },
  );

  testWidgets(
    'final page with only prior exclusions reaches end without repeating pages',
    (tester) async {
      final controller = await _buildController(
        localWorks: <RecommendLocalWork>[
          _makeLocalWork(id: 10, title: 'Known Local', tags: const ['Alpha']),
        ],
        importedOrdered: const <String>['Alpha'],
        feedback: const <int, ({TagFeedbackVote vote, List<String> tags})>{
          20: (vote: TagFeedbackVote.dislike, tags: <String>['BadTag']),
        },
      );
      final calls = <(String, int)>[];

      await tester.pumpWidget(
        _wrapScreen(
          RecommendDiscoveryScreen(
            controller: controller,
            tagPageLoaderForTest: (tag, page) async {
              calls.add((tag, page));
              if (page == 1) {
                return FetchComicResult(
                  comics: <ComicSimple>[_comic(601, 'Fresh Page 1')],
                  currentPage: 1,
                  maxPage: 2,
                );
              }
              return FetchComicResult(
                comics: <ComicSimple>[
                  _comic(10, 'Known Local'),
                  _comic(20, 'Disliked Work'),
                  _comic(601, 'Already Shown'),
                ],
                currentPage: 2,
                maxPage: 2,
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(discoverySearchButtonKey));
      await tester.pumpAndSettle();
      await _scrollAndTapDiscoveryControl(
        tester,
        discoveryLoadMoreButtonKey,
      );

      expect(calls, const <(String, int)>[('Alpha', 1), ('Alpha', 2)]);
      expect(find.byKey(discoveryItemKey(601)), findsOneWidget);
      expect(find.byKey(discoveryItemKey(10)), findsNothing);
      expect(find.byKey(discoveryItemKey(20)), findsNothing);
      expect(find.textContaining('本批均已看过或已在本地'), findsOneWidget);

      final listScrollable = find.descendant(
        of: find.byKey(discoveryListKey),
        matching: find.byType(Scrollable),
      );
      await tester.scrollUntilVisible(
        find.textContaining('已加载全部可用页'),
        120,
        scrollable: listScrollable,
      );
      expect(find.byKey(discoveryLoadMoreButtonKey), findsNothing);
      expect(find.textContaining('已加载全部可用页'), findsOneWidget);
    },
  );

  testWidgets(
    'quick route push/pop and late loader error after dispose stay safe',
    (tester) async {
      // Case A: pop before delayed initial opt-in KV load settles.
      final kvCompleter = Completer<String>();
      final delayedKv = _DelayedRecommendKv(kvCompleter);
      final delayedLocal = _SpyLocalDataSource(RecommendLocalDataset.empty);
      final delayedController = TagRecommendController(
        store: RecommendStore(kv: delayedKv),
        localDataSource: delayedLocal,
        folderSource: _DummyOfficialFolderSource(),
      );
      final navigatorKey = GlobalKey<NavigatorState>();

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navigatorKey,
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  key: const Key('OPEN_DELAYED_DISCOVERY'),
                  onPressed: () {
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => RecommendDiscoveryScreen(
                          controller: delayedController,
                        ),
                      ),
                    );
                  },
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('OPEN_DELAYED_DISCOVERY')));
      // Let Navigator build the pushed route and finish its entrance, without
      // pumpAndSettle: the pending profile read keeps a spinner animating.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.byType(RecommendDiscoveryScreen), findsOneWidget);
      final delayedScreenState = tester.state(
        find.byType(RecommendDiscoveryScreen),
      );
      expect(delayedScreenState.mounted, isTrue);
      expect(delayedKv.readCalls, 1);
      expect(kvCompleter.isCompleted, isFalse);
      expect(delayedController.isOptInLoaded, isFalse);
      expect(delayedLocal.loadCalls, 0);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);

      navigatorKey.currentState!.pop();
      await tester.pumpAndSettle();
      expect(delayedScreenState.mounted, isFalse);
      expect(kvCompleter.isCompleted, isFalse);
      expect(
        find.byType(RecommendDiscoveryScreen, skipOffstage: false),
        findsNothing,
      );
      expect(find.byType(CircularProgressIndicator), findsNothing);

      kvCompleter.complete('');
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('OPEN_DELAYED_DISCOVERY')), findsOneWidget);
      expect(delayedScreenState.mounted, isFalse);
      expect(
        find.byType(RecommendDiscoveryScreen, skipOffstage: false),
        findsNothing,
      );
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(delayedLocal.loadCalls, 0);
      expect(tester.takeException(), isNull);

      // Case B: pop while tag fetch is in flight, then loader completes with error.
      final controller = await _buildController(
        importedOrdered: const <String>['Alpha'],
      );
      final errorCompleter = Completer<FetchComicResult>();

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  key: const Key('OPEN_ERROR_DISCOVERY'),
                  onPressed: () {
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => RecommendDiscoveryScreen(
                          controller: controller,
                          tagPageLoaderForTest: (tag, page) =>
                              errorCompleter.future,
                        ),
                      ),
                    );
                  },
                  child: const Text('Open Error'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(const Key('OPEN_ERROR_DISCOVERY')));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(discoverySearchButtonKey));
      await tester.pump();
      final fetchingScreenState = tester.state(
        find.byType(RecommendDiscoveryScreen),
      );
      expect(errorCompleter.isCompleted, isFalse);
      expect(find.byType(CircularProgressIndicator), findsWidgets);

      Navigator.of(tester.element(find.byType(RecommendDiscoveryScreen))).pop();
      await tester.pumpAndSettle();
      expect(fetchingScreenState.mounted, isFalse);
      expect(errorCompleter.isCompleted, isFalse);
      expect(find.byType(CircularProgressIndicator), findsNothing);

      errorCompleter.completeError(StateError('late error after pop'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('OPEN_ERROR_DISCOVERY')), findsOneWidget);
      expect(fetchingScreenState.mounted, isFalse);
      expect(
        find.byType(RecommendDiscoveryScreen, skipOffstage: false),
        findsNothing,
      );
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  test(
    'keeps every fetched ID when the final batch crosses the request cap',
    () async {
      final controller = await _buildController(
        importedOrdered: const <String>['Alpha', 'Beta', 'Gamma'],
      );
      final profile = controller.snapshot.ranking!.profile;
      const tags = <String>['Alpha', 'Beta', 'Gamma'];
      var session = DiscoverySessionState.empty;
      final expectedIds = <int>{};

      // Three normal 3-tag batches of 24 picks each: 144 + 72 crosses 150.
      for (var page = 1; page <= 3; page++) {
        final outcomes = <DiscoveryTagFetchOutcome>[];
        for (var tagIndex = 0; tagIndex < tags.length; tagIndex++) {
          final comics = <ComicSimple>[];
          for (var i = 0; i < 24; i++) {
            final id = 6000 + (page - 1) * 72 + tagIndex * 24 + i;
            expectedIds.add(id);
            comics.add(_comic(id, 'Fetched $id'));
          }
          outcomes.add(
            DiscoveryTagFetchOutcome(
              tag: tags[tagIndex],
              page: page,
              result: FetchComicResult(
                comics: comics,
                currentPage: page,
                maxPage: 5,
              ),
            ),
          );
        }
        final displayedBefore = session.picks.length;
        session = applyDiscoveryBatchOutcomes(
          current: session,
          profile: profile,
          excludedIds: const <int>{},
          requestedTags: tags,
          outcomes: outcomes,
          isFreshSearch: page == 1,
        );
        expect(session.picks.length - displayedBefore, discoveryBatchLimit);
        expect(session.totalPickCount, page * 72);
        expect(session.lastSummary!.addedPickCount, 72);

        while (session.hasBufferedPicks) {
          expect(session.canLoadNextBatch, isTrue);
          expect(session.reachedSessionCap, isFalse);
          final beforeReveal = session.picks.length;
          session = revealBufferedDiscoveryPicks(
            current: session,
            excludedIds: const <int>{},
          );
          expect(session.picks.length - beforeReveal, inInclusiveRange(1, 30));
          expect(session.totalPickCount, page * 72);
        }
        expect(
          session.picks.map((pick) => pick.comic.id),
          unorderedEquals(expectedIds),
        );
        expect(session.shownIds, expectedIds);
        expect(session.canLoadNextBatch, page < 3);
      }
      expect(session.picks.length, 216);
      expect(session.reachedSessionCap, isTrue);
      expect(session.isExhausted, isFalse);
      expect(session.tagCursors['Alpha']!.nextPage, 4);
      controller.dispose();
    },
  );

  testWidgets(
    'fetched picks beyond one render chunk stay available without refetch and exhaust cleanly',
    (tester) async {
      final controller = await _buildController(
        importedOrdered: const <String>['Alpha'],
      );
      final calls = <(String, int)>[];
      final pageOneComics = <ComicSimple>[
        for (var i = 0; i < 35; i++) _comic(2000 + i, 'Fetched Pick $i'),
      ];

      await tester.pumpWidget(
        _wrapScreen(
          RecommendDiscoveryScreen(
            controller: controller,
            tagPageLoaderForTest: (tag, page) async {
              calls.add((tag, page));
              if (tag == 'Alpha' && page == 1) {
                return FetchComicResult(
                  comics: pageOneComics,
                  currentPage: 1,
                  maxPage: 2,
                );
              }
              return FetchComicResult(
                comics: <ComicSimple>[
                  _comic(2000, 'Duplicate Page One'),
                  _comic(3001, 'Page Two New'),
                ],
                currentPage: 2,
                maxPage: 2,
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(discoverySearchButtonKey));
      await tester.pumpAndSettle();

      expect(calls, const <(String, int)>[('Alpha', 1)]);
      expect(find.textContaining('已发现 30 本新作'), findsOneWidget);
      final listScrollable = find.descendant(
        of: find.byKey(discoveryListKey),
        matching: find.byType(Scrollable),
      );
      await tester.scrollUntilVisible(
        find.byKey(discoveryLoadMoreButtonKey),
        300,
        scrollable: listScrollable,
      );
      await tester.tap(find.byKey(discoveryLoadMoreButtonKey));
      await tester.pumpAndSettle();

      // Remaining already-fetched picks are revealed with zero network calls.
      expect(calls, const <(String, int)>[('Alpha', 1)]);
      tester.state<ScrollableState>(listScrollable).position.jumpTo(0);
      await tester.pump();
      expect(find.textContaining('已发现 35 本新作'), findsOneWidget);

      // Only after the buffer is drained does the next explicit tap request
      // the next tag page.
      await tester.scrollUntilVisible(
        find.byKey(discoveryLoadMoreButtonKey),
        300,
        scrollable: listScrollable,
      );
      await tester.tap(find.byKey(discoveryLoadMoreButtonKey));
      await tester.pumpAndSettle();

      expect(calls, const <(String, int)>[('Alpha', 1), ('Alpha', 2)]);
      tester.state<ScrollableState>(listScrollable).position.jumpTo(0);
      await tester.pump();
      expect(find.textContaining('已发现 36 本新作'), findsOneWidget);

      await tester.scrollUntilVisible(
        find.textContaining('已加载全部可用页'),
        300,
        scrollable: listScrollable,
      );
      expect(find.byKey(discoveryLoadMoreButtonKey), findsNothing);
      expect(find.textContaining('已加载全部可用页'), findsOneWidget);
    },
  );

  testWidgets(
    'buffered picks filter latest known work IDs before zero-network reveal',
    (tester) async {
      final controller = await _buildController(
        importedOrdered: const <String>['Alpha'],
      );
      var calls = 0;

      await tester.pumpWidget(
        _wrapScreen(
          RecommendDiscoveryScreen(
            controller: controller,
            tagPageLoaderForTest: (tag, page) async {
              calls++;
              return FetchComicResult(
                comics: <ComicSimple>[
                  for (var i = 0; i < 32; i++) _comic(2100 + i, 'Buffered $i'),
                ],
                currentPage: 1,
                maxPage: 1,
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(discoverySearchButtonKey));
      await tester.pumpAndSettle();
      expect(calls, 1);
      expect(find.textContaining('已发现 30 本新作'), findsOneWidget);

      await controller.setFeedback(
        workId: 2131,
        vote: TagFeedbackVote.dislike,
        tags: const <String>['Alpha'],
      );
      await tester.pumpAndSettle();
      expect(calls, 1);
      expect(find.byKey(discoveryNoticeBannerKey), findsNothing);

      final listScrollable = find.descendant(
        of: find.byKey(discoveryListKey),
        matching: find.byType(Scrollable),
      );
      await tester.scrollUntilVisible(
        find.byKey(discoveryLoadMoreButtonKey),
        300,
        scrollable: listScrollable,
      );
      await tester.tap(find.byKey(discoveryLoadMoreButtonKey));
      await tester.pumpAndSettle();

      expect(calls, 1);
      tester.state<ScrollableState>(listScrollable).position.jumpTo(0);
      await tester.pump();
      expect(find.textContaining('已发现 31 本新作'), findsOneWidget);
      expect(find.byKey(discoveryItemKey(2131)), findsNothing);

      await tester.scrollUntilVisible(
        find.textContaining('已加载全部可用页'),
        300,
        scrollable: listScrollable,
      );
      expect(find.byKey(discoveryItemKey(2131)), findsNothing);
      expect(find.textContaining('已加载全部可用页'), findsOneWidget);
    },
  );

  testWidgets(
    'individual feedback keeps results and scroll, only removing known work',
    (tester) async {
      final controller = await _buildController(
        importedOrdered: const <String>['Alpha'],
      );
      var calls = 0;

      await tester.pumpWidget(
        _wrapScreen(
          RecommendDiscoveryScreen(
            controller: controller,
            tagPageLoaderForTest: (tag, page) async {
              calls++;
              return FetchComicResult(
                comics: <ComicSimple>[
                  for (var i = 0; i < 20; i++) _comic(3000 + i, 'List $i'),
                ],
                currentPage: 1,
                maxPage: 1,
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(discoverySearchButtonKey));
      await tester.pumpAndSettle();
      expect(calls, 1);
      expect(find.textContaining('已发现 20 本新作'), findsOneWidget);

      final listScrollable = find.descendant(
        of: find.byKey(discoveryListKey),
        matching: find.byType(Scrollable),
      );
      await tester.scrollUntilVisible(
        find.byKey(discoveryItemKey(3010)),
        200,
        scrollable: listScrollable,
      );
      await tester.pumpAndSettle();
      final offsetBefore = tester
          .state<ScrollableState>(listScrollable)
          .position
          .pixels;
      expect(offsetBefore, greaterThan(0));

      await controller.setFeedback(
        workId: 3010,
        vote: TagFeedbackVote.dislike,
        tags: const <String>['Alpha'],
      );
      await tester.pumpAndSettle();

      expect(calls, 1);
      expect(find.byKey(discoveryNoticeBannerKey), findsNothing);
      expect(find.byKey(discoveryItemKey(3010)), findsNothing);
      expect(
        tester.state<ScrollableState>(listScrollable).position.pixels,
        closeTo(offsetBefore, 0.01),
      );

      tester.state<ScrollableState>(listScrollable).position.jumpTo(0);
      await tester.pump();
      expect(find.textContaining('已发现 19 本新作'), findsOneWidget);
      final alphaChip = tester.widget<FilterChip>(
        find.byKey(discoveryTagChipKey('Alpha')),
      );
      expect(alphaChip.selected, isTrue);
      expect(find.byKey(discoveryItemKey(3000)), findsOneWidget);
    },
  );

  testWidgets(
    'silent stale context change resets loading and allows a fresh explicit search',
    (tester) async {
      final controller = await _buildController(
        importedOrdered: const <String>['Alpha'],
      );
      var origin = host_config.defaultSiteHost;
      final pending = Completer<FetchComicResult>();
      final calls = <(String, int)>[];

      await tester.pumpWidget(
        _wrapScreen(
          RecommendDiscoveryScreen(
            controller: controller,
            currentSiteOriginForTest: () => origin,
            tagPageLoaderForTest: (tag, page) {
              calls.add((tag, page));
              if (calls.length == 1) {
                return pending.future;
              }
              return Future<FetchComicResult>.value(
                FetchComicResult(
                  comics: <ComicSimple>[_comic(3902, 'Recovered New Origin')],
                  currentPage: 1,
                  maxPage: 1,
                ),
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(discoverySearchButtonKey));
      await tester.pump();
      expect(calls.length, 1);
      expect(find.byType(CircularProgressIndicator), findsWidgets);

      origin = 'https://www.wnacg.site';
      pending.complete(
        FetchComicResult(
          comics: <ComicSimple>[_comic(3901, 'Stale Origin Result')],
          currentPage: 1,
          maxPage: 1,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(discoveryItemKey(3901)), findsNothing);
      expect(find.byKey(discoveryNoticeBannerKey), findsOneWidget);
      expect(find.textContaining('站点已切换'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);

      await tester.tap(find.byKey(discoverySearchButtonKey));
      await tester.pumpAndSettle();
      expect(calls.length, 2);
      expect(find.byKey(discoveryItemKey(3902)), findsOneWidget);
      expect(find.byKey(discoveryNoticeBannerKey), findsNothing);
      expect(find.textContaining('ACGSITE'), findsOneWidget);
    },
  );

  testWidgets(
    'tag exclusion change resets active results without auto refetch',
    (tester) async {
      final controller = await _buildController(
        importedOrdered: const <String>['Alpha'],
      );
      final calls = <(String, int)>[];

      await tester.pumpWidget(
        _wrapScreen(
          RecommendDiscoveryScreen(
            controller: controller,
            tagPageLoaderForTest: (tag, page) async {
              calls.add((tag, page));
              return FetchComicResult(
                comics: <ComicSimple>[_comic(4100, 'Reset On Exclusion')],
                currentPage: 1,
                maxPage: 1,
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(discoverySearchButtonKey));
      await tester.pumpAndSettle();
      expect(find.byKey(discoveryItemKey(4100)), findsOneWidget);
      expect(calls.length, 1);

      await controller.applyImportedTags(
        orderedTags: const <String>['Beta'],
        excludedTags: const <String>['Alpha'],
      );
      await tester.pumpAndSettle();

      expect(calls.length, 1);
      expect(find.byKey(discoveryItemKey(4100)), findsNothing);
      expect(find.byKey(discoveryNoticeBannerKey), findsOneWidget);
      expect(find.textContaining('排除标签已变更'), findsOneWidget);
      expect(find.byKey(discoveryTagChipKey('Alpha')), findsNothing);
      expect(find.byKey(discoveryTagChipKey('Beta')), findsOneWidget);
    },
  );

  testWidgets('logout resets active discovery results without extra requests', (
    tester,
  ) async {
    login_config.resetLoginStateForTest(
      loginUserLoader: () async => const LoginUser(nicename: 'offline-user'),
      sessionClearer: () async {},
    );
    addTearDown(() {
      login_config.resetLoginStateForTest();
    });
    await login_config.reloadLogin();
    expect(login_config.loginState, login_config.LoginState.success);

    final controller = await _buildController(
      importedOrdered: const <String>['Alpha'],
    );
    var calls = 0;

    await tester.pumpWidget(
      _wrapScreen(
        RecommendDiscoveryScreen(
          controller: controller,
          tagPageLoaderForTest: (tag, page) async {
            calls++;
            return FetchComicResult(
              comics: <ComicSimple>[_comic(4200, 'Logout Reset Item')],
              currentPage: 1,
              maxPage: 1,
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(discoverySearchButtonKey));
    await tester.pumpAndSettle();
    expect(find.byKey(discoveryItemKey(4200)), findsOneWidget);
    expect(calls, 1);

    await login_config.logout();
    await tester.pumpAndSettle();

    expect(calls, 1);
    expect(find.byKey(discoveryItemKey(4200)), findsNothing);
    expect(find.byKey(discoveryNoticeBannerKey), findsOneWidget);
    expect(find.textContaining('已退出登录'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    login_config.resetLoginStateForTest();
  });

  testWidgets(
    'controller rebinding resets session and storage rebind clears results',
    (tester) async {
      final controllerA = await _buildController(
        importedOrdered: const <String>['Alpha'],
      );
      final controllerB = await _buildController(
        importedOrdered: const <String>['Beta'],
      );
      final calls = <(String, int)>[];

      Future<FetchComicResult> loader(String tag, int page) async {
        calls.add((tag, page));
        return FetchComicResult(
          comics: <ComicSimple>[
            _comic(tag == 'Alpha' ? 5000 : 5001, 'Bound $tag'),
          ],
          currentPage: 1,
          maxPage: 1,
        );
      }

      await tester.pumpWidget(
        _wrapScreen(
          RecommendDiscoveryScreen(
            controller: controllerA,
            tagPageLoaderForTest: loader,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(discoverySearchButtonKey));
      await tester.pumpAndSettle();
      expect(find.byKey(discoveryItemKey(5000)), findsOneWidget);

      await tester.pumpWidget(
        _wrapScreen(
          RecommendDiscoveryScreen(
            controller: controllerB,
            tagPageLoaderForTest: loader,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(discoveryItemKey(5000)), findsNothing);
      expect(find.byKey(discoveryTagChipKey('Beta')), findsOneWidget);
      expect(calls, const <(String, int)>[('Alpha', 1)]);

      await tester.tap(find.byKey(discoverySearchButtonKey));
      await tester.pumpAndSettle();
      expect(find.byKey(discoveryItemKey(5001)), findsOneWidget);
      expect(calls, const <(String, int)>[('Alpha', 1), ('Beta', 1)]);

      controllerB.resetForTest();
      await tester.pumpAndSettle();
      expect(find.byKey(discoveryDisabledCardKey), findsOneWidget);
      expect(find.byKey(discoveryItemKey(5001)), findsNothing);
    },
  );

  testWidgets(
    'untagged local history IDs from dataset are excluded from discovery',
    (tester) async {
      final dataset = buildRecommendLocalDataset(<ShelfItem>[
        _makeShelfItem(id: 777, title: 'Untagged Local History'),
      ]);
      final spyLocal = _SpyLocalDataSource(dataset);
      final controller = await _buildController(
        localSource: spyLocal,
        importedOrdered: const <String>['Alpha'],
      );

      await tester.pumpWidget(
        _wrapScreen(
          RecommendDiscoveryScreen(
            controller: controller,
            tagPageLoaderForTest: (tag, page) async {
              return FetchComicResult(
                comics: <ComicSimple>[
                  _comic(777, 'Already Read Untagged'),
                  _comic(778, 'Fresh Discovery'),
                ],
                currentPage: 1,
                maxPage: 1,
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(discoverySearchButtonKey));
      await tester.pumpAndSettle();

      expect(find.byKey(discoveryItemKey(777)), findsNothing);
      expect(find.byKey(discoveryItemKey(778)), findsOneWidget);
    },
  );

  test(
    'retry while buffered deduplicates displayed and buffered IDs without loss',
    () async {
      final controller = await _buildController(
        importedOrdered: const <String>['Alpha', 'Beta', 'Gamma'],
      );
      addTearDown(controller.dispose);
      final profile = controller.snapshot.ranking!.profile;

      var session = applyDiscoveryBatchOutcomes(
        current: DiscoverySessionState.empty,
        profile: profile,
        excludedIds: const <int>{},
        requestedTags: const <String>['Alpha', 'Beta', 'Gamma'],
        outcomes: <DiscoveryTagFetchOutcome>[
          DiscoveryTagFetchOutcome(
            tag: 'Alpha',
            page: 1,
            result: FetchComicResult(
              comics: <ComicSimple>[
                for (var i = 0; i < 24; i++) _comic(8000 + i, 'A $i'),
              ],
              currentPage: 1,
              maxPage: 2,
            ),
          ),
          DiscoveryTagFetchOutcome(
            tag: 'Beta',
            page: 1,
            result: FetchComicResult(
              comics: <ComicSimple>[
                for (var i = 0; i < 24; i++) _comic(8024 + i, 'B $i'),
              ],
              currentPage: 1,
              maxPage: 2,
            ),
          ),
          DiscoveryTagFetchOutcome(
            tag: 'Gamma',
            page: 1,
            error: StateError('gamma failed'),
          ),
        ],
        isFreshSearch: true,
      );

      expect(session.picks.length, 30);
      expect(session.pendingPicks.length, 18);
      expect(session.shownIds.length, 48);
      expect(session.failedActiveTags, const <String>['Gamma']);

      final displayedDupId = session.picks.first.comic.id;
      final bufferedDupId = session.pendingPicks.first.comic.id;

      // Retry returning only duplicates must not drain pendingPicks.
      final zeroNewRetry = applyDiscoveryBatchOutcomes(
        current: session,
        profile: profile,
        excludedIds: const <int>{},
        requestedTags: const <String>['Gamma'],
        outcomes: <DiscoveryTagFetchOutcome>[
          DiscoveryTagFetchOutcome(
            tag: 'Gamma',
            page: 1,
            result: FetchComicResult(
              comics: <ComicSimple>[
                _comic(displayedDupId, 'Displayed Dup'),
                _comic(bufferedDupId, 'Buffered Dup'),
              ],
              currentPage: 1,
              maxPage: 2,
            ),
          ),
        ],
        isFreshSearch: false,
      );
      expect(zeroNewRetry.picks.length, 30);
      expect(zeroNewRetry.pendingPicks.length, 18);
      expect(zeroNewRetry.lastSummary!.allFilteredOut, isTrue);

      // Retry returning both displayed/buffered duplicates and 3 new IDs.
      session = applyDiscoveryBatchOutcomes(
        current: session,
        profile: profile,
        excludedIds: const <int>{},
        requestedTags: const <String>['Gamma'],
        outcomes: <DiscoveryTagFetchOutcome>[
          DiscoveryTagFetchOutcome(
            tag: 'Gamma',
            page: 1,
            result: FetchComicResult(
              comics: <ComicSimple>[
                _comic(displayedDupId, 'Displayed Dup'),
                _comic(bufferedDupId, 'Buffered Dup'),
                _comic(8100, 'Gamma New 0'),
                _comic(8101, 'Gamma New 1'),
                _comic(8102, 'Gamma New 2'),
              ],
              currentPage: 1,
              maxPage: 2,
            ),
          ),
        ],
        isFreshSearch: false,
      );

      expect(session.failedActiveTags, isEmpty);
      expect(session.lastSummary!.addedPickCount, 3);
      expect(session.picks.length, 33);
      expect(session.pendingPicks.length, 18);
      expect(session.shownIds.length, 51);

      // Failed fresh search preserves picks and pendingPicks; offline reveal
      // still serves the buffer without clearing failedFreshTags.
      session = applyDiscoveryBatchOutcomes(
        current: session,
        profile: profile,
        excludedIds: const <int>{},
        requestedTags: const <String>['Delta'],
        outcomes: <DiscoveryTagFetchOutcome>[
          DiscoveryTagFetchOutcome(
            tag: 'Delta',
            page: 1,
            error: StateError('delta failed'),
          ),
        ],
        isFreshSearch: true,
      );
      expect(session.failedFreshTags, const <String>['Delta']);
      expect(session.pendingPicks.length, 18);

      session = revealBufferedDiscoveryPicks(
        current: session,
        excludedIds: const <int>{},
      );
      expect(session.pendingPicks, isEmpty);
      expect(session.failedFreshTags, const <String>['Delta']);
      final allIds = session.picks.map((p) => p.comic.id).toList();
      expect(allIds.length, 51);
      expect(allIds.toSet().length, 51);
      expect(
        allIds.toSet(),
        equals(<int>{for (var i = 0; i < 48; i++) 8000 + i, 8100, 8101, 8102}),
      );
    },
  );

  testWidgets(
    'partial failure with buffered picks enables retries and keeps offline load-more',
    (tester) async {
      final controller = await _buildController(
        importedOrdered: const <String>['Alpha', 'Beta', 'Gamma'],
      );
      final calls = <(String, int)>[];
      var failGamma = true;

      await tester.pumpWidget(
        _wrapScreen(
          RecommendDiscoveryScreen(
            controller: controller,
            tagPageLoaderForTest: (tag, page) async {
              calls.add((tag, page));
              if (tag == 'Alpha' && page == 1) {
                return FetchComicResult(
                  comics: <ComicSimple>[
                    for (var i = 0; i < 24; i++) _comic(7000 + i, 'Alpha $i'),
                  ],
                  currentPage: 1,
                  maxPage: 2,
                );
              }
              if (tag == 'Beta' && page == 1) {
                return FetchComicResult(
                  comics: <ComicSimple>[
                    for (var i = 0; i < 24; i++) _comic(7024 + i, 'Beta $i'),
                  ],
                  currentPage: 1,
                  maxPage: 2,
                );
              }
              if (tag == 'Gamma' && page == 1) {
                if (failGamma) {
                  throw StateError('gamma page 1 failed');
                }
                return FetchComicResult(
                  comics: <ComicSimple>[
                    _comic(7000, 'Alpha Overlap'),
                    _comic(7047, 'Beta Overlap'),
                    for (var i = 0; i < 6; i++) _comic(7100 + i, 'Gamma $i'),
                  ],
                  currentPage: 1,
                  maxPage: 2,
                );
              }
              return FetchComicResult(
                comics: <ComicSimple>[_comic(7150 + calls.length, '$tag P2')],
                currentPage: 2,
                maxPage: 2,
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(discoverySearchButtonKey));
      await tester.pumpAndSettle();

      expect(calls.length, 3);
      expect(find.textContaining('已发现 30 本新作'), findsOneWidget);
      expect(find.byKey(discoveryFailureBannerKey), findsOneWidget);
      expect(
        tester
            .widget<OutlinedButton>(find.byKey(discoveryRetryAllButtonKey))
            .onPressed,
        isNotNull,
      );
      expect(
        tester
            .widget<TextButton>(find.byKey(discoveryRetryTagKey('Gamma')))
            .onPressed,
        isNotNull,
      );

      // Explicitly retry only Gamma while 18 picks remain buffered.
      calls.clear();
      failGamma = false;
      await tester.tap(find.byKey(discoveryRetryTagKey('Gamma')));
      await tester.pumpAndSettle();

      expect(calls, const <(String, int)>[('Gamma', 1)]);
      expect(find.byKey(discoveryFailureBannerKey), findsNothing);
      expect(find.textContaining('已发现 36 本新作'), findsOneWidget);

      // Load-more serves the 18 buffered picks strictly offline (0 requests).
      final listScrollable = find.descendant(
        of: find.byKey(discoveryListKey),
        matching: find.byType(Scrollable),
      );
      await _scrollAndTapDiscoveryControl(
        tester,
        discoveryLoadMoreButtonKey,
        scrollDelta: 300,
      );

      expect(calls, const <(String, int)>[('Gamma', 1)]);
      tester.state<ScrollableState>(listScrollable).position.jumpTo(0);
      await tester.pump();
      expect(find.textContaining('已发现 54 本新作'), findsOneWidget);

      // Only after buffer drains does load-more request page 2.
      await _scrollAndTapDiscoveryControl(
        tester,
        discoveryLoadMoreButtonKey,
        scrollDelta: 300,
      );

      expect(
        calls.skip(1),
        unorderedEquals(const <(String, int)>[
          ('Alpha', 2),
          ('Beta', 2),
          ('Gamma', 2),
        ]),
      );
    },
  );

  testWidgets(
    'failed fresh search while buffered keeps retry-all enabled and recovers cleanly',
    (tester) async {
      final controller = await _buildController(
        importedOrdered: const <String>['Alpha', 'Beta', 'Gamma', 'Delta'],
      );
      final calls = <(String, int)>[];
      var failDelta = true;

      await tester.pumpWidget(
        _wrapScreen(
          RecommendDiscoveryScreen(
            controller: controller,
            tagPageLoaderForTest: (tag, page) async {
              calls.add((tag, page));
              if (tag == 'Alpha') {
                return FetchComicResult(
                  comics: <ComicSimple>[
                    for (var i = 0; i < 24; i++) _comic(7200 + i, 'A $i'),
                  ],
                  currentPage: 1,
                  maxPage: 1,
                );
              }
              if (tag == 'Beta') {
                return FetchComicResult(
                  comics: <ComicSimple>[
                    for (var i = 0; i < 24; i++) _comic(7224 + i, 'B $i'),
                  ],
                  currentPage: 1,
                  maxPage: 1,
                );
              }
              if (tag == 'Delta') {
                if (failDelta) {
                  throw StateError('delta fresh failed');
                }
                return FetchComicResult(
                  comics: <ComicSimple>[
                    _comic(7300, 'Delta 0'),
                    _comic(7301, 'Delta 1'),
                    _comic(7302, 'Delta 2'),
                  ],
                  currentPage: 1,
                  maxPage: 1,
                );
              }
              return const FetchComicResult(
                comics: <ComicSimple>[],
                currentPage: 1,
                maxPage: 1,
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Search Alpha + Beta to populate 30 displayed + 18 buffered picks.
      await tester.tap(find.byKey(discoveryTagChipKey('Gamma')));
      await tester.pump();
      await tester.tap(find.byKey(discoverySearchButtonKey));
      await tester.pumpAndSettle();
      expect(calls.length, 2);
      expect(find.textContaining('已发现 30 本新作'), findsOneWidget);

      // Switch to Delta and fail fresh search while 18 picks stay buffered.
      await tester.tap(find.byKey(discoveryTagChipKey('Alpha')));
      await tester.pump();
      await tester.tap(find.byKey(discoveryTagChipKey('Beta')));
      await tester.pump();
      await tester.tap(find.byKey(discoveryTagChipKey('Delta')));
      await tester.pump();
      expect(calls.length, 2);

      calls.clear();
      await tester.tap(find.byKey(discoverySearchButtonKey));
      await tester.pumpAndSettle();

      expect(calls, const <(String, int)>[('Delta', 1)]);
      expect(find.textContaining('已发现 30 本新作'), findsOneWidget);
      expect(find.byKey(discoveryFailureBannerKey), findsOneWidget);
      expect(find.text('重试本次查找'), findsOneWidget);
      expect(find.byKey(discoveryRetryTagKey('Delta')), findsNothing);
      expect(
        tester
            .widget<OutlinedButton>(find.byKey(discoveryRetryAllButtonKey))
            .onPressed,
        isNotNull,
      );

      // Explicit retry while still buffered fires Delta again and preserves old
      // results on repeated failure.
      await tester.tap(find.byKey(discoveryRetryAllButtonKey));
      await tester.pumpAndSettle();
      expect(calls, const <(String, int)>[('Delta', 1), ('Delta', 1)]);
      expect(find.textContaining('已发现 30 本新作'), findsOneWidget);
      expect(find.byKey(discoveryFailureBannerKey), findsOneWidget);

      // Subsequent retry succeeds and replaces previous buffered session cleanly.
      failDelta = false;
      await tester.tap(find.byKey(discoveryRetryAllButtonKey));
      await tester.pumpAndSettle();
      expect(calls.length, 3);
      expect(find.byKey(discoveryFailureBannerKey), findsNothing);
      expect(find.textContaining('已发现 3 本新作'), findsOneWidget);
      expect(find.byKey(discoveryItemKey(7300)), findsOneWidget);
      expect(find.byKey(discoveryLoadMoreButtonKey), findsNothing);
    },
  );

  testWidgets(
    'safe refresh reconciles selected tag to current site raw observed spelling',
    (tester) async {
      final localSource = _MutableLocalDataSource(RecommendLocalDataset.empty);
      final controller = await _buildController(
        localSource: localSource,
        importedOrdered: const <String>['纯爱', 'Beta'],
        tagCanonicalizerLoader: () async =>
            (raw) => defaultCanonicalizeTag(raw).replaceAll('純愛', '纯爱'),
      );
      final calls = <(String, int)>[];

      await tester.pumpWidget(
        _wrapScreen(
          RecommendDiscoveryScreen(
            controller: controller,
            tagPageLoaderForTest: (tag, page) async {
              calls.add((tag, page));
              return FetchComicResult(
                comics: <ComicSimple>[
                  _comic(tag == 'Beta' ? 7401 : 7400, 'Observed Spelling $tag'),
                ],
                currentPage: 1,
                maxPage: 1,
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(calls, isEmpty);
      expect(find.byKey(discoveryTagChipKey('纯爱')), findsOneWidget);
      expect(
        tester
            .widget<FilterChip>(find.byKey(discoveryTagChipKey('纯爱')))
            .selected,
        isTrue,
      );

      await tester.tap(find.byKey(discoverySearchButtonKey));
      await tester.pumpAndSettle();
      expect(
        calls,
        unorderedEquals(const <(String, int)>[('纯爱', 1), ('Beta', 1)]),
      );
      expect(find.byKey(discoveryItemKey(7400)), findsOneWidget);

      // Safe local refresh introduces site-observed download spelling without
      // changing exclusions or triggering any automatic request.
      localSource.dataset = buildRecommendLocalDataset(<ShelfItem>[
        _makeDownloadedShelfItem(
          id: 90,
          title: 'Downloaded Site Spelling',
          downloadTags: const <String>['純愛'],
        ),
      ]);
      await controller.loadView(forceReloadLocal: true);
      await tester.pumpAndSettle();

      expect(calls.length, 2);
      expect(find.byKey(discoveryNoticeBannerKey), findsNothing);
      expect(find.byKey(discoveryItemKey(7400)), findsOneWidget);
      expect(find.byKey(discoveryTagChipKey('純愛')), findsOneWidget);
      expect(find.byKey(discoveryTagChipKey('纯爱')), findsNothing);
      expect(
        tester
            .widget<FilterChip>(find.byKey(discoveryTagChipKey('純愛')))
            .selected,
        isTrue,
      );

      // Next explicit search sends the reconciled site spelling.
      calls.clear();
      await tester.tap(find.byKey(discoverySearchButtonKey));
      await tester.pumpAndSettle();
      expect(
        calls,
        unorderedEquals(const <(String, int)>[('純愛', 1), ('Beta', 1)]),
      );
    },
  );

  testWidgets(
    'host change during retry with buffered picks clears session and ignores late response',
    (tester) async {
      final controller = await _buildController(
        importedOrdered: const <String>['Alpha', 'Beta', 'Gamma'],
      );
      final calls = <(String, int)>[];
      final retryCompleter = Completer<FetchComicResult>();
      var gammaAttempts = 0;

      await tester.pumpWidget(
        _wrapScreen(
          RecommendDiscoveryScreen(
            controller: controller,
            tagPageLoaderForTest: (tag, page) {
              calls.add((tag, page));
              if (tag == 'Alpha') {
                return Future<FetchComicResult>.value(
                  FetchComicResult(
                    comics: <ComicSimple>[
                      for (var i = 0; i < 24; i++) _comic(7500 + i, 'A $i'),
                    ],
                    currentPage: 1,
                    maxPage: 2,
                  ),
                );
              }
              if (tag == 'Beta') {
                return Future<FetchComicResult>.value(
                  FetchComicResult(
                    comics: <ComicSimple>[
                      for (var i = 0; i < 24; i++) _comic(7524 + i, 'B $i'),
                    ],
                    currentPage: 1,
                    maxPage: 2,
                  ),
                );
              }
              gammaAttempts++;
              if (gammaAttempts == 1) {
                return Future<FetchComicResult>.error(
                  StateError('gamma initial fail'),
                );
              }
              return retryCompleter.future;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(discoverySearchButtonKey));
      await tester.pumpAndSettle();
      expect(calls.length, 3);
      expect(find.byKey(discoveryRetryTagKey('Gamma')), findsOneWidget);

      await tester.tap(find.byKey(discoveryRetryTagKey('Gamma')));
      await tester.pump();
      expect(calls.length, 4);

      host_config.host = 'https://www.wnacg.site';
      host_config.hostEvent.broadcast();
      await tester.pump();

      retryCompleter.complete(
        FetchComicResult(
          comics: <ComicSimple>[_comic(7601, 'Late Retry Old Host')],
          currentPage: 1,
          maxPage: 1,
        ),
      );
      await tester.pumpAndSettle();

      expect(calls.length, 4);
      expect(find.byKey(discoveryItemKey(7601)), findsNothing);
      expect(find.byKey(discoveryLoadMoreButtonKey), findsNothing);
      expect(find.byKey(discoveryFailureBannerKey), findsNothing);
      expect(find.byKey(discoveryNoticeBannerKey), findsOneWidget);
      expect(find.textContaining('ACGSITE'), findsOneWidget);
    },
  );

  testWidgets(
    'expanded reason details omit +0.0 and -0.0 for near-zero history weights',
    (tester) async {
      // Spread implicit history across many tags on a single local work so the
      // per-tag history contribution rounds to 0.0 at 1 decimal place.
      final manyTags = <String>[
        for (var i = 1; i <= 20; i++) 'TinyTag$i',
      ];
      final controller = await _buildController(
        localWorks: <RecommendLocalWork>[
          _makeLocalWork(id: 50, title: 'Old Read', tags: manyTags),
        ],
      );
      await tester.pumpWidget(
        _wrapScreen(
          RecommendDiscoveryScreen(
            controller: controller,
            readingListStoreForTest: _emptyReadingListStore(),
            tagPageLoaderForTest: (tag, page) async => FetchComicResult(
              comics: <ComicSimple>[_comic(9101, 'Tiny Weight Pick')],
              currentPage: 1,
              maxPage: 1,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(discoverySearchButtonKey));
      await tester.pumpAndSettle();

      expect(find.byKey(discoveryItemKey(9101)), findsOneWidget);
      await tester.tap(find.byKey(discoveryReasonKey(9101)));
      await tester.pumpAndSettle();

      final detailBox = find.byKey(discoveryReasonDetailKey(9101));
      expect(detailBox, findsOneWidget);
      final texts = tester
          .widgetList<Text>(
            find.descendant(of: detailBox, matching: find.byType(Text)),
          )
          .map((t) => t.data ?? '')
          .join('\n');
      expect(texts, isNot(contains('+0.0')));
      expect(texts, isNot(contains('-0.0')));
      expect(texts, contains('历史'));
    },
  );
}
