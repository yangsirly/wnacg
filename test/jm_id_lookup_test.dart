import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/jm_id_lookup.dart';

void main() {
  tearDown(resetJmIdLookupForTest);

  group('parseJmSearchHits', () {
    test('extracts unique album IDs and cleaned titles', () {
      const html = '''
        <div class="list-col">
          <a href="/album/412345/sample-slug" title="春の旅（中文翻訳） - 禁漫天堂">
            <img alt="fallback" />
          </a>
          <a href="/album/412345/dup" title="duplicate"></a>
          <a href="https://18comic.vip/album/987654/">
            <img alt="夏の記録" />
          </a>
          <a href="/search/photos?search_query=foo" title="ignore"></a>
        </div>
      ''';
      final hits = parseJmSearchHits(html);
      expect(hits, isNotNull);
      expect(hits, hasLength(2));
      expect(hits![0].id, 412345);
      expect(hits[0].title, '春の旅（中文翻訳）');
      expect(hits[1].id, 987654);
      expect(hits[1].title, '夏の記録');
    });

    test('returns null on Cloudflare challenge pages', () {
      const html = '<title>Just a moment...</title><div class="cf-turnstile"></div>';
      expect(parseJmSearchHits(html), isNull);
    });
  });

  group('matchHighConfidenceJmId', () {
    test('returns ID only for a single exact normalized match', () {
      expect(
        matchHighConfidenceJmId(
          title: '[汉化] 春の旅（中文翻訳）',
          hits: const [
            (id: 111111, title: '春の旅'),
            (id: 222222, title: '春の旅 外伝'),
          ],
        ),
        '111111',
      );
    });

    test('returns null when multiple exact matches or no exact match', () {
      expect(
        matchHighConfidenceJmId(
          title: '春の旅',
          hits: const [
            (id: 111111, title: '[汉化] 春の旅'),
            (id: 222222, title: '[修正版] 春の旅'),
          ],
        ),
        isNull,
      );
      expect(
        matchHighConfidenceJmId(
          title: '春の旅',
          hits: const [
            (id: 111111, title: '春の旅 第2巻'),
          ],
        ),
        isNull,
      );
    });
  });

  group('resolveJmIdForComicInBackground', () {
    test('caches positive hit and respects TTL across reloads', () async {
      final storage = <String, String>{};
      var now = DateTime.utc(2026, 12, 25, 10);
      var calls = 0;

      configureJmIdLookupForTest(
        loadProperty: (key) async => storage[key] ?? '',
        saveProperty: (key, value) async => storage[key] = value,
        clock: () => now,
        resolver: ({required title, author}) async {
          calls++;
          return '456789';
        },
      );

      final first = await resolveJmIdForComicInBackground(
        comicId: 1001,
        title: 'テスト作品',
      );
      expect(first, '456789');
      expect(calls, 1);
      expect(storage[jmIdCachePropertyKey], contains('456789'));

      // Reload from persisted store with fresh in-memory cache.
      configureJmIdLookupForTest(
        loadProperty: (key) async => storage[key] ?? '',
        saveProperty: (key, value) async => storage[key] = value,
        clock: () => now.add(const Duration(days: 5)),
        resolver: ({required title, author}) async {
          calls++;
          return '999999';
        },
      );

      final second = await loadCachedJmId(1001);
      expect(second, '456789');
      final third = await resolveJmIdForComicInBackground(
        comicId: 1001,
        title: 'テスト作品',
      );
      expect(third, '456789');
      expect(calls, 1);
    });

    test('applies short-term negative cache on miss or error', () async {
      final storage = <String, String>{};
      var now = DateTime.utc(2026, 12, 25, 10);
      var calls = 0;

      configureJmIdLookupForTest(
        loadProperty: (key) async => storage[key] ?? '',
        saveProperty: (key, value) async => storage[key] = value,
        clock: () => now,
        resolver: ({required title, author}) async {
          calls++;
          if (calls == 1) throw Exception('network down');
          return '555666';
        },
      );

      final first = await resolveJmIdForComicInBackground(
        comicId: 2002,
        title: '失敗テスト',
      );
      expect(first, isNull);
      expect(calls, 1);

      // Within negative TTL: no second request.
      final second = await resolveJmIdForComicInBackground(
        comicId: 2002,
        title: '失敗テスト',
      );
      expect(second, isNull);
      expect(calls, 1);

      // After negative TTL expires: retries and caches hit.
      now = now.add(jmIdNegativeCacheTtl + const Duration(minutes: 1));
      final third = await resolveJmIdForComicInBackground(
        comicId: 2002,
        title: '失敗テスト',
      );
      expect(third, '555666');
      expect(calls, 2);
    });

    test('deduplicates concurrent in-flight requests per comic', () async {
      final completer = Completer<String?>();
      var calls = 0;
      configureJmIdLookupForTest(
        loadProperty: (_) async => '',
        saveProperty: (_, _) async {},
        resolver: ({required title, author}) {
          calls++;
          return completer.future;
        },
      );

      final f1 = resolveJmIdForComicInBackground(comicId: 3003, title: '重複');
      final f2 = resolveJmIdForComicInBackground(comicId: 3003, title: '重複');
      completer.complete('777888');
      expect(await f1, '777888');
      expect(await f2, '777888');
      expect(calls, 1);
    });

    test('sends cookie-less HTTP search requests', () async {
      final seenHeaders = <Map<String, String>>[];
      configureJmIdLookupForTest(
        loadProperty: (_) async => '',
        saveProperty: (_, _) async {},
        client: MockClient((request) async {
          seenHeaders.add(Map<String, String>.from(request.headers));
          return http.Response(
            '<a href="/album/321654/" title="春の旅">春の旅</a>',
            200,
            headers: const {'content-type': 'text/html; charset=utf-8'},
          );
        }),
      );

      final resolved = await resolveJmIdForComicInBackground(
        comicId: 4004,
        title: '春の旅',
      );
      expect(resolved, '321654');
      expect(seenHeaders, isNotEmpty);
      for (final headers in seenHeaders) {
        expect(headers.keys.map((k) => k.toLowerCase()), isNot(contains('cookie')));
      }
    });
  });
}
