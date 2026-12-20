import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/discover/discover_matcher.dart';
import 'package:wnacg/lab/discover/discover_models.dart';

const String _origin = 'https://discover.example.test';

DiscoverLoadedItem _candidate({
  required int id,
  required String title,
  DiscoverSource source = DiscoverSource.updates,
  String channelKey = 'all',
  int page = 1,
}) =>
    DiscoverLoadedItem(
      origin: _origin,
      source: source,
      channelKey: channelKey,
      channelLabel: channelKey,
      page: page,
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
  group('DiscoverTextMatcher recommendation-mix-compatible behavior', () {
    const matcher = DiscoverTextMatcher();

    test('collects concentrated interests while retaining sparse-tag candidates', () {
      final candidates = <DiscoverLoadedItem>[
        _candidate(id: 1, title: '[冒险] [奇幻] 双标签作品'),
        _candidate(id: 2, title: '[冒险] 单标签作品'),
        _candidate(id: 3, title: '无订阅标签作品'),
      ];
      final rules = DiscoverRuleSet(<DiscoverRule>[
        _rule('interest-adventure', DiscoverRuleKind.subscribe, '冒险'),
        _rule('interest-fantasy', DiscoverRuleKind.subscribe, '奇幻'),
      ]);

      final result = matcher.evaluate(items: candidates, rules: rules);

      expect(result.visibleSubscriptionItems.map((e) => e.item.comic.id), [1, 2]);
      expect(
        result.visibleSubscriptionItems.first.subscriptionMatches
            .map((match) => match.rule.id),
        ['interest-adventure', 'interest-fantasy'],
      );
      // Sparse/no-tag entries remain in the ordinary filtered candidate pool;
      // evaluation does not force every candidate into a recommendation bucket.
      expect(result.visibleFilteredItems.map((e) => e.item.comic.id), [1, 2, 3]);
      expect(result.visibleFilteredItems.last.hasSubscriptionHit, isFalse);
    });

    test('deduplicates repeated comic IDs, keeping the first candidate record', () {
      final candidates = <DiscoverLoadedItem>[
        _candidate(id: 10, title: '首个标题含冒险', channelKey: 'updates'),
        _candidate(id: 10, title: '重复记录含奇幻', channelKey: 'rank'),
        _candidate(id: 11, title: '另一本含奇幻'),
      ];
      final rules = DiscoverRuleSet(<DiscoverRule>[
        _rule('adventure', DiscoverRuleKind.subscribe, '冒险'),
        _rule('fantasy', DiscoverRuleKind.subscribe, '奇幻'),
      ]);

      final result = matcher.evaluate(items: candidates, rules: rules);

      expect(result.totalCount, 2);
      expect(result.allItems.map((e) => e.item.comic.id), [10, 11]);
      expect(result.allItems.first.item.comic.title, '首个标题含冒险');
      expect(
        result.visibleSubscriptionItems.map((e) => e.item.comic.id),
        [10, 11],
      );
      expect(
        result.visibleSubscriptionItems.first.subscriptionMatches
            .map((match) => match.rule.id),
        ['adventure'],
      );
    });

    test('preserves source/channel diversity and input order rather than ranking candidates', () {
      final candidates = <DiscoverLoadedItem>[
        _candidate(
          id: 21,
          title: '冒险更新',
          source: DiscoverSource.updates,
          channelKey: 'updates',
        ),
        _candidate(
          id: 22,
          title: '奇幻日榜',
          source: DiscoverSource.rank,
          channelKey: 'daily',
        ),
        _candidate(
          id: 23,
          title: '无标签更新',
          source: DiscoverSource.updates,
          channelKey: 'updates',
        ),
      ];
      final rules = DiscoverRuleSet(<DiscoverRule>[
        _rule('adventure', DiscoverRuleKind.subscribe, '冒险'),
        _rule('fantasy', DiscoverRuleKind.subscribe, '奇幻'),
      ]);

      final result = matcher.evaluate(items: candidates, rules: rules);

      expect(
        result.visibleFilteredItems
            .map((entry) => (
                  entry.item.comic.id,
                  entry.item.source,
                  entry.item.channelKey,
                ))
            .toList(),
        [
          (21, DiscoverSource.updates, 'updates'),
          (22, DiscoverSource.rank, 'daily'),
          (23, DiscoverSource.updates, 'updates'),
        ],
      );
    });

    test('applies exclusion feedback and keeps explicitly rescued candidates', () {
      final candidates = <DiscoverLoadedItem>[
        _candidate(id: 31, title: '冒险汉化作品'),
        _candidate(id: 32, title: '冒险生肉作品'),
        _candidate(id: 33, title: '奇幻生肉特辑'),
      ];
      final rules = DiscoverRuleSet(<DiscoverRule>[
        _rule('adventure', DiscoverRuleKind.subscribe, '冒险'),
        _rule('raw', DiscoverRuleKind.exclude, '生肉'),
        _rule('keep-special', DiscoverRuleKind.keepException, '特辑'),
      ]);

      final result = matcher.evaluate(items: candidates, rules: rules);

      expect(result.excludedCount, 1);
      expect(result.rescuedCount, 1);
      expect(result.visibleFilteredItems.map((e) => e.item.comic.id), [31, 33]);
      expect(result.allItems[1].isExcluded, isTrue);
      expect(result.allItems[2].isRescuedByException, isTrue);
      expect(result.visibleSubscriptionItems.map((e) => e.item.comic.id), [31]);
    });

    test('repeated evaluations produce the same ordered matches and feedback', () {
      final candidates = <DiscoverLoadedItem>[
        _candidate(id: 41, title: '冒险与奇幻'),
        _candidate(id: 42, title: '生肉冒险'),
        _candidate(id: 41, title: '重复ID不替换首条'),
        _candidate(id: 43, title: '无匹配作品', source: DiscoverSource.rank),
      ];
      final rules = DiscoverRuleSet(<DiscoverRule>[
        _rule('adventure', DiscoverRuleKind.subscribe, '冒险'),
        _rule('fantasy', DiscoverRuleKind.subscribe, '奇幻'),
        _rule('raw', DiscoverRuleKind.exclude, '生肉'),
      ]);

      List<Object?> snapshot(DiscoverEvaluationResult result) => [
            result.allItems.map((entry) => entry.item.comic.id).toList(),
            result.visibleFilteredItems.map((entry) => entry.item.comic.id).toList(),
            result.visibleSubscriptionItems.map((entry) => entry.item.comic.id).toList(),
            result.allItems
                .map((entry) => entry.subscriptionMatches
                    .map((match) => match.rule.id)
                    .toList())
                .toList(),
            result.allItems.map((entry) => entry.isExcluded).toList(),
            result.excludedCount,
          ];

      final first = matcher.evaluate(items: candidates, rules: rules);
      final second = matcher.evaluate(items: candidates, rules: rules);

      expect(snapshot(second), snapshot(first));
    });
  });
}
