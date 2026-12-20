import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/discover/discover_access.dart';
import 'package:wnacg/lab/discover/discover_models.dart';
import 'package:wnacg/lab/discover/discover_store.dart';

const String _testOrigin = 'https://mirror-a.example.test';

FetchComicResult _samplePage(int id, String title) {
  return FetchComicResult(
    comics: <ComicSimple>[
      ComicSimple(
        id: id,
        cover: '$_testOrigin/cover/$id.jpg',
        title: title,
        favouriteId: 0,
      ),
    ],
    currentPage: 1,
    maxPage: 1,
  );
}

void main() {
  tearDown(resetDiscoverAccessForTest);

  test('defaults to false, loads lazily once, and caches result', () async {
    final kv = <String, String>{discoverEnabledPropertyKey: 'true'};
    var readCount = 0;
    final store = DiscoverFeedStore();

    configureDiscoverAccessForTest(
      readProperty: (key) async {
        readCount++;
        return kv[key] ?? '';
      },
      writeProperty: (key, value) async {
        kv[key] = value;
      },
      store: store,
    );

    expect(discoverEnabled.value, isFalse);
    expect(readCount, 0);

    await Future.wait<void>(<Future<void>>[
      loadDiscoverEnabled(),
      loadDiscoverEnabled(),
    ]);
    expect(discoverEnabled.value, isTrue);
    expect(readCount, 1);

    await loadDiscoverEnabled();
    expect(readCount, 1);
  });

  test('cold restart restores opt-in and then persisted deselection', () async {
    final kv = <String, String>{};
    var reads = 0;
    void restart() {
      configureDiscoverAccessForTest(
        readProperty: (key) async {
          expect(key, discoverEnabledPropertyKey);
          reads++;
          return kv[key] ?? '';
        },
        writeProperty: (key, value) async {
          kv[key] = value;
        },
        store: DiscoverFeedStore(),
      );
    }

    restart();
    expect(await setDiscoverEnabled(true), isTrue);
    restart();
    expect(discoverEnabled.value, isFalse);
    await loadDiscoverEnabled();
    expect(discoverEnabled.value, isTrue);
    await loadDiscoverEnabled();
    expect(reads, 1);

    expect(await setDiscoverEnabled(false), isTrue);
    restart();
    await loadDiscoverEnabled();
    expect(discoverEnabled.value, isFalse);
    expect(kv[discoverEnabledPropertyKey], 'false');
    expect(reads, 2);
  });

  for (final raw in <String>['', 'false', 'invalid']) {
    test('cold preference "$raw" stays off with one cached read', () async {
      var reads = 0;
      configureDiscoverAccessForTest(
        readProperty: (key) async {
          reads++;
          return raw;
        },
        store: DiscoverFeedStore(),
      );
      await loadDiscoverEnabled();
      await loadDiscoverEnabled();
      expect(discoverEnabled.value, isFalse);
      expect(reads, 1);
    });
  }

  test('synchronous KV failure is safe and retryable', () async {
    var reads = 0;
    configureDiscoverAccessForTest(
      readProperty: (key) {
        if (++reads == 1) throw StateError('synchronous KV failure');
        return Future<String>.value('true');
      },
      store: DiscoverFeedStore(),
    );
    await loadDiscoverEnabled();
    expect(discoverEnabled.value, isFalse);
    await loadDiscoverEnabled();
    expect(discoverEnabled.value, isTrue);
    expect(reads, 2);
  });

  test('hydration during a pending toggle cannot publish stale opt-in', () async {
    final writeGate = Completer<void>();
    var reads = 0;
    final published = <bool>[];
    configureDiscoverAccessForTest(
      readProperty: (key) async {
        reads++;
        return 'true';
      },
      writeProperty: (key, value) => writeGate.future,
      store: DiscoverFeedStore(),
    );
    void observe() => published.add(discoverEnabled.value);
    discoverEnabled.addListener(observe);
    try {
      final deselect = setDiscoverEnabled(false);
      final hydrate = loadDiscoverEnabled();
      await Future<void>.value();
      expect(reads, 0);
      expect(discoverEnabled.value, isFalse);
      writeGate.complete();
      expect(await deselect, isTrue);
      await hydrate;
      expect(reads, 0);
      expect(published, isEmpty);
      expect(discoverEnabled.value, isFalse);
    } finally {
      discoverEnabled.removeListener(observe);
    }
  });

  test('failed load degrades to false and remains retryable', () async {
    var attempts = 0;
    configureDiscoverAccessForTest(
      readProperty: (key) async {
        attempts++;
        if (attempts == 1) {
          throw StateError('kv read error');
        }
        return 'true';
      },
      writeProperty: (key, value) async {},
      store: DiscoverFeedStore(),
    );

    await loadDiscoverEnabled();
    expect(discoverEnabled.value, isFalse);
    expect(attempts, 1);

    await loadDiscoverEnabled();
    expect(discoverEnabled.value, isTrue);
    expect(attempts, 2);
  });

  test(
    'disabling clears only feed capture while preserving user rules in KV',
    () async {
      final kv = <String, String>{};
      final store = DiscoverFeedStore();
      final ruleRepo = DiscoverRuleRepository(
        readProperty: (key) async => kv[key] ?? '',
        writeProperty: (key, value) async {
          kv[key] = value;
        },
      );

      configureDiscoverAccessForTest(
        readProperty: (key) async => kv[key] ?? '',
        writeProperty: (key, value) async {
          kv[key] = value;
        },
        store: store,
      );

      final savedRules = DiscoverRuleSet(const <DiscoverRule>[
        DiscoverRule(
          id: 'sub-1',
          kind: DiscoverRuleKind.subscribe,
          keyword: '汉化',
        ),
      ]);
      await ruleRepo.save(DiscoverSource.updates, savedRules);

      expect(await setDiscoverEnabled(true), isTrue);
      expect(discoverEnabled.value, isTrue);

      store.recordLoadedPage(
        origin: _testOrigin,
        source: DiscoverSource.updates,
        channelKey: 'all',
        channelLabel: '全部更新',
        page: 1,
        result: _samplePage(101, '更新样本'),
      );
      store.recordLoadedPage(
        origin: _testOrigin,
        source: DiscoverSource.rank,
        channelKey: 'day',
        channelLabel: '日榜',
        page: 1,
        result: _samplePage(201, '排行样本'),
      );
      expect(
        store
            .snapshotFor(origin: _testOrigin, source: DiscoverSource.updates)
            .isNotEmpty,
        isTrue,
      );

      final epochBeforeDisable = discoverCaptureEpoch;
      expect(await setDiscoverEnabled(false), isTrue);
      expect(discoverEnabled.value, isFalse);
      expect(discoverCaptureEpoch, greaterThan(epochBeforeDisable));
      expect(
        store
            .snapshotFor(origin: _testOrigin, source: DiscoverSource.updates)
            .isEmpty,
        isTrue,
      );
      expect(
        store
            .snapshotFor(origin: _testOrigin, source: DiscoverSource.rank)
            .isEmpty,
        isTrue,
      );

      final rulesAfterDisable = await ruleRepo.load(DiscoverSource.updates);
      expect(rulesAfterDisable, savedRules);
    },
  );

  test('failed write returns false without changing discoverEnabled', () async {
    configureDiscoverAccessForTest(
      readProperty: (key) async => '',
      writeProperty: (key, value) async => throw StateError('kv write error'),
      store: DiscoverFeedStore(),
    );

    expect(await setDiscoverEnabled(true), isFalse);
    expect(discoverEnabled.value, isFalse);
  });

  test('pending load race cannot overwrite newer setDiscoverEnabled', () async {
    final kv = <String, String>{discoverEnabledPropertyKey: 'true'};
    final slowRead = Completer<String>();
    final store = DiscoverFeedStore();

    configureDiscoverAccessForTest(
      readProperty: (key) => slowRead.future,
      writeProperty: (key, value) async {
        kv[key] = value;
      },
      store: store,
    );

    final pendingLoad = loadDiscoverEnabled();
    expect(await setDiscoverEnabled(false), isTrue);
    expect(discoverEnabled.value, isFalse);

    slowRead.complete('true');
    await pendingLoad;

    expect(discoverEnabled.value, isFalse);
    expect(kv[discoverEnabledPropertyKey], 'false');
  });

  test('rapid setDiscoverEnabled writes execute in serialized order', () async {
    final kv = <String, String>{};
    final firstWriteGate = Completer<void>();
    final store = DiscoverFeedStore();
    var writeCalls = 0;

    configureDiscoverAccessForTest(
      readProperty: (key) async => kv[key] ?? '',
      writeProperty: (key, value) async {
        writeCalls++;
        if (writeCalls == 1) {
          await firstWriteGate.future;
        }
        kv[key] = value;
      },
      store: store,
    );

    final enableFuture = setDiscoverEnabled(true);
    final disableFuture = setDiscoverEnabled(false);

    firstWriteGate.complete();
    final results = await Future.wait<bool>(<Future<bool>>[
      enableFuture,
      disableFuture,
    ]);

    expect(results, <bool>[true, true]);
    expect(discoverEnabled.value, isFalse);
    expect(kv[discoverEnabledPropertyKey], 'false');
  });
}
