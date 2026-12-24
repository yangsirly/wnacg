import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/downloads.dart' as downloads;
import 'package:wnacg/backend/site.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/lab/discover/creator_watch.dart';
import 'package:wnacg/lab/discover/creator_watch_screen.dart';
import 'package:wnacg/lab/discover/discover_models.dart';
import 'package:wnacg/lab/discover/discover_screen.dart';
import 'package:wnacg/lab/discover/discover_store.dart';
import 'package:wnacg/lab/lab_screen.dart';
import 'package:wnacg/lab/recommend/discovery_screen.dart';
import 'package:wnacg/lab/recommend/recommend_controller.dart';
import 'package:wnacg/lab/recommend/recommend_models.dart';
import 'package:wnacg/lab/recommend/recommend_repository.dart';
import 'package:wnacg/lab/recommend/recommend_request_governor.dart';
import 'package:wnacg/lab/recommend/recommend_screen.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';
import 'package:wnacg/lab/share/reading_list_store.dart';
import 'package:wnacg/lab/share/reading_lists_screen.dart';
import 'package:wnacg/lab/shelf/shelf_models.dart';

class _MemRecommendKv implements RecommendKvStore {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String> read(String key) async => values[key] ?? '';

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }
}

class _StaticLocalSource implements RecommendLocalDataSource {
  const _StaticLocalSource(this.dataset);
  final RecommendLocalDataset dataset;

  @override
  Future<RecommendLocalDataset> loadTaggedLocalData({
    int historyLimit = defaultRecommendHistoryLimit,
  }) async => dataset;
}

ComicSimple _comic(int id, String title) =>
    ComicSimple(id: id, cover: '', title: title, favouriteId: 0);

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

RecommendLocalDataset _sampleDataset() {
  return buildRecommendLocalDataset(<ShelfItem>[
    _makeShelfItem(
      id: 101,
      title: '本地纯爱测试本',
      tags: const <String>['纯爱', '校园'],
      viewedAt: 1700000100000,
    ),
    _makeShelfItem(id: 102, title: '本地奇幻测试本', tags: const <String>['奇幻', '冒险']),
  ]);
}

void main() {
  group('sanitizeWideSiteError', () {
    test(
      'maps rate limit, challenge, cross-origin, parse, timeout, and fallback',
      () {
        const challenge = '站点触发访问校验，已自动暂停';
        const crossOrigin = '站点域名变化，已自动暂停';
        const parse = '站点返回结构异常，已自动暂停';
        const timeout = '站点请求超时，已自动暂停';
        const fallback = '请求失败，请稍后重试';

        expect(
          sanitizeWideSiteError(
            const SiteHttpException(
              'too many requests',
              statusCode: 429,
              retryAfter: Duration(seconds: 45),
            ),
            retryAfterCap: const Duration(seconds: 120),
            challengeMessage: challenge,
            crossOriginMessage: crossOrigin,
            parseMessage: parse,
            timeoutMessage: timeout,
            fallbackMessage: fallback,
          ),
          '上游限流（HTTP 429，建议等待 45 秒）',
        );
        expect(
          sanitizeWideSiteError(
            const SiteHttpException('service unavailable', statusCode: 503),
            retryAfterCap: const Duration(seconds: 120),
            challengeMessage: challenge,
            crossOriginMessage: crossOrigin,
            parseMessage: parse,
            timeoutMessage: timeout,
            fallbackMessage: fallback,
          ),
          '站点响应异常（HTTP 503）',
        );
        expect(
          sanitizeWideSiteError(
            const SiteChallengeException('blocked'),
            retryAfterCap: const Duration(seconds: 120),
            challengeMessage: challenge,
            crossOriginMessage: crossOrigin,
            parseMessage: parse,
            timeoutMessage: timeout,
            fallbackMessage: fallback,
          ),
          challenge,
        );
        expect(
          sanitizeWideSiteError(
            SiteCrossOriginException(
              'origin changed',
              targetUri: Uri.parse('https://other.example.test'),
            ),
            retryAfterCap: const Duration(seconds: 120),
            challengeMessage: challenge,
            crossOriginMessage: crossOrigin,
            parseMessage: parse,
            timeoutMessage: timeout,
            fallbackMessage: fallback,
          ),
          crossOrigin,
        );
        expect(
          sanitizeWideSiteError(
            const SiteParseException('bad html'),
            retryAfterCap: const Duration(seconds: 120),
            challengeMessage: challenge,
            crossOriginMessage: crossOrigin,
            parseMessage: parse,
            timeoutMessage: timeout,
            fallbackMessage: fallback,
          ),
          parse,
        );
        expect(
          sanitizeWideSiteError(
            TimeoutException('slow'),
            retryAfterCap: const Duration(seconds: 120),
            challengeMessage: challenge,
            crossOriginMessage: crossOrigin,
            parseMessage: parse,
            timeoutMessage: timeout,
            fallbackMessage: fallback,
          ),
          timeout,
        );
        expect(
          sanitizeWideSiteError(
            StateError('internal secret details'),
            retryAfterCap: const Duration(seconds: 120),
            challengeMessage: challenge,
            crossOriginMessage: crossOrigin,
            parseMessage: parse,
            timeoutMessage: timeout,
            fallbackMessage: fallback,
          ),
          fallback,
        );
      },
    );
  });

  group('Lab UX polish: above-the-fold, sheets, and plain Chinese copy', () {
    testWidgets(
      'LabScreen lists 发现筛选 and 画师关注 without 阅读偏好; ReadingListsScreen uses 画师关注',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(390, 844));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(const MaterialApp(home: LabScreen()));
        await tester.pumpAndSettle();

        expect(find.text('阅读偏好'), findsNothing);
        expect(find.text('发现筛选'), findsOneWidget);
        expect(find.text('画师关注'), findsOneWidget);
        expect(find.byKey(labCreatorWatchEntryKey), findsOneWidget);

        final mem = <String, String>{};
        await tester.pumpWidget(
          MaterialApp(
            home: ReadingListsScreen(
              storeForTest: ReadingListStore(
                read: (k) async => mem[k],
                write: (k, v) async => mem[k] = v,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('画师关注'), findsOneWidget);
        expect(find.text('关注作者'), findsNothing);
      },
    );

    testWidgets(
      'DiscoverScreen shows first item above the fold on 390x844 and moves scope & opt-in to settings sheet',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(390, 844));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final memDiscover = <String, String>{};
        final prevRepo = discoverRuleRepository;
        host_config.host = 'https://mirror-a.example.test';
        discoverRuleRepository = DiscoverRuleRepository(
          readProperty: (k) async => memDiscover[k] ?? '',
          writeProperty: (k, v) async => memDiscover[k] = v,
        );
        discoverStore.clear();
        addTearDown(() {
          discoverStore.clear();
          discoverRuleRepository = prevRepo;
        });

        discoverStore.recordLoadedPage(
          origin: 'https://mirror-a.example.test',
          source: DiscoverSource.updates,
          channelKey: 'all',
          channelLabel: '全部更新',
          page: 1,
          result: FetchComicResult(
            comics: <ComicSimple>[
              _comic(901, '[汉化] 第一本测试漫画'),
              _comic(902, '[汉化] 第二本测试漫画'),
            ],
            currentPage: 1,
            maxPage: 2,
          ),
        );

        await tester.pumpWidget(const MaterialApp(home: DiscoverScreen()));
        await tester.pumpAndSettle();

        expect(find.text('发现筛选'), findsOneWidget);
        expect(find.byKey(const Key('DISCOVER_SCOPE_BANNER')), findsNothing);
        expect(
          find.byKey(const Key('DISCOVER_FEED_EXCLUSIONS_OPT_IN')),
          findsNothing,
        );
        expect(find.textContaining('completed'), findsNothing);

        final firstItem = find.byKey(const Key('DISCOVER_ITEM_901'));
        expect(firstItem, findsOneWidget);
        final rect = tester.getRect(firstItem);
        expect(rect.top, lessThan(844));
        expect(rect.bottom, lessThanOrEqualTo(844));

        await tester.tap(find.byKey(const Key('DISCOVER_SETTINGS_ACTION')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('DISCOVER_SCOPE_BANNER')), findsOneWidget);
        expect(find.textContaining('已读完按本地阅读历史判定'), findsOneWidget);
        expect(find.textContaining('completed'), findsNothing);
        expect(
          find.byKey(const Key('DISCOVER_FEED_EXCLUSIONS_OPT_IN')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'RecommendScreen shows first ranked item above the fold on 390x844 and moves secondary controls to manage sheet',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(390, 844));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final kv = _MemRecommendKv();
        final controller = TagRecommendController(
          store: RecommendStore(kv: kv),
          localDataSource: _StaticLocalSource(_sampleDataset()),
          now: () => DateTime.fromMillisecondsSinceEpoch(1700000100000),
        );
        await controller.setEnabled(true);

        await tester.pumpWidget(
          MaterialApp(home: RecommendScreen(controllerForTest: controller)),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(recommendSummaryCardKey), findsNothing);
        expect(find.byKey(recommendJmImportButtonKey), findsNothing);
        expect(find.textContaining('jmcomic-next'), findsNothing);

        final firstItem = find.byKey(const Key('RECOMMEND_ITEM_101'));
        expect(firstItem, findsOneWidget);
        final rect = tester.getRect(firstItem);
        expect(rect.top, lessThan(844));
        expect(rect.bottom, lessThanOrEqualTo(844));

        await tester.tap(find.byKey(recommendManageSheetButtonKey));
        await tester.pumpAndSettle();
        expect(find.byKey(recommendEnableSwitchKey), findsOneWidget);
        expect(find.byKey(recommendSummaryCardKey), findsOneWidget);
        expect(find.byKey(recommendOfficialFolderButtonKey), findsOneWidget);
        expect(find.byKey(recommendPasteImportButtonKey), findsOneWidget);
        expect(find.byKey(recommendShareCopyButtonKey), findsOneWidget);
        expect(find.byKey(recommendClearDisableButtonKey), findsOneWidget);
        expect(find.textContaining('jmcomic-next'), findsNothing);
      },
    );

    testWidgets(
      'CreatorWatchScreen hides inline disclaimers, simplifies candidate labels, and exposes info sheet',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(390, 844));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final mem = <String, String>{};
        final controller = CreatorWatchController(
          repository: CreatorWatchRepository(
            read: (k) async => mem[k] ?? '',
            write: (k, v) async => mem[k] = v,
          ),
        );
        await controller.load();
        await controller.saveArtist(WatchedArtist(name: '测试画师'));
        await controller.observeLoaded(<ComicSimple>[
          _comic(501, '[社团 (测试画师)] 候选作品标题'),
        ]);

        await tester.pumpWidget(
          MaterialApp(home: CreatorWatchScreen(controller: controller)),
        );
        await tester.pumpAndSettle();

        expect(find.textContaining('最多 40 位画师'), findsNothing);
        expect(find.text('测试画师'), findsOneWidget);
        final artistRect = tester.getRect(find.text('测试画师'));
        expect(artistRect.top, lessThan(844));

        await tester.tap(find.textContaining('候选'));
        await tester.pumpAndSettle();
        expect(find.textContaining('按标题匹配 · 仅供参考'), findsOneWidget);
        expect(find.textContaining('标题括号画师位'), findsNothing);
        expect(find.textContaining('标题字面（角色不明）'), findsNothing);
        expect(find.textContaining('候选 · 未确认作品归属'), findsNothing);

        await tester.tap(find.byKey(const Key('CREATOR_WATCH_INFO_ACTION')));
        await tester.pumpAndSettle();
        expect(find.text('画师关注说明'), findsOneWidget);
        expect(
          find.byKey(const Key('CREATOR_WATCH_INFO_SCOPE')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'RecommendDiscoveryScreen hides inline wide disclosure and shows plain Chinese info sheet on tap',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(390, 844));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final kv = _MemRecommendKv();
        final controller = TagRecommendController(
          store: RecommendStore(kv: kv),
          localDataSource: _StaticLocalSource(_sampleDataset()),
          now: () => DateTime.fromMillisecondsSinceEpoch(1700000300000),
        );
        await controller.setEnabled(true);

        await tester.pumpWidget(
          MaterialApp(
            home: RecommendDiscoveryScreen(
              controller: controller,
              tagPageLoaderForTest: (tag, page) async => const FetchComicResult(
                comics: <ComicSimple>[],
                currentPage: 1,
                maxPage: 1,
              ),
              autoFirstStageEnrichForTest: false,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(wideDiscoveryDisclosureTextKey), findsNothing);
        expect(find.textContaining('缓存命中'), findsNothing);
        expect(find.textContaining('≥90 天'), findsNothing);

        await tester.tap(find.byKey(wideDiscoveryInfoButtonKey));
        await tester.pumpAndSettle();
        expect(find.byKey(wideDiscoveryDisclosureTextKey), findsOneWidget);
        expect(find.textContaining('缓存命中'), findsNothing);
        expect(find.textContaining('≥90 天'), findsNothing);
      },
    );
  });
}
