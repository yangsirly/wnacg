import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/downloads.dart' as downloads;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/themes.dart';
import 'package:wnacg/lab/recommend/discovery_screen.dart'
    show RecommendDiscoveryScreen;
import 'package:wnacg/lab/recommend/folder_analysis_task.dart';
import 'package:wnacg/lab/recommend/jm_import.dart';
import 'package:wnacg/lab/recommend/preference_insights.dart'
    show PreferenceInsightsScreen;
import 'package:wnacg/lab/recommend/recommend_controller.dart';
import 'package:wnacg/lab/recommend/recommend_models.dart';
import 'package:wnacg/lab/recommend/recommend_repository.dart';
import 'package:wnacg/lab/recommend/recommend_screen.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';
import 'package:wnacg/lab/shelf/shelf_models.dart';

class _RejectHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw const SocketException('Direct network calls disabled in test');
  }
}

class _MemoryRecommendKv implements RecommendKvStore {
  final Map<String, String> values = <String, String>{};
  final List<String> writtenKeys = <String>[];
  int readCalls = 0;
  int writeCalls = 0;

  int get nonTaskWriteCalls =>
      writtenKeys.where((k) => k != labFolderAnalysisTaskPropertyKey).length;

  @override
  Future<String> read(String key) async {
    readCalls++;
    return values[key] ?? '';
  }

  @override
  Future<void> write(String key, String value) async {
    writeCalls++;
    writtenKeys.add(key);
    values[key] = value;
  }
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

class _FakeOfficialFolderSource implements OfficialFolderSource {
  @override
  bool isLoggedIn;

  @override
  String sessionScopeKey = 'https://example.invalid|success|synthetic_user';

  final List<FavoritesPartitionDto> folders;
  final Map<String, FetchComicResult> pages;
  Future<FetchComicResult> Function(int folderId, int page)? onFetchPage;
  int listCalls = 0;
  final List<(int folderId, int page)> fetchCalls = <(int, int)>[];

  _FakeOfficialFolderSource({
    this.isLoggedIn = true,
    this.folders = const <FavoritesPartitionDto>[],
    this.pages = const <String, FetchComicResult>{},
  });

  @override
  Future<List<FavoritesPartitionDto>> listFolders() async {
    listCalls++;
    return folders;
  }

  @override
  Future<FetchComicResult> fetchFolderPage(int folderId, int page) async {
    fetchCalls.add((folderId, page));
    final handler = onFetchPage;
    if (handler != null) {
      return handler(folderId, page);
    }
    final key = '$folderId:$page';
    return pages[key] ??
        FetchComicResult(
          comics: const <ComicSimple>[],
          currentPage: page,
          maxPage: page,
        );
  }
}

typedef _RecordedBatchCall = ({
  int folderId,
  String folderName,
  int startPage,
  bool appendToExisting,
  int maxPages,
  bool Function()? cancelled,
  void Function(int currentPage, int maxPage)? onProgress,
});

class _SpyBatchRecommendController extends TagRecommendController {
  final List<_RecordedBatchCall> batchCalls = <_RecordedBatchCall>[];
  final bool passSinglePageCallsToSuper;
  Future<RecommendFolderSnapshot> Function(_RecordedBatchCall call)?
  onBatchCall;

  _SpyBatchRecommendController({
    required super.store,
    required super.localDataSource,
    required super.folderSource,
    required super.now,
    this.onBatchCall,
    this.passSinglePageCallsToSuper = false,
  });

  @override
  Future<RecommendFolderSnapshot> captureOfficialFolderBatch({
    required int folderId,
    required String folderName,
    required int startPage,
    required bool appendToExisting,
    int maxPages = 5,
    bool fetchMissingTags = false,
    bool Function()? cancelled,
    Future<bool?> Function(int missingCount)? confirmLargeTagLookup,
    void Function(int currentPage, int maxPage)? onProgress,
    void Function(int done, int total)? onTagProgress,
  }) {
    final recorded = (
      folderId: folderId,
      folderName: folderName,
      startPage: startPage,
      appendToExisting: appendToExisting,
      maxPages: maxPages,
      cancelled: cancelled,
      onProgress: onProgress,
    );
    batchCalls.add(recorded);
    final handler = onBatchCall;
    if (handler != null &&
        !(passSinglePageCallsToSuper && recorded.maxPages == 1)) {
      return handler(recorded);
    }
    return super.captureOfficialFolderBatch(
      folderId: folderId,
      folderName: folderName,
      startPage: startPage,
      appendToExisting: appendToExisting,
      maxPages: maxPages,
      fetchMissingTags: fetchMissingTags,
      cancelled: cancelled,
      confirmLargeTagLookup: confirmLargeTagLookup,
      onProgress: onProgress,
      onTagProgress: onTagProgress,
    );
  }
}

ShelfItem _makeShelfItem({
  required int id,
  required String title,
  required List<String> tags,
  int? viewedAt,
}) {
  final history = viewedAt != null
      ? ShelfHistoryRecord(
          comicId: id,
          title: title,
          cover: '',
          lastPage: 10,
          viewedAt: viewedAt,
        )
      : null;
  final download = ShelfDownloadRecord(
    id: id,
    host: 'https://example.invalid',
    cover: '',
    title: title,
    status: downloads.downloadStatusSuccess,
    coverDownload: false,
    fetchedInfo: true,
    fetchPage: true,
    pageCount: 20,
    pageDown: 20,
    deleting: false,
    coverPath: '',
    tags: tags,
  );
  final cls = classifyShelfSignals(history: history, download: download);
  return ShelfItem(
    comicId: id,
    title: title,
    coverUrl: '',
    localCoverPath: '',
    hasLocalCover: false,
    history: history,
    download: download,
    marker: ShelfMarker.empty,
    readingState: cls.readingState,
    downloadState: cls.downloadState,
    classificationBasis: cls.basis,
  );
}

RecommendLocalDataset _buildSampleDataset() {
  return buildRecommendLocalDataset(<ShelfItem>[
    _makeShelfItem(
      id: 101,
      title: '本地纯爱测试本',
      tags: const <String>['纯爱', '校园'],
      viewedAt: 1700000100000,
    ),
    _makeShelfItem(id: 102, title: '本地奇幻测试本', tags: const <String>['奇幻', '冒险']),
    _makeShelfItem(id: 103, title: '本地日常测试本', tags: const <String>['日常']),
  ]);
}

Finder _recommendScrollable() => find
    .descendant(
      of: find.byKey(recommendRankedListKey),
      matching: find.byType(Scrollable),
    )
    .first;

Future<void> _settleAndExpectNoException(
  WidgetTester tester,
  String step,
) async {
  await tester.pumpAndSettle();
  expect(
    tester.takeException(),
    isNull,
    reason: 'Unexpected exception after $step',
  );
}

Future<void> _revealInRecommendList(
  WidgetTester tester,
  Finder target, {
  required double delta,
  required String step,
}) async {
  final sheetSwitch = find.byKey(recommendEnableSwitchKey);
  if (sheetSwitch.evaluate().isNotEmpty) {
    final sheetScrollable = find.byType(Scrollable).last;
    final inSheet = find.descendant(of: sheetScrollable, matching: target);
    if (inSheet.evaluate().isEmpty) {
      try {
        await tester.scrollUntilVisible(
          inSheet,
          200,
          scrollable: sheetScrollable,
          maxScrolls: 40,
        );
      } on StateError {
        Navigator.of(tester.element(sheetSwitch)).pop();
        await _settleAndExpectNoException(tester, 'closing manage sheet');
      }
    }
    if (inSheet.evaluate().isNotEmpty) {
      await tester.ensureVisible(inSheet);
      await _settleAndExpectNoException(tester, step);
      return;
    }
  }

  if (target.evaluate().isEmpty) {
    try {
      await tester.scrollUntilVisible(
        target,
        delta,
        scrollable: _recommendScrollable(),
      );
    } on StateError {
      final manageButton = find.byKey(recommendManageSheetButtonKey);
      if (manageButton.evaluate().isEmpty) {
        await tester.scrollUntilVisible(
          manageButton,
          -240,
          scrollable: _recommendScrollable(),
          maxScrolls: 40,
        );
      }
      await tester.ensureVisible(manageButton);
      await _settleAndExpectNoException(tester, 'scrolling to manage button');
      await tester.tap(manageButton);
      await _settleAndExpectNoException(tester, 'opening manage sheet');
      if (target.evaluate().isEmpty) {
        final sheetScrollable = find.byType(Scrollable).last;
        await tester.scrollUntilVisible(
          target,
          200,
          scrollable: sheetScrollable,
          maxScrolls: 40,
        );
      }
    }
  }
  await tester.ensureVisible(target);
  await _settleAndExpectNoException(tester, step);
}

void _expectNarrowDoubleScale(WidgetTester tester, Finder target) {
  final context = tester.element(target);
  expect(MediaQuery.sizeOf(context).width, 320);
  expect(MediaQuery.textScalerOf(context).scale(14), closeTo(28, 0.001));
}

Future<void> _expectVisibleEnabledAction(
  WidgetTester tester,
  Key key,
  String label, {
  double delta = 200,
  bool checkMinBounds = false,
}) async {
  final finder = find.byKey(key);
  await _revealInRecommendList(
    tester,
    finder,
    delta: delta,
    step: 'revealing $label',
  );
  expect(finder, findsOneWidget);
  expect(
    find.descendant(of: finder, matching: find.text(label)),
    findsOneWidget,
  );
  expect(
    finder.hitTestable(),
    findsOneWidget,
    reason: '$label should be visible',
  );
  expect(
    tester.widget<ButtonStyleButton>(finder).onPressed,
    isNotNull,
    reason: '$label should be enabled',
  );
  if (checkMinBounds) {
    final size = tester.getSize(finder);
    expect(
      size.height,
      greaterThanOrEqualTo(48.0),
      reason: '$label height should be >= 48dp',
    );
    expect(
      size.width,
      greaterThanOrEqualTo(48.0),
      reason: '$label width should be >= 48dp',
    );
  }
}

void _expectMinTouchTarget(WidgetTester tester, Finder target, String label) {
  final size = tester.getSize(target);
  expect(
    size.height,
    greaterThanOrEqualTo(48.0),
    reason: '$label height should be >= 48dp',
  );
  expect(
    size.width,
    greaterThanOrEqualTo(48.0),
    reason: '$label width should be >= 48dp',
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  HttpOverrides? previousHttpOverrides;

  setUp(() {
    previousHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = _RejectHttpOverrides();
    resetContentConvertForTest();
  });

  tearDown(() {
    resetContentConvertForTest();
    HttpOverrides.global = previousHttpOverrides;
  });

  group('RecommendScreen enabled action entries and factual wording', () {
    testWidgets(
      'opt-in OFF hides discovery and insights entries, uses factual network wording, and makes zero reads or requests',
      (tester) async {
        final kv = _MemoryRecommendKv();
        final localSpy = _SpyLocalDataSource(_buildSampleDataset());
        final folderFake = _FakeOfficialFolderSource(isLoggedIn: true);
        final controller = TagRecommendController(
          store: RecommendStore(kv: kv, nowMs: () => 1700000500000),
          localDataSource: localSpy,
          folderSource: folderFake,
          now: () => DateTime.fromMillisecondsSinceEpoch(1700000500000),
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: lightTheme,
            home: RecommendScreen(controllerForTest: controller),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(recommendOptInCardKey), findsOneWidget);
        expect(find.byKey(recommendDiscoveryButtonKey), findsNothing);
        expect(find.byKey(recommendInsightsButtonKey), findsNothing);
        expect(find.text('个性发现'), findsNothing);
        expect(find.text('发现新作'), findsNothing);
        expect(find.text('偏好分析'), findsNothing);
        expect(find.textContaining('默认离线排序'), findsOneWidget);
        expect(find.textContaining('不会后台运行'), findsOneWidget);
        expect(find.textContaining('发现检索和收藏夹分析都要在你确认后才联网'), findsOneWidget);
        expect(localSpy.loadCalls, 0);
        expect(folderFake.listCalls, 0);
        expect(folderFake.fetchCalls, isEmpty);
        expect(kv.writeCalls, 0);

        await tester.tap(find.byKey(recommendOptInEnableButtonKey));
        await tester.pumpAndSettle();

        expect(controller.isEnabled, isTrue);
        expect(find.byKey(recommendDiscoveryButtonKey), findsOneWidget);
        expect(find.byKey(recommendInsightsButtonKey), findsOneWidget);
        expect(find.text('个性发现'), findsOneWidget);
        expect(find.text('发现新作'), findsNothing);
        expect(find.text('偏好分析'), findsOneWidget);
        await _revealInRecommendList(
          tester,
          find.byKey(recommendOfficialFolderButtonKey),
          delta: 200,
          step: 'revealing official folder button',
        );
        expect(find.byKey(recommendOfficialFolderButtonKey), findsOneWidget);
        await _revealInRecommendList(
          tester,
          find.byKey(recommendPasteImportButtonKey),
          delta: 200,
          step: 'revealing paste import button',
        );
        expect(find.byKey(recommendPasteImportButtonKey), findsOneWidget);
        await _revealInRecommendList(
          tester,
          find.byKey(recommendClearDisableButtonKey),
          delta: 200,
          step: 'revealing clear disable button',
        );
        expect(find.byKey(recommendClearDisableButtonKey), findsOneWidget);
        await _revealInRecommendList(
          tester,
          find.byKey(recommendEnableSwitchKey),
          delta: -200,
          step: 'returning to top header',
        );
        expect(find.textContaining('默认离线排序'), findsOneWidget);
        expect(folderFake.listCalls, 0);
        expect(folderFake.fetchCalls, isEmpty);
      },
    );

    testWidgets(
      'enabled actions push RecommendDiscoveryScreen and PreferenceInsightsScreen with zero automatic network',
      (tester) async {
        final kv = _MemoryRecommendKv();
        final localSpy = _SpyLocalDataSource(_buildSampleDataset());
        final folderFake = _FakeOfficialFolderSource(isLoggedIn: false);
        final controller = TagRecommendController(
          store: RecommendStore(kv: kv, nowMs: () => 1700000500000),
          localDataSource: localSpy,
          folderSource: folderFake,
          now: () => DateTime.fromMillisecondsSinceEpoch(1700000500000),
        );
        await controller.setEnabled(true);

        await tester.pumpWidget(
          MaterialApp(
            theme: lightTheme,
            home: RecommendScreen(controllerForTest: controller),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(recommendDiscoveryButtonKey));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(find.byType(RecommendDiscoveryScreen), findsOneWidget);
        expect(tester.takeException(), isNull);
        expect(folderFake.listCalls, 0);
        expect(folderFake.fetchCalls, isEmpty);

        Navigator.of(
          tester.element(find.byType(RecommendDiscoveryScreen)),
        ).pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(find.byType(RecommendScreen), findsOneWidget);

        await tester.tap(find.byKey(recommendInsightsButtonKey));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(find.byType(PreferenceInsightsScreen), findsOneWidget);
        expect(tester.takeException(), isNull);
        expect(folderFake.listCalls, 0);
        expect(folderFake.fetchCalls, isEmpty);

        Navigator.of(
          tester.element(find.byType(PreferenceInsightsScreen)),
        ).pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(find.byType(RecommendScreen), findsOneWidget);
      },
    );
  });

  group('Official folder dialog whole-folder default and quick modes', () {
    testWidgets(
      'latest-N scope is discoverable, accepts a custom count, and does not scan before confirmation',
      (tester) async {
        final folderFake = _FakeOfficialFolderSource(
          isLoggedIn: true,
          folders: const <FavoritesPartitionDto>[
            FavoritesPartitionDto(id: 42, name: '精选'),
          ],
        );
        final controller = TagRecommendController(
          store: RecommendStore(
            kv: _MemoryRecommendKv(),
            nowMs: () => 1700000600000,
          ),
          localDataSource: _SpyLocalDataSource(_buildSampleDataset()),
          folderSource: folderFake,
          now: () => DateTime.fromMillisecondsSinceEpoch(1700000600000),
        );
        await controller.setEnabled(true);
        await tester.pumpWidget(
          MaterialApp(
            theme: lightTheme,
            home: RecommendScreen(controllerForTest: controller),
          ),
        );
        await tester.pumpAndSettle();
        await _revealInRecommendList(
          tester,
          find.byKey(recommendOfficialFolderButtonKey),
          delta: 200,
          step: 'revealing official folder button',
        );
        await tester.tap(find.byKey(recommendOfficialFolderButtonKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('RECOMMEND_FOLDER_OPT_42')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(recommendFolderChooseNextKey));
        await tester.pumpAndSettle();

        expect(find.byKey(recommendFolderRangeAllKey), findsOneWidget);
        expect(find.byKey(recommendFolderRangeLatestKey), findsOneWidget);
        expect(find.byKey(recommendFolderFetchTagsKey), findsOneWidget);
        expect(
          tester
              .widget<CheckboxListTile>(find.byKey(recommendFolderFetchTagsKey))
              .value,
          isTrue,
        );
        await tester.tap(find.byKey(recommendFolderRangeLatestKey));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(recommendFolderLatestCountFieldKey),
          '12',
        );
        await tester.pumpAndSettle();
        expect(find.text('异步分析最近 12 本'), findsOneWidget);
        expect(folderFake.fetchCalls, isEmpty);
        expect(find.byKey(recommendFolderProgressKey), findsNothing);
      },
    );

    testWidgets(
      'empty and zero latest counts show inline validation; valid edits update the label without scanning',
      (tester) async {
        final folderFake = _FakeOfficialFolderSource(
          isLoggedIn: true,
          folders: const <FavoritesPartitionDto>[
            FavoritesPartitionDto(id: 42, name: '精选'),
          ],
        );
        final controller = TagRecommendController(
          store: RecommendStore(
            kv: _MemoryRecommendKv(),
            nowMs: () => 1700000600000,
          ),
          localDataSource: _SpyLocalDataSource(_buildSampleDataset()),
          folderSource: folderFake,
          now: () => DateTime.fromMillisecondsSinceEpoch(1700000600000),
        );
        await controller.setEnabled(true);
        await tester.pumpWidget(
          MaterialApp(
            theme: lightTheme,
            home: RecommendScreen(controllerForTest: controller),
          ),
        );
        await tester.pumpAndSettle();
        await _revealInRecommendList(
          tester,
          find.byKey(recommendOfficialFolderButtonKey),
          delta: 200,
          step: 'revealing official folder button',
        );
        await tester.tap(find.byKey(recommendOfficialFolderButtonKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('RECOMMEND_FOLDER_OPT_42')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(recommendFolderChooseNextKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(recommendFolderRangeLatestKey));
        await tester.pumpAndSettle();

        final countField = find.byKey(recommendFolderLatestCountFieldKey);
        await tester.enterText(countField, '');
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(recommendFolderConfirmFetchKey));
        await tester.pumpAndSettle();
        expect(
          tester.widget<TextField>(countField).decoration!.errorText,
          isNotNull,
        );
        expect(folderFake.fetchCalls, isEmpty);

        await tester.enterText(countField, '0');
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(recommendFolderConfirmFetchKey));
        await tester.pumpAndSettle();
        expect(
          tester.widget<TextField>(countField).decoration!.errorText,
          isNotNull,
        );
        expect(folderFake.fetchCalls, isEmpty);

        await tester.enterText(countField, '12');
        await tester.pumpAndSettle();
        expect(find.text('异步分析最近 12 本'), findsOneWidget);
        expect(folderFake.fetchCalls, isEmpty);
        expect(find.byKey(recommendFolderProgressKey), findsNothing);
      },
    );

    testWidgets(
      'whole-shelf latest-N confirmation persists the bounded scope and avoids exhaustive wording',
      (tester) async {
        final folderFake = _FakeOfficialFolderSource(
          isLoggedIn: true,
          folders: const <FavoritesPartitionDto>[
            FavoritesPartitionDto(id: 42, name: '精选'),
          ],
          pages: const <String, FetchComicResult>{
            '0:1': FetchComicResult(
              comics: <ComicSimple>[
                ComicSimple(
                  id: 101,
                  cover: '',
                  title: '本地纯爱测试本',
                  favouriteId: 1,
                ),
                ComicSimple(
                  id: 9901,
                  cover: '',
                  title: '范围内缺标签',
                  favouriteId: 2,
                ),
                ComicSimple(id: 102, cover: '', title: '范围外作品', favouriteId: 3),
              ],
              currentPage: 1,
              maxPage: 4,
            ),
          },
        );
        final controller = TagRecommendController(
          store: RecommendStore(
            kv: _MemoryRecommendKv(),
            nowMs: () => 1700000600000,
          ),
          localDataSource: _SpyLocalDataSource(_buildSampleDataset()),
          folderSource: folderFake,
          now: () => DateTime.fromMillisecondsSinceEpoch(1700000600000),
        );
        await controller.setEnabled(true);
        await tester.pumpWidget(
          MaterialApp(
            theme: lightTheme,
            home: RecommendScreen(controllerForTest: controller),
          ),
        );
        await tester.pumpAndSettle();
        await _revealInRecommendList(
          tester,
          find.byKey(recommendOfficialFolderButtonKey),
          delta: 200,
          step: 'revealing official folder button',
        );
        await tester.tap(find.byKey(recommendOfficialFolderButtonKey));
        await tester.pumpAndSettle();
        expect(find.text('整个书架'), findsOneWidget);
        await tester.tap(find.byKey(const Key('RECOMMEND_FOLDER_OPT_0')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(recommendFolderChooseNextKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(recommendFolderRangeLatestKey));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(recommendFolderLatestCountFieldKey),
          '2',
        );
        await tester.pumpAndSettle();

        expect(folderFake.fetchCalls, isEmpty);
        expect(find.text('异步分析最近 2 本'), findsOneWidget);
        await tester.tap(find.byKey(recommendFolderConfirmFetchKey));
        await tester.pumpAndSettle();

        expect(folderFake.fetchCalls, equals(const <(int, int)>[(0, 1)]));
        final snapshot = controller.storedState.folderSnapshot!;
        expect(snapshot.folderId, 0);
        expect(snapshot.wholeFolder, isTrue);
        expect(snapshot.maxBooks, 2);
        expect(snapshot.taggedWorkIds, equals(const <int>[101]));
        expect(snapshot.missingTagCount, 1);
        expect(snapshot.totalFetchedCount, 2);
        expect(
          find.descendant(
            of: find.byKey(recommendFolderTaskCardKey),
            matching: find.textContaining('异步分析已完成'),
          ),
          findsOneWidget,
        );
        await _revealInRecommendList(
          tester,
          find.byKey(recommendFolderSnapshotCardKey),
          delta: 200,
          step: 'revealing folder snapshot card',
        );
        expect(
          find.descendant(
            of: find.byKey(recommendFolderSnapshotCardKey),
            matching: find.text('限量分析 · 最近 2 本'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(recommendFolderSnapshotCardKey),
            matching: find.text('全部 · 最近 2 本'),
          ),
          findsOneWidget,
        );
        expect(find.textContaining('最多 2 本'), findsNothing);
        expect(find.textContaining('已完成整个书架分析'), findsNothing);

        // A short shelf must report the actual captured count, not the requested cap.
        folderFake.onFetchPage = (_, page) async => const FetchComicResult(
          comics: <ComicSimple>[
            ComicSimple(id: 101, cover: '', title: '本地纯爱测试本', favouriteId: 1),
          ],
          currentPage: 1,
          maxPage: 1,
        );
        await tester.tap(find.byKey(recommendOfficialFolderButtonKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('RECOMMEND_FOLDER_OPT_0')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(recommendFolderChooseNextKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(recommendFolderRangeLatestKey));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(recommendFolderLatestCountFieldKey),
          '2',
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(recommendFolderConfirmFetchKey));
        await tester.pumpAndSettle();

        final shortShelfSnapshot = controller.storedState.folderSnapshot!;
        expect(shortShelfSnapshot.maxBooks, 2);
        expect(shortShelfSnapshot.totalFetchedCount, 1);
        await _revealInRecommendList(
          tester,
          find.byKey(recommendFolderSnapshotCardKey),
          delta: 200,
          step: 'revealing short shelf snapshot card',
        );
        expect(
          find.descendant(
            of: find.byKey(recommendFolderSnapshotCardKey),
            matching: find.text('限量分析 · 最近 1 本'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(recommendFolderSnapshotCardKey),
            matching: find.text('全部 · 最近 1 本'),
          ),
          findsOneWidget,
        );
        expect(find.textContaining('最多 2 本'), findsNothing);
      },
    );

    testWidgets(
      'defaults to whole folder and supports explicit single-page and 5-page batch from next page for matching folder',
      (tester) async {
        final kv = _MemoryRecommendKv();
        final folderFake = _FakeOfficialFolderSource(
          isLoggedIn: true,
          folders: const <FavoritesPartitionDto>[
            FavoritesPartitionDto(id: 42, name: '精选'),
            FavoritesPartitionDto(id: 99, name: '其他'),
          ],
          pages: <String, FetchComicResult>{
            '42:1': const FetchComicResult(
              comics: <ComicSimple>[
                ComicSimple(id: 101, cover: '', title: '本1', favouriteId: 1),
                ComicSimple(id: 9001, cover: '', title: '缺标签', favouriteId: 2),
              ],
              currentPage: 1,
              maxPage: 7,
            ),
          },
        );
        final controller = _SpyBatchRecommendController(
          store: RecommendStore(kv: kv, nowMs: () => 1700000600000),
          localDataSource: _SpyLocalDataSource(_buildSampleDataset()),
          folderSource: folderFake,
          now: () => DateTime.fromMillisecondsSinceEpoch(1700000600000),
          passSinglePageCallsToSuper: true,
          onBatchCall: (call) async {
            call.onProgress?.call(call.startPage, 7);
            return RecommendFolderSnapshot(
              folderId: call.folderId,
              folderName: call.folderName,
              taggedWorkIds: const <int>[101, 102],
              missingTagCount: 3,
              fetchedPages: 6,
              maxPage: 7,
              capturedAtMs: 1700000600000,
            );
          },
        );
        await controller.setEnabled(true);

        await tester.pumpWidget(
          MaterialApp(
            theme: lightTheme,
            home: RecommendScreen(controllerForTest: controller),
          ),
        );
        await tester.pumpAndSettle();

        // 1. Fresh folder: default is whole-folder analysis with tag fetch ON.
        await _revealInRecommendList(
          tester,
          find.byKey(recommendOfficialFolderButtonKey),
          delta: 200,
          step: 'revealing official folder button',
        );
        await tester.tap(find.byKey(recommendOfficialFolderButtonKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('RECOMMEND_FOLDER_OPT_42')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(recommendFolderChooseNextKey));
        await tester.pumpAndSettle();

        expect(find.byKey(recommendFolderConfirmViewKey), findsOneWidget);
        expect(find.byKey(recommendFolderModeAllKey), findsOneWidget);
        expect(find.byKey(recommendFolderFetchTagsKey), findsOneWidget);
        expect(
          tester
              .widget<CheckboxListTile>(find.byKey(recommendFolderFetchTagsKey))
              .value,
          isTrue,
        );
        expect(find.byKey(recommendFolderContinueToggleKey), findsNothing);
        expect(find.text('整个收藏夹'), findsOneWidget);
        expect(find.text('单页'), findsOneWidget);
        expect(find.text('最多 5 页'), findsOneWidget);
        expect(find.text('开始异步分析'), findsOneWidget);

        // Explicitly select single-page quick mode (page 1 only).
        await tester.tap(find.byKey(recommendFolderModeSingleKey));
        await tester.pumpAndSettle();
        expect(find.byKey(recommendFolderFetchTagsKey), findsOneWidget);
        expect(
          tester
              .widget<CheckboxListTile>(find.byKey(recommendFolderFetchTagsKey))
              .value,
          isTrue,
        );
        expect(find.text('异步分析第 1 页'), findsOneWidget);

        await tester.tap(find.byKey(recommendFolderConfirmFetchKey));
        await tester.pumpAndSettle();
        expect(folderFake.fetchCalls, equals(const <(int, int)>[(42, 1)]));
        expect(controller.batchCalls, hasLength(1));
        final singleCall = controller.batchCalls.single;
        expect(singleCall.folderId, 42);
        expect(singleCall.folderName, '精选');
        expect(singleCall.startPage, 1);
        expect(singleCall.appendToExisting, isFalse);
        expect(singleCall.maxPages, 1);
        expect(singleCall.cancelled, isNotNull);

        // 2. Re-open for matching folder 42 (1/7 fetched): still defaults to
        //    whole folder; switching to quick modes reveals continue toggle.
        await _revealInRecommendList(
          tester,
          find.byKey(recommendOfficialFolderButtonKey),
          delta: 200,
          step: 'revealing official folder button',
        );
        await tester.tap(find.byKey(recommendOfficialFolderButtonKey));
        await tester.pumpAndSettle();
        expect(find.textContaining('已读 1/7 页'), findsOneWidget);
        await tester.tap(find.byKey(const Key('RECOMMEND_FOLDER_OPT_42')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(recommendFolderChooseNextKey));
        await tester.pumpAndSettle();

        expect(find.byKey(recommendFolderContinueToggleKey), findsNothing);
        expect(find.text('开始异步分析'), findsOneWidget);

        await tester.tap(find.byKey(recommendFolderModeSingleKey));
        await tester.pumpAndSettle();
        expect(find.byKey(recommendFolderContinueToggleKey), findsOneWidget);
        expect(find.text('异步分析第 2 页'), findsOneWidget);

        await tester.tap(find.byKey(recommendFolderModeBatchKey));
        await tester.pumpAndSettle();
        expect(find.text('异步分析第 2–6 页'), findsOneWidget);

        // Unchecking continue switches confirmed range back to 1-5.
        await tester.tap(find.byKey(recommendFolderContinueToggleKey));
        await tester.pumpAndSettle();
        expect(find.text('异步分析第 1–5 页'), findsOneWidget);

        // Re-check continue -> 2-6 and confirm batch capture.
        await tester.tap(find.byKey(recommendFolderContinueToggleKey));
        await tester.pumpAndSettle();
        expect(find.text('异步分析第 2–6 页'), findsOneWidget);

        await tester.tap(find.byKey(recommendFolderConfirmFetchKey));
        await tester.pumpAndSettle();

        expect(controller.batchCalls, hasLength(2));
        final call = controller.batchCalls.last;
        expect(call.folderId, 42);
        expect(call.folderName, '精选');
        expect(call.startPage, 2);
        expect(call.appendToExisting, isTrue);
        expect(call.maxPages, recommendFolderBatchMaxPages);
        expect(call.cancelled, isNotNull);
        expect(call.onProgress, isNotNull);
        expect(
          find.descendant(
            of: find.byKey(recommendFolderTaskCardKey),
            matching: find.textContaining('异步分析已完成'),
          ),
          findsOneWidget,
        );
        await _revealInRecommendList(
          tester,
          find.byKey(recommendFolderSnapshotCardKey),
          delta: 200,
          step: 'revealing partial folder snapshot card',
        );
        expect(find.textContaining('部分'), findsWidgets);
        expect(controller.folderAnalysisTask?.pagesDone, 6);
        expect(controller.folderAnalysisTask?.maxPage, 7);
      },
    );

    testWidgets(
      'batch mode shows progress, cancels cleanly without stale updates, and reports session errors',
      (tester) async {
        final kv = _MemoryRecommendKv();
        final folderFake = _FakeOfficialFolderSource(
          isLoggedIn: true,
          folders: const <FavoritesPartitionDto>[
            FavoritesPartitionDto(id: 42, name: '精选'),
          ],
        );
        late Completer<RecommendFolderSnapshot> pendingBatch;
        late _RecordedBatchCall activeCall;

        final controller = _SpyBatchRecommendController(
          store: RecommendStore(kv: kv, nowMs: () => 1700000650000),
          localDataSource: _SpyLocalDataSource(_buildSampleDataset()),
          folderSource: folderFake,
          now: () => DateTime.fromMillisecondsSinceEpoch(1700000650000),
          onBatchCall: (call) {
            activeCall = call;
            pendingBatch = Completer<RecommendFolderSnapshot>();
            return pendingBatch.future;
          },
        );
        await controller.setEnabled(true);

        await tester.pumpWidget(
          MaterialApp(
            theme: lightTheme,
            home: RecommendScreen(controllerForTest: controller),
          ),
        );
        await tester.pumpAndSettle();

        // 1. User starts batch capture, sees live progress, then cancels.
        await _revealInRecommendList(
          tester,
          find.byKey(recommendOfficialFolderButtonKey),
          delta: 200,
          step: 'revealing official folder button',
        );
        await tester.tap(find.byKey(recommendOfficialFolderButtonKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('RECOMMEND_FOLDER_OPT_42')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(recommendFolderChooseNextKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(recommendFolderModeBatchKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(recommendFolderConfirmFetchKey));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));

        expect(find.byKey(recommendFolderConfirmViewKey), findsNothing);
        expect(find.byKey(recommendFolderTaskCardKey), findsOneWidget);
        expect(find.byKey(recommendFolderTaskCancelKey), findsOneWidget);
        expect(find.text('取消任务'), findsOneWidget);
        expect(activeCall.cancelled!(), isFalse);

        activeCall.onProgress!(2, 6);
        await tester.pump();
        expect(
          find.descendant(
            of: find.byKey(recommendFolderTaskCardKey),
            matching: find.textContaining('已完成 2/6 页'),
          ),
          findsOneWidget,
        );

        await tester.tap(find.byKey(recommendFolderTaskCancelKey));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        expect(activeCall.cancelled!(), isTrue);
        expect(
          find.descendant(
            of: find.byKey(recommendFolderTaskCardKey),
            matching: find.textContaining('异步分析已取消'),
          ),
          findsOneWidget,
        );

        // Late progress and cancellation exception after cancelling must not
        // crash or show stale completed summaries.
        activeCall.onProgress!(3, 6);
        pendingBatch.completeError(
          const RecommendFolderSessionChangedException(),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.textContaining('异步分析已完成'), findsNothing);
        expect(find.textContaining('已完成部分分析'), findsNothing);
        expect(find.textContaining('已完成整个收藏夹分析'), findsNothing);

        // 2. Session change surfaces login-expired state on the task card.
        await _revealInRecommendList(
          tester,
          find.byKey(recommendOfficialFolderButtonKey),
          delta: 200,
          step: 'revealing official folder button',
        );
        await tester.tap(find.byKey(recommendOfficialFolderButtonKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('RECOMMEND_FOLDER_OPT_42')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(recommendFolderChooseNextKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(recommendFolderModeBatchKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(recommendFolderConfirmFetchKey));
        await tester.pump();

        pendingBatch.completeError(
          const RecommendFolderSessionChangedException(),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(recommendFolderTaskCardKey), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(recommendFolderTaskCardKey),
            matching: find.textContaining('登录已失效'),
          ),
          findsOneWidget,
        );
        final retryBtn = tester.widget<FilledButton>(
          find.byKey(recommendFolderTaskRetryKey),
        );
        expect(retryBtn.onPressed, isNotNull);
      },
    );

    testWidgets(
      'single-page and batch captures abort without writes on cancel, closing, or account change and validate single-page metadata',
      (tester) async {
        final kv = _MemoryRecommendKv();
        final folderFake = _FakeOfficialFolderSource(
          isLoggedIn: true,
          folders: const <FavoritesPartitionDto>[
            FavoritesPartitionDto(id: 42, name: '精选'),
          ],
        );
        final controller = TagRecommendController(
          store: RecommendStore(kv: kv, nowMs: () => 1700000680000),
          localDataSource: _SpyLocalDataSource(_buildSampleDataset()),
          folderSource: folderFake,
          now: () => DateTime.fromMillisecondsSinceEpoch(1700000680000),
        );
        await controller.setEnabled(true);

        await tester.pumpWidget(
          MaterialApp(
            theme: lightTheme,
            home: RecommendScreen(controllerForTest: controller),
          ),
        );
        await tester.pumpAndSettle();
        final nonTaskWritesBefore = kv.nonTaskWriteCalls;

        Future<void> openConfirm({required bool batch}) async {
          folderFake.fetchCalls.clear();
          await _revealInRecommendList(
            tester,
            find.byKey(recommendOfficialFolderButtonKey),
            delta: 200,
            step: 'revealing official folder button',
          );
          await tester.tap(find.byKey(recommendOfficialFolderButtonKey));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const Key('RECOMMEND_FOLDER_OPT_42')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(recommendFolderChooseNextKey));
          await tester.pumpAndSettle();
          if (batch) {
            await tester.tap(find.byKey(recommendFolderModeBatchKey));
          } else {
            await tester.tap(find.byKey(recommendFolderModeSingleKey));
          }
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(recommendFolderConfirmFetchKey));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 350));
        }

        Completer<FetchComicResult> holdNextFetch() {
          final pending = Completer<FetchComicResult>();
          folderFake.onFetchPage = (_, _) => pending.future;
          return pending;
        }

        const validPage = FetchComicResult(
          comics: <ComicSimple>[
            ComicSimple(id: 101, cover: '', title: '本1', favouriteId: 1),
          ],
          currentPage: 1,
          maxPage: 7,
        );

        // 1. Single-page task cancel: late page result must not write snapshot.
        var pending = holdNextFetch();
        await openConfirm(batch: false);
        expect(find.byKey(recommendFolderConfirmViewKey), findsNothing);
        expect(find.byKey(recommendFolderTaskCardKey), findsOneWidget);
        expect(find.byKey(recommendFolderTaskCancelKey), findsOneWidget);
        expect(folderFake.fetchCalls, equals(const <(int, int)>[(42, 1)]));
        await tester.tap(find.byKey(recommendFolderTaskCancelKey));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(
          find.descendant(
            of: find.byKey(recommendFolderTaskCardKey),
            matching: find.textContaining('异步分析已取消'),
          ),
          findsOneWidget,
        );
        pending.complete(validPage);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(controller.storedState.folderSnapshot, isNull);
        expect(kv.nonTaskWriteCalls, nonTaskWritesBefore);
        expect(find.textContaining('异步分析已完成'), findsNothing);
        expect(find.textContaining('已完成部分分析'), findsNothing);
        expect(find.textContaining('已完成整个收藏夹分析'), findsNothing);

        // 2. Closing the confirm dialog before confirmation makes no requests.
        folderFake.fetchCalls.clear();
        await _revealInRecommendList(
          tester,
          find.byKey(recommendOfficialFolderButtonKey),
          delta: 200,
          step: 'revealing official folder button',
        );
        await tester.tap(find.byKey(recommendOfficialFolderButtonKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('RECOMMEND_FOLDER_OPT_42')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(recommendFolderChooseNextKey));
        await tester.pumpAndSettle();
        Navigator.of(
          tester.element(find.byKey(recommendFolderConfirmViewKey)),
        ).pop();
        await tester.pumpAndSettle();
        expect(find.byKey(recommendFolderConfirmViewKey), findsNothing);
        expect(folderFake.fetchCalls, isEmpty);
        expect(controller.storedState.folderSnapshot, isNull);
        expect(kv.nonTaskWriteCalls, nonTaskWritesBefore);

        // 3. Single-page page-metadata mismatch is rejected before any snapshot write.
        pending = holdNextFetch();
        await openConfirm(batch: false);
        expect(folderFake.fetchCalls, equals(const <(int, int)>[(42, 1)]));
        pending.complete(
          const FetchComicResult(
            comics: <ComicSimple>[
              ComicSimple(id: 101, cover: '', title: '本1', favouriteId: 1),
            ],
            currentPage: 2,
            maxPage: 7,
          ),
        );
        await tester.pumpAndSettle();
        expect(
          controller.folderAnalysisTask?.stage,
          FolderAnalysisStage.failed,
        );
        expect(
          find.descendant(
            of: find.byKey(recommendFolderTaskCardKey),
            matching: find.textContaining('错误'),
          ),
          findsOneWidget,
        );
        expect(controller.storedState.folderSnapshot, isNull);
        expect(kv.nonTaskWriteCalls, nonTaskWritesBefore);
        await _revealInRecommendList(
          tester,
          find.byKey(recommendFolderTaskDismissKey),
          delta: -200,
          step: 'revealing task dismiss button',
        );
        await tester.tap(find.byKey(recommendFolderTaskDismissKey));
        await tester.pumpAndSettle();

        // 4. Account/session change mid-flight aborts single-page capture.
        pending = holdNextFetch();
        await openConfirm(batch: false);
        expect(folderFake.fetchCalls, equals(const <(int, int)>[(42, 1)]));
        folderFake.sessionScopeKey =
            'https://example.invalid|success|other_user';
        pending.complete(validPage);
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byKey(recommendFolderTaskCardKey),
            matching: find.textContaining('登录已失效'),
          ),
          findsOneWidget,
        );
        expect(controller.storedState.folderSnapshot, isNull);
        expect(kv.nonTaskWriteCalls, nonTaskWritesBefore);
        folderFake.sessionScopeKey =
            'https://example.invalid|success|synthetic_user';
        await _revealInRecommendList(
          tester,
          find.byKey(recommendFolderTaskDismissKey),
          delta: -200,
          step: 'revealing task dismiss button',
        );
        await tester.tap(find.byKey(recommendFolderTaskDismissKey));
        await tester.pumpAndSettle();

        // 5. Multi-page task cancel: late completion stops before page 2.
        pending = holdNextFetch();
        await openConfirm(batch: true);
        expect(find.byKey(recommendFolderTaskCardKey), findsOneWidget);
        expect(find.byKey(recommendFolderTaskCancelKey), findsOneWidget);
        expect(folderFake.fetchCalls, equals(const <(int, int)>[(42, 1)]));
        await tester.ensureVisible(find.byKey(recommendFolderTaskCancelKey));
        await tester.pump();
        await tester.tap(find.byKey(recommendFolderTaskCancelKey));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(
          find.descendant(
            of: find.byKey(recommendFolderTaskCardKey),
            matching: find.textContaining('异步分析已取消'),
          ),
          findsOneWidget,
        );
        pending.complete(validPage);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(folderFake.fetchCalls, equals(const <(int, int)>[(42, 1)]));
        expect(controller.storedState.folderSnapshot, isNull);
        expect(kv.nonTaskWriteCalls, nonTaskWritesBefore);
      },
    );
  });

  group('End-to-end batch integration and narrow-screen accessibility', () {
    testWidgets(
      'real TagRecommendController batch capture from next page caps at 5 pages and preserves single-page next control',
      (tester) async {
        final kv = _MemoryRecommendKv();
        final pages = <String, FetchComicResult>{
          for (var p = 1; p <= 8; p++)
            '42:$p': FetchComicResult(
              comics: <ComicSimple>[
                if (p == 1)
                  const ComicSimple(
                    id: 101,
                    cover: '',
                    title: '纯爱本',
                    favouriteId: 1,
                  ),
                if (p == 4)
                  const ComicSimple(
                    id: 102,
                    cover: '',
                    title: '奇幻本',
                    favouriteId: 4,
                  ),
                if (p == 7)
                  const ComicSimple(
                    id: 103,
                    cover: '',
                    title: '日常本',
                    favouriteId: 7,
                  ),
                ComicSimple(
                  id: 9100 + p,
                  cover: '',
                  title: '缺标签$p',
                  favouriteId: 100 + p,
                ),
              ],
              currentPage: p,
              maxPage: 8,
            ),
        };
        final folderFake = _FakeOfficialFolderSource(
          isLoggedIn: true,
          folders: const <FavoritesPartitionDto>[
            FavoritesPartitionDto(id: 42, name: '长收藏夹'),
          ],
          pages: pages,
        );
        final controller = TagRecommendController(
          store: RecommendStore(kv: kv, nowMs: () => 1700000700000),
          localDataSource: _SpyLocalDataSource(_buildSampleDataset()),
          folderSource: folderFake,
          now: () => DateTime.fromMillisecondsSinceEpoch(1700000700000),
        );
        await controller.setEnabled(true);

        await tester.pumpWidget(
          MaterialApp(
            theme: lightTheme,
            home: RecommendScreen(controllerForTest: controller),
          ),
        );
        await tester.pumpAndSettle();

        // Capture page 1 via explicit single-page quick mode.
        await _revealInRecommendList(
          tester,
          find.byKey(recommendOfficialFolderButtonKey),
          delta: 200,
          step: 'revealing official folder button',
        );
        await tester.tap(find.byKey(recommendOfficialFolderButtonKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('RECOMMEND_FOLDER_OPT_42')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(recommendFolderChooseNextKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(recommendFolderModeSingleKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(recommendFolderConfirmFetchKey));
        await tester.pumpAndSettle();
        expect(folderFake.fetchCalls, equals(const <(int, int)>[(42, 1)]));

        // Continue from page 2 with batch up to 5 pages -> fetches pages 2..6.
        await _revealInRecommendList(
          tester,
          find.byKey(recommendOfficialFolderButtonKey),
          delta: 200,
          step: 'revealing official folder button',
        );
        await tester.tap(find.byKey(recommendOfficialFolderButtonKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('RECOMMEND_FOLDER_OPT_42')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(recommendFolderChooseNextKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(recommendFolderModeBatchKey));
        await tester.pumpAndSettle();
        expect(find.text('异步分析第 2–6 页'), findsOneWidget);

        await tester.tap(find.byKey(recommendFolderConfirmFetchKey));
        await tester.pumpAndSettle();

        expect(
          folderFake.fetchCalls,
          equals(const <(int, int)>[
            (42, 1),
            (42, 2),
            (42, 3),
            (42, 4),
            (42, 5),
            (42, 6),
          ]),
        );
        final afterBatch = controller.storedState.folderSnapshot!;
        expect(afterBatch.fetchedPages, 6);
        expect(afterBatch.maxPage, 8);
        expect(afterBatch.taggedWorkIds, equals(const <int>[101, 102]));

        // Single-page next-page control on summary card still works for page 7.
        await _revealInRecommendList(
          tester,
          find.byKey(recommendFolderNextPageButtonKey),
          delta: 200,
          step: 'revealing next page button',
        );
        expect(find.byKey(recommendFolderNextPageButtonKey), findsOneWidget);
        await tester.tap(find.byKey(recommendFolderNextPageButtonKey));
        await tester.pumpAndSettle();
        await tester.tap(find.text('确认读取'));
        await tester.pumpAndSettle();

        expect(
          folderFake.fetchCalls,
          equals(const <(int, int)>[
            (42, 1),
            (42, 2),
            (42, 3),
            (42, 4),
            (42, 5),
            (42, 6),
            (42, 7),
          ]),
        );
        expect(
          controller.storedState.folderSnapshot!.taggedWorkIds,
          equals(const <int>[101, 102, 103]),
        );
      },
    );

    testWidgets(
      '320dp narrow screen at 2.0x text scale renders actions and batch confirm view cleanly in light and dark themes',
      (tester) async {
        tester.view.physicalSize = const Size(320, 568);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final kv = _MemoryRecommendKv();
        final folderFake = _FakeOfficialFolderSource(
          isLoggedIn: true,
          folders: const <FavoritesPartitionDto>[
            FavoritesPartitionDto(id: 42, name: '窄屏测试目录'),
          ],
          pages: const <String, FetchComicResult>{
            '42:1': FetchComicResult(
              comics: <ComicSimple>[
                ComicSimple(id: 101, cover: '', title: '纯爱本', favouriteId: 1),
              ],
              currentPage: 1,
              maxPage: 7,
            ),
          },
        );
        final controller = TagRecommendController(
          store: RecommendStore(kv: kv, nowMs: () => 1700000800000),
          localDataSource: _SpyLocalDataSource(_buildSampleDataset()),
          folderSource: folderFake,
          now: () => DateTime.fromMillisecondsSinceEpoch(1700000800000),
        );
        await controller.setEnabled(true);
        await controller.captureOfficialFolderBatch(
          folderId: 42,
          folderName: '窄屏测试目录',
          startPage: 1,
          appendToExisting: false,
          maxPages: 1,
        );

        const importChannel = MethodChannel(
          'wnacg/test_recommend_actions_import',
        );
        var importCalls = 0;
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          importChannel,
          (call) async {
            expect(call.method, jmPreferencesPickMethod);
            importCalls++;
            return null; // Cancel the synthetic Android picker.
          },
        );
        addTearDown(() {
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            importChannel,
            null,
          );
        });
        final importer = JmPreferenceImporter(
          channel: importChannel,
          isAndroid: () => true,
        );
        final openedIds = <int>[];

        for (final theme in <ThemeData>[lightTheme!, darkTheme!]) {
          openedIds.clear();
          await tester.pumpWidget(
            MaterialApp(
              key: UniqueKey(),
              theme: theme,
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: const TextScaler.linear(2.0)),
                child: child!,
              ),
              home: RecommendScreen(
                controllerForTest: controller,
                jmImporterForTest: importer,
                onOpenItemForTest: (_, item) => openedIds.add(item.comicId),
              ),
            ),
          );
          await _settleAndExpectNoException(tester, 'initial narrow render');
          _expectNarrowDoubleScale(tester, find.byKey(recommendRankedListKey));
          expect(find.byKey(recommendManageSheetButtonKey), findsOneWidget);

          // Action entries stay visible, enabled, >=48dp, and keep factual copy.
          await _expectVisibleEnabledAction(
            tester,
            recommendDiscoveryButtonKey,
            '个性发现',
            checkMinBounds: true,
          );
          await _expectVisibleEnabledAction(
            tester,
            recommendInsightsButtonKey,
            '偏好分析',
            checkMinBounds: true,
          );
          await _expectVisibleEnabledAction(
            tester,
            recommendOfficialFolderButtonKey,
            '选择收藏夹',
            checkMinBounds: true,
          );
          await _expectVisibleEnabledAction(
            tester,
            recommendJmImportButtonKey,
            '从其他应用导入标签',
            checkMinBounds: true,
          );
          await _expectVisibleEnabledAction(
            tester,
            recommendPasteImportButtonKey,
            '粘贴标签',
            checkMinBounds: true,
          );
          await _expectVisibleEnabledAction(
            tester,
            recommendClearDisableButtonKey,
            '清空并关闭',
            checkMinBounds: true,
          );

          // New headers push the ranked card beyond the initial cache extent;
          // scroll to mount it and verify it is on-screen before tapping.
          final firstItem = find.byKey(const Key('RECOMMEND_ITEM_101'));
          await _revealInRecommendList(
            tester,
            firstItem,
            delta: 200,
            step: 'revealing RECOMMEND_ITEM_101',
          );
          expect(firstItem, findsOneWidget);
          final listRect = tester.getRect(find.byKey(recommendRankedListKey));
          final itemRect = tester.getRect(firstItem);
          expect(
            itemRect.top >= listRect.top - 0.01 &&
                itemRect.bottom <= listRect.bottom + 0.01,
            isTrue,
            reason: 'RECOMMEND_ITEM_101 should be fully visible before tap',
          );

          // Open the recommendation without entering a real detail page.
          await tester.tap(firstItem);
          await _settleAndExpectNoException(tester, 'opening item 101');
          expect(openedIds, equals(<int>[101]));

          // Scrolling to the item can unmount the lazy header; scroll back first.
          final enableSwitch = find.byKey(recommendEnableSwitchKey);
          await _revealInRecommendList(
            tester,
            enableSwitch,
            delta: -200,
            step: 'scrolling back to header',
          );
          expect(enableSwitch, findsOneWidget);
          expect(
            tester.widget<SwitchListTile>(enableSwitch).onChanged,
            isNotNull,
          );

          // Android import stays reachable; picker cancellation changes nothing.
          await _expectVisibleEnabledAction(
            tester,
            recommendJmImportButtonKey,
            '从其他应用导入标签',
          );
          final importsBefore = importCalls;
          final writesBefore = kv.writeCalls;
          final foldersBefore = folderFake.listCalls;
          final fetchesBefore = folderFake.fetchCalls.length;
          await tester.tap(find.byKey(recommendJmImportButtonKey));
          await _settleAndExpectNoException(tester, 'tapping jm import');
          expect(importCalls, importsBefore + 1);
          expect(kv.writeCalls, writesBefore);
          expect(folderFake.listCalls, foldersBefore);
          expect(folderFake.fetchCalls, hasLength(fetchesBefore));
          expect(find.byKey(recommendJmImportDialogKey), findsNothing);

          await _expectVisibleEnabledAction(
            tester,
            recommendOfficialFolderButtonKey,
            '选择收藏夹',
            delta: -200,
            checkMinBounds: true,
          );
          await tester.tap(find.byKey(recommendOfficialFolderButtonKey));
          await _settleAndExpectNoException(tester, 'opening folder dialog');
          expect(find.byKey(recommendFolderDialogKey), findsOneWidget);
          _expectNarrowDoubleScale(
            tester,
            find.byKey(recommendFolderDialogKey),
          );

          final folderOption = find.byKey(const Key('RECOMMEND_FOLDER_OPT_42'));
          await tester.ensureVisible(folderOption);
          await _settleAndExpectNoException(
            tester,
            'revealing folder option 42',
          );
          expect(
            find.descendant(
              of: folderOption,
              matching: find.textContaining('已读 1/7 页'),
            ),
            findsOneWidget,
          );
          await tester.tap(folderOption);
          await _settleAndExpectNoException(
            tester,
            'selecting folder option 42',
          );

          final chooseNext = find.byKey(recommendFolderChooseNextKey);
          expect(chooseNext.hitTestable(), findsOneWidget);
          expect(tester.widget<FilledButton>(chooseNext).onPressed, isNotNull);
          expect(
            find.descendant(of: chooseNext, matching: find.text('下一步')),
            findsOneWidget,
          );
          _expectMinTouchTarget(tester, chooseNext, '下一步');
          await tester.tap(chooseNext);
          await _settleAndExpectNoException(
            tester,
            'opening folder confirm view',
          );

          final confirmView = find.byKey(recommendFolderConfirmViewKey);
          expect(confirmView, findsOneWidget);
          _expectNarrowDoubleScale(tester, confirmView);
          expect(find.text('整个收藏夹'), findsOneWidget);
          expect(find.text('单页'), findsOneWidget);
          expect(find.text('最多 5 页'), findsOneWidget);

          final wholeMode = find.byKey(recommendFolderModeAllKey);
          await tester.ensureVisible(wholeMode);
          await _settleAndExpectNoException(
            tester,
            'revealing whole folder mode',
          );
          _expectMinTouchTarget(tester, wholeMode, '整个收藏夹');

          final fetchTagsToggle = find.byKey(recommendFolderFetchTagsKey);
          await tester.ensureVisible(fetchTagsToggle);
          await _settleAndExpectNoException(
            tester,
            'revealing fetch tags toggle',
          );
          expect(
            tester.widget<CheckboxListTile>(fetchTagsToggle).value,
            isTrue,
          );
          _expectMinTouchTarget(tester, fetchTagsToggle, '补充官网标签');

          final batchMode = find.byKey(recommendFolderModeBatchKey);
          await tester.ensureVisible(batchMode);
          await _settleAndExpectNoException(
            tester,
            'revealing folder batch mode',
          );
          expect(batchMode.hitTestable(), findsOneWidget);
          _expectMinTouchTarget(tester, batchMode, '最多 5 页');
          await tester.tap(batchMode);
          await _settleAndExpectNoException(
            tester,
            'selecting folder batch mode',
          );
          expect(find.byKey(recommendFolderFetchTagsKey), findsOneWidget);
          expect(find.text('异步分析第 2–6 页'), findsOneWidget);

          final confirmFetch = find.byKey(recommendFolderConfirmFetchKey);
          _expectMinTouchTarget(tester, confirmFetch, '确认读取按钮');

          final cancelCapture = find.byKey(recommendFolderCancelCaptureKey);
          expect(cancelCapture, findsOneWidget);
          expect(cancelCapture.hitTestable(), findsOneWidget);
          expect(tester.widget<IconButton>(cancelCapture).onPressed, isNotNull);
          expect(tester.widget<IconButton>(cancelCapture).tooltip, '取消选择');
          _expectMinTouchTarget(tester, cancelCapture, '取消');
          await tester.tap(cancelCapture);
          await _settleAndExpectNoException(tester, 'cancelling folder dialog');
          expect(find.byKey(recommendFolderConfirmViewKey), findsNothing);
        }
      },
    );
  });

  group('Whole-folder default analysis, opt-in tags, cancel, and empty state', () {
    testWidgets(
      'whole-folder default scans 7 pages with zero tag calls before opt-in and shows accurate summary',
      (tester) async {
        final kv = _MemoryRecommendKv();
        final pages = <String, FetchComicResult>{
          for (var p = 1; p <= 7; p++)
            '42:$p': FetchComicResult(
              comics: <ComicSimple>[
                if (p == 1 || p == 2)
                  const ComicSimple(
                    id: 101,
                    cover: '',
                    title: '纯爱本',
                    favouriteId: 1,
                  ),
                if (p == 4)
                  const ComicSimple(
                    id: 102,
                    cover: '',
                    title: '奇幻本',
                    favouriteId: 4,
                  ),
                if (p == 7)
                  const ComicSimple(
                    id: 103,
                    cover: '',
                    title: '日常本',
                    favouriteId: 7,
                  ),
                ComicSimple(
                  id: 9200 + p,
                  cover: '',
                  title: '缺标签$p',
                  favouriteId: 200 + p,
                ),
              ],
              currentPage: p,
              maxPage: 7,
            ),
        };
        final folderFake = _FakeOfficialFolderSource(
          isLoggedIn: true,
          folders: const <FavoritesPartitionDto>[
            FavoritesPartitionDto(id: 42, name: '七页收藏夹'),
          ],
          pages: pages,
        );
        final tagCalls = <int>[];
        final controller = TagRecommendController(
          store: RecommendStore(kv: kv, nowMs: () => 1700000900000),
          localDataSource: _SpyLocalDataSource(_buildSampleDataset()),
          folderSource: folderFake,
          folderTagLoader: (id) async {
            tagCalls.add(id);
            return const <String>['不应调用'];
          },
          now: () => DateTime.fromMillisecondsSinceEpoch(1700000900000),
        );
        await controller.setEnabled(true);

        await tester.pumpWidget(
          MaterialApp(
            theme: lightTheme,
            home: RecommendScreen(controllerForTest: controller),
          ),
        );
        await tester.pumpAndSettle();

        // Opening screen performs zero folder or tag requests.
        expect(folderFake.listCalls, 0);
        expect(folderFake.fetchCalls, isEmpty);
        expect(tagCalls, isEmpty);

        await _revealInRecommendList(
          tester,
          find.byKey(recommendOfficialFolderButtonKey),
          delta: 200,
          step: 'revealing official folder button',
        );
        await tester.tap(find.byKey(recommendOfficialFolderButtonKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('RECOMMEND_FOLDER_OPT_42')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(recommendFolderChooseNextKey));
        await tester.pumpAndSettle();

        // Default whole-folder mode is ON, fetchTags defaults ON, and opt-out copy is accurate.
        expect(find.byKey(recommendFolderModeAllKey), findsOneWidget);
        expect(find.text('整个收藏夹'), findsOneWidget);
        expect(find.text('开始异步分析'), findsOneWidget);
        expect(
          tester
              .widget<CheckboxListTile>(find.byKey(recommendFolderFetchTagsKey))
              .value,
          isTrue,
        );
        expect(find.text('结果只保存在本机，不修改官网收藏。'), findsOneWidget);
        expect(find.text('无本地标签的作品会查询官网详情标签，≥100 本时会先确认'), findsOneWidget);
        // Opt out of tag fetching explicitly.
        await tester.tap(find.byKey(recommendFolderFetchTagsKey));
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<CheckboxListTile>(find.byKey(recommendFolderFetchTagsKey))
              .value,
          isFalse,
        );
        expect(find.text('读取整个收藏夹；缺少标签的作品只计数，不参与排序。'), findsOneWidget);
        expect(folderFake.fetchCalls, isEmpty);
        expect(tagCalls, isEmpty);

        await tester.tap(find.byKey(recommendFolderConfirmFetchKey));
        await tester.pumpAndSettle();

        expect(
          folderFake.fetchCalls,
          equals(const <(int, int)>[
            (42, 1),
            (42, 2),
            (42, 3),
            (42, 4),
            (42, 5),
            (42, 6),
            (42, 7),
          ]),
        );
        expect(tagCalls, isEmpty);
        final snap = controller.storedState.folderSnapshot!;
        expect(snap.wholeFolder, isTrue);
        expect(snap.fetchedPages, 7);
        expect(snap.maxPage, 7);
        expect(snap.taggedWorkIds, equals(const <int>[101, 102, 103]));
        expect(snap.missingTagCount, 7);
        expect(snap.fetchedTags, isEmpty);
        expect(
          find.descendant(
            of: find.byKey(recommendFolderTaskCardKey),
            matching: find.textContaining('异步分析已完成'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(recommendFolderTaskCardKey),
            matching: find.textContaining('已分析 3 本 · 缺标签 7 本'),
          ),
          findsOneWidget,
        );
        await _revealInRecommendList(
          tester,
          find.byKey(recommendFolderSnapshotCardKey),
          delta: 200,
          step: 'revealing folder snapshot card',
        );
        expect(find.textContaining('已完成分析'), findsOneWidget);
        expect(find.textContaining('七页收藏夹 · 共 7 页'), findsOneWidget);
        expect(find.byKey(recommendFolderNextPageButtonKey), findsNothing);
      },
    );

    testWidgets(
      'opt-in fetchMissingTags shows live list and tag progress, skips unavailable tags, hides in quick modes, and updates ranking',
      (tester) async {
        final kv = _MemoryRecommendKv();
        final page2Completer = Completer<FetchComicResult>();
        final tag9301Completer = Completer<List<String>>();
        final tag9302Completer = Completer<List<String>>();
        final tagCalls = <int>[];

        final folderFake =
            _FakeOfficialFolderSource(
                isLoggedIn: true,
                folders: const <FavoritesPartitionDto>[
                  FavoritesPartitionDto(id: 42, name: '补标收藏夹'),
                ],
              )
              ..onFetchPage = (_, page) {
                if (page == 1) {
                  return Future<FetchComicResult>.value(
                    const FetchComicResult(
                      comics: <ComicSimple>[
                        ComicSimple(
                          id: 101,
                          cover: '',
                          title: '纯爱本',
                          favouriteId: 1,
                        ),
                        ComicSimple(
                          id: 9301,
                          cover: '',
                          title: '待补1',
                          favouriteId: 2,
                        ),
                      ],
                      currentPage: 1,
                      maxPage: 2,
                    ),
                  );
                }
                return page2Completer.future;
              };

        final controller = TagRecommendController(
          store: RecommendStore(kv: kv, nowMs: () => 1700000950000),
          localDataSource: _SpyLocalDataSource(_buildSampleDataset()),
          folderSource: folderFake,
          folderTagLoader: (id) {
            tagCalls.add(id);
            if (id == 9301) return tag9301Completer.future;
            return tag9302Completer.future;
          },
          now: () => DateTime.fromMillisecondsSinceEpoch(1700000950000),
        );
        await controller.setEnabled(true);

        await tester.pumpWidget(
          MaterialApp(
            theme: lightTheme,
            home: RecommendScreen(controllerForTest: controller),
          ),
        );
        await tester.pumpAndSettle();

        await _revealInRecommendList(
          tester,
          find.byKey(recommendOfficialFolderButtonKey),
          delta: 200,
          step: 'revealing official folder button',
        );
        await tester.tap(find.byKey(recommendOfficialFolderButtonKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('RECOMMEND_FOLDER_OPT_42')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(recommendFolderChooseNextKey));
        await tester.pumpAndSettle();

        // Tag fetch toggle is ON by default, remains available in quick mode, and supports opt-out.
        expect(
          tester
              .widget<CheckboxListTile>(find.byKey(recommendFolderFetchTagsKey))
              .value,
          isTrue,
        );
        await tester.tap(find.byKey(recommendFolderFetchTagsKey));
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<CheckboxListTile>(find.byKey(recommendFolderFetchTagsKey))
              .value,
          isFalse,
        );
        await tester.tap(find.byKey(recommendFolderModeSingleKey));
        await tester.pumpAndSettle();
        expect(find.byKey(recommendFolderFetchTagsKey), findsOneWidget);
        await tester.tap(find.byKey(recommendFolderModeAllKey));
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<CheckboxListTile>(find.byKey(recommendFolderFetchTagsKey))
              .value,
          isFalse,
        );

        // Re-enable tag fetch and confirm.
        await tester.tap(find.byKey(recommendFolderFetchTagsKey));
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<CheckboxListTile>(find.byKey(recommendFolderFetchTagsKey))
              .value,
          isTrue,
        );
        await tester.tap(find.byKey(recommendFolderConfirmFetchKey));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));

        // Live list progress renders on the async task card while page 2 is in flight.
        expect(find.byKey(recommendFolderConfirmViewKey), findsNothing);
        expect(find.byKey(recommendFolderTaskCardKey), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(recommendFolderTaskCardKey),
            matching: find.textContaining('已完成 1/2 页'),
          ),
          findsOneWidget,
        );
        expect(tagCalls, isEmpty);

        page2Completer.complete(
          const FetchComicResult(
            comics: <ComicSimple>[
              ComicSimple(id: 9302, cover: '', title: '待补2', favouriteId: 3),
            ],
            currentPage: 2,
            maxPage: 2,
          ),
        );
        await tester.pump();
        await tester.pump();

        // Tag phase starts sequentially for unmatched IDs only (never local 101).
        expect(tagCalls, equals(const <int>[9301]));
        tag9301Completer.complete(const <String>['百合', '校园']);
        await tester.pump();
        await tester.pump();

        expect(
          find.descendant(
            of: find.byKey(recommendFolderTaskCardKey),
            matching: find.textContaining('已补充 1/2 本'),
          ),
          findsOneWidget,
        );
        expect(tagCalls, equals(const <int>[9301, 9302]));

        // Unavailable tags for 9302 are skipped gracefully.
        tag9302Completer.complete(const <String>[]);
        await tester.pumpAndSettle();

        final snap = controller.storedState.folderSnapshot!;
        expect(snap.wholeFolder, isTrue);
        expect(snap.taggedWorkIds, equals(const <int>[101, 9301]));
        expect(snap.missingTagCount, 1);
        expect(snap.fetchedTags[9301], equals(const <String>['百合', '校园']));
        expect(snap.fetchedTags.containsKey(9302), isFalse);
        final profile = controller.snapshot.ranking!.profile;
        expect(
          profile.tagAffinities[profile.tagKey('百合')]?.score ?? 0.0,
          greaterThan(0.0),
        );
        expect(
          find.descendant(
            of: find.byKey(recommendFolderTaskCardKey),
            matching: find.textContaining('异步分析已完成'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(recommendFolderTaskCardKey),
            matching: find.textContaining('含补充标签 1 本'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(recommendFolderTaskCardKey),
            matching: find.textContaining('缺标签 1 本'),
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'large missing-tag lookup asks once and existing-only choice makes no tag requests',
      (tester) async {
        final kv = _MemoryRecommendKv();
        final tagCalls = <int>[];
        final missingComics = <ComicSimple>[
          for (var id = 2000; id < 2100; id++)
            ComicSimple(id: id, cover: '', title: '缺标签$id', favouriteId: id),
        ];
        final folderFake = _FakeOfficialFolderSource(
          isLoggedIn: true,
          folders: const <FavoritesPartitionDto>[
            FavoritesPartitionDto(id: 42, name: '大量缺标签收藏夹'),
          ],
          pages: <String, FetchComicResult>{
            '42:1': FetchComicResult(
              comics: missingComics,
              currentPage: 1,
              maxPage: 1,
            ),
          },
        );
        final controller = TagRecommendController(
          store: RecommendStore(kv: kv, nowMs: () => 1700000960000),
          localDataSource: _SpyLocalDataSource(_buildSampleDataset()),
          folderSource: folderFake,
          folderTagLoader: (id) async {
            tagCalls.add(id);
            return const <String>[];
          },
          now: () => DateTime.fromMillisecondsSinceEpoch(1700000960000),
        );
        await controller.setEnabled(true);

        await tester.pumpWidget(
          MaterialApp(
            theme: lightTheme,
            home: RecommendScreen(controllerForTest: controller),
          ),
        );
        await tester.pumpAndSettle();
        await _revealInRecommendList(
          tester,
          find.byKey(recommendOfficialFolderButtonKey),
          delta: 200,
          step: 'revealing official folder button',
        );
        await tester.tap(find.byKey(recommendOfficialFolderButtonKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('RECOMMEND_FOLDER_OPT_42')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(recommendFolderChooseNextKey));
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<CheckboxListTile>(find.byKey(recommendFolderFetchTagsKey))
              .value,
          isTrue,
        );
        await tester.tap(find.byKey(recommendFolderConfirmFetchKey));
        await tester.pumpAndSettle();

        expect(find.byKey(recommendFolderTaskCardKey), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(recommendFolderTaskCardKey),
            matching: find.textContaining('等待确认补充官网标签'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(recommendFolderTaskCardKey),
            matching: find.textContaining('发现 100 本作品缺少标签'),
          ),
          findsOneWidget,
        );
        expect(find.byKey(recommendFolderTaskSkipTagsKey), findsOneWidget);
        expect(find.text('仅用已有标签'), findsOneWidget);
        await tester.tap(find.byKey(recommendFolderTaskSkipTagsKey));
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(tagCalls, isEmpty);
        expect(folderFake.fetchCalls, equals(const <(int, int)>[(42, 1)]));
        expect(controller.storedState.folderSnapshot?.missingTagCount, 100);
        expect(
          find.descendant(
            of: find.byKey(recommendFolderTaskCardKey),
            matching: find.textContaining('异步分析已完成'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(recommendFolderTaskCardKey),
            matching: find.textContaining('缺标签 100 本'),
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'whole-folder cancel and session change preserve previous snapshot without stale writes',
      (tester) async {
        final kv = _MemoryRecommendKv();
        final page2Completer = Completer<FetchComicResult>();
        final sessionCompleter = Completer<FetchComicResult>();
        var useSessionCompleter = false;

        final folderFake = _FakeOfficialFolderSource(
          isLoggedIn: true,
          folders: const <FavoritesPartitionDto>[
            FavoritesPartitionDto(id: 42, name: '取消测试目录'),
          ],
          pages: const <String, FetchComicResult>{
            '42:1': FetchComicResult(
              comics: <ComicSimple>[
                ComicSimple(id: 101, cover: '', title: '纯爱本', favouriteId: 1),
              ],
              currentPage: 1,
              maxPage: 7,
            ),
          },
        );
        final controller = TagRecommendController(
          store: RecommendStore(kv: kv, nowMs: () => 1700000980000),
          localDataSource: _SpyLocalDataSource(_buildSampleDataset()),
          folderSource: folderFake,
          now: () => DateTime.fromMillisecondsSinceEpoch(1700000980000),
        );
        await controller.setEnabled(true);
        await controller.captureOfficialFolderBatch(
          folderId: 42,
          folderName: '取消测试目录',
          startPage: 1,
          appendToExisting: false,
          maxPages: 1,
        );
        final priorSnapshot = controller.storedState.folderSnapshot!;
        final nonTaskWritesBefore = kv.nonTaskWriteCalls;
        folderFake.fetchCalls.clear();

        folderFake.onFetchPage = (_, page) {
          if (useSessionCompleter) {
            return sessionCompleter.future;
          }
          if (page == 1) {
            return Future<FetchComicResult>.value(
              const FetchComicResult(
                comics: <ComicSimple>[
                  ComicSimple(id: 102, cover: '', title: '奇幻本', favouriteId: 2),
                ],
                currentPage: 1,
                maxPage: 7,
              ),
            );
          }
          return page2Completer.future;
        };

        await tester.pumpWidget(
          MaterialApp(
            theme: lightTheme,
            home: RecommendScreen(controllerForTest: controller),
          ),
        );
        await tester.pumpAndSettle();

        // 1. Cancel mid-scan on page 2 retains prior partial snapshot.
        await _revealInRecommendList(
          tester,
          find.byKey(recommendOfficialFolderButtonKey),
          delta: 200,
          step: 'revealing official folder button',
        );
        await tester.tap(find.byKey(recommendOfficialFolderButtonKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('RECOMMEND_FOLDER_OPT_42')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(recommendFolderChooseNextKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(recommendFolderConfirmFetchKey));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));

        expect(find.byKey(recommendFolderConfirmViewKey), findsNothing);
        expect(find.byKey(recommendFolderTaskCardKey), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(recommendFolderTaskCardKey),
            matching: find.textContaining('已完成 1/7 页'),
          ),
          findsOneWidget,
        );
        await tester.tap(find.byKey(recommendFolderTaskCancelKey));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        page2Completer.complete(
          const FetchComicResult(
            comics: <ComicSimple>[
              ComicSimple(id: 103, cover: '', title: '日常本', favouriteId: 3),
            ],
            currentPage: 2,
            maxPage: 7,
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(
          folderFake.fetchCalls,
          equals(const <(int, int)>[(42, 1), (42, 2)]),
        );
        expect(kv.nonTaskWriteCalls, nonTaskWritesBefore);
        expect(controller.storedState.folderSnapshot!.wholeFolder, isFalse);
        expect(
          controller.storedState.folderSnapshot!.taggedWorkIds,
          equals(priorSnapshot.taggedWorkIds),
        );
        expect(
          find.descendant(
            of: find.byKey(recommendFolderTaskCardKey),
            matching: find.textContaining('异步分析已取消'),
          ),
          findsOneWidget,
        );
        expect(find.textContaining('异步分析已完成'), findsNothing);
        expect(find.textContaining('已完成整个收藏夹分析'), findsNothing);

        // 2. Session change mid-flight surfaces error on task card and preserves prior snapshot.
        useSessionCompleter = true;
        await _revealInRecommendList(
          tester,
          find.byKey(recommendOfficialFolderButtonKey),
          delta: 200,
          step: 'revealing official folder button',
        );
        await tester.tap(find.byKey(recommendOfficialFolderButtonKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('RECOMMEND_FOLDER_OPT_42')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(recommendFolderChooseNextKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(recommendFolderConfirmFetchKey));
        await tester.pump();

        folderFake.sessionScopeKey =
            'https://example.invalid|success|other_user';
        sessionCompleter.complete(
          const FetchComicResult(
            comics: <ComicSimple>[
              ComicSimple(id: 102, cover: '', title: '奇幻本', favouriteId: 2),
            ],
            currentPage: 1,
            maxPage: 1,
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byKey(recommendFolderTaskCardKey),
            matching: find.textContaining('登录已失效'),
          ),
          findsOneWidget,
        );
        expect(kv.nonTaskWriteCalls, nonTaskWritesBefore);
        expect(controller.storedState.folderSnapshot!.wholeFolder, isFalse);
      },
    );

    testWidgets(
      'empty legitimate folder completes whole-folder analysis gracefully',
      (tester) async {
        final kv = _MemoryRecommendKv();
        final folderFake = _FakeOfficialFolderSource(
          isLoggedIn: true,
          folders: const <FavoritesPartitionDto>[
            FavoritesPartitionDto(id: 42, name: '空收藏夹'),
          ],
          pages: const <String, FetchComicResult>{
            '42:1': FetchComicResult(
              comics: <ComicSimple>[],
              currentPage: 1,
              maxPage: 1,
            ),
          },
        );
        final tagCalls = <int>[];
        final controller = TagRecommendController(
          store: RecommendStore(kv: kv, nowMs: () => 1700000990000),
          localDataSource: _SpyLocalDataSource(_buildSampleDataset()),
          folderSource: folderFake,
          folderTagLoader: (id) async {
            tagCalls.add(id);
            return const <String>[];
          },
          now: () => DateTime.fromMillisecondsSinceEpoch(1700000990000),
        );
        await controller.setEnabled(true);

        await tester.pumpWidget(
          MaterialApp(
            theme: lightTheme,
            home: RecommendScreen(controllerForTest: controller),
          ),
        );
        await tester.pumpAndSettle();

        await _revealInRecommendList(
          tester,
          find.byKey(recommendOfficialFolderButtonKey),
          delta: 200,
          step: 'revealing official folder button',
        );
        await tester.tap(find.byKey(recommendOfficialFolderButtonKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('RECOMMEND_FOLDER_OPT_42')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(recommendFolderChooseNextKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(recommendFolderConfirmFetchKey));
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(folderFake.fetchCalls, equals(const <(int, int)>[(42, 1)]));
        expect(tagCalls, isEmpty);
        final snap = controller.storedState.folderSnapshot!;
        expect(snap.wholeFolder, isTrue);
        expect(snap.totalFetchedCount, 0);
        expect(snap.taggedWorkIds, isEmpty);
        expect(snap.missingTagCount, 0);
        expect(
          find.descendant(
            of: find.byKey(recommendFolderTaskCardKey),
            matching: find.textContaining('异步分析已完成'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(recommendFolderTaskCardKey),
            matching: find.textContaining('已分析 0 本 · 缺标签 0 本'),
          ),
          findsOneWidget,
        );
        await _revealInRecommendList(
          tester,
          find.byKey(recommendFolderSnapshotCardKey),
          delta: 200,
          step: 'revealing empty folder snapshot card',
        );
        expect(find.text('收藏夹为空'), findsOneWidget);
      },
    );
  });
}
