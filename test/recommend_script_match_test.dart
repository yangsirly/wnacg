import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/convert.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/discover/discover_matcher.dart';
import 'package:wnacg/lab/recommend/discovery_mixer.dart';
import 'package:wnacg/lab/recommend/discovery_screen.dart';
import 'package:wnacg/lab/recommend/discovery_session.dart';
import 'package:wnacg/lab/recommend/recommend_controller.dart';
import 'package:wnacg/lab/recommend/recommend_models.dart';
import 'package:wnacg/lab/recommend/recommend_repository.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';
import 'package:wnacg/lab/recommend/tag_engine.dart';

final _time = DateTime.utc(2026, 12, 17);

TagCanonicalizer _foldingKey() => DiscoverTextMatcher(
  t2sConverter: ZhConverter.fromDictionaries(
    phrasesText: '圖鑑\t图鉴\n',
    charactersText: '圖\t图\n鑑\t鉴\n',
  ),
).normalizeFolded;

class _NoHttp extends HttpOverrides {
  int attempts = 0;

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    attempts++;
    throw const SocketException('Network forbidden in script matching tests');
  }
}

class _MemoryKv implements RecommendKvStore {
  final _values = <String, String>{};

  @override
  Future<String> read(String key) async => _values[key] ?? '';

  @override
  Future<void> write(String key, String value) async => _values[key] = value;
}

class _EmptyLocal implements RecommendLocalDataSource {
  @override
  Future<RecommendLocalDataset> loadTaggedLocalData({
    int historyLimit = defaultRecommendHistoryLimit,
  }) async => RecommendLocalDataset.empty;
}

class _NoFolders implements OfficialFolderSource {
  @override
  bool get isLoggedIn => false;

  @override
  String get sessionScopeKey => 'synthetic-offline';

  @override
  Future<List<FavoritesPartitionDto>> listFolders() async =>
      throw StateError('Unexpected folder request');

  @override
  Future<FetchComicResult> fetchFolderPage(int folderId, int page) async =>
      throw StateError('Unexpected folder request');
}

TagRecommendController _controller({
  TagRecommendationEngine? engine,
  Future<TagCanonicalizer> Function()? loader,
}) => TagRecommendController(
  store: RecommendStore(
    kv: _MemoryKv(),
    nowMs: () => _time.millisecondsSinceEpoch,
  ),
  localDataSource: _EmptyLocal(),
  folderSource: _NoFolders(),
  engine: engine,
  tagCanonicalizerLoader: loader,
  now: () => _time,
);

ComicSimple _comic(int id) =>
    ComicSimple(id: id, title: 'Synthetic $id', cover: '', favouriteId: 0);

void main() {
  late HttpOverrides? previousHttp;
  late _NoHttp noHttp;
  late TagRecommendationEngine engine;

  setUp(() {
    previousHttp = HttpOverrides.current;
    noHttp = _NoHttp();
    HttpOverrides.global = noHttp;
    engine = TagRecommendationEngine(canonicalizer: _foldingKey());
  });

  tearDown(() {
    HttpOverrides.global = previousHttp;
    expect(noHttp.attempts, 0, reason: 'No real HTTP client may be created');
  });

  test('script aliases share affinity without conflating unrelated tags', () {
    final profile = engine.buildProfile(
      feedback: <TagFeedbackRecord>[
        TagFeedbackRecord(
          workId: 1,
          vote: TagFeedbackVote.like,
          tags: const ['圖鑑'],
          timestamp: _time,
        ),
      ],
      referenceTime: _time,
    );

    expect(profile.tagKey(' 图鉴 '), profile.tagKey('圖鑑'));
    expect(profile.tagKey('旅行'), isNot(profile.tagKey('圖鑑')));
    expect(profile.tagKey(''), isEmpty);
    expect(profile.tagKey(' '), isEmpty);
    expect(profile.affinityOf('图鉴'), greaterThan(0));
    expect(profile.affinityOf('圖鑑'), profile.affinityOf('图鉴'));
    expect(
      profile.tagAffinities[profile.tagKey('图鉴')],
      same(profile.tagAffinities[profile.tagKey('圖鑑')]),
    );
    expect(profile.affinityOf('旅行'), 0);
    expect(profile.tagLabel('图鉴'), '圖鑑');
    final repeated = engine.buildProfile(
      feedback: <TagFeedbackRecord>[
        TagFeedbackRecord(
          workId: 1,
          vote: TagFeedbackVote.like,
          tags: const ['圖鑑', '图鉴', '圖鑑'],
          timestamp: _time,
        ),
      ],
      referenceTime: _time,
    );
    expect(repeated.channelStats.explicitWorkCount, 1);
    expect(repeated.affinityOf('图鉴'), profile.affinityOf('图鉴'));
  });

  test('mixed imported aliases keep first order and do not double priors', () {
    final weights = buildImportedOrderedTagWeights(const [
      '图鉴',
      '圖鑑',
      '旅行',
      '图鉴',
    ], canonicalizer: engine.canonicalizer);
    final baseline = buildImportedOrderedTagWeights(const [
      '图鉴',
      '旅行',
    ], canonicalizer: engine.canonicalizer);
    expect(weights, baseline);
    expect(weights.keys.toList(), ['图鉴', '旅行']);
    expect(weights['图鉴']!, greaterThan(weights['旅行']!));

    final profile = engine.buildProfile(
      importedTagWeights: weights,
      orderedTags: const ['图鉴', '圖鑑', '旅行'],
      preferredTagLabels: const ['圖鑑', '旅行'],
      referenceTime: _time,
    );
    expect(profile.channelStats.importedTagCount, 2);
    expect(profile.orderedTags, ['图鉴', '旅行']);
    expect(buildDiscoveryCandidateTags(profile), ['圖鑑', '旅行']);
    expect(initialSelectedDiscoveryTags(profile, ['圖鑑', '旅行']), ['圖鑑', '旅行']);
    expect(profile.tagLabel('图鉴'), '圖鑑');
  });

  test(
    'simplified exclusions override imports and traditional site matches',
    () {
      final weights = buildImportedOrderedTagWeights(
        const ['圖鑑', '旅行', '图鉴'],
        excludedTags: const ['图鉴'],
        canonicalizer: engine.canonicalizer,
      );
      expect(weights.keys.toList(), ['旅行']);
      final profile = engine.buildProfile(
        importedTagWeights: weights,
        orderedTags: const ['圖鑑', '旅行'],
        excludedTags: const ['图鉴'],
        referenceTime: _time,
      );
      expect(profile.isExcluded('圖鑑'), isTrue);
      expect(profile.affinityOf('圖鑑'), 0);
      expect(buildDiscoveryCandidateTags(profile), ['旅行']);

      final ranked = engine.rankCandidates(
        profile: profile,
        candidates: const [
          TagWorkCandidate(workId: 10, tags: ['圖鑑', '旅行']),
          TagWorkCandidate(workId: 11, tags: ['旅行']),
        ],
      );
      expect(ranked.excludedWorkIds, [10]);
      expect(ranked.items.map((item) => item.workId).toList(), [11]);
      final mixed = mixDiscovery(
        profile: profile,
        byTag: {
          '圖鑑': [_comic(10)],
          '旅行': [_comic(10), _comic(11)],
        },
        excludedIds: <int>{},
      );
      expect(mixed.map((pick) => pick.comic.id).toList(), [11]);
    },
  );

  test(
    'alias pages deduplicate without multi-tag bonus or unstable ordering',
    () {
      final profile = engine.buildProfile(
        importedTagWeights: buildImportedOrderedTagWeights(const [
          '图鉴',
          '旅行',
        ], canonicalizer: engine.canonicalizer),
        orderedTags: const ['图鉴', '旅行'],
        preferredTagLabels: const ['圖鑑', '旅行'],
        referenceTime: _time,
      );
      final page = [_comic(20), _comic(21)];
      final single = mixDiscovery(
        profile: profile,
        byTag: {'圖鑑': page},
        excludedIds: <int>{},
      );
      final aliases = mixDiscovery(
        profile: profile,
        byTag: {'图鉴': page, '圖鑑': page},
        excludedIds: <int>{},
      );
      final reversed = mixDiscovery(
        profile: profile,
        byTag: {'圖鑑': page, '图鉴': page},
        excludedIds: <int>{},
      );
      expect(single.map((pick) => pick.comic.id).toList(), [20, 21]);
      for (final result in [aliases, reversed]) {
        expect(result.map((pick) => pick.comic.id).toList(), [20, 21]);
        expect(
          result.map((pick) => pick.score).toList(),
          single.map((pick) => pick.score).toList(),
        );
        expect(result.every((pick) => pick.matchedTags.length == 1), isTrue);
        expect(result.first.matchedTags, ['圖鑑']);
      }
      final twoTags = mixDiscovery(
        profile: profile,
        byTag: {
          '圖鑑': [_comic(20)],
          '旅行': [_comic(20)],
        },
        excludedIds: <int>{},
      );
      expect(twoTags.single.matchedTags, ['圖鑑', '旅行']);
      expect(twoTags.single.score, greaterThan(single.first.score));
    },
  );

  test(
    'failed optional dictionary keeps usable raw matching without retries',
    () async {
      var loads = 0;
      final controller = _controller(
        loader: () async {
          loads++;
          throw const FormatException('Synthetic dictionary unavailable');
        },
      );
      addTearDown(controller.dispose);
      await controller.setEnabled(true);
      await controller.applyImportedTags(
        orderedTags: const ['图鉴', '旅行'],
        excludedTags: const [],
      );
      final first = await controller.loadView();
      final second = await controller.loadView();
      expect(loads, 1);
      for (final view in [first, second]) {
        final profile = view.ranking!.profile;
        expect(profile.affinityOf('图鉴'), greaterThan(0));
        expect(profile.affinityOf('旅行'), greaterThan(0));
        expect(profile.tagKey('图鉴'), isNot(profile.tagKey('圖鑑')));
        expect(profile.tagKey(' TRAVEL  '), profile.tagKey('travel'));
        expect(buildDiscoveryCandidateTags(profile), ['图鉴', '旅行']);
      }
    },
  );

  testWidgets(
    'manual search preserves observed spelling and never auto-queries aliases',
    (tester) async {
      final controller = _controller(engine: engine);
      addTearDown(controller.dispose);
      await controller.setEnabled(true);
      await controller.applyImportedTags(
        orderedTags: const ['图鉴', '圖鑑', '旅行'],
        excludedTags: const [],
      );
      await controller.setFeedback(
        workId: 1,
        vote: TagFeedbackVote.like,
        tags: const ['圖鑑'],
      );
      final calls = <(String, int)>[];
      await tester.pumpWidget(
        MaterialApp(
          home: RecommendDiscoveryScreen(
            controller: controller,
            tagPageLoaderForTest: (tag, page) async {
              calls.add((tag, page));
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
      expect(calls, isEmpty);
      await tester.tap(find.byKey(discoveryModeManualChipKey));
      await tester.pumpAndSettle();
      expect(calls, isEmpty);
      expect(find.byKey(discoveryTagChipKey('圖鑑')), findsOneWidget);
      expect(find.byKey(discoveryTagChipKey('图鉴')), findsNothing);
      await tester.tap(find.byKey(discoveryTagChipKey('旅行')));
      await tester.pump();
      await tester.tap(find.byKey(discoveryTagChipKey('旅行')));
      await tester.pump();
      expect(calls, isEmpty);

      await tester.tap(find.byKey(discoverySearchButtonKey));
      await tester.pumpAndSettle();
      expect(calls, unorderedEquals([('圖鑑', 1), ('旅行', 1)]));
      // Empty results must not cause a hidden second request using another script.
      await tester.pump(const Duration(seconds: 1));
      expect(calls, unorderedEquals([('圖鑑', 1), ('旅行', 1)]));
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
