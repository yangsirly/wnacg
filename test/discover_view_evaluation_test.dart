import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/discover/discover_matcher.dart';
import 'package:wnacg/lab/discover/discover_models.dart';
import 'package:wnacg/lab/discover/discover_view_evaluation.dart';

class _CountingMatcher extends DiscoverTextMatcher {
  int calls = 0;

  @override
  DiscoverEvaluationResult evaluate({
    required List<DiscoverLoadedItem> items,
    required DiscoverRuleSet rules,
    bool showAllOverride = false,
  }) {
    calls++;
    return super.evaluate(
      items: items,
      rules: rules,
      showAllOverride: showAllOverride,
    );
  }
}

const _origin = 'https://discover.invalid';

DiscoverLoadedItem _item(int id, String title) => DiscoverLoadedItem(
  origin: _origin,
  source: DiscoverSource.updates,
  channelKey: 'synthetic',
  channelLabel: 'Synthetic',
  page: 1,
  comic: ComicSimple(id: id, cover: '', title: title, favouriteId: 0),
);

DiscoverSourceSnapshot _snapshot(
  Iterable<DiscoverLoadedItem> items, {
  String origin = _origin,
  DiscoverSource source = DiscoverSource.updates,
  int loadedPageCount = 1,
}) => DiscoverSourceSnapshot(
  origin: origin,
  source: source,
  items: List.unmodifiable(items),
  loadedPageCount: loadedPageCount,
  evictedCount: 0,
);

final _rules = DiscoverRuleSet([
  const DiscoverRule(
    id: 'subscribe',
    kind: DiscoverRuleKind.subscribe,
    keyword: 'interest',
  ),
  const DiscoverRule(
    id: 'exclude',
    kind: DiscoverRuleKind.exclude,
    keyword: 'blocked',
  ),
  const DiscoverRule(
    id: 'keep',
    kind: DiscoverRuleKind.keepException,
    keyword: 'rescue',
  ),
]);

Object _presentation(DiscoverEvaluationResult result) {
  Object entries(List<DiscoverEvaluatedItem> values) => [
    for (final entry in values)
      (
        entry.item.comic.id,
        entry.item.comic.title,
        entry.isExcluded,
        entry.subscriptionExplanation,
        entry.filterExplanation,
      ),
  ];
  return [
    entries(result.allItems),
    entries(result.visibleFilteredItems),
    entries(result.visibleSubscriptionItems),
    result.totalCount,
    result.excludedCount,
    result.rescuedCount,
    result.totalSubscriptionHitCount,
    result.hiddenSubscriptionHitCount,
    result.usedZhConverter,
  ];
}

void main() {
  test(
    'presentation-only updates keep original matcher output with one match',
    () {
      final items = [
        _item(1, 'interest blocked'),
        _item(2, 'interest blocked rescue'),
        _item(3, 'unmatched novel'),
        _item(3, 'duplicate interest'),
      ];
      final original = _CountingMatcher();
      final matcher = _CountingMatcher();
      final cache = DiscoverViewEvaluation();

      // Mimic the old build call for each render, without loading a real screen.
      const renderModes = [false, false, true, true, false];
      for (var i = 0; i < renderModes.length; i++) {
        final showAll = renderModes[i];
        final uncached = original.evaluate(
          items: items,
          rules: _rules,
          showAllOverride: showAll,
        );
        final cached = cache.evaluate(
          snapshot: _snapshot(items, loadedPageCount: i + 1),
          rules: _rules,
          matcher: matcher,
          showAll: showAll,
        );
        expect(_presentation(cached), _presentation(uncached));
        expect(cached.rescuedCount, 1);
        expect(cached.hiddenSubscriptionHitCount, 1);
        expect(
          cached.visibleSubscriptionItems.map((entry) => entry.item.comic.id),
          showAll ? [1, 2] : [2],
        );
      }
      expect(original.calls, 5);
      expect(matcher.calls, 1);
    },
  );

  test(
    'ordered items, rules, matcher and scope invalidate cached evaluation',
    () {
      final matcher = _CountingMatcher();
      final cache = DiscoverViewEvaluation();
      final items = [_item(8, 'first'), _item(9, 'second')];
      DiscoverEvaluationResult read(
        DiscoverSourceSnapshot snapshot, {
        DiscoverRuleSet? rules,
        DiscoverTextMatcher? textMatcher,
      }) => cache.evaluate(
        snapshot: snapshot,
        rules: rules ?? _rules,
        matcher: textMatcher ?? matcher,
        showAll: false,
      );

      var scope = _snapshot(items);
      final initial = read(scope);
      expect(read(_snapshot(items)), same(initial));
      expect(matcher.calls, 1);

      scope = _snapshot(items.reversed);
      expect(read(scope).allItems.map((e) => e.item.comic.id), [9, 8]);
      expect(matcher.calls, 2);

      scope = _snapshot([_item(9, 'blocked'), items.first]);
      expect(read(scope).visibleFilteredItems.map((e) => e.item.comic.id), [8]);
      expect(matcher.calls, 3);
      expect(
        read(scope, rules: DiscoverRuleSet.empty).visibleFilteredItems.length,
        2,
      );
      expect(matcher.calls, 4);

      final otherMatcher = _CountingMatcher();
      final alternate = read(scope, textMatcher: otherMatcher);
      expect(otherMatcher.calls, 1);
      scope = _snapshot(scope.items, source: DiscoverSource.rank);
      expect(read(scope, textMatcher: otherMatcher), isNot(same(alternate)));
      expect(otherMatcher.calls, 2);
      scope = _snapshot(
        scope.items,
        origin: 'https://other-discover.invalid',
        source: DiscoverSource.rank,
      );
      read(scope, textMatcher: otherMatcher);
      expect(otherMatcher.calls, 3);
      read(_snapshot(const []), textMatcher: otherMatcher);
      expect(otherMatcher.calls, 4);
    },
  );

  test('explicit recommendation remains bounded and ignores show-all', () {
    final items = [
      _item(1, 'interest blocked'),
      _item(2, 'interest blocked rescue'),
      _item(2, 'duplicate interest'),
      for (var id = 3; id < 300; id++) _item(id, 'unmatched'),
      _item(999, 'interest outside raw cap'),
    ];
    final matcher = _CountingMatcher();
    final cache = DiscoverViewEvaluation();
    final snapshot = _snapshot(items);
    final shown = cache.evaluate(
      snapshot: snapshot,
      rules: _rules,
      matcher: matcher,
      showAll: true,
    );
    expect(items[300].comic.id, 999);
    expect(shown.visibleFilteredItems.map((e) => e.item.comic.id), contains(1));
    expect(
      shown.visibleFilteredItems.map((e) => e.item.comic.id),
      contains(999),
    );

    final ranked = DiscoverRecommendationMatcher(
      textMatcher: matcher,
    ).recommend(items: items, rules: _rules);
    final rankedIds = ranked.map((e) => e.item.comic.id).toList();
    expect(rankedIds.first, 2);
    expect(rankedIds, isNot(contains(1)));
    expect(rankedIds, isNot(contains(999)));
    expect(matcher.calls, 2);
  });
}
