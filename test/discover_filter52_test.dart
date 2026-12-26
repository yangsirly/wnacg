import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/convert.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/discover/discover_filter.dart';
import 'package:wnacg/lab/discover/discover_matcher.dart';
import 'package:wnacg/lab/discover/discover_models.dart';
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

class _ThrowingTagKv implements RecommendKvStore {
  @override
  Future<String> read(String key) async => throw StateError('cache read error');

  @override
  Future<void> write(String key, String value) async {}
}

DiscoverLoadedItem _item(int id, String title) => DiscoverLoadedItem(
  origin: 'https://filter.test',
  source: DiscoverSource.updates,
  channelKey: 'all',
  channelLabel: 'all',
  page: 1,
  comic: ComicSimple(id: id, cover: '', title: title, favouriteId: 0),
);

void main() {
  test('old rules decode as title rules and target rules persist', () {
    final old = DiscoverRuleSet.decodeJson(
      '{"rules":[{"id":"old","kind":"exclude","keyword":"raw"}]}',
    );
    expect(old.rules.single.target, DiscoverRuleTarget.title);

    final extended = DiscoverRuleSet(const [
      DiscoverRule(
        id: 'tag',
        kind: DiscoverRuleKind.exclude,
        keyword: 'spoiler',
        target: DiscoverRuleTarget.tag,
      ),
    ]);
    expect(DiscoverRuleSet.decodeJson(extended.encodeJson()), extended);
  });

  test('metadata excludes only known matches; unknown remains visible', () {
    const matcher = DiscoverTextMatcher();
    final known = _item(1, 'Ordinary title');
    final unknown = _item(2, 'Also ordinary');
    final rules = DiscoverRuleSet(const [
      DiscoverRule(
        id: 'tag',
        kind: DiscoverRuleKind.exclude,
        keyword: 'spoiler',
        target: DiscoverRuleTarget.tag,
      ),
      DiscoverRule(
        id: 'finished',
        kind: DiscoverRuleKind.exclude,
        keyword: 'completed',
        target: DiscoverRuleTarget.completed,
      ),
    ]);
    final metadata = <String, DiscoverDetailMetadata>{
      known.stableKey: const DiscoverDetailMetadata(
        tags: ['spoiler'],
        completed: true,
      ),
    };

    final result = matcher.evaluateWithMetadata(
      items: [known, unknown],
      rules: rules,
      metadata: metadata,
    );
    expect(result.visibleFilteredItems.map((entry) => entry.item.comic.id), [
      2,
    ]);
    expect(result.excludedCount, 1);
    expect(result.allItems.first.filterExplanation, contains('spoiler'));
  });

  test('work dislike is exact ID, series dislike is explicit title phrase', () {
    const matcher = DiscoverTextMatcher();
    final targeted = _item(12, 'A named series - volume 2');
    final other = _item(13, 'Another series');
    final rules = DiscoverRuleSet(const [
      DiscoverRule(
        id: 'work',
        kind: DiscoverRuleKind.exclude,
        keyword: '12',
        target: DiscoverRuleTarget.workDislike,
      ),
      DiscoverRule(
        id: 'series',
        kind: DiscoverRuleKind.exclude,
        keyword: 'named series',
        target: DiscoverRuleTarget.seriesDislike,
      ),
    ]);
    final result = matcher.evaluate(items: [targeted, other], rules: rules);
    expect(result.visibleFilteredItems.map((entry) => entry.item.comic.id), [
      13,
    ]);
    expect(result.excludedCount, 1);
  });

  test('detail recording is opt-in, bounded and origin-scoped', () {
    final index = DiscoverFilterMetadataIndex(maxEntries: 1);
    const metadata = DiscoverDetailMetadata(tags: ['tag']);
    index.recordFetchedDetail(
      enabled: false,
      origin: 'https://filter.test',
      comicId: 1,
      metadata: metadata,
    );
    expect(index.length, 0);
    index.setRules(
      DiscoverSource.updates,
      DiscoverRuleSet(const [
        DiscoverRule(
          id: 'tag',
          kind: DiscoverRuleKind.exclude,
          keyword: 'tag',
          target: DiscoverRuleTarget.tag,
        ),
      ]),
    );
    index.recordFetchedDetail(
      enabled: true,
      origin: 'https://filter.test',
      comicId: 1,
      metadata: metadata,
    );
    index.recordFetchedDetail(
      enabled: true,
      origin: 'https://filter.test',
      comicId: 2,
      metadata: metadata,
    );
    expect(index.length, 1);
    expect(index.forItem(_item(1, 'old')), isNull);
    expect(index.forItem(_item(2, 'new'))?.tags, ['tag']);
  });

  test('active and recommendation exclusion paths share the same metadata', () {
    const textMatcher = DiscoverTextMatcher();
    final item = _item(1, 'Plain title');
    final rules = DiscoverRuleSet(const [
      DiscoverRule(
        id: 'bad-tag',
        kind: DiscoverRuleKind.exclude,
        keyword: 'blocked',
        target: DiscoverRuleTarget.tag,
      ),
    ]);
    final metadata = <String, DiscoverDetailMetadata>{
      item.stableKey: const DiscoverDetailMetadata(tags: ['blocked']),
    };
    expect(
      textMatcher
          .evaluateWithMetadata(items: [item], rules: rules, metadata: metadata)
          .visibleFilteredItems,
      isEmpty,
    );
    expect(
      const DiscoverRecommendationMatcher(
        textMatcher: textMatcher,
      ).recommend(items: [item], rules: rules, metadata: metadata),
      isEmpty,
    );
  });

  test(
    'history loader batches bounded IDs and failed/unknown completion stays open',
    () async {
      var calls = 0;
      final result = await loadDiscoverFilterMetadata(
        enabled: true,
        origin: 'https://filter.test',
        items: [_item(1, 'Known'), _item(2, 'Unknown')],
        rules: DiscoverRuleSet(const [
          DiscoverRule(
            id: 'finished',
            kind: DiscoverRuleKind.exclude,
            keyword: 'completed',
            target: DiscoverRuleTarget.completed,
          ),
        ]),
        index: DiscoverFilterMetadataIndex(),
        readHistory: (origin, ids) async {
          calls++;
          expect(ids, [1, 2]);
          return {
            1: const DiscoverReadingEvidence(4, totalPages: 5, title: 'Known'),
          };
        },
      );
      expect(calls, 1);
      expect(
        result.values.firstWhere((value) => value.completed == true).completed,
        true,
      );
      expect(
        result.values.firstWhere((value) => value.completed == null).completed,
        isNull,
      );
    },
  );

  test(
    'loads persisted ComicTagCache tags for tag rules and includeDetailTags when RAM index is empty',
    () async {
      final kv = _MemoryTagKv();
      final writerCache = ComicTagCache(kv: kv);
      await writerCache.putMetadataBatch(
        'https://filter.test',
        <int, ({List<String> tags, int? pageCount, int? favoriteCount})>{
          1: (
            tags: const <String>['spoiler', 'fantasy'],
            pageCount: null,
            favoriteCount: null,
          ),
          2: (
            tags: const <String>['fullcolor'],
            pageCount: null,
            favoriteCount: null,
          ),
        },
      );
      // Fresh instance simulates persisted cache before load() has been called.
      final readerCache = ComicTagCache(kv: kv);
      final emptyRamIndex = DiscoverFilterMetadataIndex();
      final items = <DiscoverLoadedItem>[
        _item(1, 'Plain title one'),
        _item(2, 'Plain title two'),
        _item(3, 'Uncached title'),
      ];

      final forTagRule = await loadDiscoverFilterMetadata(
        enabled: true,
        origin: 'https://filter.test',
        items: items,
        rules: DiscoverRuleSet(const <DiscoverRule>[
          DiscoverRule(
            id: 'tag-ex',
            kind: DiscoverRuleKind.exclude,
            keyword: 'spoiler',
            target: DiscoverRuleTarget.tag,
          ),
        ]),
        index: emptyRamIndex,
        tagCache: readerCache,
      );
      expect(forTagRule[items[0].stableKey]?.tags, const <String>[
        'spoiler',
        'fantasy',
      ]);
      expect(forTagRule[items[1].stableKey]?.tags, const <String>['fullcolor']);
      expect(forTagRule[items[2].stableKey]?.tags, isEmpty);

      // Also loads persisted tags when includeDetailTags is true with empty rules.
      final freshCache = ComicTagCache(kv: kv);
      final forIncludeTags = await loadDiscoverFilterMetadata(
        enabled: true,
        origin: 'https://filter.test',
        items: items,
        rules: DiscoverRuleSet.empty,
        includeDetailTags: true,
        index: emptyRamIndex,
        tagCache: freshCache,
      );
      expect(forIncludeTags[items[0].stableKey]?.tags, const <String>[
        'spoiler',
        'fantasy',
      ]);
      expect(forIncludeTags[items[1].stableKey]?.tags, const <String>[
        'fullcolor',
      ]);
    },
  );

  test(
    'prefers non-empty RAM tags over persisted ComicTagCache tags and degrades safely on cache errors',
    () async {
      final kv = _MemoryTagKv();
      final cache = ComicTagCache(kv: kv);
      await cache.putMetadataBatch(
        'https://filter.test',
        <int, ({List<String> tags, int? pageCount, int? favoriteCount})>{
          1: (
            tags: const <String>['cached-tag'],
            pageCount: null,
            favoriteCount: null,
          ),
          2: (
            tags: const <String>['cached-fallback'],
            pageCount: null,
            favoriteCount: null,
          ),
        },
      );

      final ramIndex = DiscoverFilterMetadataIndex();
      ramIndex.setBridgedNeedsMetadata(true);
      ramIndex.recordFetchedDetail(
        enabled: true,
        origin: 'https://filter.test',
        comicId: 1,
        metadata: const DiscoverDetailMetadata(
          tags: <String>['fresher-ram-tag'],
        ),
      );
      ramIndex.recordFetchedDetail(
        enabled: true,
        origin: 'https://filter.test',
        comicId: 2,
        metadata: const DiscoverDetailMetadata(tags: <String>[]),
      );

      final items = <DiscoverLoadedItem>[
        _item(1, 'RAM fresher'),
        _item(2, 'RAM empty falls back to cache'),
      ];
      final merged = await loadDiscoverFilterMetadata(
        enabled: true,
        origin: 'https://filter.test',
        items: items,
        rules: DiscoverRuleSet.empty,
        includeDetailTags: true,
        index: ramIndex,
        tagCache: cache,
      );
      expect(merged[items[0].stableKey]?.tags, const <String>[
        'fresher-ram-tag',
      ]);
      expect(merged[items[1].stableKey]?.tags, const <String>[
        'cached-fallback',
      ]);

      // Cache failures stay best-effort and never throw or hide comics.
      final brokenCache = ComicTagCache(kv: _ThrowingTagKv());
      final fallback = await loadDiscoverFilterMetadata(
        enabled: true,
        origin: 'https://filter.test',
        items: items,
        rules: DiscoverRuleSet(const <DiscoverRule>[
          DiscoverRule(
            id: 'tag-ex',
            kind: DiscoverRuleKind.exclude,
            keyword: 'cached-fallback',
            target: DiscoverRuleTarget.tag,
          ),
        ]),
        index: DiscoverFilterMetadataIndex(),
        tagCache: brokenCache,
      );
      expect(fallback[items[0].stableKey]?.tags, isEmpty);
      expect(fallback[items[1].stableKey]?.tags, isEmpty);
    },
  );

  test(
    'DiscoverRuleTarget scopes targets per kind and formats completed display labels',
    () {
      expect(DiscoverRuleTarget.completed.id, 'completed');
      expect(DiscoverRuleTarget.completed.label, '已读至末页');

      expect(DiscoverRuleTarget.allowedFor(DiscoverRuleKind.subscribe), const [
        DiscoverRuleTarget.title,
        DiscoverRuleTarget.tag,
        DiscoverRuleTarget.uploader,
        DiscoverRuleTarget.completed,
      ]);
      expect(
        DiscoverRuleTarget.allowedFor(DiscoverRuleKind.keepException),
        const [
          DiscoverRuleTarget.title,
          DiscoverRuleTarget.tag,
          DiscoverRuleTarget.uploader,
          DiscoverRuleTarget.completed,
        ],
      );
      expect(
        DiscoverRuleTarget.allowedFor(DiscoverRuleKind.exclude),
        DiscoverRuleTarget.values,
      );

      const completedRule = DiscoverRule(
        id: 'done-1',
        kind: DiscoverRuleKind.exclude,
        keyword: 'completed',
        target: DiscoverRuleTarget.completed,
      );
      const completedRuleWithNote = DiscoverRule(
        id: 'done-2',
        kind: DiscoverRuleKind.exclude,
        keyword: 'completed',
        note: '本地记录',
        target: DiscoverRuleTarget.completed,
      );
      const titleRule = DiscoverRule(
        id: 'title-1',
        kind: DiscoverRuleKind.subscribe,
        keyword: 'completed',
        target: DiscoverRuleTarget.title,
      );

      expect(completedRule.displayKeyword, '已读至末页');
      expect(titleRule.displayKeyword, 'completed');
      expect(
        const DiscoverRuleMatch(
          rule: completedRule,
          viaScriptConvert: false,
        ).formatLabel(),
        '已读至末页',
      );
      expect(
        const DiscoverRuleMatch(
          rule: completedRuleWithNote,
          viaScriptConvert: false,
        ).formatLabel(),
        '已读至末页·本地记录',
      );
    },
  );

  test(
    'preserves exact interleaved rule order across all targets and duplicate workDislike IDs',
    () {
      const matcher = DiscoverTextMatcher();
      final item = _item(42, 'Alpha Series Special');
      final nonPositive = _item(0, 'Zero ID Series');
      final rules = DiscoverRuleSet(const <DiscoverRule>[
        DiscoverRule(
          id: 'ex-title',
          kind: DiscoverRuleKind.exclude,
          keyword: 'alpha',
          target: DiscoverRuleTarget.title,
        ),
        DiscoverRule(
          id: 'ex-work-1',
          kind: DiscoverRuleKind.exclude,
          keyword: '42',
          target: DiscoverRuleTarget.workDislike,
        ),
        DiscoverRule(
          id: 'ex-tag',
          kind: DiscoverRuleKind.exclude,
          keyword: 'spoiler',
          target: DiscoverRuleTarget.tag,
        ),
        DiscoverRule(
          id: 'ex-work-invalid',
          kind: DiscoverRuleKind.exclude,
          keyword: 'not-a-number',
          target: DiscoverRuleTarget.workDislike,
        ),
        DiscoverRule(
          id: 'ex-uploader',
          kind: DiscoverRuleKind.exclude,
          keyword: 'uid-99',
          target: DiscoverRuleTarget.uploader,
        ),
        DiscoverRule(
          id: 'ex-work-2',
          kind: DiscoverRuleKind.exclude,
          keyword: ' 42 ',
          target: DiscoverRuleTarget.workDislike,
        ),
        DiscoverRule(
          id: 'ex-completed',
          kind: DiscoverRuleKind.exclude,
          keyword: 'completed',
          target: DiscoverRuleTarget.completed,
        ),
        DiscoverRule(
          id: 'ex-series',
          kind: DiscoverRuleKind.exclude,
          keyword: 'alpha series',
          target: DiscoverRuleTarget.seriesDislike,
        ),
        DiscoverRule(
          id: 'ex-work-3',
          kind: DiscoverRuleKind.exclude,
          keyword: '42',
          note: 'dup',
          target: DiscoverRuleTarget.workDislike,
        ),
      ]);
      final metadata = <String, DiscoverDetailMetadata>{
        item.stableKey: const DiscoverDetailMetadata(
          tags: <String>['fantasy', 'spoiler'],
          uploaderName: 'UploaderA',
          uploaderUid: 'uid-99',
          completed: true,
        ),
      };

      final result = matcher.evaluateWithMetadata(
        items: <DiscoverLoadedItem>[item, nonPositive],
        rules: rules,
        metadata: metadata,
      );

      final evaluated = result.allItems.first;
      expect(evaluated.excludeMatches.map((m) => m.rule.id).toList(), <String>[
        'ex-title',
        'ex-work-1',
        'ex-tag',
        'ex-uploader',
        'ex-work-2',
        'ex-completed',
        'ex-series',
        'ex-work-3',
      ]);
      expect(
        evaluated.excludeMatches.every((m) => !m.viaScriptConvert),
        isTrue,
      );
      expect(
        evaluated.filterExplanation,
        '已按排除隐藏：alpha、42、spoiler、uid-99、42、已读至末页、alpha series、42·dup',
      );
      expect(result.allItems[1].isExcluded, isFalse);
      expect(result.visibleFilteredItems.map((e) => e.item.comic.id), <int>[0]);
    },
  );

  test(
    'preserves viaScriptConvert precedence on mixed Traditional/Simplified metadata and null converter',
    () {
      final converter = ZhConverter.fromDictionaries(
        phrasesText: '',
        charactersText: '體\t体\n漢\t汉\n組\t组\n',
      );
      final foldingMatcher = DiscoverTextMatcher(t2sConverter: converter);
      const rawMatcher = DiscoverTextMatcher();

      final tradFirst = _item(101, '普通標題');
      final simpFirst = _item(102, '普通标题');
      final rules = DiscoverRuleSet(const <DiscoverRule>[
        DiscoverRule(
          id: 'sub-tag',
          kind: DiscoverRuleKind.subscribe,
          keyword: '繁体',
          target: DiscoverRuleTarget.tag,
        ),
        DiscoverRule(
          id: 'sub-uploader',
          kind: DiscoverRuleKind.subscribe,
          keyword: '汉化组',
          target: DiscoverRuleTarget.uploader,
        ),
      ]);
      final metadata = <String, DiscoverDetailMetadata>{
        tradFirst.stableKey: const DiscoverDetailMetadata(
          tags: <String>['繁體', '繁体'],
          uploaderName: '漢化組',
        ),
        simpFirst.stableKey: const DiscoverDetailMetadata(
          tags: <String>['繁体', '繁體'],
          uploaderName: '汉化组',
        ),
      };

      final foldedResult = foldingMatcher.evaluateWithMetadata(
        items: <DiscoverLoadedItem>[tradFirst, simpFirst],
        rules: rules,
        metadata: metadata,
      );
      expect(
        foldedResult.allItems[0].subscriptionMatches
            .map((m) => (m.rule.id, m.viaScriptConvert))
            .toList(),
        <(String, bool)>[('sub-tag', true), ('sub-uploader', true)],
      );
      expect(
        foldedResult.allItems[1].subscriptionMatches
            .map((m) => (m.rule.id, m.viaScriptConvert))
            .toList(),
        <(String, bool)>[('sub-tag', false), ('sub-uploader', false)],
      );

      final rawResult = rawMatcher.evaluateWithMetadata(
        items: <DiscoverLoadedItem>[tradFirst, simpFirst],
        rules: rules,
        metadata: metadata,
      );
      // Without converter, tradFirst still hits the second tag ('繁体') directly
      // and misses the Traditional uploaderName ('漢化組').
      expect(
        rawResult.allItems[0].subscriptionMatches
            .map((m) => (m.rule.id, m.viaScriptConvert))
            .toList(),
        <(String, bool)>[('sub-tag', false)],
      );
      expect(
        rawResult.allItems[1].subscriptionMatches
            .map((m) => (m.rule.id, m.viaScriptConvert))
            .toList(),
        <(String, bool)>[('sub-tag', false), ('sub-uploader', false)],
      );
    },
  );

  test(
    'preserves keepException rescue order and explanation across interleaved rules',
    () {
      const matcher = DiscoverTextMatcher();
      final rescuedItem = _item(77, 'Featured Anthology');
      final rules = DiscoverRuleSet(const <DiscoverRule>[
        DiscoverRule(
          id: 'ex-work',
          kind: DiscoverRuleKind.exclude,
          keyword: '77',
          target: DiscoverRuleTarget.workDislike,
        ),
        DiscoverRule(
          id: 'ex-tag',
          kind: DiscoverRuleKind.exclude,
          keyword: 'spoiler',
          target: DiscoverRuleTarget.tag,
        ),
        DiscoverRule(
          id: 'keep-tag',
          kind: DiscoverRuleKind.keepException,
          keyword: 'favorite',
          target: DiscoverRuleTarget.tag,
        ),
        DiscoverRule(
          id: 'keep-title',
          kind: DiscoverRuleKind.keepException,
          keyword: 'anthology',
          target: DiscoverRuleTarget.title,
        ),
        DiscoverRule(
          id: 'keep-completed',
          kind: DiscoverRuleKind.keepException,
          keyword: 'completed',
          target: DiscoverRuleTarget.completed,
        ),
      ]);
      final metadata = <String, DiscoverDetailMetadata>{
        rescuedItem.stableKey: const DiscoverDetailMetadata(
          tags: <String>['spoiler', 'favorite'],
          completed: true,
        ),
      };

      final result = matcher.evaluateWithMetadata(
        items: <DiscoverLoadedItem>[rescuedItem],
        rules: rules,
        metadata: metadata,
      );

      expect(result.excludedCount, 0);
      expect(result.rescuedCount, 1);
      expect(result.visibleFilteredItems.length, 1);
      final evaluated = result.allItems.single;
      expect(evaluated.isRescuedByException, isTrue);
      expect(evaluated.excludeMatches.map((m) => m.rule.id).toList(), <String>[
        'ex-work',
        'ex-tag',
      ]);
      expect(
        evaluated.exceptionMatches.map((m) => m.rule.id).toList(),
        <String>['keep-tag', 'keep-title', 'keep-completed'],
      );
      expect(
        evaluated.filterExplanation,
        '优先保留：favorite、anthology、已读至末页（覆盖排除：77、spoiler）',
      );
    },
  );
}
