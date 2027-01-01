import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/downloads.dart' as downloads;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/themes.dart';
import 'package:wnacg/lab/recommend/discovery_state_store.dart';
import 'package:wnacg/lab/recommend/preference_insights.dart';
import 'package:wnacg/lab/recommend/recommend_controller.dart';
import 'package:wnacg/lab/recommend/recommend_models.dart';
import 'package:wnacg/lab/recommend/recommend_repository.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';
import 'package:wnacg/lab/recommend/tag_engine.dart';
import 'package:wnacg/lab/shelf/shelf_models.dart';

class _RejectHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw const SocketException('Direct network calls disabled in test');
  }
}

class _MemoryRecommendKv implements RecommendKvStore {
  final Map<String, String> values = <String, String>{};
  int readCalls = 0;
  int writeCalls = 0;
  Future<void> Function(String key, String value)? onWrite;

  @override
  Future<String> read(String key) async {
    readCalls++;
    return values[key] ?? '';
  }

  @override
  Future<void> write(String key, String value) async {
    writeCalls++;
    if (onWrite != null) {
      await onWrite!(key, value);
    }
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

class _ScriptedLocalDataSource implements RecommendLocalDataSource {
  final List<Future<RecommendLocalDataset> Function()> steps;
  int loadCalls = 0;

  _ScriptedLocalDataSource(this.steps);

  @override
  Future<RecommendLocalDataset> loadTaggedLocalData({
    int historyLimit = defaultRecommendHistoryLimit,
  }) {
    final index = loadCalls++;
    return steps[index]();
  }
}

class _FakeOfficialFolderSource implements OfficialFolderSource {
  @override
  bool isLoggedIn;

  @override
  String sessionScopeKey = 'https://example.invalid|guest|';

  int listCalls = 0;
  int fetchCalls = 0;

  _FakeOfficialFolderSource({this.isLoggedIn = false});

  @override
  Future<List<FavoritesPartitionDto>> listFolders() async {
    listCalls++;
    return const <FavoritesPartitionDto>[];
  }

  @override
  Future<FetchComicResult> fetchFolderPage(int folderId, int page) async {
    fetchCalls++;
    return FetchComicResult(
      comics: const <ComicSimple>[],
      currentPage: page,
      maxPage: page,
    );
  }
}

ShelfItem _makeShelfItem({
  required int id,
  required String title,
  List<String> customTags = const <String>[],
  List<String> downloadTags = const <String>[],
  int? viewedAt,
  int lastPage = 0,
  int? totalPages,
}) {
  final history = viewedAt != null
      ? ShelfHistoryRecord(
          comicId: id,
          title: title,
          cover: '',
          lastPage: lastPage,
          viewedAt: viewedAt,
        )
      : null;
  final download = downloadTags.isNotEmpty || totalPages != null
      ? ShelfDownloadRecord(
          id: id,
          host: 'https://www.wnacg.buzz',
          cover: '',
          title: title,
          status: downloads.downloadStatusSuccess,
          coverDownload: false,
          fetchedInfo: true,
          fetchPage: totalPages != null,
          pageCount: totalPages ?? 0,
          pageDown: totalPages ?? 0,
          deleting: false,
          coverPath: '',
          tags: downloadTags,
        )
      : null;
  final marker = customTags.isNotEmpty
      ? ShelfMarker(tags: customTags, updatedAt: 1000)
      : ShelfMarker.empty;
  final cls = classifyShelfSignals(history: history, download: download);
  return ShelfItem(
    comicId: id,
    title: title,
    coverUrl: '',
    localCoverPath: '',
    hasLocalCover: false,
    history: history,
    download: download,
    marker: marker,
    readingState: cls.readingState,
    downloadState: cls.downloadState,
    classificationBasis: cls.basis,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  HttpOverrides? previousHttpOverrides;
  final fixedNow = DateTime.fromMillisecondsSinceEpoch(1700000100000);

  setUp(() {
    previousHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = _RejectHttpOverrides();
    resetContentConvertForTest();
  });

  tearDown(() {
    resetContentConvertForTest();
    HttpOverrides.global = previousHttpOverrides;
  });

  testWidgets(
    'respects opt-in OFF with zero local/folder reads and reacts to opt-in toggle',
    (tester) async {
      final kv = _MemoryRecommendKv();
      final dataset = buildRecommendLocalDataset(<ShelfItem>[
        _makeShelfItem(
          id: 101,
          title: '带标签作品',
          downloadTags: const <String>['纯爱', '校园'],
          viewedAt: 1700000000000,
          lastPage: 10,
          totalPages: 20,
        ),
      ]);
      final localSpy = _SpyLocalDataSource(dataset);
      final folderFake = _FakeOfficialFolderSource(isLoggedIn: true);
      final controller = TagRecommendController(
        store: RecommendStore(
          kv: kv,
          nowMs: () => fixedNow.millisecondsSinceEpoch,
        ),
        localDataSource: localSpy,
        folderSource: folderFake,
        now: () => fixedNow,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: lightTheme,
          home: PreferenceInsightsScreen(controller: controller),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(preferenceInsightsOptInOffKey), findsOneWidget);
      expect(find.byKey(preferenceInsightsTabBarKey), findsOneWidget);
      expect(localSpy.loadCalls, 0);
      expect(folderFake.listCalls, 0);
      expect(folderFake.fetchCalls, 0);
      expect(kv.writeCalls, 0);

      await controller.setEnabled(true);
      await tester.pumpAndSettle();

      expect(find.byKey(preferenceInsightsOptInOffKey), findsNothing);
      expect(find.byKey(preferenceInsightsTabBarKey), findsOneWidget);
      expect(find.byKey(const Key('PREF_INSIGHT_TAG_纯爱')), findsOneWidget);
      expect(localSpy.loadCalls, 1);
      expect(folderFake.listCalls, 0);
      expect(folderFake.fetchCalls, 0);

      // Search & switch to feedback tab, then disable and re-enable:
      // transient filter/tab state must reset cleanly instead of leaking.
      await tester.enterText(
        find.byKey(preferenceInsightsSearchFieldKey),
        '不存在',
      );
      await tester.tap(find.byKey(preferenceInsightsFeedbackTabKey));
      await tester.pumpAndSettle();

      await controller.setEnabled(false);
      await tester.pumpAndSettle();

      expect(find.byKey(preferenceInsightsOptInOffKey), findsOneWidget);
      expect(find.byKey(preferenceInsightsTabBarKey), findsOneWidget);

      await controller.setEnabled(true);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('PREF_INSIGHT_TAG_纯爱')), findsOneWidget);
      expect(find.byKey(preferenceInsightsSearchEmptyKey), findsNothing);
    },
  );

  testWidgets(
    'orders positive tags by strength without probability percent, shows real sources, missing-tag counts, and compact search',
    (tester) async {
      final kv = _MemoryRecommendKv();
      final dataset = buildRecommendLocalDataset(<ShelfItem>[
        _makeShelfItem(
          id: 201,
          title: '核心喜欢本',
          downloadTags: const <String>['奇幻'],
          viewedAt: 1700000000000,
          lastPage: 20,
          totalPages: 20,
        ),
        _makeShelfItem(
          id: 202,
          title: '普通历史本',
          downloadTags: const <String>['日常'],
          viewedAt: 1700000001000,
          lastPage: 4,
          totalPages: 20,
        ),
        _makeShelfItem(
          id: 203,
          title: '缺标签历史本',
          viewedAt: 1700000002000,
          lastPage: 5,
        ),
        _makeShelfItem(id: 204, title: '缺标签下载本', totalPages: 12),
      ]);
      final controller = TagRecommendController(
        store: RecommendStore(
          kv: kv,
          nowMs: () => fixedNow.millisecondsSinceEpoch,
        ),
        localDataSource: _SpyLocalDataSource(dataset),
        folderSource: _FakeOfficialFolderSource(),
        now: () => fixedNow,
      );
      await controller.setEnabled(true);
      await controller.setFeedback(
        workId: 201,
        vote: TagFeedbackVote.like,
        tags: const <String>['奇幻'],
      );
      await controller.applyImportedTags(
        orderedTags: const <String>['校园'],
        excludedTags: const <String>[],
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: lightTheme,
          home: PreferenceInsightsScreen(controller: controller),
        ),
      );
      await tester.pumpAndSettle();

      // Missing-tag local records are explicitly counted and skipped.
      expect(find.textContaining('已跳过缺标签本地记录 2 条（其中历史 1 条）'), findsOneWidget);

      final fantasyFinder = find.byKey(const Key('PREF_INSIGHT_TAG_奇幻'));
      final schoolFinder = find.byKey(const Key('PREF_INSIGHT_TAG_校园'));
      final dailyFinder = find.byKey(const Key('PREF_INSIGHT_TAG_日常'));
      expect(fantasyFinder, findsOneWidget);
      expect(schoolFinder, findsOneWidget);
      expect(dailyFinder, findsOneWidget);

      // Strictly ordered by actual preference strength: 奇幻 > 校园 > 日常.
      expect(
        tester.getTopLeft(fantasyFinder).dy,
        lessThan(tester.getTopLeft(schoolFinder).dy),
      );
      expect(
        tester.getTopLeft(schoolFinder).dy,
        lessThan(tester.getTopLeft(dailyFinder).dy),
      );

      // Never render misleading probability percentages.
      expect(find.textContaining('%'), findsNothing);

      // Keep the collapsed source line readable; numeric breakdown stays on tap.
      final sourceLine = find.descendant(
        of: fantasyFinder,
        matching: find.textContaining('来源：'),
      );
      expect(sourceLine, findsOneWidget);
      expect(
        tester.widget<Text>(sourceLine).data,
        isNot(matches(RegExp(r'[+-]\d'))),
      );
      expect(find.text('喜欢/不喜欢反馈'), findsNothing);
      expect(find.textContaining('不会算作不喜欢'), findsOneWidget);

      // Tap to inspect real source contribution details.
      await tester.tap(fantasyFinder);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('PREF_INSIGHT_TAG_DETAIL_奇幻')),
        findsOneWidget,
      );
      expect(find.text('喜欢/不喜欢反馈'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const Key('PREF_INSIGHT_TAG_DETAIL_奇幻')),
          matching: find.textContaining(RegExp(r'^\+\d+\.\d+$')),
        ),
        findsWidgets,
      );

      // Compact search filters matching tags and handles empty search cleanly.
      await tester.enterText(
        find.byKey(preferenceInsightsSearchFieldKey),
        '日常',
      );
      await tester.pumpAndSettle();
      expect(dailyFinder, findsOneWidget);
      expect(fantasyFinder, findsNothing);

      await tester.enterText(
        find.byKey(preferenceInsightsSearchFieldKey),
        '不存在标签',
      );
      await tester.pumpAndSettle();
      expect(find.byKey(preferenceInsightsSearchEmptyKey), findsOneWidget);

      await tester.tap(find.byKey(preferenceInsightsSearchClearKey));
      await tester.pumpAndSettle();
      expect(fantasyFinder, findsOneWidget);
    },
  );

  testWidgets(
    'supports non-destructive promote, exclude, restore, and undo while preserving existing tags',
    (tester) async {
      final kv = _MemoryRecommendKv();
      final dataset = buildRecommendLocalDataset(<ShelfItem>[
        _makeShelfItem(
          id: 301,
          title: '纯爱作品',
          downloadTags: const <String>['纯爱', '校园'],
          viewedAt: 1700000000000,
          lastPage: 15,
          totalPages: 20,
        ),
      ]);
      final controller = TagRecommendController(
        store: RecommendStore(
          kv: kv,
          nowMs: () => fixedNow.millisecondsSinceEpoch,
        ),
        localDataSource: _SpyLocalDataSource(dataset),
        folderSource: _FakeOfficialFolderSource(),
        now: () => fixedNow,
      );
      await controller.setEnabled(true);
      await controller.applyImportedTags(
        orderedTags: const <String>['保留优先'],
        excludedTags: const <String>['保留排除'],
      );
      await controller.setFeedback(
        workId: 301,
        vote: TagFeedbackVote.like,
        tags: const <String>['纯爱', '校园'],
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: lightTheme,
          home: PreferenceInsightsScreen(controller: controller),
        ),
      );
      await tester.pumpAndSettle();

      // Expand 纯爱 and promote to front.
      await tester.tap(find.byKey(const Key('PREF_INSIGHT_TAG_纯爱')));
      await tester.pumpAndSettle();
      expect(find.textContaining('相对强度'), findsOneWidget);
      expect(find.textContaining('综合多个来源'), findsOneWidget);
      expect(find.textContaining('多标签均分'), findsNothing);
      expect(find.textContaining('显式双曲压缩'), findsNothing);
      expect(find.textContaining('双曲压缩'), findsNothing);
      expect(find.textContaining('收藏归一化'), findsNothing);
      expect(find.textContaining('时间衰减'), findsNothing);
      expect(find.textContaining('收缩'), findsNothing);
      expect(find.textContaining('原始'), findsNothing);
      expect(find.textContaining('导入标签仅截断加权'), findsNothing);
      await tester.ensureVisible(
        find.byKey(const Key('PREF_INSIGHT_PROMOTE_纯爱')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('PREF_INSIGHT_PROMOTE_纯爱')));
      await tester.pumpAndSettle();

      expect(
        controller.storedState.importedTags.orderedTags,
        equals(const <String>['纯爱', '保留优先']),
      );
      expect(
        controller.storedState.importedTags.excludedTags,
        equals(const <String>['保留排除']),
      );

      // Undo restores exact previous ordered/excluded lists.
      await tester.tap(find.text('撤销'));
      await tester.pumpAndSettle();
      expect(
        controller.storedState.importedTags.orderedTags,
        equals(const <String>['保留优先']),
      );
      expect(
        controller.storedState.importedTags.excludedTags,
        equals(const <String>['保留排除']),
      );

      // Exclude 纯爱 -> moved into excludedTags while preserving 保留排除 & 保留优先.
      // Keep the spacious action target above the undo SnackBar before tapping.
      await Scrollable.ensureVisible(
        tester.element(find.byKey(const Key('PREF_INSIGHT_EXCLUDE_纯爱'))),
        alignment: 0.6,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('PREF_INSIGHT_EXCLUDE_纯爱')));
      await tester.pumpAndSettle();
      expect(
        controller.storedState.importedTags.excludedTags,
        equals(const <String>['保留排除', '纯爱']),
      );
      expect(
        controller.storedState.importedTags.orderedTags,
        equals(const <String>['保留优先']),
      );
      expect(find.byKey(const Key('PREF_INSIGHT_TAG_纯爱')), findsNothing);

      // Let the undo SnackBar dismiss before scrolling and tapping restore.
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();

      // Restore 纯爱 directly from the excluded section.
      await tester.scrollUntilVisible(
        find.byKey(const Key('PREF_INSIGHT_RESTORE_纯爱')),
        200,
        scrollable: find.descendant(
          of: find.byKey(preferenceInsightsTagsListKey),
          matching: find.byType(Scrollable),
        ),
      );
      await tester.tap(find.byKey(const Key('PREF_INSIGHT_RESTORE_纯爱')));
      await tester.pumpAndSettle();
      expect(
        controller.storedState.importedTags.excludedTags,
        equals(const <String>['保留排除']),
      );
      expect(
        controller.storedState.importedTags.orderedTags,
        equals(const <String>['保留优先']),
      );
    },
  );

  testWidgets(
    'blocks promote and exclude non-destructively when ordered/excluded caps are full',
    (tester) async {
      final kv = _MemoryRecommendKv();
      final dataset = buildRecommendLocalDataset(<ShelfItem>[
        _makeShelfItem(
          id: 401,
          title: '高分作品',
          downloadTags: const <String>['高分测试标签'],
          viewedAt: 1700000000000,
          lastPage: 20,
          totalPages: 20,
        ),
      ]);
      final controller = TagRecommendController(
        store: RecommendStore(
          kv: kv,
          nowMs: () => fixedNow.millisecondsSinceEpoch,
        ),
        localDataSource: _SpyLocalDataSource(dataset),
        folderSource: _FakeOfficialFolderSource(),
        now: () => fixedNow,
      );
      final fullOrdered = List<String>.generate(
        maxRecommendOrderedTags,
        (i) => '优先${i + 1}',
      );
      final fullExcluded = List<String>.generate(
        maxRecommendExcludedTags,
        (i) => '排除${i + 1}',
      );
      await controller.setEnabled(true);
      await controller.applyImportedTags(
        orderedTags: fullOrdered,
        excludedTags: fullExcluded,
      );
      await controller.setFeedback(
        workId: 401,
        vote: TagFeedbackVote.like,
        tags: const <String>['高分测试标签'],
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: lightTheme,
          home: PreferenceInsightsScreen(controller: controller),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('PREF_INSIGHT_TAG_高分测试标签')));
      await tester.pumpAndSettle();

      // Promoting a 51st tag must be blocked without dropping 优先50.
      await tester.tap(find.byKey(const Key('PREF_INSIGHT_PROMOTE_高分测试标签')));
      await tester.pumpAndSettle();
      expect(
        controller.storedState.importedTags.orderedTags,
        equals(fullOrdered),
      );
      expect(find.textContaining('优先标签已达上限'), findsOneWidget);

      // Excluding a 101st tag must be blocked without dropping any existing exclusion.
      await tester.tap(find.byKey(const Key('PREF_INSIGHT_EXCLUDE_高分测试标签')));
      await tester.pumpAndSettle();
      expect(
        controller.storedState.importedTags.excludedTags,
        equals(fullExcluded),
      );
      expect(find.textContaining('排除标签已达上限'), findsOneWidget);
    },
  );

  testWidgets(
    'reviews liked and disliked feedback accurately, supports filtering, retracting, undo, and updates profile',
    (tester) async {
      final kv = _MemoryRecommendKv();
      final dataset = buildRecommendLocalDataset(<ShelfItem>[
        _makeShelfItem(
          id: 501,
          title: '本地喜欢作品',
          downloadTags: const <String>['纯爱', '甜宠'],
        ),
      ]);
      final controller = TagRecommendController(
        store: RecommendStore(
          kv: kv,
          nowMs: () => fixedNow.millisecondsSinceEpoch,
        ),
        localDataSource: _SpyLocalDataSource(dataset),
        folderSource: _FakeOfficialFolderSource(),
        now: () => fixedNow,
      );
      await controller.setEnabled(true);
      await controller.setFeedback(
        workId: 501,
        vote: TagFeedbackVote.like,
        tags: const <String>['纯爱', '甜宠'],
      );
      await controller.setFeedback(
        workId: 909,
        vote: TagFeedbackVote.dislike,
        tags: const <String>['重口'],
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: lightTheme,
          home: PreferenceInsightsScreen(controller: controller),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(preferenceInsightsFeedbackTabKey));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('PREF_INSIGHT_FEEDBACK_501')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('PREF_INSIGHT_FEEDBACK_909')),
        findsOneWidget,
      );
      expect(find.text('本地喜欢作品'), findsOneWidget);
      expect(find.text('作品 #909'), findsOneWidget);

      // Filter to liked only.
      await tester.tap(find.byKey(preferenceInsightsFeedbackFilterLikeKey));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('PREF_INSIGHT_FEEDBACK_501')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('PREF_INSIGHT_FEEDBACK_909')), findsNothing);

      // Filter back to all, then retract 501.
      final affinityWithLike =
          controller.snapshot.ranking?.profile.affinityOf('纯爱') ?? 0.0;
      await tester.tap(find.byKey(preferenceInsightsFeedbackFilterAllKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('PREF_INSIGHT_RETRACT_501')));
      await tester.pumpAndSettle();

      expect(controller.storedState.feedback[501], isNull);
      expect(find.byKey(const Key('PREF_INSIGHT_FEEDBACK_501')), findsNothing);
      final affinityAfterRetract =
          controller.snapshot.ranking?.profile.affinityOf('纯爱') ?? 0.0;
      expect(affinityAfterRetract, lessThan(affinityWithLike));
      expect(affinityAfterRetract, closeTo(0.0, 0.001));

      // Undo restores 501 and its positive tag affinity.
      await tester.tap(find.text('撤销'));
      await tester.pumpAndSettle();
      expect(controller.storedState.feedback[501]?.vote, TagFeedbackVote.like);
      expect(
        controller.snapshot.ranking?.profile.affinityOf('纯爱'),
        closeTo(affinityWithLike, 1e-9),
      );

      // Retract both -> useful empty feedback state appears.
      await tester.tap(find.byKey(const Key('PREF_INSIGHT_RETRACT_501')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('PREF_INSIGHT_RETRACT_909')));
      await tester.pumpAndSettle();
      expect(find.byKey(preferenceInsightsFeedbackEmptyKey), findsOneWidget);
    },
  );

  testWidgets(
    'renders cleanly at 320px narrow width for populated and empty states without overflow',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      // 1. Populated state with long tag name and feedback at 320px.
      final kv = _MemoryRecommendKv();
      final populatedDataset = buildRecommendLocalDataset(<ShelfItem>[
        _makeShelfItem(
          id: 601,
          title: '非常长非常长的本地漫画标题用于检验三百二十像素窄屏布局',
          downloadTags: const <String>['超长标签名称测试用于验证窄屏省略不溢出', '校园'],
          viewedAt: 1700000000000,
          lastPage: 10,
          totalPages: 10,
        ),
        _makeShelfItem(
          id: 602,
          title: '无标签历史',
          viewedAt: 1700000001000,
          lastPage: 3,
        ),
      ]);
      final controller = TagRecommendController(
        store: RecommendStore(
          kv: kv,
          nowMs: () => fixedNow.millisecondsSinceEpoch,
        ),
        localDataSource: _SpyLocalDataSource(populatedDataset),
        folderSource: _FakeOfficialFolderSource(),
        now: () => fixedNow,
      );
      await controller.setEnabled(true);
      await controller.setFeedback(
        workId: 601,
        vote: TagFeedbackVote.like,
        tags: const <String>['超长标签名称测试用于验证窄屏省略不溢出', '校园'],
      );
      await controller.applyImportedTags(
        orderedTags: const <String>['校园'],
        excludedTags: const <String>['测试排除长标签名称用于窄屏验证'],
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: lightTheme,
          home: PreferenceInsightsScreen(controller: controller),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // Filter by search at 320px and verify tag actions remain reachable.
      await tester.enterText(
        find.byKey(preferenceInsightsSearchFieldKey),
        '超长',
      );
      await tester.pumpAndSettle();
      final longTagFinder = find.byKey(
        const Key('PREF_INSIGHT_TAG_超长标签名称测试用于验证窄屏省略不溢出'),
      );
      expect(longTagFinder, findsOneWidget);
      await tester.ensureVisible(longTagFinder);
      await tester.tap(longTagFinder);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      final promoteLongFinder = find.byKey(
        const Key('PREF_INSIGHT_PROMOTE_超长标签名称测试用于验证窄屏省略不溢出'),
      );
      await tester.ensureVisible(promoteLongFinder);
      await tester.tap(promoteLongFinder);
      await tester.pumpAndSettle();
      expect(
        controller.storedState.importedTags.orderedTags.first,
        equals('超长标签名称测试用于验证窄屏省略不溢出'),
      );
      expect(tester.takeException(), isNull);

      // Let SnackBar dismiss, then change search to find & restore excluded tag.
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(preferenceInsightsSearchFieldKey),
        '测试排除',
      );
      await tester.pumpAndSettle();
      final restoreFinder = find.byKey(
        const Key('PREF_INSIGHT_RESTORE_测试排除长标签名称用于窄屏验证'),
      );
      expect(restoreFinder, findsOneWidget);
      await tester.ensureVisible(restoreFinder);
      await tester.tap(restoreFinder);
      await tester.pumpAndSettle();
      expect(controller.storedState.importedTags.excludedTags, isEmpty);
      expect(find.byKey(preferenceInsightsSearchEmptyKey), findsOneWidget);
      expect(tester.takeException(), isNull);

      // Clear search and confirm full list + unpin action remain reachable at 320px.
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(preferenceInsightsSearchClearKey));
      await tester.pumpAndSettle();
      expect(longTagFinder, findsOneWidget);
      final unpinLongFinder = find.byKey(
        const Key('PREF_INSIGHT_UNPIN_超长标签名称测试用于验证窄屏省略不溢出'),
      );
      expect(unpinLongFinder, findsOneWidget);
      await tester.ensureVisible(unpinLongFinder);
      await tester.tap(unpinLongFinder);
      await tester.pumpAndSettle();
      expect(
        controller.storedState.importedTags.orderedTags,
        equals(const <String>['校园']),
      );
      expect(tester.takeException(), isNull);

      // Switch to feedback tab and verify retract action is reachable at 320px.
      await tester.tap(find.byKey(preferenceInsightsFeedbackTabKey));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('PREF_INSIGHT_FEEDBACK_601')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('PREF_INSIGHT_RETRACT_601')));
      await tester.pumpAndSettle();
      expect(controller.storedState.feedback, isEmpty);
      expect(find.byKey(preferenceInsightsFeedbackEmptyKey), findsOneWidget);
      expect(tester.takeException(), isNull);

      // 2. Empty state when all local records lack tags (also verifies controller
      // swap resets stale tab/search state back to Tags tab).
      final emptyKv = _MemoryRecommendKv();
      final untaggedOnlyDataset = buildRecommendLocalDataset(<ShelfItem>[
        _makeShelfItem(
          id: 701,
          title: '缺标签历史',
          viewedAt: 1700000001000,
          lastPage: 2,
        ),
      ]);
      final emptyController = TagRecommendController(
        store: RecommendStore(
          kv: emptyKv,
          nowMs: () => fixedNow.millisecondsSinceEpoch,
        ),
        localDataSource: _SpyLocalDataSource(untaggedOnlyDataset),
        folderSource: _FakeOfficialFolderSource(),
        now: () => fixedNow,
      );
      await emptyController.setEnabled(true);

      await tester.pumpWidget(
        MaterialApp(
          theme: lightTheme,
          home: PreferenceInsightsScreen(controller: emptyController),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(preferenceInsightsEmptyTagsKey), findsOneWidget);
      expect(find.textContaining('已跳过缺标签本地记录 1 条'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'allows removing a preferred tag that dropped to a negative score',
    (tester) async {
      final kv = _MemoryRecommendKv();
      final controller = TagRecommendController(
        store: RecommendStore(
          kv: kv,
          nowMs: () => fixedNow.millisecondsSinceEpoch,
        ),
        localDataSource: _SpyLocalDataSource(
          buildRecommendLocalDataset(<ShelfItem>[]),
        ),
        folderSource: _FakeOfficialFolderSource(),
        now: () => fixedNow,
      );
      await controller.setEnabled(true);
      await controller.applyImportedTags(
        orderedTags: const <String>['负分优先'],
        excludedTags: const <String>[],
      );
      await controller.setFeedback(
        workId: 801,
        vote: TagFeedbackVote.dislike,
        tags: const <String>['负分优先'],
      );
      expect(
        controller.snapshot.ranking?.profile.affinityOf('负分优先'),
        lessThan(0.0),
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: lightTheme,
          home: PreferenceInsightsScreen(controller: controller),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(preferenceInsightsNegativeSectionKey));
      await tester.pumpAndSettle();
      final card = find.byKey(const Key('PREF_INSIGHT_TAG_负分优先'));
      expect(card, findsOneWidget);
      await tester.ensureVisible(card);
      await tester.tap(card);
      await tester.pumpAndSettle();
      expect(find.textContaining('优先#1'), findsOneWidget);

      final unpin = find.byKey(const Key('PREF_INSIGHT_UNPIN_负分优先'));
      expect(unpin, findsOneWidget);
      await tester.ensureVisible(unpin);
      await tester.tap(unpin);
      await tester.pumpAndSettle();
      expect(controller.storedState.importedTags.orderedTags, isEmpty);
      expect(find.byKey(const Key('PREF_INSIGHT_UNPIN_负分优先')), findsNothing);
    },
  );

  testWidgets('surfaces zero-score preferred tags for search and removal', (
    tester,
  ) async {
    final kv = _MemoryRecommendKv();
    final controller = TagRecommendController(
      store: RecommendStore(
        kv: kv,
        nowMs: () => fixedNow.millisecondsSinceEpoch,
      ),
      localDataSource: _SpyLocalDataSource(
        buildRecommendLocalDataset(<ShelfItem>[]),
      ),
      folderSource: _FakeOfficialFolderSource(),
      engine: const TagRecommendationEngine(
        config: TagEngineConfig(importedWeight: 0.0),
      ),
      now: () => fixedNow,
    );
    await controller.setEnabled(true);
    await controller.applyImportedTags(
      orderedTags: const <String>['零分优先'],
      excludedTags: const <String>[],
    );
    expect(
      controller.snapshot.ranking?.profile.affinityOf('零分优先'),
      equals(0.0),
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: lightTheme,
        home: PreferenceInsightsScreen(controller: controller),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(preferenceInsightsNeutralSectionKey), findsOneWidget);
    final card = find.byKey(const Key('PREF_INSIGHT_TAG_零分优先'));
    expect(card, findsOneWidget);

    await tester.enterText(find.byKey(preferenceInsightsSearchFieldKey), '零分');
    await tester.pumpAndSettle();
    expect(card, findsOneWidget);

    await tester.enterText(find.byKey(preferenceInsightsSearchFieldKey), '无关词');
    await tester.pumpAndSettle();
    expect(find.byKey(preferenceInsightsSearchEmptyKey), findsOneWidget);
    await tester.tap(find.byKey(preferenceInsightsSearchClearKey));
    await tester.pumpAndSettle();

    await tester.ensureVisible(card);
    await tester.tap(card);
    await tester.pumpAndSettle();
    final unpin = find.byKey(const Key('PREF_INSIGHT_UNPIN_零分优先'));
    expect(unpin, findsOneWidget);
    await tester.ensureVisible(unpin);
    await tester.tap(unpin);
    await tester.pumpAndSettle();
    expect(controller.storedState.importedTags.orderedTags, isEmpty);
    expect(card, findsNothing);
  });

  testWidgets('ignores stale load errors after opt-in is turned off mid-load', (
    tester,
  ) async {
    final kv = _MemoryRecommendKv();
    final staleLoad = Completer<RecommendLocalDataset>();
    final source = _ScriptedLocalDataSource([
      () async => throw StateError('first load failed'),
      () => staleLoad.future,
    ]);
    final controller = TagRecommendController(
      store: RecommendStore(
        kv: kv,
        nowMs: () => fixedNow.millisecondsSinceEpoch,
      ),
      localDataSource: source,
      folderSource: _FakeOfficialFolderSource(),
      now: () => fixedNow,
    );
    await expectLater(controller.setEnabled(true), throwsStateError);
    expect(controller.isEnabled, isTrue);

    await tester.pumpWidget(
      MaterialApp(
        theme: lightTheme,
        home: PreferenceInsightsScreen(controller: controller),
      ),
    );
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    await controller.setEnabled(false);
    await tester.pump();
    expect(find.byKey(preferenceInsightsOptInOffKey), findsOneWidget);

    staleLoad.completeError(StateError('stale failure'));
    await tester.pumpAndSettle();
    expect(find.byKey(preferenceInsightsOptInOffKey), findsOneWidget);
    expect(find.text('加载偏好分析失败'), findsNothing);
    expect(source.loadCalls, 2);
  });

  testWidgets(
    'tab labels have readable rendered contrast in light and dark at 320px',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final controller = TagRecommendController(
        store: RecommendStore(kv: _MemoryRecommendKv()),
        localDataSource: _SpyLocalDataSource(RecommendLocalDataset.empty),
        folderSource: _FakeOfficialFolderSource(),
        now: () => fixedNow,
      );
      await controller.setEnabled(true);
      await controller.setFeedback(
        workId: 901,
        vote: TagFeedbackVote.like,
        tags: const ['旅行'],
      );
      addTearDown(controller.dispose);

      for (final theme in [lightTheme!, darkTheme!]) {
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: const TextScaler.linear(1.3)),
              child: child!,
            ),
            home: PreferenceInsightsScreen(controller: controller),
          ),
        );
        await tester.pumpAndSettle();
        final tabBar = tester.widget<TabBar>(
          find.byKey(preferenceInsightsTabBarKey),
        );
        final appBar = tester.widget<AppBar>(find.byType(AppBar));
        expect(appBar.backgroundColor, theme.colorScheme.surface);
        expect(tabBar.labelColor, theme.colorScheme.onSurface);
        expect(tabBar.unselectedLabelColor, theme.colorScheme.onSurfaceVariant);

        // Inspect resolved RichText, not just the declared theme or widget text.
        for (final selectedKey in [
          preferenceInsightsTagsTabKey,
          preferenceInsightsFeedbackTabKey,
        ]) {
          await tester.tap(find.byKey(selectedKey));
          await tester.pumpAndSettle();
          for (final key in [
            preferenceInsightsTagsTabKey,
            preferenceInsightsFeedbackTabKey,
          ]) {
            final label = tester.widget<RichText>(
              find.descendant(
                of: find.byKey(key),
                matching: find.byType(RichText),
              ),
            );
            final style = label.text.style!;
            final color = style.foreground?.color ?? style.color!;
            expect(
              color,
              key == selectedKey
                  ? theme.colorScheme.onSurface
                  : theme.colorScheme.onSurfaceVariant,
            );
            final foreground = Color.alphaBlend(color, appBar.backgroundColor!);
            final f = foreground.computeLuminance();
            final b = appBar.backgroundColor!.computeLuminance();
            final contrast = f > b
                ? (f + 0.05) / (b + 0.05)
                : (b + 0.05) / (f + 0.05);
            expect(contrast, greaterThanOrEqualTo(4.5));
            expect(style.fontSize, greaterThanOrEqualTo(14));
            expect(
              label.textScaler.scale(style.fontSize!),
              greaterThanOrEqualTo(18.2),
            );
            expect(
              tester.getSize(find.byKey(key)).height,
              greaterThanOrEqualTo(46),
            );
          }
          expect(tester.takeException(), isNull);
        }
      }
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final oldFails in [false, true]) {
    testWidgets(
      'controller swap ignores old load ${oldFails ? 'failure' : 'success'} while new load is pending',
      (tester) async {
        final oldLoad = Completer<RecommendLocalDataset>();
        final newLoad = Completer<RecommendLocalDataset>();
        TagRecommendController makeController(
          Completer<RecommendLocalDataset> load,
        ) => TagRecommendController(
          store: RecommendStore(kv: _MemoryRecommendKv()),
          localDataSource: _ScriptedLocalDataSource([
            () async => throw StateError('initial local load failed'),
            () => load.future,
          ]),
          folderSource: _FakeOfficialFolderSource(),
          now: () => fixedNow,
        );
        final oldController = makeController(oldLoad);
        final newController = makeController(newLoad);
        addTearDown(oldController.dispose);
        addTearDown(newController.dispose);
        await expectLater(oldController.setEnabled(true), throwsStateError);
        await expectLater(newController.setEnabled(true), throwsStateError);

        Widget screen(TagRecommendController controller) => MaterialApp(
          theme: lightTheme,
          home: PreferenceInsightsScreen(controller: controller),
        );
        await tester.pumpWidget(screen(oldController));
        await tester.pump();
        await tester.pumpWidget(screen(newController));
        await tester.pump();
        expect(find.byType(CircularProgressIndicator), findsOneWidget);

        if (oldFails) {
          oldLoad.completeError(StateError('old controller failure'));
        } else {
          oldLoad.complete(RecommendLocalDataset.empty);
        }
        await tester.pump();
        expect(find.byType(CircularProgressIndicator), findsOneWidget);
        expect(find.text('读取本地偏好数据失败'), findsNothing);
        expect(tester.takeException(), isNull);

        newLoad.complete(RecommendLocalDataset.empty);
        await tester.pumpAndSettle();
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(find.byKey(preferenceInsightsEmptyTagsKey), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets(
    'empty search echoes trimmed original input while folded key drives matching',
    (tester) async {
      String foldTraditional(String raw) => defaultCanonicalizeTag(
        raw,
      ).replaceAll('純愛', '纯爱').replaceAll('無結果漢字', '无结果汉字');

      final kv = _MemoryRecommendKv();
      final dataset = buildRecommendLocalDataset(<ShelfItem>[
        _makeShelfItem(
          id: 951,
          title: '繁简搜索本',
          downloadTags: const <String>['纯爱'],
          viewedAt: 1700000000000,
          lastPage: 10,
          totalPages: 20,
        ),
      ]);
      final controller = TagRecommendController(
        store: RecommendStore(
          kv: kv,
          nowMs: () => fixedNow.millisecondsSinceEpoch,
        ),
        localDataSource: _SpyLocalDataSource(dataset),
        folderSource: _FakeOfficialFolderSource(),
        tagCanonicalizerLoader: () async => foldTraditional,
        now: () => fixedNow,
      );
      addTearDown(controller.dispose);
      await controller.setEnabled(true);

      await tester.pumpWidget(
        MaterialApp(
          theme: lightTheme,
          home: PreferenceInsightsScreen(controller: controller),
        ),
      );
      await tester.pumpAndSettle();

      // Folded key matches Traditional query against Simplified tag.
      await tester.enterText(
        find.byKey(preferenceInsightsSearchFieldKey),
        '  純愛  ',
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('PREF_INSIGHT_TAG_纯爱')), findsOneWidget);
      expect(find.byKey(preferenceInsightsSearchEmptyKey), findsNothing);

      // Empty search echoes trimmed Traditional input instead of folded key.
      await tester.enterText(
        find.byKey(preferenceInsightsSearchFieldKey),
        '  無結果漢字  ',
      );
      await tester.pumpAndSettle();
      expect(find.byKey(preferenceInsightsSearchEmptyKey), findsOneWidget);
      expect(find.text('未找到包含「無結果漢字」的标签'), findsOneWidget);
      expect(find.textContaining('无结果汉字'), findsNothing);

      // Empty search preserves original casing for mixed-case ASCII queries.
      await tester.enterText(
        find.byKey(preferenceInsightsSearchFieldKey),
        '  FooBar  ',
      );
      await tester.pumpAndSettle();
      expect(find.byKey(preferenceInsightsSearchEmptyKey), findsOneWidget);
      expect(find.text('未找到包含「FooBar」的标签'), findsOneWidget);
      expect(find.textContaining('foobar'), findsNothing);

      await tester.tap(find.byKey(preferenceInsightsSearchClearKey));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('PREF_INSIGHT_TAG_纯爱')), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'surfaces storage error snackbar on failed tag edit and recovers for subsequent edits',
    (tester) async {
      final kv = _MemoryRecommendKv();
      final dataset = buildRecommendLocalDataset(<ShelfItem>[
        _makeShelfItem(
          id: 961,
          title: '存储失败测试本',
          downloadTags: const <String>['纯爱'],
          viewedAt: 1700000000000,
          lastPage: 10,
          totalPages: 20,
        ),
      ]);
      final controller = TagRecommendController(
        store: RecommendStore(
          kv: kv,
          nowMs: () => fixedNow.millisecondsSinceEpoch,
        ),
        localDataSource: _SpyLocalDataSource(dataset),
        folderSource: _FakeOfficialFolderSource(),
        now: () => fixedNow,
      );
      addTearDown(controller.dispose);
      await controller.setEnabled(true);

      await tester.pumpWidget(
        MaterialApp(
          theme: lightTheme,
          home: PreferenceInsightsScreen(controller: controller),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('PREF_INSIGHT_TAG_纯爱')));
      await tester.pumpAndSettle();

      const storageError = RecommendStorageException(
        kind: RecommendStorageErrorKind.corruptJson,
        detail: 'simulated storage write failure',
      );
      kv.onWrite = (_, _) async {
        throw storageError;
      };
      await tester.ensureVisible(
        find.byKey(const Key('PREF_INSIGHT_EXCLUDE_纯爱')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('PREF_INSIGHT_EXCLUDE_纯爱')));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(SnackBar),
          matching: find.text(storageError.userMessage),
        ),
        findsOneWidget,
      );
      expect(controller.storedState.importedTags.excludedTags, isEmpty);

      // Recovery: clearing the fault allows subsequent edits to succeed.
      kv.onWrite = null;
      await tester.tap(find.byKey(const Key('PREF_INSIGHT_EXCLUDE_纯爱')));
      await tester.pumpAndSettle();
      expect(controller.storedState.importedTags.excludedTags, contains('纯爱'));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('ignores stale undo action after style epoch changes', (
    tester,
  ) async {
    final kv = _MemoryRecommendKv();
    final dataset = buildRecommendLocalDataset(<ShelfItem>[
      _makeShelfItem(
        id: 962,
        title: '风格切换撤销本',
        downloadTags: const <String>['纯爱'],
        viewedAt: 1700000000000,
        lastPage: 10,
        totalPages: 20,
      ),
    ]);
    final controller = TagRecommendController(
      store: RecommendStore(
        kv: kv,
        nowMs: () => fixedNow.millisecondsSinceEpoch,
      ),
      localDataSource: _SpyLocalDataSource(dataset),
      folderSource: _FakeOfficialFolderSource(),
      now: () => fixedNow,
    );
    addTearDown(controller.dispose);
    await controller.setEnabled(true);

    await tester.pumpWidget(
      MaterialApp(
        theme: lightTheme,
        home: PreferenceInsightsScreen(controller: controller),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('PREF_INSIGHT_TAG_纯爱')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(
      find.byKey(const Key('PREF_INSIGHT_EXCLUDE_纯爱')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('PREF_INSIGHT_EXCLUDE_纯爱')));
    await tester.pumpAndSettle();
    expect(controller.storedState.importedTags.excludedTags, contains('纯爱'));
    final undoAction = tester.widget<SnackBarAction>(
      find.byType(SnackBarAction),
    );
    expect(undoAction.label, '撤销');

    // Switch to a new style; the snackbar is dismissed and the captured undo
    // callback becomes stale across the style epoch boundary.
    await controller.createStyle('新风格');
    await tester.pumpAndSettle();
    expect(find.text('撤销'), findsNothing);
    final writesAfterSwitch = kv.writeCalls;

    // Invoking the stale undo callback must be a no-op.
    undoAction.onPressed();
    await tester.pumpAndSettle();
    expect(kv.writeCalls, writesAfterSwitch);
    expect(controller.storedState.importedTags.excludedTags, isEmpty);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'tab bar keeps count labels single-line and horizontally aligned across phone widths and text scales',
    (tester) async {
      final kv = _MemoryRecommendKv();
      final stateStore = DiscoveryStateStore(kv: kv, scopeProvider: () => '');
      await stateStore.dismiss(<int>[for (var i = 1; i <= 24; i++) 2000 + i]);

      final controller = TagRecommendController(
        store: RecommendStore(
          kv: kv,
          nowMs: () => fixedNow.millisecondsSinceEpoch,
        ),
        localDataSource: _SpyLocalDataSource(RecommendLocalDataset.empty),
        folderSource: _FakeOfficialFolderSource(),
        discoveryStateStore: stateStore,
        now: () => fixedNow,
      );
      addTearDown(controller.dispose);
      await controller.setEnabled(true);
      for (var i = 1; i <= 128; i++) {
        await controller.setFeedback(
          workId: 3000 + i,
          vote: i.isEven ? TagFeedbackVote.like : TagFeedbackVote.dislike,
          tags: const <String>['纯爱'],
        );
      }

      addTearDown(tester.view.reset);

      for (final size in const <Size>[Size(360, 800), Size(412, 915)]) {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;

        for (final scale in const <double>[1.0, 1.15, 1.3]) {
          await tester.pumpWidget(
            MaterialApp(
              theme: lightTheme,
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: TextScaler.linear(scale)),
                child: child!,
              ),
              home: PreferenceInsightsScreen(
                controller: controller,
                discoveryStateStore: stateStore,
                originProviderForTest: () => 'https://offline.invalid',
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(tester.takeException(), isNull);
          expect(find.text('标签偏好'), findsOneWidget);
          expect(find.text('反馈记录 (128)'), findsOneWidget);
          expect(find.text('已隐藏 (24)'), findsOneWidget);

          final tabKeys = const <Key>[
            preferenceInsightsTagsTabKey,
            preferenceInsightsFeedbackTabKey,
            preferenceInsightsHiddenTabKey,
          ];
          final textCenterYs = <double>[];
          final tabCenterYs = <double>[];
          for (final key in tabKeys) {
            final richTextFinder = find.descendant(
              of: find.byKey(key),
              matching: find.byType(RichText),
            );
            expect(richTextFinder, findsOneWidget);
            final paragraph = tester.renderObject<RenderParagraph>(
              richTextFinder,
            );
            final painter = TextPainter(
              text: paragraph.text,
              textDirection: paragraph.textDirection,
              textScaler: paragraph.textScaler,
              maxLines: paragraph.maxLines,
            )..layout(maxWidth: paragraph.constraints.maxWidth);
            addTearDown(painter.dispose);
            expect(
              painter.computeLineMetrics().length,
              1,
              reason:
                  'Tab $key must render single-line at ${size.width}x${size.height} scale=$scale',
            );
            final plainText = paragraph.text.toPlainText();
            final boxes = paragraph.getBoxesForSelection(
              TextSelection(baseOffset: 0, extentOffset: plainText.length),
            );
            expect(boxes, isNotEmpty);
            expect(
              boxes.map((b) => b.top.round()).toSet().length,
              1,
              reason:
                  'Tab $key boxes must sit on one horizontal line at ${size.width}x${size.height} scale=$scale',
            );
            textCenterYs.add(tester.getCenter(richTextFinder).dy);
            tabCenterYs.add(tester.getCenter(find.byKey(key)).dy);
          }

          for (var i = 1; i < tabKeys.length; i++) {
            expect(
              (textCenterYs[i] - textCenterYs[0]).abs(),
              lessThanOrEqualTo(1.5),
              reason:
                  'Tab text center.dy mismatch at ${size.width}x${size.height} scale=$scale',
            );
            expect(
              (tabCenterYs[i] - tabCenterYs[0]).abs(),
              lessThanOrEqualTo(1.5),
              reason:
                  'Tab box center.dy mismatch at ${size.width}x${size.height} scale=$scale',
            );
          }
        }
      }

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
