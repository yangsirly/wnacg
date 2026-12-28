import 'dart:async';
import 'dart:convert' show utf8;

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/basic/bounded_batch_runner.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/screens/components/comic_pager.dart'
    show runDefaultDeleteForTest;

const _testHost = 'https://qa-batch-runner.example.com';

class _MemorySessionStore implements account.SessionStore {
  final Map<String, String> entries = <String, String>{};

  @override
  Future<String?> readCookie(String origin) async {
    return entries[account.normalizeHttpsOrigin(origin)];
  }

  @override
  Future<void> writeCookie(String origin, String cookieHeader) async {
    entries[account.normalizeHttpsOrigin(origin)] = account
        .sanitizeCookieHeader(cookieHeader);
  }

  @override
  Future<void> deleteCookie(String origin) async {
    entries.remove(account.normalizeHttpsOrigin(origin));
  }
}

http.Response _utf8Html(String body, {int statusCode = 200}) {
  return http.Response.bytes(
    utf8.encode(body),
    statusCode,
    headers: const {'content-type': 'text/html; charset=utf-8'},
  );
}

ComicSimple _comic({required int id, required int favouriteId}) =>
    ComicSimple(id: id, title: '作品-$id', cover: '', favouriteId: favouriteId);

void main() {
  group('runBoundedBatchMutations', () {
    test('returns empty list for empty input', () async {
      var calls = 0;
      final results = await runBoundedBatchMutations<int, int>(
        const <int>[],
        task: (item) async {
          calls++;
          return item;
        },
      );
      expect(results, isEmpty);
      expect(calls, equals(0));
    });

    test('runs single-item batch with 1 worker', () async {
      var peak = 0;
      var inFlight = 0;
      final results = await runBoundedBatchMutations<int, int>(
        const <int>[42],
        task: (item) async {
          inFlight++;
          if (inFlight > peak) peak = inFlight;
          await Future<void>.delayed(Duration.zero);
          inFlight--;
          return item * 2;
        },
      );
      expect(results, equals(<int?>[84]));
      expect(peak, equals(1));
    });

    test(
      '2-item batch dispatches only 1 worker at a time for session recheck safety',
      () async {
        final started = <int>[];
        final firstCompleter = Completer<void>();
        var inFlight = 0;
        var peak = 0;
        var allowContinue = true;

        final future = runBoundedBatchMutations<int, String>(
          const <int>[1, 2],
          concurrency: defaultBatchMutationConcurrency,
          shouldContinue: () => allowContinue,
          task: (item) async {
            inFlight++;
            if (inFlight > peak) peak = inFlight;
            started.add(item);
            if (item == 1) {
              await firstCompleter.future;
            }
            inFlight--;
            return 'ok-$item';
          },
        );

        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(started, equals(<int>[1]));
        expect(peak, equals(1));

        // Flip shouldContinue before releasing item 1 -> item 2 must never start.
        allowContinue = false;
        firstCompleter.complete();
        final results = await future;
        expect(started, equals(<int>[1]));
        expect(peak, equals(1));
        expect(results, equals(<String?>['ok-1', null]));
      },
    );

    test(
      'bounds worker count to (items.length - 1).clamp(1, concurrency) and never exceeds 4',
      () async {
        Future<int> measurePeak(int count) async {
          var inFlight = 0;
          var peak = 0;
          final completers = <Completer<void>>[];
          final future = runBoundedBatchMutations<int, int>(
            List<int>.generate(count, (i) => i),
            concurrency: defaultBatchMutationConcurrency,
            task: (item) async {
              inFlight++;
              if (inFlight > peak) peak = inFlight;
              final c = Completer<void>();
              completers.add(c);
              await c.future;
              inFlight--;
              return item;
            },
          );
          final expectedWave = count <= 1
              ? 1
              : (count - 1).clamp(1, defaultBatchMutationConcurrency);
          while (completers.length < expectedWave) {
            await Future<void>.delayed(Duration.zero);
          }
          await Future<void>.delayed(const Duration(milliseconds: 10));
          expect(inFlight, equals(expectedWave));
          while (completers.isNotEmpty) {
            final batch = List<Completer<void>>.of(completers);
            completers.clear();
            for (final c in batch) {
              c.complete();
            }
            await Future<void>.delayed(Duration.zero);
          }
          await future;
          return peak;
        }

        expect(await measurePeak(3), equals(2));
        expect(await measurePeak(4), equals(3));
        expect(await measurePeak(10), equals(4));
      },
    );

    test(
      'preserves input order even when tasks resolve out of order',
      () async {
        final completers = <int, Completer<void>>{
          for (var i = 0; i < 6; i++) i: Completer<void>(),
        };
        final started = <int>[];
        final future = runBoundedBatchMutations<int, String>(
          const <int>[0, 1, 2, 3, 4, 5],
          task: (item) async {
            started.add(item);
            await completers[item]!.future;
            return 'res-$item';
          },
        );

        while (started.length < 4) {
          await Future<void>.delayed(Duration.zero);
        }
        // Complete first wave in reverse order: 3, 2, 1, 0.
        for (final i in const <int>[3, 2, 1, 0]) {
          completers[i]!.complete();
          await Future<void>.delayed(Duration.zero);
        }
        while (started.length < 6) {
          await Future<void>.delayed(Duration.zero);
        }
        completers[5]!.complete();
        completers[4]!.complete();

        final results = await future;
        expect(
          results,
          equals(<String?>[
            'res-0',
            'res-1',
            'res-2',
            'res-3',
            'res-4',
            'res-5',
          ]),
        );
      },
    );

    test(
      '20-item batch at 50 ms simulated RTT achieves >= 3.5x speedup over sequential',
      () async {
        const itemCount = 20;
        const rtt = Duration(milliseconds: 50);
        const sequentialMs = itemCount * 50; // 1000 ms

        var inFlight = 0;
        var peak = 0;
        final sw = Stopwatch()..start();
        final results = await runBoundedBatchMutations<int, int>(
          List<int>.generate(itemCount, (i) => i),
          concurrency: defaultBatchMutationConcurrency,
          task: (item) async {
            inFlight++;
            if (inFlight > peak) peak = inFlight;
            await Future<void>.delayed(rtt);
            inFlight--;
            return item;
          },
        );
        sw.stop();

        expect(results, equals(List<int?>.generate(itemCount, (i) => i)));
        expect(peak, equals(defaultBatchMutationConcurrency));
        expect(peak, greaterThan(1));
        final speedup = sequentialMs / sw.elapsedMilliseconds;
        expect(
          speedup,
          greaterThanOrEqualTo(3.5),
          reason:
              'Expected >= 3.5x speedup over ${sequentialMs}ms sequential, '
              'got ${sw.elapsedMilliseconds}ms (${speedup.toStringAsFixed(2)}x)',
        );
      },
    );
  });

  group('_runDefaultDelete', () {
    setUp(() {
      host_config.host = _testHost;
    });

    tearDown(() {
      account.resetAccountServiceForTest();
    });

    test(
      'handles mixed valid/invalid favouriteIds and partial failures in input order with concurrency <= 4',
      () async {
        final store = _MemorySessionStore();
        await store.writeCookie(_testHost, 'MPIC_AUTH=tok_del_mix');

        final requestedFavIds = <int>[];
        var inFlight = 0;
        var peakInFlight = 0;
        final completers = <int, Completer<void>>{};

        account.configureAccountServiceForTest(
          account.AccountService(
            store: store,
            client: MockClient((request) async {
              final match = RegExp(
                r'^/users-fav_del-aid-(\d+)\.html$',
              ).firstMatch(request.url.path);
              if (match != null) {
                final favId = int.parse(match.group(1)!);
                requestedFavIds.add(favId);
                inFlight++;
                if (inFlight > peakInFlight) peakInFlight = inFlight;
                final c = completers.putIfAbsent(favId, Completer<void>.new);
                try {
                  await c.future;
                } finally {
                  inFlight--;
                }
                if (favId == 9002 || favId == 9005) {
                  return _utf8Html('server error $favId', statusCode: 500);
                }
                return _utf8Html('{"ret": true}');
              }
              return _utf8Html('not found', statusCode: 404);
            }),
          ),
        );

        final items = <ComicSimple>[
          _comic(id: 1, favouriteId: 9001), // valid -> removed
          _comic(id: 2, favouriteId: 9002), // valid -> network error
          _comic(id: 3, favouriteId: 0), // invalid -> failed (no HTTP call)
          _comic(id: 4, favouriteId: 9004), // valid -> removed
          _comic(
            id: 5,
            favouriteId: 9005,
          ), // valid -> network error (lastError)
          _comic(
            id: 6,
            favouriteId: -1,
          ), // invalid -> failed (must not clear lastError)
          _comic(id: 7, favouriteId: 9007), // valid -> removed
        ];

        final resultFuture = runDefaultDeleteForTest(
          items: items,
          isHistoryPager: false,
        );

        // Wait for wave 1 of valid requests to enter flight.
        while (completers.length < 4) {
          await Future<void>.delayed(Duration.zero);
        }
        expect(peakInFlight, equals(4));

        // Complete wave 1 in reverse order to verify input-ordered aggregation.
        for (final favId in completers.keys.toList().reversed) {
          completers[favId]!.complete();
          await Future<void>.delayed(Duration.zero);
        }
        while (completers.length < 5) {
          await Future<void>.delayed(Duration.zero);
        }
        for (final c in completers.values) {
          if (!c.isCompleted) c.complete();
        }

        final result = await resultFuture;
        expect(peakInFlight, inInclusiveRange(2, 4));
        expect(requestedFavIds, isNot(contains(0)));
        expect(requestedFavIds, isNot(contains(-1)));
        expect(requestedFavIds.length, equals(5));
        expect(
          result.removed.map((c) => c.id).toList(),
          equals(<int>[1, 4, 7]),
        );
        expect(
          result.failed.map((c) => c.id).toList(),
          equals(<int>[2, 3, 5, 6]),
        );
        expect(result.lastError, isNotNull);
      },
    );

    test(
      '20-item default delete at 50 ms simulated RTT achieves >= 3.5x speedup',
      () async {
        final store = _MemorySessionStore();
        await store.writeCookie(_testHost, 'MPIC_AUTH=tok_del_bench');

        const itemCount = 20;
        const rtt = Duration(milliseconds: 50);
        const sequentialMs = itemCount * 50; // 1000 ms
        var inFlight = 0;
        var peakInFlight = 0;

        account.configureAccountServiceForTest(
          account.AccountService(
            store: store,
            client: MockClient((request) async {
              if (request.url.path.startsWith('/users-fav_del-aid-')) {
                inFlight++;
                if (inFlight > peakInFlight) peakInFlight = inFlight;
                await Future<void>.delayed(rtt);
                inFlight--;
                return _utf8Html('{"ret": true}');
              }
              return _utf8Html('not found', statusCode: 404);
            }),
          ),
        );

        // Warm up AccountService/MockClient once before timing the 20-item batch.
        await runDefaultDeleteForTest(
          items: <ComicSimple>[_comic(id: 99, favouriteId: 7999)],
          isHistoryPager: false,
        );
        peakInFlight = 0;

        final items = List<ComicSimple>.generate(
          itemCount,
          (i) => _comic(id: 100 + i, favouriteId: 8000 + i),
        );

        final sw = Stopwatch()..start();
        final result = await runDefaultDeleteForTest(
          items: items,
          isHistoryPager: false,
        );
        sw.stop();

        expect(result.removed.length, equals(itemCount));
        expect(result.failed, isEmpty);
        expect(peakInFlight, equals(defaultBatchMutationConcurrency));
        final speedup = sequentialMs / sw.elapsedMilliseconds;
        expect(
          speedup,
          greaterThanOrEqualTo(3.5),
          reason:
              'Expected >= 3.5x speedup over ${sequentialMs}ms sequential, '
              'got ${sw.elapsedMilliseconds}ms (${speedup.toStringAsFixed(2)}x)',
        );
      },
    );
  });
}
