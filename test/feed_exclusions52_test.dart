import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/discover/discover_filter.dart';
import 'package:wnacg/lab/discover/discover_matcher.dart';
import 'package:wnacg/lab/discover/discover_models.dart';
import 'package:wnacg/lab/discover/feed_exclusions.dart';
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

ComicSimple _comic(int id, String title) =>
    ComicSimple(id: id, cover: '', title: title, favouriteId: 0);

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

  test(
    'enabled helper applies exclusions only, honors exceptions and order',
    () async {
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
    },
  );

  test(
    'all excluded items produce an empty view without mutating the feed',
    () async {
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
    },
  );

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

  test(
    'filterLoadedFeed excludes comics whose excluded tags exist only in ComicTagCache for Updates and Rank',
    () async {
      final kv = _MemoryTagKv();
      final writerCache = ComicTagCache(kv: kv);
      await writerCache.putMetadataBatch(
        origin,
        <int, ({List<String> tags, int? pageCount, int? favoriteCount})>{
          10: (
            tags: const <String>['spoiler', 'drama'],
            pageCount: null,
            favoriteCount: null,
          ),
          11: (
            tags: const <String>['comedy'],
            pageCount: null,
            favoriteCount: null,
          ),
        },
      );
      final bridged = BridgedRecommendPreferences(
        excludedTags: const <String>['spoiler'],
      );
      final feed = <ComicSimple>[
        _comic(10, 'Cached excluded title'),
        _comic(11, 'Cached safe title'),
        _comic(12, 'Uncached ordinary title'),
      ];

      for (final feedSource in <DiscoverSource>[
        DiscoverSource.updates,
        DiscoverSource.rank,
      ]) {
        final emptyRamIndex = DiscoverFilterMetadataIndex();
        expect(emptyRamIndex.needsMetadata, isFalse);
        final readerCache = ComicTagCache(kv: kv);
        final visible = await filterLoadedFeed(
          enabled: true,
          origin: origin,
          source: feedSource,
          comics: feed,
          rules: DiscoverRuleSet.empty,
          matcher: matcher,
          bridgedPreferences: bridged,
          metadataIndex: emptyRamIndex,
          tagCache: readerCache,
        );
        expect(visible.map((comic) => comic.id), <int>[
          11,
          12,
        ], reason: 'Failed for source ${feedSource.id}');
      }
    },
  );

  group('discoverFeedExclusionsOptIn KV toggle concurrency', () {
    tearDown(resetDiscoverFeedExclusionsForTest);

    test('deduplicates concurrent loads and caches result', () async {
      final kv = <String, String>{
        discoverFeedExclusionsEnabledPropertyKey: 'true',
      };
      var readCount = 0;

      configureDiscoverFeedExclusionsForTest(
        readProperty: (key) async {
          expect(key, discoverFeedExclusionsEnabledPropertyKey);
          readCount++;
          return kv[key] ?? '';
        },
        writeProperty: (key, value) async {
          kv[key] = value;
        },
      );

      expect(discoverFeedExclusionsOptIn.value, isFalse);
      expect(readCount, 0);

      await Future.wait<void>(<Future<void>>[
        loadDiscoverFeedExclusionsEnabled(),
        loadDiscoverFeedExclusionsEnabled(),
      ]);
      expect(discoverFeedExclusionsOptIn.value, isTrue);
      expect(readCount, 1);

      await loadDiscoverFeedExclusionsEnabled();
      expect(readCount, 1);
    });

    test(
      'hydration during a pending toggle cannot publish stale opt-in',
      () async {
        final writeGate = Completer<void>();
        var reads = 0;
        final published = <bool>[];

        configureDiscoverFeedExclusionsForTest(
          readProperty: (key) async {
            reads++;
            return 'true';
          },
          writeProperty: (key, value) => writeGate.future,
        );
        void observe() => published.add(discoverFeedExclusionsOptIn.value);
        discoverFeedExclusionsOptIn.addListener(observe);
        try {
          final deselect = setDiscoverFeedExclusionsEnabled(false);
          final hydrate = loadDiscoverFeedExclusionsEnabled();
          await Future<void>.value();
          expect(reads, 0);
          expect(discoverFeedExclusionsOptIn.value, isFalse);
          writeGate.complete();
          expect(await deselect, isTrue);
          await hydrate;
          expect(reads, 0);
          expect(published, isEmpty);
          expect(discoverFeedExclusionsOptIn.value, isFalse);
        } finally {
          discoverFeedExclusionsOptIn.removeListener(observe);
        }
      },
    );

    test(
      'pending load race cannot overwrite newer setDiscoverFeedExclusionsEnabled',
      () async {
        final kv = <String, String>{
          discoverFeedExclusionsEnabledPropertyKey: 'true',
        };
        final slowRead = Completer<String>();

        configureDiscoverFeedExclusionsForTest(
          readProperty: (key) => slowRead.future,
          writeProperty: (key, value) async {
            kv[key] = value;
          },
        );

        final pendingLoad = loadDiscoverFeedExclusionsEnabled();
        expect(await setDiscoverFeedExclusionsEnabled(false), isTrue);
        expect(discoverFeedExclusionsOptIn.value, isFalse);

        slowRead.complete('true');
        await pendingLoad;

        expect(discoverFeedExclusionsOptIn.value, isFalse);
        expect(kv[discoverFeedExclusionsEnabledPropertyKey], 'false');
      },
    );

    test(
      'synchronous and async read errors degrade safely and remain retryable',
      () async {
        var syncReads = 0;
        configureDiscoverFeedExclusionsForTest(
          readProperty: (key) {
            if (++syncReads == 1) {
              throw StateError('sync KV read failure');
            }
            return Future<String>.value('true');
          },
        );

        await loadDiscoverFeedExclusionsEnabled();
        expect(discoverFeedExclusionsOptIn.value, isFalse);
        await loadDiscoverFeedExclusionsEnabled();
        expect(discoverFeedExclusionsOptIn.value, isTrue);
        expect(syncReads, 2);

        var asyncReads = 0;
        configureDiscoverFeedExclusionsForTest(
          readProperty: (key) async {
            if (++asyncReads == 1) {
              throw StateError('async KV read failure');
            }
            return 'true';
          },
        );

        await loadDiscoverFeedExclusionsEnabled();
        expect(discoverFeedExclusionsOptIn.value, isFalse);
        await loadDiscoverFeedExclusionsEnabled();
        expect(discoverFeedExclusionsOptIn.value, isTrue);
        expect(asyncReads, 2);
      },
    );

    test(
      'rapid setDiscoverFeedExclusionsEnabled writes execute in serialized order',
      () async {
        final kv = <String, String>{};
        final firstWriteGate = Completer<void>();
        var writeCalls = 0;

        configureDiscoverFeedExclusionsForTest(
          readProperty: (key) async => kv[key] ?? '',
          writeProperty: (key, value) async {
            writeCalls++;
            if (writeCalls == 1) {
              await firstWriteGate.future;
            }
            kv[key] = value;
          },
        );

        final enableFuture = setDiscoverFeedExclusionsEnabled(true);
        final disableFuture = setDiscoverFeedExclusionsEnabled(false);

        firstWriteGate.complete();
        final results = await Future.wait<bool>(<Future<bool>>[
          enableFuture,
          disableFuture,
        ]);

        expect(results, <bool>[true, true]);
        expect(discoverFeedExclusionsOptIn.value, isFalse);
        expect(kv[discoverFeedExclusionsEnabledPropertyKey], 'false');
      },
    );
  });
}
