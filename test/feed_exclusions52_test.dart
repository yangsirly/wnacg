import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/discover/discover_matcher.dart';
import 'package:wnacg/lab/discover/discover_models.dart';
import 'package:wnacg/lab/discover/feed_exclusions.dart';

ComicSimple _comic(int id, String title) => ComicSimple(
      id: id,
      cover: '',
      title: title,
      favouriteId: 0,
    );

void main() {
  const matcher = DiscoverTextMatcher();
  const source = DiscoverSource.updates;
  const origin = 'https://feed.test';

  test('rule cache shares pages and invalidates after rule changes', () async {
    final cache = DiscoverFeedRuleCache();
    var reads = 0;
    Future<DiscoverRuleSet> read() async {
      reads++;
      return DiscoverRuleSet.empty;
    }

    await cache.load(source, read);
    await cache.load(source, read);
    expect(reads, 1);

    cache.invalidate(source);
    await cache.load(source, read);
    expect(reads, 2);
  });

  test('failed rule read is evicted and retried by the next fetch', () async {
    final cache = DiscoverFeedRuleCache();
    var reads = 0;
    await expectLater(
      cache.load(source, () async {
        reads++;
        throw StateError('temporary read failure');
      }),
      throwsA(isA<StateError>()),
    );

    final retried = await cache.load(source, () async {
      reads++;
      return DiscoverRuleSet.empty;
    });
    expect(retried, DiscoverRuleSet.empty);
    expect(reads, 2);
  });

  test('disabled helper is a no-op and requires no metadata work', () async {
    final feed = [_comic(1, 'blocked'), _comic(2, 'visible')];
    final result = await filterLoadedFeed(
      enabled: false,
      origin: origin,
      source: source,
      comics: feed,
      rules: DiscoverRuleSet(const [
        DiscoverRule(
          id: 'exclude',
          kind: DiscoverRuleKind.exclude,
          keyword: 'blocked',
        ),
      ]),
      matcher: matcher,
    );
    expect(identical(result, feed), isTrue);
    expect(discoverFeedExclusionsEnabled, isFalse);
  });

  test('enabled helper applies exclusions only, honors exceptions and order', () async {
    final feed = [
      _comic(1, 'first visible'),
      _comic(2, 'blocked item'),
      _comic(3, 'keep blocked item'),
      _comic(4, 'subscription only'),
    ];
    final result = await filterLoadedFeed(
      enabled: true,
      origin: origin,
      source: source,
      comics: feed,
      rules: DiscoverRuleSet(const [
        DiscoverRule(
          id: 'block',
          kind: DiscoverRuleKind.exclude,
          keyword: 'blocked',
        ),
        DiscoverRule(
          id: 'keep',
          kind: DiscoverRuleKind.keepException,
          keyword: 'keep',
        ),
        DiscoverRule(
          id: 'sub',
          kind: DiscoverRuleKind.subscribe,
          keyword: 'subscription',
        ),
      ]),
      matcher: matcher,
      page: 2,
    );
    expect(result.map((comic) => comic.id), [1, 3, 4]);
  });

  test('all excluded items produce an empty view without mutating the feed', () async {
    final feed = [_comic(6, 'blocked one'), _comic(7, 'blocked two')];
    final result = await filterLoadedFeed(
      enabled: true,
      origin: origin,
      source: source,
      comics: feed,
      rules: DiscoverRuleSet(const [
        DiscoverRule(
          id: 'block-all',
          kind: DiscoverRuleKind.exclude,
          keyword: 'blocked',
        ),
      ]),
      matcher: matcher,
      page: 3,
    );
    expect(result, isEmpty);
    expect(feed.map((comic) => comic.id), [6, 7]);
  });

  test('unknown local metadata remains visible', () async {
    final feed = [_comic(5, 'ordinary title')];
    final result = await filterLoadedFeed(
      enabled: true,
      origin: origin,
      source: source,
      comics: feed,
      rules: DiscoverRuleSet(const [
        DiscoverRule(
          id: 'tag',
          kind: DiscoverRuleKind.exclude,
          keyword: 'spoiler',
          target: DiscoverRuleTarget.tag,
        ),
      ]),
      matcher: matcher,
    );
    expect(result.map((comic) => comic.id), [5]);
  });
}
