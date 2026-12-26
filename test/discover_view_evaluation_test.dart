import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/convert.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/discover/discover_matcher.dart';
import 'package:wnacg/lab/discover/discover_models.dart';
import 'package:wnacg/lab/discover/discover_view_evaluation.dart';

class _CountingZhConverter implements ZhConverter {
  final ZhConverter _inner;
  int convertCalls = 0;

  _CountingZhConverter(this._inner);

  @override
  int get cacheLimit => _inner.cacheLimit;

  @override
  int get cacheLength => _inner.cacheLength;

  @override
  void clearCache() => _inner.clearCache();

  @override
  String convert(String input) {
    convertCalls++;
    return _inner.convert(input);
  }
}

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

  group('DiscoverMatcherProvider matcher caching', () {
    test(
      'reuses cached DiscoverTextMatcher across presentation updates and hits DiscoverViewEvaluation cache',
      () {
        final countingConverter = _CountingZhConverter(
          ZhConverter.fromDictionaries(
            phrasesText: '畫師\t画师\n',
            charactersText: '畫\t画\n師\t师\n',
          ),
        );
        final provider = DiscoverMatcherProvider()
          ..resetForTest(converter: countingConverter);
        final cache = DiscoverViewEvaluation();
        final rules = DiscoverRuleSet(const <DiscoverRule>[
          DiscoverRule(
            id: 'sub_artist',
            kind: DiscoverRuleKind.subscribe,
            keyword: '画师',
          ),
          DiscoverRule(
            id: 'excl_blocked',
            kind: DiscoverRuleKind.exclude,
            keyword: 'blocked',
          ),
        ]);
        final items = <DiscoverLoadedItem>[
          _item(1, '畫師作品'),
          _item(2, '畫師 blocked'),
          _item(3, '普通作品'),
        ];

        final firstMatcher = provider.current;
        expect(provider.current, same(firstMatcher));

        final first = cache.evaluate(
          snapshot: _snapshot(items, loadedPageCount: 1),
          rules: rules,
          matcher: provider.current,
          showAll: false,
        );
        expect(first.usedZhConverter, isTrue);
        expect(first.totalSubscriptionHitCount, 2);
        final callsAfterFirst = countingConverter.convertCalls;
        expect(callsAfterFirst, greaterThan(0));

        // Repeated presentation-only rebuilds reuse the same matcher and skip re-evaluation.
        for (var i = 0; i < 4; i++) {
          final currentMatcher = provider.current;
          expect(currentMatcher, same(firstMatcher));
          final reused = cache.evaluate(
            snapshot: _snapshot(items, loadedPageCount: i + 2),
            rules: rules,
            matcher: currentMatcher,
            showAll: i.isOdd,
          );
          if (!i.isOdd) {
            expect(reused, same(first));
          }
        }
        expect(countingConverter.convertCalls, callsAfterFirst);
      },
    );

    test(
      'ensureLoaded and resetForTest with new converters replace matcher and invalidate DiscoverViewEvaluation',
      () async {
        final provider = DiscoverMatcherProvider()
          ..resetForTest(
            assetLoader: (assetPath) async {
              if (assetPath == t2sPhrasesAsset) {
                return '畫師\t画师\n';
              }
              return '畫\t画\n師\t师\n';
            },
          );
        final cache = DiscoverViewEvaluation();
        final rules = DiscoverRuleSet(const <DiscoverRule>[
          DiscoverRule(
            id: 'sub_artist',
            kind: DiscoverRuleKind.subscribe,
            keyword: '画师',
          ),
        ]);
        final items = <DiscoverLoadedItem>[_item(1, '畫師作品')];

        final fallbackMatcher = provider.current;
        expect(fallbackMatcher.supportsZhScriptFolding, isFalse);
        final beforeLoad = cache.evaluate(
          snapshot: _snapshot(items),
          rules: rules,
          matcher: provider.current,
          showAll: false,
        );
        expect(beforeLoad.usedZhConverter, isFalse);
        expect(beforeLoad.totalSubscriptionHitCount, 0);

        // Loading the OpenCC converter emits a new matcher and invalidates cache.
        final loadedMatcher = await provider.ensureLoaded();
        expect(loadedMatcher, same(provider.current));
        expect(loadedMatcher, isNot(same(fallbackMatcher)));
        expect(loadedMatcher.supportsZhScriptFolding, isTrue);

        final afterLoad = cache.evaluate(
          snapshot: _snapshot(items),
          rules: rules,
          matcher: provider.current,
          showAll: false,
        );
        expect(afterLoad, isNot(same(beforeLoad)));
        expect(afterLoad.usedZhConverter, isTrue);
        expect(afterLoad.totalSubscriptionHitCount, 1);

        // resetForTest with a different converter replaces the matcher and invalidates cache.
        final replacementConverter = _CountingZhConverter(
          ZhConverter.fromDictionaries(
            phrasesText: '畫師\t画师\n',
            charactersText: '畫\t画\n師\t师\n',
          ),
        );
        provider.resetForTest(converter: replacementConverter);
        final replacedMatcher = provider.current;
        expect(replacedMatcher, isNot(same(loadedMatcher)));

        final afterReset = cache.evaluate(
          snapshot: _snapshot(items),
          rules: rules,
          matcher: replacedMatcher,
          showAll: false,
        );
        expect(afterReset, isNot(same(afterLoad)));
        expect(replacementConverter.convertCalls, greaterThan(0));
      },
    );

    test(
      'failed ensureLoaded keeps fallback matcher instance and preserves DiscoverViewEvaluation cache',
      () async {
        final provider = DiscoverMatcherProvider()
          ..resetForTest(
            assetLoader: (_) async => throw StateError('missing dictionary'),
          );
        final cache = DiscoverViewEvaluation();
        final items = <DiscoverLoadedItem>[_item(1, 'interest title')];

        final beforeMatcher = provider.current;
        final beforeResult = cache.evaluate(
          snapshot: _snapshot(items),
          rules: _rules,
          matcher: beforeMatcher,
          showAll: false,
        );

        final afterMatcher = await provider.ensureLoaded();
        expect(provider.loadFailed, isTrue);
        expect(provider.currentConverter, isNull);
        expect(afterMatcher, same(beforeMatcher));
        expect(provider.current, same(beforeMatcher));

        final afterResult = cache.evaluate(
          snapshot: _snapshot(items),
          rules: _rules,
          matcher: provider.current,
          showAll: false,
        );
        expect(afterResult, same(beforeResult));
      },
    );
  });
}
