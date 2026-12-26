import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/discover/discover_filter.dart';
import 'package:wnacg/lab/discover/discover_matcher.dart';
import 'package:wnacg/lab/discover/discover_models.dart';
import 'package:wnacg/lab/discover/recommend_preference_bridge.dart';
import 'package:wnacg/lab/recommend/comic_tag_cache.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';

class _MemoryTagKv implements RecommendKvStore {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String> read(String key) async => values[key] ?? '';

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }
}

const String _origin = 'https://discover.example.test';

DiscoverLoadedItem _candidate({
  required int id,
  required String title,
  DiscoverSource source = DiscoverSource.updates,
  String channelKey = 'all',
}) => DiscoverLoadedItem(
  origin: _origin,
  source: source,
  channelKey: channelKey,
  channelLabel: channelKey,
  page: 1,
  comic: ComicSimple(
    id: id,
    cover: '$_origin/cover/$id.jpg',
    title: title,
    favouriteId: 0,
  ),
);

DiscoverRule _rule(String id, DiscoverRuleKind kind, String keyword) =>
    DiscoverRule(id: id, kind: kind, keyword: keyword);

void main() {
  const matcher = DiscoverRecommendationMatcher();

  group('DiscoverRecommendationMatcher.recommend', () {
    test(
      'interleaves candidates across distinct interests within a score tier',
      () {
        final candidates = <DiscoverLoadedItem>[
          _candidate(id: 1, title: '[冒险] 第一部'),
          _candidate(id: 2, title: '[冒险] 第二部'),
          _candidate(id: 3, title: '[奇幻] 第三部'),
          _candidate(id: 4, title: '[奇幻] 第四部'),
        ];
        final rules = DiscoverRuleSet(<DiscoverRule>[
          _rule('adventure', DiscoverRuleKind.subscribe, '冒险'),
          _rule('fantasy', DiscoverRuleKind.subscribe, '奇幻'),
        ]);

        final result = matcher.recommend(items: candidates, rules: rules);

        expect(result.map((entry) => entry.item.comic.id), [1, 3, 2, 4]);
        expect(result.map((entry) => entry.score), [1, 1, 1, 1]);
        expect(result.map((entry) => entry.matchedInterests), [
          [0],
          [1],
          [0],
          [1],
        ]);
      },
    );

    test(
      'ranks multiple-interest matches ahead of single hits and exploration',
      () {
        final candidates = <DiscoverLoadedItem>[
          _candidate(id: 5, title: '普通作品'),
          _candidate(id: 6, title: '[冒险] 单兴趣'),
          _candidate(id: 7, title: '[冒险] [奇幻] 双兴趣'),
          _candidate(id: 8, title: '[奇幻] 单兴趣'),
        ];
        final rules = DiscoverRuleSet(<DiscoverRule>[
          _rule('adventure', DiscoverRuleKind.subscribe, '冒险'),
          _rule('fantasy', DiscoverRuleKind.subscribe, '奇幻'),
        ]);

        final result = matcher.recommend(items: candidates, rules: rules);

        expect(result.map((entry) => entry.item.comic.id), [7, 6, 8, 5]);
        expect(result.map((entry) => entry.score), [2, 1, 1, 0]);
        expect(result.first.matchedInterests, [0, 1]);
        expect(result.last.matchedInterests, isEmpty);
      },
    );

    test(
      'applies negative feedback exclusions while retaining explicit exceptions',
      () {
        final candidates = <DiscoverLoadedItem>[
          _candidate(id: 10, title: '[冒险] 汉化作品'),
          _candidate(id: 11, title: '[冒险] 生肉作品'),
          _candidate(id: 12, title: '[冒险] 生肉特辑'),
        ];
        final rules = DiscoverRuleSet(<DiscoverRule>[
          _rule('adventure', DiscoverRuleKind.subscribe, '冒险'),
          _rule('raw', DiscoverRuleKind.exclude, '生肉'),
          _rule('keep-special', DiscoverRuleKind.keepException, '特辑'),
        ]);

        final result = matcher.recommend(items: candidates, rules: rules);

        expect(result.map((entry) => entry.item.comic.id), [10, 12]);
        expect(result.every((entry) => entry.score == 1), isTrue);
      },
    );

    test('deduplicates comic IDs and keeps the first source record', () {
      final candidates = <DiscoverLoadedItem>[
        _candidate(
          id: 20,
          title: '[冒险] 首条记录',
          source: DiscoverSource.updates,
          channelKey: 'updates',
        ),
        _candidate(
          id: 20,
          title: '[奇幻] 重复记录',
          source: DiscoverSource.rank,
          channelKey: 'daily',
        ),
        _candidate(
          id: 21,
          title: '[奇幻] 另一本',
          source: DiscoverSource.rank,
          channelKey: 'weekly',
        ),
      ];
      final rules = DiscoverRuleSet(<DiscoverRule>[
        _rule('adventure', DiscoverRuleKind.subscribe, '冒险'),
        _rule('fantasy', DiscoverRuleKind.subscribe, '奇幻'),
      ]);

      final result = matcher.recommend(items: candidates, rules: rules);

      expect(result.map((entry) => entry.item.comic.id), [20, 21]);
      expect(result.first.item.comic.title, '[冒险] 首条记录');
      expect(result.first.item.source, DiscoverSource.updates);
      expect(result.first.item.channelKey, 'updates');
      expect(result.first.matchedInterests, [0]);
    });

    test(
      'retains no-tag candidates as stable exploration after tokenized titles',
      () {
        final candidates = <DiscoverLoadedItem>[
          _candidate(id: 30, title: ''),
          _candidate(id: 31, title: '[日常] 有标题标签'),
          _candidate(id: 32, title: '   '),
        ];

        final result = matcher.recommend(
          items: candidates,
          rules: DiscoverRuleSet.empty,
        );

        expect(result.map((entry) => entry.item.comic.id), [31, 30, 32]);
        expect(result.map((entry) => entry.score), [0, 0, 0]);
        expect(result.map((entry) => entry.matchedInterests), [
          <int>[],
          <int>[],
          <int>[],
        ]);
      },
    );

    test(
      'groups recommendation tokens across whitespace, parentheses, s, and Chinese punctuation',
      () {
        final candidates = <DiscoverLoadedItem>[
          _candidate(id: 33, title: 'news (space)'),
          _candidate(id: 34, title: 'news（space）'),
          _candidate(id: 35, title: '冒险，星海'),
          _candidate(id: 36, title: '冒险：星海'),
          // A literal '无标签' is a valid token, not a tokenless title.
          _candidate(id: 37, title: ''),
        ];

        List<int> ids() => matcher
            .recommend(items: candidates, rules: DiscoverRuleSet.empty)
            .map((entry) => entry.item.comic.id)
            .toList();

        expect(ids(), [33, 35, 34, 36, 37]);
        expect(ids(), [33, 35, 34, 36, 37]);
      },
    );

    test('interleaves literal no-tag text as a valid exploration token', () {
      final candidates = <DiscoverLoadedItem>[
        _candidate(id: 33, title: 'news (space)'),
        _candidate(id: 34, title: 'news（space）'),
        _candidate(id: 35, title: '冒险，星海'),
        _candidate(id: 36, title: '冒险：星海'),
        _candidate(id: 37, title: '无标签'),
      ];

      List<int> ids() => matcher
          .recommend(items: candidates, rules: DiscoverRuleSet.empty)
          .map((entry) => entry.item.comic.id)
          .toList();

      expect(ids(), [33, 35, 37, 34, 36]);
      expect(ids(), [33, 35, 37, 34, 36]);
    });

    test('honors the requested limit, including non-positive limits', () {
      final candidates = <DiscoverLoadedItem>[
        for (var id = 40; id < 45; id++)
          _candidate(id: id, title: '[冒险] 作品$id'),
      ];
      final rules = DiscoverRuleSet(<DiscoverRule>[
        _rule('adventure', DiscoverRuleKind.subscribe, '冒险'),
      ]);

      expect(
        matcher
            .recommend(items: candidates, rules: rules, limit: 2)
            .map((entry) => entry.item.comic.id),
        [40, 41],
      );
      expect(
        matcher.recommend(items: candidates, rules: rules, limit: 0),
        isEmpty,
      );
      expect(
        matcher.recommend(items: candidates, rules: rules, limit: -1),
        isEmpty,
      );
    });

    test(
      'returns deterministic ordering and match metadata across repeated calls',
      () {
        final candidates = <DiscoverLoadedItem>[
          _candidate(id: 50, title: '[冒险] [奇幻] 双兴趣'),
          _candidate(id: 51, title: '[冒险] 冒险作品'),
          _candidate(id: 52, title: '[奇幻] 奇幻作品', source: DiscoverSource.rank),
          _candidate(id: 53, title: '无订阅标签作品'),
        ];
        final rules = DiscoverRuleSet(<DiscoverRule>[
          _rule('adventure', DiscoverRuleKind.subscribe, '冒险'),
          _rule('fantasy', DiscoverRuleKind.subscribe, '奇幻'),
        ]);

        List<Object?> snapshot(List<DiscoverRecommendation> result) => [
          for (final entry in result)
            <Object?>[
              entry.item.comic.id,
              entry.item.source,
              entry.item.channelKey,
              entry.score,
              entry.matchedInterests.toList(),
            ],
        ];

        final first = matcher.recommend(items: candidates, rules: rules);
        final second = matcher.recommend(items: candidates, rules: rules);

        expect(snapshot(second), snapshot(first));
      },
    );

    test('preserves candidates from multiple sources and channels', () {
      final candidates = <DiscoverLoadedItem>[
        _candidate(
          id: 60,
          title: '[冒险] 更新作品',
          source: DiscoverSource.updates,
          channelKey: 'updates',
        ),
        _candidate(
          id: 61,
          title: '[奇幻] 日榜作品',
          source: DiscoverSource.rank,
          channelKey: 'daily',
        ),
        _candidate(
          id: 62,
          title: '[冒险] 周榜作品',
          source: DiscoverSource.rank,
          channelKey: 'weekly',
        ),
      ];
      final rules = DiscoverRuleSet(<DiscoverRule>[
        _rule('adventure', DiscoverRuleKind.subscribe, '冒险'),
        _rule('fantasy', DiscoverRuleKind.subscribe, '奇幻'),
      ]);

      final result = matcher.recommend(items: candidates, rules: rules);

      expect(
        result
            .map(
              (entry) => (
                entry.item.comic.id,
                entry.item.source,
                entry.item.channelKey,
              ),
            )
            .toList(),
        [
          (60, DiscoverSource.updates, 'updates'),
          (61, DiscoverSource.rank, 'daily'),
          (62, DiscoverSource.rank, 'weekly'),
        ],
      );
    });

    test('returns no results for empty input or an entirely excluded pool', () {
      final rules = DiscoverRuleSet(<DiscoverRule>[
        _rule('adventure', DiscoverRuleKind.subscribe, '冒险'),
        _rule('raw', DiscoverRuleKind.exclude, '生肉'),
      ]);

      expect(
        matcher.recommend(items: <DiscoverLoadedItem>[], rules: rules),
        isEmpty,
      );
      expect(
        matcher.recommend(
          items: <DiscoverLoadedItem>[
            _candidate(id: 70, title: '[冒险] 生肉作品'),
            _candidate(id: 71, title: '生肉探索作品'),
          ],
          rules: rules,
        ),
        isEmpty,
      );
    });

    test('handles exactly 300 candidates with default and explicit limits', () {
      final candidates = <DiscoverLoadedItem>[
        for (var index = 0; index < 300; index++)
          _candidate(
            id: 1000 + index,
            title: index < 150 ? '[冒险] 作品$index' : '[奇幻] 作品$index',
            source: index < 150 ? DiscoverSource.updates : DiscoverSource.rank,
          ),
      ];
      final rules = DiscoverRuleSet(<DiscoverRule>[
        _rule('adventure', DiscoverRuleKind.subscribe, '冒险'),
        _rule('fantasy', DiscoverRuleKind.subscribe, '奇幻'),
      ]);

      final result = matcher.recommend(
        items: candidates,
        rules: rules,
        limit: 300,
      );
      final defaultResult = matcher.recommend(items: candidates, rules: rules);

      expect(result, hasLength(300));
      expect(
        result.map((entry) => entry.item.comic.id).toSet(),
        hasLength(300),
      );
      expect(result.map((entry) => entry.item.comic.id), [
        for (var index = 0; index < 150; index++) ...[
          1000 + index,
          1150 + index,
        ],
      ]);
      expect(defaultResult, hasLength(20));
      expect(
        defaultResult.map((entry) => entry.item.comic.id),
        result.take(20).map((entry) => entry.item.comic.id),
      );
    });

    test('caps recommendations at the 300-item upper bound', () {
      final candidates = <DiscoverLoadedItem>[
        for (var id = 100; id < 450; id++) _candidate(id: id, title: '探索作品$id'),
      ];

      final result = matcher.recommend(
        items: candidates,
        rules: DiscoverRuleSet.empty,
        limit: 500,
      );

      expect(result, hasLength(300));
      expect(
        result.map((entry) => entry.item.comic.id).toSet(),
        hasLength(300),
      );
    });

    test('does not evaluate candidates beyond the first 300 local items', () {
      final candidates = <DiscoverLoadedItem>[
        for (var id = 2000; id < 2300; id++)
          _candidate(id: id, title: '探索作品$id'),
        _candidate(id: 2300, title: '[冒险] 超出候选上限'),
      ];
      final rules = DiscoverRuleSet(<DiscoverRule>[
        _rule('adventure', DiscoverRuleKind.subscribe, '冒险'),
      ]);

      final result = matcher.recommend(
        items: candidates,
        rules: rules,
        limit: 500,
      );

      expect(result, hasLength(300));
      expect(result.every((entry) => entry.score == 0), isTrue);
      expect(
        result.map((entry) => entry.item.comic.id),
        everyElement(inInclusiveRange(2000, 2299)),
      );
    });

    test(
      'applies full 1.0x tag weight from ComicTagCache and returns matchedPreferenceTags ordered by contribution',
      () async {
        final kv = _MemoryTagKv();
        final cache = ComicTagCache(kv: kv);
        await cache.putMetadataBatch(
          _origin,
          <int, ({List<String> tags, int? pageCount, int? favoriteCount})>{
            3001: (
              tags: const <String>['FullColor', 'Fantasy'],
              pageCount: null,
              favoriteCount: null,
            ),
            3003: (
              tags: const <String>['Horror'],
              pageCount: null,
              favoriteCount: null,
            ),
          },
        );
        final items = <DiscoverLoadedItem>[
          _candidate(id: 3001, title: 'Plain cached work'),
          _candidate(id: 3002, title: 'FullColor title fallback work'),
          _candidate(id: 3003, title: 'Negative cached work'),
        ];
        final metadata = await loadDiscoverFilterMetadata(
          enabled: true,
          origin: _origin,
          items: items,
          rules: DiscoverRuleSet.empty,
          includeDetailTags: true,
          index: DiscoverFilterMetadataIndex(),
          tagCache: ComicTagCache(kv: kv),
        );
        final bridged = BridgedRecommendPreferences(
          tagWeights: const <String, double>{
            'Fantasy': 0.4,
            'FullColor': 0.8,
            'Horror': -0.9,
          },
        );

        final ranked = matcher.recommend(
          items: items,
          rules: DiscoverRuleSet.empty,
          metadata: metadata,
          bridgedPreferences: bridged,
        );

        expect(ranked.map((entry) => entry.item.comic.id), <int>[
          3001,
          3002,
          3003,
        ]);
        // Cached tags get full 1.0x weight (0.8 + 0.4 = 1.2), not 0.75x fallback.
        expect(ranked[0].preferenceScore, closeTo(1.2, 1e-6));
        expect(ranked[0].matchedPreferenceTags, const <String>[
          'FullColor',
          'Fantasy',
        ]);
        // Title-only match gets 0.75x weight (0.8 * 0.75 = 0.6).
        expect(ranked[1].preferenceScore, closeTo(0.6, 1e-6));
        expect(ranked[1].matchedPreferenceTags, const <String>['FullColor']);
        // Negative preference score has no positive matchedPreferenceTags.
        expect(ranked[2].preferenceScore, closeTo(-0.9, 1e-6));
        expect(ranked[2].matchedPreferenceTags, isEmpty);
      },
    );
  });
}
