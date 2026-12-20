import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/discover/discover_filter.dart';
import 'package:wnacg/lab/discover/discover_matcher.dart';
import 'package:wnacg/lab/discover/discover_models.dart';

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
    expect(result.visibleFilteredItems.map((entry) => entry.item.comic.id), [2]);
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
    expect(result.visibleFilteredItems.map((entry) => entry.item.comic.id), [13]);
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
      textMatcher.evaluateWithMetadata(
        items: [item],
        rules: rules,
        metadata: metadata,
      ).visibleFilteredItems,
      isEmpty,
    );
    expect(
      const DiscoverRecommendationMatcher(textMatcher: textMatcher)
          .recommend(items: [item], rules: rules, metadata: metadata),
      isEmpty,
    );
  });

  test('history loader batches bounded IDs and failed/unknown completion stays open',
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
          1: const DiscoverReadingEvidence(
            4,
            totalPages: 5,
            title: 'Known',
          ),
        };
      },
    );
    expect(calls, 1);
    expect(result.values.firstWhere((value) => value.completed == true).completed, true);
    expect(result.values.firstWhere((value) => value.completed == null).completed, isNull);
  });
}
