import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/convert.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/lab/discover/discover_access.dart';
import 'package:wnacg/lab/discover/discover_filter.dart';
import 'package:wnacg/lab/discover/discover_matcher.dart';
import 'package:wnacg/lab/discover/discover_models.dart';
import 'package:wnacg/lab/discover/discover_screen.dart';
import 'package:wnacg/lab/discover/discover_store.dart';
import 'package:wnacg/lab/lab_screen.dart';
import 'package:wnacg/lab/recommend/discover_exclusion_bridge.dart';
import 'package:wnacg/lab/recommend/discovery_screen.dart';
import 'package:wnacg/lab/recommend/discovery_state_store.dart';
import 'package:wnacg/lab/recommend/recommend_controller.dart';
import 'package:wnacg/lab/recommend/recommend_models.dart';
import 'package:wnacg/lab/recommend/recommend_repository.dart';
import 'package:wnacg/lab/recommend/recommend_screen.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';
import 'package:wnacg/lab/recommend/wide_feed_gate.dart';
import 'package:wnacg/lab/share/reading_list_store.dart';
import 'package:wnacg/lab/share/reading_lists_screen.dart';
import 'package:wnacg/screens/app_screen.dart';
import 'package:wnacg/screens/browser_screen.dart';
import 'package:wnacg/screens/components/main_tab_header.dart';

class _RejectHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw const SocketException('Direct network calls disabled in test');
  }
}

class _CountingZhConverter implements ZhConverter {
  final ZhConverter _inner;
  final Map<String, int> callsByInput = <String, int>{};
  int totalCalls = 0;

  _CountingZhConverter(this._inner);

  @override
  int get cacheLimit => _inner.cacheLimit;

  @override
  int get cacheLength => _inner.cacheLength;

  @override
  void clearCache() => _inner.clearCache();

  @override
  String convert(String input) {
    totalCalls++;
    callsByInput.update(input, (count) => count + 1, ifAbsent: () => 1);
    return _inner.convert(input);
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

class _StubLocalDataSource implements RecommendLocalDataSource {
  final RecommendLocalDataset dataset;
  int loadCalls = 0;

  _StubLocalDataSource(this.dataset);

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
        maxPage: 1,
      );
}

ComicSimple _comic(int id, String title, {int? pageCount = 24}) => ComicSimple(
  id: id,
  title: title,
  cover: '',
  favouriteId: 0,
  pageCount: pageCount,
);

Future<TagRecommendController> _createEnabledController({
  List<String> importedTags = const <String>['纯爱', '短篇'],
}) async {
  final kv = _MemoryRecommendKv();
  final controller = TagRecommendController(
    store: RecommendStore(kv: kv),
    localDataSource: _StubLocalDataSource(RecommendLocalDataset.empty),
    folderSource: _DummyOfficialFolderSource(),
  );
  await controller.setEnabled(true);
  await controller.applyImportedTags(
    orderedTags: importedTags,
    excludedTags: const <String>[],
  );
  await controller.loadView();
  return controller;
}

TagRecommendController _createDisabledController() {
  final kv = _MemoryRecommendKv();
  return TagRecommendController(
    store: RecommendStore(kv: kv),
    localDataSource: _StubLocalDataSource(RecommendLocalDataset.empty),
    folderSource: _DummyOfficialFolderSource(),
  );
}

ReadingListStore _memoryReadingListStore() {
  final mem = <String, String>{};
  return ReadingListStore(
    read: (k) async => mem[k],
    write: (k, v) async => mem[k] = v,
  );
}

DiscoveryStateStore _memoryDiscoveryStateStore() {
  return DiscoveryStateStore(kv: _MemoryRecommendKv());
}

Future<DiscoveryModePreferenceStore> _memoryModeStore({
  bool? initialWide,
}) async {
  final store = DiscoveryModePreferenceStore(kv: _MemoryRecommendKv());
  if (initialWide != null) {
    await store.save(initialWide);
  }
  return store;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    HttpOverrides.global = _RejectHttpOverrides();
    host_config.host = 'https://mirror-a.example.test';
    configureDiscoverAccessForTest(initialEnabled: true, markLoaded: true);
    resetDiscoverForTest();
    discoverFilterMetadata.clear();
  });

  tearDown(() {
    HttpOverrides.global = null;
    resetDiscoverAccessForTest();
    resetDiscoverForTest();
    resetDiscoverExclusionBridgeForTest();
    discoverFilterMetadata.clear();
  });

  group('BridgedDiscoverExclusions & DiscoverExclusionBridge unit tests', () {
    test(
      'honors DiscoverRuleTarget semantics (tag only when known, title, uploader, workDislike) and keepException override',
      () {
        const exclusions = <DiscoverRule>[
          DiscoverRule(
            id: 'e_tag',
            kind: DiscoverRuleKind.exclude,
            keyword: '猎奇',
            target: DiscoverRuleTarget.tag,
          ),
          DiscoverRule(
            id: 'e_title',
            kind: DiscoverRuleKind.exclude,
            keyword: '机翻',
            target: DiscoverRuleTarget.title,
          ),
          DiscoverRule(
            id: 'e_uploader',
            kind: DiscoverRuleKind.exclude,
            keyword: 'spammer',
            target: DiscoverRuleTarget.uploader,
          ),
          DiscoverRule(
            id: 'e_work',
            kind: DiscoverRuleKind.exclude,
            keyword: '404',
            target: DiscoverRuleTarget.workDislike,
          ),
          DiscoverRule(
            id: 'k_title',
            kind: DiscoverRuleKind.keepException,
            keyword: '精校',
            target: DiscoverRuleTarget.title,
          ),
          DiscoverRule(
            id: 'k_tag',
            kind: DiscoverRuleKind.keepException,
            keyword: '白名单标签',
            target: DiscoverRuleTarget.tag,
          ),
        ];

        final bridged = BridgedDiscoverExclusions(
          active: true,
          accountScope: 'guest',
          origin: 'https://mirror-a.example.test',
          rules: exclusions,
        );

        // Tag exclusion: unknown tags must NOT hide the work.
        expect(
          bridged.isExcluded(
            workId: 10,
            title: '猎奇标题但无标签',
            knownTags: const <String>[],
          ),
          isFalse,
        );
        // Tag exclusion: known tag hides the work.
        expect(
          bridged.isExcluded(
            workId: 11,
            title: '普通标题',
            knownTags: const <String>['纯爱', '猎奇'],
          ),
          isTrue,
        );
        // Keep-exception tag rescues an excluded work.
        expect(
          bridged.isExcluded(
            workId: 12,
            title: '普通标题',
            knownTags: const <String>['猎奇', '白名单标签'],
          ),
          isFalse,
        );
        // Title exclusion hides matching title; keep-exception title rescues it.
        expect(bridged.isExcluded(workId: 13, title: '[机翻] 测试作品'), isTrue);
        expect(bridged.isExcluded(workId: 14, title: '[机翻][精校] 测试作品'), isFalse);
        // Uploader exclusion matches detailMetadata uploaderName/uploaderUid.
        expect(
          bridged.isExcluded(
            workId: 15,
            title: '正常标题',
            detailMetadata: const DiscoverDetailMetadata(
              uploaderName: 'Spammer01',
            ),
          ),
          isTrue,
        );
        expect(bridged.isExcluded(workId: 16, title: '正常标题'), isFalse);
        // Work ID exclusion hides matching workId.
        expect(bridged.isExcluded(workId: 404, title: '正常标题'), isTrue);
        // Keep-exception overrides workId exclusion as well.
        expect(bridged.isExcluded(workId: 404, title: '[精校] 正常标题'), isFalse);
      },
    );

    test(
      'passesStrictWideFeedGate applies BridgedDiscoverExclusions and respects keepException',
      () async {
        final controller = await _createEnabledController(
          importedTags: const <String>['纯爱'],
        );
        final profile = controller.snapshot.ranking!.profile;
        final bridged = BridgedDiscoverExclusions(
          active: true,
          rules: const <DiscoverRule>[
            DiscoverRule(
              id: 'e1',
              kind: DiscoverRuleKind.exclude,
              keyword: '禁看',
              target: DiscoverRuleTarget.title,
            ),
            DiscoverRule(
              id: 'k1',
              kind: DiscoverRuleKind.keepException,
              keyword: '例外保留',
              target: DiscoverRuleTarget.title,
            ),
          ],
        );

        expect(
          passesStrictWideFeedGate(
            workId: 100,
            score: 2.0,
            tags: const <String>['纯爱'],
            profile: profile,
            title: '[禁看] 候选',
            discoverExclusions: bridged,
          ),
          isFalse,
        );
        expect(
          passesStrictWideFeedGate(
            workId: 101,
            score: 2.0,
            tags: const <String>['纯爱'],
            profile: profile,
            title: '[禁看][例外保留] 候选',
            discoverExclusions: bridged,
          ),
          isTrue,
        );
      },
    );

    test(
      'DiscoverExclusionBridge is read-only, respects discoverEnabled, and isolates account scopes',
      () async {
        final kv = <String, String>{};
        var writeCount = 0;
        var currentScope = 'acct_a';
        final repo = DiscoverRuleRepository(
          readProperty: (key) async => kv[key] ?? '',
          writeProperty: (key, value) async {
            writeCount++;
            kv[key] = value;
          },
          scopeProvider: () => currentScope,
        );

        await repo.save(
          DiscoverSource.updates,
          DiscoverRuleSet(const <DiscoverRule>[
            DiscoverRule(
              id: 'a_excl',
              kind: DiscoverRuleKind.exclude,
              keyword: 'A屏蔽词',
              target: DiscoverRuleTarget.title,
            ),
          ]),
        );
        await repo.save(
          DiscoverSource.rank,
          DiscoverRuleSet(const <DiscoverRule>[
            DiscoverRule(
              id: 'a_keep',
              kind: DiscoverRuleKind.keepException,
              keyword: 'A例外',
              target: DiscoverRuleTarget.title,
            ),
          ]),
        );

        currentScope = 'acct_b';
        await repo.save(
          DiscoverSource.updates,
          DiscoverRuleSet(const <DiscoverRule>[
            DiscoverRule(
              id: 'b_excl',
              kind: DiscoverRuleKind.exclude,
              keyword: 'B屏蔽词',
              target: DiscoverRuleTarget.title,
            ),
          ]),
        );

        final writesBeforeBridge = writeCount;
        final bridge = DiscoverExclusionBridge(
          ruleRepository: repo,
          discoverEnabledReader: () => discoverEnabled.value,
          ensureDiscoverEnabledLoaded: () async {},
          accountScopeReader: () => recommendAccountScopeId(currentScope),
          originReader: () => 'https://mirror-a.example.test',
          matcherProvider: DiscoverMatcherProvider()..resetForTest(),
        );

        // Account B sees only B's rule, never A's rule.
        final snapB = await bridge.load();
        expect(snapB.hasExclusions, isTrue);
        expect(snapB.isExcluded(workId: 1, title: 'B屏蔽词 作品'), isTrue);
        expect(snapB.isExcluded(workId: 2, title: 'A屏蔽词 作品'), isFalse);

        // Switch to Account A: sees A's updates exclusion + rank keepException.
        currentScope = 'acct_a';
        final snapA = await bridge.load();
        expect(snapA.hasExclusions, isTrue);
        expect(snapA.isExcluded(workId: 3, title: 'A屏蔽词 作品'), isTrue);
        expect(snapA.isExcluded(workId: 4, title: 'A屏蔽词 A例外'), isFalse);
        expect(snapA.isExcluded(workId: 5, title: 'B屏蔽词 作品'), isFalse);

        // Disabling discoverEnabled clears bridged exclusions.
        configureDiscoverAccessForTest(initialEnabled: false, markLoaded: true);
        final snapDisabled = await bridge.load();
        expect(snapDisabled.hasExclusions, isFalse);
        expect(snapDisabled.isExcluded(workId: 3, title: 'A屏蔽词 作品'), isFalse);

        // Bridge never writes to DiscoverRuleRepository.
        expect(writeCount, equals(writesBeforeBridge));
      },
    );

    test(
      'pre-indexed BridgedDiscoverExclusions preserves all targets, script folding, keepException overrides, and edge cases',
      () {
        final zhConverter = ZhConverter.fromDictionaries(
          phrasesText: '獵奇\t猎奇\n漢化\t汉化\n精校\t精校\n完結\t完结\n',
          charactersText: '獵\t猎\n漢\t汉\n體\t体\n',
        );
        final bridged = BridgedDiscoverExclusions(
          active: true,
          accountScope: 'guest',
          origin: 'https://mirror-a.example.test',
          matcher: DiscoverTextMatcher(t2sConverter: zhConverter),
          rules: const <DiscoverRule>[
            DiscoverRule(
              id: 'e_work',
              kind: DiscoverRuleKind.exclude,
              keyword: '777',
              target: DiscoverRuleTarget.workDislike,
            ),
            DiscoverRule(
              id: 'e_work_zero',
              kind: DiscoverRuleKind.exclude,
              keyword: '0',
              target: DiscoverRuleTarget.workDislike,
            ),
            DiscoverRule(
              id: 'e_series',
              kind: DiscoverRuleKind.exclude,
              keyword: '汉化',
              target: DiscoverRuleTarget.seriesDislike,
            ),
            DiscoverRule(
              id: 'e_tag',
              kind: DiscoverRuleKind.exclude,
              keyword: '猎奇',
              target: DiscoverRuleTarget.tag,
            ),
            DiscoverRule(
              id: 'e_uploader',
              kind: DiscoverRuleKind.exclude,
              keyword: 'uid_bad',
              target: DiscoverRuleTarget.uploader,
            ),
            DiscoverRule(
              id: 'e_completed',
              kind: DiscoverRuleKind.exclude,
              keyword: 'completed',
              target: DiscoverRuleTarget.completed,
            ),
            DiscoverRule(
              id: 'e_blank',
              kind: DiscoverRuleKind.exclude,
              keyword: '   ',
              target: DiscoverRuleTarget.tag,
            ),
            DiscoverRule(
              id: 'k_tag',
              kind: DiscoverRuleKind.keepException,
              keyword: '保留体',
              target: DiscoverRuleTarget.tag,
            ),
          ],
        );

        // Non-positive workId is ignored even if '0' is in rules.
        expect(bridged.isExcluded(workId: 0, title: '正常'), isFalse);
        expect(bridged.isExcluded(workId: -1, title: '正常'), isFalse);

        // Positive workDislike matches and can be rescued by keepException tag (via T2S folding).
        expect(bridged.isExcluded(workId: 777, title: '正常'), isTrue);
        expect(
          bridged.isExcluded(
            workId: 777,
            title: '正常',
            knownTags: const <String>['保留體'],
          ),
          isFalse,
        );

        // seriesDislike matches title via T2S folding.
        expect(bridged.isExcluded(workId: 10, title: '[漢化] 作品'), isTrue);

        // tag matches via T2S folding and ignores blank tags.
        expect(
          bridged.isExcluded(
            workId: 11,
            title: '正常',
            knownTags: const <String>['  ', '獵奇'],
          ),
          isTrue,
        );

        // uploader matches uploaderUid.
        expect(
          bridged.isExcluded(workId: 12, title: '正常', uploaderUid: 'UID_BAD'),
          isTrue,
        );

        // completed matches when completed == true or detailMetadata.completed == true.
        expect(
          bridged.isExcluded(workId: 13, title: '正常', completed: true),
          isTrue,
        );
        expect(
          bridged.isExcluded(workId: 14, title: '正常', completed: false),
          isFalse,
        );
        expect(
          bridged.isExcluded(
            workId: 15,
            title: '正常',
            detailMetadata: const DiscoverDetailMetadata(completed: true),
          ),
          isTrue,
        );

        // Empty const instance remains inactive.
        expect(BridgedDiscoverExclusions.empty.isEmpty, isTrue);
        expect(BridgedDiscoverExclusions.empty.hasExclusions, isFalse);
      },
    );

    test(
      'folds each unique tag at most once per isExcluded call across multiple tag rules and short-circuits workDislike',
      () {
        final counting = _CountingZhConverter(
          ZhConverter.fromDictionaries(
            phrasesText: '獵奇\t猎奇\n保留\t保留\n',
            charactersText: '獵\t猎\n體\t体\n',
          ),
        );
        final bridged = BridgedDiscoverExclusions(
          active: true,
          matcher: DiscoverTextMatcher(t2sConverter: counting),
          rules: <DiscoverRule>[
            const DiscoverRule(
              id: 'e_work',
              kind: DiscoverRuleKind.exclude,
              keyword: '900',
              target: DiscoverRuleTarget.workDislike,
            ),
            for (var i = 0; i < 12; i++)
              DiscoverRule(
                id: 'e_tag_$i',
                kind: DiscoverRuleKind.exclude,
                keyword: '屏蔽标签$i',
                target: DiscoverRuleTarget.tag,
              ),
            const DiscoverRule(
              id: 'e_tag_match',
              kind: DiscoverRuleKind.exclude,
              keyword: '猎奇',
              target: DiscoverRuleTarget.tag,
            ),
            for (var i = 0; i < 5; i++)
              DiscoverRule(
                id: 'k_tag_$i',
                kind: DiscoverRuleKind.keepException,
                keyword: '例外标签$i',
                target: DiscoverRuleTarget.tag,
              ),
          ],
        );

        counting.callsByInput.clear();
        counting.totalCalls = 0;

        // Tag appears in both knownTags and detailMetadata.tags with extra spaces,
        // and there are 13 tag exclude rules + 5 tag keep-exception rules.
        final excluded = bridged.isExcluded(
          workId: 100,
          title: '普通标题',
          knownTags: const <String>['普通標籤A', '  普通標籤A  ', '獵奇'],
          detailMetadata: const DiscoverDetailMetadata(
            tags: <String>['普通標籤A', '普通標籤B'],
          ),
        );
        expect(excluded, isTrue);
        // Each unique normalized tag is folded at most once across all 18 tag rules.
        expect(counting.callsByInput['普通標籤a'], 1);
        expect(counting.callsByInput['普通標籤b'], 1);
        expect(counting.callsByInput['獵奇'], 1);

        // workDislike with no keep-exceptions short-circuits with zero ZhConverter calls.
        final noExceptionBridge = BridgedDiscoverExclusions(
          active: true,
          matcher: DiscoverTextMatcher(t2sConverter: counting),
          rules: const <DiscoverRule>[
            DiscoverRule(
              id: 'e_work',
              kind: DiscoverRuleKind.exclude,
              keyword: '900',
              target: DiscoverRuleTarget.workDislike,
            ),
            DiscoverRule(
              id: 'e_tag',
              kind: DiscoverRuleKind.exclude,
              keyword: '猎奇',
              target: DiscoverRuleTarget.tag,
            ),
          ],
        );
        counting.totalCalls = 0;
        expect(
          noExceptionBridge.isExcluded(
            workId: 900,
            title: '繁體標題',
            knownTags: const <String>['繁體標籤1', '繁體標籤2'],
          ),
          isTrue,
        );
        expect(counting.totalCalls, 0);
      },
    );
  });

  group('Direct discovery entry points and copy reframing', () {
    testWidgets(
      'AppScreen keeps 4-tab BottomNavigationBar unchanged and BrowserScreen exposes direct discovery entry',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(390, 844));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          const MaterialApp(home: AppScreen(initialIndex: 1)),
        );
        await tester.pump();

        final navBar = tester.widget<BottomNavigationBar>(
          find.byKey(mainBottomNavKey),
        );
        expect(navBar.items.length, equals(4));
        expect(
          navBar.items.map((item) => item.label).toList(),
          equals(<String>['首页', '更新', '排行', '我的书架']),
        );

        final browserAppBar = find.descendant(
          of: find.byType(BrowserScreen),
          matching: find.byType(AppBar),
        );
        final discoveryAction = find.descendant(
          of: browserAppBar,
          matching: find.byKey(mainTabDiscoveryActionKey),
        );
        expect(discoveryAction, findsOneWidget);

        await tester.tap(discoveryAction);
        await tester.pumpAndSettle();

        expect(find.byType(RecommendDiscoveryScreen), findsOneWidget);
        expect(find.text('个性发现'), findsOneWidget);
        expect(find.text('发现新作'), findsNothing);
        expect(find.textContaining('查找新作'), findsNothing);
      },
    );

    testWidgets('DiscoverScreen opens RecommendDiscoveryScreen in one tap', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final kv = <String, String>{};
      discoverRuleRepository = DiscoverRuleRepository(
        readProperty: (k) async => kv[k] ?? '',
        writeProperty: (k, v) async => kv[k] = v,
      );

      await tester.pumpWidget(const MaterialApp(home: DiscoverScreen()));
      await tester.pumpAndSettle();

      final action = find.byKey(discoverOpenRecommendDiscoveryActionKey);
      expect(action, findsOneWidget);

      await tester.tap(action);
      await tester.pumpAndSettle();

      expect(find.byType(RecommendDiscoveryScreen), findsOneWidget);
      expect(find.text('个性发现'), findsOneWidget);
    });

    testWidgets(
      'ReadingListsScreen exposes 个性发现 shortcut alongside 画师关注 and opens RecommendDiscoveryScreen',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(390, 844));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          MaterialApp(
            home: ReadingListsScreen(storeForTest: _memoryReadingListStore()),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(shelfListsCreatorWatchEntryKey), findsOneWidget);
        expect(find.byKey(shelfListsDiscoveryEntryKey), findsOneWidget);
        expect(find.text('画师关注'), findsOneWidget);
        expect(find.text('个性发现'), findsOneWidget);

        await tester.tap(find.byKey(shelfListsDiscoveryEntryKey));
        await tester.pumpAndSettle();

        expect(find.byType(RecommendDiscoveryScreen), findsOneWidget);
      },
    );

    testWidgets(
      'LabScreen excludes 阅读偏好 and disabled RecommendDiscoveryScreen offers direct button to RecommendScreen with zero network calls',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(390, 844));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(const MaterialApp(home: LabScreen()));
        await tester.pumpAndSettle();

        expect(find.text('阅读偏好'), findsNothing);
        expect(find.textContaining('个性发现'), findsNothing);
        expect(find.textContaining('发现新作'), findsNothing);
        expect(find.textContaining('查找新作'), findsNothing);

        final disabledController = _createDisabledController();
        final modeStore = await _memoryModeStore(initialWide: false);
        var loaderCalls = 0;
        await tester.pumpWidget(
          MaterialApp(
            home: RecommendDiscoveryScreen(
              controller: disabledController,
              stateStoreForTest: _memoryDiscoveryStateStore(),
              modePreferenceStoreForTest: modeStore,
              readingListStoreForTest: _memoryReadingListStore(),
              tagPageLoaderForTest: (tag, page) async {
                loaderCalls++;
                return FetchComicResult(
                  comics: const <ComicSimple>[],
                  currentPage: 1,
                  maxPage: 1,
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(loaderCalls, equals(0));
        expect(find.text('个性发现'), findsOneWidget);
        expect(find.text('发现新作'), findsNothing);
        expect(find.textContaining('查找新作'), findsNothing);
        expect(find.byKey(discoveryDisabledCardKey), findsOneWidget);
        expect(find.byKey(discoveryOpenRecommendButtonKey), findsOneWidget);

        await tester.tap(find.byKey(discoveryOpenRecommendButtonKey));
        await tester.pumpAndSettle();

        expect(find.byType(RecommendScreen), findsOneWidget);
        expect(loaderCalls, equals(0));
      },
    );
  });

  group('RecommendDiscoveryScreen bridged Discover exclusions (manual & wide)', () {
    testWidgets(
      'manual mode hides Discover-excluded candidates (title, tag, uploader, workId) and retains keepException candidates',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(390, 844));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final controller = await _createEnabledController(
          importedTags: const <String>['纯爱', '短篇'],
        );
        final kv = <String, String>{};
        final repo = DiscoverRuleRepository(
          readProperty: (k) async => kv[k] ?? '',
          writeProperty: (k, v) async => kv[k] = v,
          scopeProvider: () => 'guest',
        );
        await repo.save(
          DiscoverSource.updates,
          DiscoverRuleSet(const <DiscoverRule>[
            DiscoverRule(
              id: 'r_title',
              kind: DiscoverRuleKind.exclude,
              keyword: '屏蔽标题',
              target: DiscoverRuleTarget.title,
            ),
            DiscoverRule(
              id: 'r_tag',
              kind: DiscoverRuleKind.exclude,
              keyword: '短篇',
              target: DiscoverRuleTarget.tag,
            ),
            DiscoverRule(
              id: 'r_uploader',
              kind: DiscoverRuleKind.exclude,
              keyword: 'blocked_up',
              target: DiscoverRuleTarget.uploader,
            ),
            DiscoverRule(
              id: 'r_work',
              kind: DiscoverRuleKind.exclude,
              keyword: '204',
              target: DiscoverRuleTarget.workDislike,
            ),
            DiscoverRule(
              id: 'r_keep',
              kind: DiscoverRuleKind.keepException,
              keyword: '特例保留',
              target: DiscoverRuleTarget.title,
            ),
          ]),
        );

        final metadataIndex = DiscoverFilterMetadataIndex();
        metadataIndex.setRules(
          DiscoverSource.updates,
          await repo.load(DiscoverSource.updates),
        );
        metadataIndex.recordFetchedDetail(
          enabled: true,
          origin: 'https://mirror-a.example.test',
          comicId: 203,
          metadata: const DiscoverDetailMetadata(uploaderName: 'blocked_up'),
        );

        final bridge = DiscoverExclusionBridge(
          ruleRepository: repo,
          discoverEnabledReader: () => discoverEnabled.value,
          ensureDiscoverEnabledLoaded: () async {},
          accountScopeReader: () => 'guest',
          originReader: () => 'https://mirror-a.example.test',
          matcherProvider: DiscoverMatcherProvider()..resetForTest(),
        );

        final modeStore = await _memoryModeStore(initialWide: false);
        var loaderCalls = 0;
        await tester.pumpWidget(
          MaterialApp(
            home: RecommendDiscoveryScreen(
              controller: controller,
              stateStoreForTest: _memoryDiscoveryStateStore(),
              modePreferenceStoreForTest: modeStore,
              readingListStoreForTest: _memoryReadingListStore(),
              discoverExclusionBridgeForTest: bridge,
              discoverMetadataIndexForTest: metadataIndex,
              currentSiteOriginForTest: () => 'https://mirror-a.example.test',
              tagPageLoaderForTest: (tag, page) async {
                loaderCalls++;
                if (tag == '纯爱') {
                  return FetchComicResult(
                    comics: <ComicSimple>[
                      _comic(201, '正常可见作品'),
                      _comic(202, '[屏蔽标题] 隐藏作品'),
                      _comic(203, '上传者被屏蔽作品'),
                      _comic(204, '按ID屏蔽作品'),
                      _comic(205, '[屏蔽标题][特例保留] 救回作品'),
                    ],
                    currentPage: 1,
                    maxPage: 1,
                  );
                }
                return FetchComicResult(
                  comics: <ComicSimple>[_comic(206, '短篇标签屏蔽作品')],
                  currentPage: 1,
                  maxPage: 1,
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Zero network requests before explicit search.
        expect(loaderCalls, equals(0));

        await tester.tap(find.byKey(discoverySearchButtonKey));
        await tester.pumpAndSettle();

        expect(loaderCalls, greaterThan(0));
        expect(find.text('正常可见作品'), findsOneWidget);
        expect(find.text('[屏蔽标题][特例保留] 救回作品'), findsOneWidget);
        expect(find.text('[屏蔽标题] 隐藏作品'), findsNothing);
        expect(find.text('上传者被屏蔽作品'), findsNothing);
        expect(find.text('按ID屏蔽作品'), findsNothing);
        expect(find.text('短篇标签屏蔽作品'), findsNothing);
      },
    );

    testWidgets(
      'wide mode hides Discover-excluded candidates, retains keepException, and clears exclusions when discoverEnabled is disabled',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(390, 844));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final controller = await _createEnabledController(
          importedTags: const <String>['纯爱'],
        );
        final kv = <String, String>{};
        final repo = DiscoverRuleRepository(
          readProperty: (k) async => kv[k] ?? '',
          writeProperty: (k, v) async => kv[k] = v,
          scopeProvider: () => 'guest',
        );
        await repo.save(
          DiscoverSource.updates,
          DiscoverRuleSet(const <DiscoverRule>[
            DiscoverRule(
              id: 'w_title',
              kind: DiscoverRuleKind.exclude,
              keyword: '黑名单',
              target: DiscoverRuleTarget.title,
            ),
            DiscoverRule(
              id: 'w_keep',
              kind: DiscoverRuleKind.keepException,
              keyword: '白名单',
              target: DiscoverRuleTarget.title,
            ),
          ]),
        );

        final bridge = DiscoverExclusionBridge(
          ruleRepository: repo,
          discoverEnabledReader: () => discoverEnabled.value,
          ensureDiscoverEnabledLoaded: () async {},
          accountScopeReader: () => 'guest',
          originReader: () => 'https://mirror-a.example.test',
          matcherProvider: DiscoverMatcherProvider()..resetForTest(),
        );

        final modeStore = await _memoryModeStore(initialWide: true);
        await tester.pumpWidget(
          MaterialApp(
            home: RecommendDiscoveryScreen(
              controller: controller,
              stateStoreForTest: _memoryDiscoveryStateStore(),
              modePreferenceStoreForTest: modeStore,
              readingListStoreForTest: _memoryReadingListStore(),
              discoverExclusionBridgeForTest: bridge,
              autoFirstStageEnrichForTest: false,
              currentSiteOriginForTest: () => 'https://mirror-a.example.test',
              tagPageLoaderForTest: (tag, page) async {
                return FetchComicResult(
                  comics: <ComicSimple>[
                    _comic(301, '综合可见作品'),
                    _comic(302, '[黑名单] 综合隐藏作品'),
                    _comic(303, '[黑名单][白名单] 综合例外作品'),
                  ],
                  currentPage: 1,
                  maxPage: 1,
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(wideDiscoverySearchButtonKey));
        await tester.pumpAndSettle();

        expect(find.text('综合可见作品'), findsOneWidget);
        expect(find.text('[黑名单][白名单] 综合例外作品'), findsOneWidget);
        expect(find.text('[黑名单] 综合隐藏作品'), findsNothing);

        // Disabling discoverEnabled clears bridged exclusions without breaking
        // the active RecommendDiscoveryScreen session.
        discoverEnabled.value = false;
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.text('综合可见作品'), findsOneWidget);
      },
    );
  });
}
