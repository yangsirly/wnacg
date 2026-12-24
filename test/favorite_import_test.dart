import 'dart:async';
import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/account.dart';
import 'package:wnacg/backend/favorite_import/batch_favorite.dart';
import 'package:wnacg/backend/favorite_import/credential_store.dart';
import 'package:wnacg/backend/favorite_import/eh_favorites.dart';
import 'package:wnacg/backend/favorite_import/import_checkpoint.dart';
import 'package:wnacg/backend/favorite_import/import_http.dart';
import 'package:wnacg/backend/favorite_import/import_runner.dart';
import 'package:wnacg/backend/favorite_import/pica_client.dart';
import 'package:wnacg/backend/favorite_import/pica_sign.dart';
import 'package:wnacg/backend/favorite_import/title_match.dart';
import 'package:wnacg/backend/site.dart';

class _MemorySecureStorage extends FlutterSecureStorage {
  _MemorySecureStorage() : super();

  final Map<String, String> data = <String, String>{};

  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (value == null) {
      data.remove(key);
    } else {
      data[key] = value;
    }
  }

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    return data[key];
  }

  @override
  Future<void> delete({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    data.remove(key);
  }
}

class _TrackingClient extends http.BaseClient {
  _TrackingClient(this._handler);

  final Future<http.Response> Function(http.BaseRequest request) _handler;
  bool closed = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final response = await _handler(request);
    return http.StreamedResponse(
      Stream<List<int>>.value(utf8.encode(response.body)),
      response.statusCode,
      headers: response.headers,
      request: request,
    );
  }

  @override
  void close() {
    closed = true;
    super.close();
  }
}

void main() {
  group('PicACG signature', () {
    test('signs path, time, nonce, method and api key', () {
      final signature = signPicaRequest(
        path: 'auth/sign-in',
        method: 'POST',
        time: '1700000000',
        nonce: 'abcdef',
      );
      expect(
        signature,
        '7b844bfcdb774e0f14dd0c3357f5caf5fdd4e2a1fea04651d3ac81e5c36951c3',
      );
    });

    test('drops the base URL and leading slash but keeps the query', () {
      expect(
        picaSignPath(
          'https://picaapi.picacomic.com/users/favourite?s=dd&page=2',
        ),
        'users/favourite?s=dd&page=2',
      );
      expect(
        picaSignPath('/users/favourite?s=dd&page=2'),
        'users/favourite?s=dd&page=2',
      );
    });

    test('puts the token in authorization and not in the signature', () {
      const path = 'users/favourite?s=dd&page=1';
      final without = picaHeaders(
        path: path,
        method: 'GET',
        time: '1700000000',
        nonce: 'abcdef',
      );
      final withToken = picaHeaders(
        path: path,
        method: 'GET',
        time: '1700000000',
        nonce: 'abcdef',
        token: 'session-token',
      );
      expect(withToken['signature'], without['signature']);
      expect(withToken['authorization'], 'session-token');
      expect(without.containsKey('authorization'), isFalse);
      expect(withToken['app-version'], picaAppVersion);
      expect(newPicaNonce().length, 32);
    });
  });

  group('E-Hentai favorites parser', () {
    test('reads gallery id, token and glink, and dedupes', () {
      const html = '''
<html><body>
<div class="gl1t">
  <a href="https://e-hentai.org/g/12345/abcdef0123/">
    <div class="glink">春の旅</div>
  </a>
</div>
<a href="/g/12345/abcdef0123/"><div class="glink">重复</div></a>
<div class="glname">
  <a href="/g/99/0123456789/">thumb</a>
  <div class="glink">另一本</div>
</div>
<a href="favorites.php?favcat=0">Favorites 3</a>
<a href="favorites.php?page=2">2</a>
</body></html>
''';
      final page = parseEhFavoritesHtml(html);
      expect(page.rateLimited, isFalse);
      expect(page.galleries.map((g) => g.externalId), [
        '12345/abcdef0123',
        '99/0123456789',
      ]);
      expect(page.galleries.map((g) => g.title), ['春の旅', '另一本']);
      expect(page.page, 0);
      expect(page.pages, 3);
      expect(page.categories.single.id, 0);
      expect(page.categories.single.name, 'Favorites 3');
    });

    test('stops on the rate-limit notice without inventing galleries', () {
      final page = parseEhFavoritesHtml(
        '<html><body>You are opening pages too fast.</body></html>',
        requestedPage: 1,
      );
      expect(page.rateLimited, isTrue);
      expect(page.banned, isFalse);
      expect(page.galleries, isEmpty);
      expect(page.page, 1);
    });

    test('flags temporary IP ban notice without returning an empty success', () {
      final page = parseEhFavoritesHtml(
        '<html><body>Your IP address has been temporarily banned.</body></html>',
        requestedPage: 0,
      );
      expect(page.banned, isTrue);
      expect(page.galleries, isEmpty);
      expect(page.page, 0);
    });

    test('keeps only a complete forum session cookie including igneous', () {
      expect(
        selectEhSessionCookie(
          'ipb_member_id=7; other=no; ipb_pass_hash=abc; igneous=ig123; sk=xyz',
        ),
        'ipb_member_id=7; ipb_pass_hash=abc; igneous=ig123; sk=xyz',
      );
      expect(
        selectEhSessionCookie(
          'IPB_MEMBER_ID=7; ipb_pass_hash=abc; IGNEOUS=ig9',
        ),
        'ipb_member_id=7; ipb_pass_hash=abc; igneous=ig9',
      );
      expect(selectEhSessionCookie('ipb_member_id=7; sk=xyz'), isEmpty);
    });
  });

  group('title and author match', () {
    String fold(String text) => text.replaceAll('測', '测').replaceAll('試', '试');

    test('cleans author parentheses, event tokens and folded text', () {
      expect(
        favoriteSearchQuery(
          '[汉化] (Sample Circle) 作品 第3巻',
          author: 'Sample Circle',
        ),
        '作品 第3巻',
      );
      expect(favoriteSearchQuery('作品 (C99) 同人志'), '作品');
      expect(favoriteSearchQuery('測試作品', fold: fold), '测试作品');
    });

    test('grades unique exact, several exacts, a short list and a miss', () {
      TitleMatch match(List<({int id, String title})> hits) {
        return rankSearchHits(externalTitle: '春の旅', hits: hits);
      }

      final unique = match(<({int id, String title})>[
        (id: 10, title: '春の旅'),
        (id: 11, title: '别的书'),
      ]);
      expect(unique.confidence, MatchConfidence.high);
      expect(unique.hits.first.exact, isTrue);

      final tied = match(<({int id, String title})>[
        (id: 10, title: '春の旅'),
        (id: 12, title: '春の旅'),
      ]);
      expect(tied.confidence, MatchConfidence.review);

      final review = match(<({int id, String title})>[
        (id: 1, title: '甲'),
        (id: 2, title: '乙'),
      ]);
      expect(review.confidence, MatchConfidence.review);

      final crowded = match(<({int id, String title})>[
        for (var i = 1; i <= 6; i++) (id: i, title: '其他$i'),
      ]);
      expect(crowded.confidence, MatchConfidence.miss);
      expect(
        match(const <({int id, String title})>[]).confidence,
        MatchConfidence.miss,
      );
    });

    test('stores an author retry and does not search it automatically', () {
      final searches = <String>[];
      final match = rankSearchHits(
        externalTitle: '[汉化] (Sample Circle) 很长的作品名',
        author: 'Sample Circle',
        hits: const <({int id, String title})>[(id: 8, title: '很长的作品名')],
      );
      expect(match.confidence, MatchConfidence.high);
      expect(match.query, '很长的作品名');
      expect(match.authorRetry, isNotNull);
      expect(match.authorRetry!.contains('Sample'), isTrue);
      expect(searches, isEmpty);
    });
  });

  group('list import dedup and checkpoint', () {
    ImportItem item(String externalId, ImportItemPhase phase, int? wnacgId) {
      return ImportItem(
        externalId: externalId,
        title: '作品 $externalId',
        phase: phase,
        wnacgId: wnacgId,
        candidates: wnacgId == null
            ? const <ImportCandidate>[]
            : <ImportCandidate>[ImportCandidate(id: wnacgId, title: '作品')],
      );
    }

    test('skips ids already in the list and repeated in the same batch', () {
      final plan = planListSave(
        <ImportItem>[
          item('a', ImportItemPhase.high, 10),
          item('b', ImportItemPhase.high, 10),
          item('c', ImportItemPhase.high, 11),
          item('d', ImportItemPhase.review, 12),
          item('e', ImportItemPhase.review, null),
        ],
        <int>{11},
      );
      expect(plan.toSave.map((e) => e.externalId), ['a', 'd']);
      expect(plan.items.map((e) => e.phase), [
        ImportItemPhase.high,
        ImportItemPhase.skipped,
        ImportItemPhase.skipped,
        ImportItemPhase.review,
        ImportItemPhase.review,
      ]);
      final saved = markSaved(plan.items, <int>{10, 12});
      expect(saved[0].phase, ImportItemPhase.saved);
      expect(saved[3].phase, ImportItemPhase.saved);
      expect(saved[1].phase, ImportItemPhase.skipped);
    });

    test(
      'applyTitleMatch defaults review item to first candidate and allows switch/clear',
      () {
        final base = const ImportItem(externalId: 'r1', title: '测试标题');
        final matched = applyTitleMatch(
          base,
          const TitleMatch(
            confidence: MatchConfidence.review,
            query: '测试标题',
            hits: <MatchHit>[
              MatchHit(id: 101, title: '候选A', exact: false),
              MatchHit(id: 202, title: '候选B', exact: false),
            ],
          ),
        );
        expect(matched.phase, ImportItemPhase.review);
        expect(matched.wnacgId, 101);

        final switched = chooseCandidate(matched, 202);
        expect(switched.wnacgId, 202);

        final cleared = clearCandidateChoice(switched);
        expect(cleared.phase, ImportItemPhase.review);
        expect(cleared.wnacgId, isNull);
        expect(cleared.choiceCleared, isTrue);

        final emptyReview = applyTitleMatch(
          base,
          const TitleMatch(
            confidence: MatchConfidence.review,
            query: '测试标题',
            hits: <MatchHit>[],
          ),
        );
        expect(emptyReview.phase, ImportItemPhase.review);
        expect(emptyReview.wnacgId, isNull);
      },
    );

    test(
      'applyDefaultReviewSelections upgrades legacy checkpoints while preserving manual clears',
      () {
        final legacyJson = jsonEncode(<String, Object?>{
          'source': 'pica',
          'listName': '旧进度',
          'pullComplete': true,
          'items': <Map<String, Object?>>[
            <String, Object?>{
              'externalId': 'legacy',
              'title': '旧待确认',
              'phase': 'review',
              'candidates': <Map<String, Object?>>[
                <String, Object?>{'id': 11, 'title': '候选1'},
                <String, Object?>{'id': 12, 'title': '候选2'},
              ],
            },
            <String, Object?>{
              'externalId': 'cleared',
              'title': '手动取消过',
              'phase': 'review',
              'choiceCleared': true,
              'candidates': <Map<String, Object?>>[
                <String, Object?>{'id': 21, 'title': '候选A'},
                <String, Object?>{'id': 22, 'title': '候选B'},
              ],
            },
            <String, Object?>{
              'externalId': 'chosen_second',
              'title': '已选第二项',
              'phase': 'review',
              'wnacgId': 32,
              'candidates': <Map<String, Object?>>[
                <String, Object?>{'id': 31, 'title': '候选X'},
                <String, Object?>{'id': 32, 'title': '候选Y'},
              ],
            },
          ],
        });

        final decoded = ImportCheckpoint.decode(legacyJson)!;
        expect(decoded.items[0].wnacgId, isNull);
        expect(decoded.items[0].choiceCleared, isFalse);
        expect(decoded.items[1].wnacgId, isNull);
        expect(decoded.items[1].choiceCleared, isTrue);

        final upgraded = applyDefaultReviewSelections(decoded);
        expect(identical(upgraded, decoded), isFalse);
        expect(upgraded.items[0].wnacgId, 11);
        expect(upgraded.items[0].choiceCleared, isFalse);
        expect(upgraded.items[1].wnacgId, isNull);
        expect(upgraded.items[1].choiceCleared, isTrue);
        expect(upgraded.items[2].wnacgId, 32);

        // Calling again is a no-op returning the same instance.
        expect(identical(applyDefaultReviewSelections(upgraded), upgraded), isTrue);

        // Bulk select first overrides manual clears and non-first choices.
        final allFirst = selectFirstForAllReview(upgraded);
        expect(allFirst.items.map((e) => e.wnacgId).toList(), [11, 21, 31]);
        expect(allFirst.items.every((e) => !e.choiceCleared), isTrue);

        // Bulk clear unselects all review items and persists choiceCleared.
        final allCleared = clearAllReviewSelections(allFirst);
        expect(allCleared.items.every((e) => e.wnacgId == null), isTrue);
        expect(allCleared.items.every((e) => e.choiceCleared), isTrue);
        final roundTripped = ImportCheckpoint.decode(allCleared.encode())!;
        expect(
          applyDefaultReviewSelections(roundTripped)
              .items
              .every((e) => e.wnacgId == null),
          isTrue,
        );
      },
    );

    test('round-trips page 0 and dedupes a pulled page', () {
      final fresh = ImportCheckpoint.decode(
        '{"source":"eh","listName":"外部收藏","items":[]}',
      );
      expect(fresh, isNotNull);
      expect(fresh!.nextPage, 0);
      expect(
        ImportCheckpoint.decode(
          '{"source":"pica","listName":"外部收藏","items":[]}',
        )!.nextPage,
        1,
      );

      final first = mergePulledPage(
        checkpoint: fresh,
        pageItems: const <({String externalId, String title, String? author})>[
          (externalId: '1/aaaaaaaaaa', title: '春の旅', author: null),
          (externalId: '1/aaaaaaaaaa', title: '重复', author: null),
        ],
        page: 0,
        lastPage: false,
      );
      expect(first.items.single.externalId, '1/aaaaaaaaaa');
      expect(first.nextPage, 1);
      expect(first.pullComplete, isFalse);

      final encoded = ImportCheckpoint.decode(first.encode());
      expect(encoded!.nextPage, 1);
      expect(encoded.items.single.phase, ImportItemPhase.pending);

      final done = mergePulledPage(
        checkpoint: first,
        pageItems: const <({String externalId, String title, String? author})>[
          (externalId: '2/bbbbbbbbbb', title: '第二本', author: '作者'),
        ],
        page: 1,
        lastPage: true,
      );
      expect(done.pullComplete, isTrue);
      expect(done.nextPage, 1);
      expect(done.items.length, 2);

      final jsonText = done.encode();
      expect(jsonText, isNot(contains('token')));
      expect(jsonText, isNot(contains('cookie')));
      expect(jsonText, isNot(contains('password')));
      expect(jsonText, isNot(contains('email')));
    });

    test(
      'moves pending items through match results and pauses in place',
      () async {
        final checkpoint = ImportCheckpoint(
          source: 'eh',
          listName: '外部收藏',
          nextPage: 0,
          items: const <ImportItem>[
            ImportItem(externalId: '1', title: '春の旅'),
            ImportItem(externalId: '2', title: '下一本'),
          ],
        );
        final waits = <Duration>[];
        final challenged = await matchPending(
          checkpoint: checkpoint,
          search: (query) async {
            throw const SiteChallengeException('cloudflare');
          },
          wait: (delay) async => waits.add(delay),
        );
        expect(challenged.paused, isTrue);
        expect(challenged.checkpoint.items[0].phase, ImportItemPhase.pending);
        expect(challenged.checkpoint.items[1].phase, ImportItemPhase.pending);
        expect(challenged.checkpoint.pauseReason, contains('暂停'));

        final matched = await matchPending(
          checkpoint: checkpoint,
          search: (query) async => <({int id, String title})>[
            (id: 10, title: query),
          ],
          wait: (delay) async => waits.add(delay),
          gap: const Duration(milliseconds: 1200),
        );
        expect(matched.paused, isFalse);
        expect(matched.checkpoint.items[0].phase, ImportItemPhase.high);
        expect(matched.checkpoint.items[0].wnacgId, 10);
        expect(matched.checkpoint.items[1].phase, ImportItemPhase.high);
        expect(waits, [favoriteImportGap]);

        final retried = retryWithQuery(matched.checkpoint.items[1], '手改词');
        expect(retried.phase, ImportItemPhase.pending);
        expect(retried.queryOverride, '手改词');
        expect(retried.wnacgId, isNull);
      },
    );
  });

  group('batch favorite dedup', () {
    test('skips known ids and treats 已收藏 as already present', () async {
      final calls = <int>[];
      final result = await runBatchFavorite(
        comicIds: const <int>[1, 2, 3],
        existingIds: <int>{1},
        favorite: (id) async {
          calls.add(id);
          if (id == 2) {
            throw const AccountException(
              AccountErrorKind.invalidResponse,
              'GET 收藏响应提示已收藏或重复操作，已中止补发写入',
            );
          }
        },
        wait: (_) async {},
      );
      expect(calls, [2, 3]);
      expect(result.paused, isFalse);
      expect(result.nextIndex, 3);
      expect(result.skippedExisting, 1);
      expect(result.alreadyExists, 1);
      expect(result.added, 1);
      expect(
        isAlreadyFavoritedSignal(
          const AccountException(AccountErrorKind.invalidResponse, '请勿重复'),
        ),
        isTrue,
      );
    });

    test('pauses on Cloudflare without writing the later ids', () async {
      final calls = <int>[];
      final result = await runBatchFavorite(
        comicIds: const <int>[4, 5],
        existingIds: <int>{},
        favorite: (id) async {
          calls.add(id);
          if (id == 4) {
            throw AccountException(
              AccountErrorKind.invalidResponse,
              'cloudflare challenge',
              stage: AccountFailureStage.challengeOrBlocked,
            );
          }
        },
        wait: (_) async {},
      );
      expect(calls, [4]);
      expect(result.paused, isTrue);
      expect(result.nextIndex, 0);
      expect(result.steps.single.kind, BatchWriteKind.paused);
    });

    test(
      'waits for the larger of the gap and Retry-After, then continues',
      () async {
        final waits = <Duration>[];
        var attempts = 0;
        final result = await runBatchFavorite(
          comicIds: const <int>[7, 8],
          existingIds: <int>{},
          favorite: (id) async {
            attempts++;
            if (id == 7 && attempts == 1) {
              throw const SiteHttpException(
                'slow',
                statusCode: 429,
                retryAfter: Duration(seconds: 3),
              );
            }
          },
          wait: (delay) async => waits.add(delay),
        );
        expect(result.added, 2);
        expect(result.failed, 0);
        expect(waits, <Duration>[
          const Duration(seconds: 3),
          favoriteImportGap,
        ]);
        expect(
          paceDelay(retryAfter: const Duration(milliseconds: 200)),
          favoriteImportGap,
        );
      },
    );

    test(
      'stops immediately when cancelled during gap or Retry-After wait',
      () async {
        final calls = <int>[];
        var cancelled = false;
        final afterGap = await runBatchFavorite(
          comicIds: const <int>[1, 2, 3],
          existingIds: <int>{},
          cancelled: () => cancelled,
          favorite: (id) async => calls.add(id),
          wait: (_) async {
            cancelled = true;
          },
        );
        expect(calls, [1]);
        expect(afterGap.paused, isTrue);
        expect(afterGap.nextIndex, 1);
        expect(afterGap.failed, 0);
        expect(afterGap.added, 1);

        calls.clear();
        cancelled = false;
        final afterRetry = await runBatchFavorite(
          comicIds: const <int>[10, 11],
          existingIds: <int>{},
          cancelled: () => cancelled,
          favorite: (id) async {
            calls.add(id);
            throw const SiteHttpException(
              'rate limit',
              statusCode: 429,
              retryAfter: Duration(seconds: 2),
            );
          },
          wait: (_) async {
            cancelled = true;
          },
        );
        expect(calls, [10]);
        expect(afterRetry.paused, isTrue);
        expect(afterRetry.nextIndex, 0);
        expect(afterRetry.failed, 0);
        expect(afterRetry.steps, isEmpty);
      },
    );

    test(
      'collectFavoriteIds checks cancellation and truncation at maxPages',
      () async {
        var pagesRead = 0;
        var cancelled = false;
        await expectLater(
          () => collectFavoriteIds((page) async {
            pagesRead++;
            cancelled = true;
            return (ids: <int>[page], maxPage: 3);
          }, cancelled: () => cancelled),
          throwsA(isA<FavoriteIdsIncompleteException>()),
        );
        expect(pagesRead, 1);

        await expectLater(
          () => collectFavoriteIds(
            (page) async => (ids: <int>[page], maxPage: 5),
            maxPages: 2,
          ),
          throwsA(isA<FavoriteIdsIncompleteException>()),
        );

        final exact = await collectFavoriteIds(
          (page) async => (ids: <int>[page], maxPage: 2),
          maxPages: 2,
        );
        expect(exact, {1, 2});
      },
    );
  });

  group('matchPending cancellation and folded retry', () {
    test(
      'retries the folded query once when the folded query hits Retry-After',
      () async {
        final queries = <String>[];
        var foldedAttempts = 0;
        var foldCalls = 0;
        String stepFold(String text) {
          foldCalls++;
          if (foldCalls <= 1) {
            return text;
          }
          return text.replaceAll('測', '测').replaceAll('試', '试');
        }

        final checkpoint = ImportCheckpoint(
          source: 'eh',
          listName: '外部收藏',
          items: const <ImportItem>[ImportItem(externalId: '1', title: '測試')],
        );
        final run = await matchPending(
          checkpoint: checkpoint,
          fold: stepFold,
          wait: (_) async {},
          search: (query) async {
            queries.add(query);
            if (query == '測試') {
              return const <({int id, String title})>[];
            }
            foldedAttempts++;
            if (foldedAttempts == 1) {
              throw const SiteHttpException(
                '429',
                statusCode: 429,
                retryAfter: Duration(seconds: 2),
              );
            }
            return const <({int id, String title})>[(id: 42, title: '测试')];
          },
        );
        expect(queries, ['測試', '测试', '测试']);
        expect(run.paused, isFalse);
        expect(run.checkpoint.items.single.phase, ImportItemPhase.high);
        expect(run.checkpoint.items.single.wnacgId, 42);
      },
    );

    test(
      'pauses before folded query and after Retry-After when cancelled',
      () async {
        final queries = <String>[];
        var cancelled = false;
        var foldCalls = 0;
        String stepFold(String text) {
          foldCalls++;
          if (foldCalls <= 1) {
            return text;
          }
          return text.replaceAll('測', '测').replaceAll('試', '试');
        }

        final checkpoint = ImportCheckpoint(
          source: 'pica',
          listName: '外部收藏',
          items: const <ImportItem>[ImportItem(externalId: '1', title: '測試')],
        );
        final run = await matchPending(
          checkpoint: checkpoint,
          fold: stepFold,
          cancelled: () => cancelled,
          search: (query) async {
            queries.add(query);
            return const <({int id, String title})>[];
          },
          wait: (_) async {
            cancelled = true;
          },
        );
        expect(queries, ['測試']);
        expect(run.paused, isTrue);
        expect(run.checkpoint.items.single.phase, ImportItemPhase.pending);

        queries.clear();
        cancelled = false;
        foldCalls = 0;
        final afterRetry = await matchPending(
          checkpoint: checkpoint,
          fold: stepFold,
          cancelled: () => cancelled,
          search: (query) async {
            queries.add(query);
            throw const SiteHttpException(
              '429',
              statusCode: 429,
              retryAfter: Duration(seconds: 1),
            );
          },
          wait: (_) async {
            cancelled = true;
          },
        );
        expect(queries, ['測試']);
        expect(afterRetry.paused, isTrue);
        expect(
          afterRetry.checkpoint.items.single.phase,
          ImportItemPhase.pending,
        );
      },
    );
  });

  group('import_http, clients and credential store', () {
    test('parses case-insensitive Retry-After seconds', () {
      expect(
        parseImportRetryAfter({'ReTrY-AfTeR': ' 5 '}),
        const Duration(seconds: 5),
      );
      expect(parseImportRetryAfter({'Retry-After': '-1'}), isNull);
      expect(
        parseImportRetryAfter({'Retry-After': 'Wed, 21 Oct 2026'}),
        isNull,
      );
    });

    test(
      'preserves injected client ownership and times out slow responses',
      () async {
        final injected = _TrackingClient((request) async {
          await Future<void>.delayed(const Duration(milliseconds: 120));
          return http.Response('{}', 200);
        });
        final pica = PicaClient(
          client: injected,
          timeout: const Duration(milliseconds: 20),
        );
        await expectLater(
          () => pica.favorites(token: 'tok', page: 1),
          throwsA(
            isA<PicaException>().having(
              (e) => e.message,
              'message',
              contains('超时'),
            ),
          ),
        );
        expect(injected.closed, isFalse);

        final eh = EhFavoritesClient(
          client: injected,
          timeout: const Duration(milliseconds: 20),
        );
        await expectLater(
          () => eh.fetch(cookie: 'ipb_member_id=1; ipb_pass_hash=x'),
          throwsA(
            isA<EhFavoritesException>().having(
              (e) => e.message,
              'message',
              contains('超时'),
            ),
          ),
        );
        expect(injected.closed, isFalse);
        injected.close();
      },
    );

    test(
      'distinguishes login form, challenge, unknown HTML, empty state and 403',
      () async {
        final loginPage = parseEhFavoritesHtml(
          '<form action="login.php"><input type="password" name="PassWord"></form>',
        );
        expect(loginPage.authExpired, isTrue);

        final challengePage = parseEhFavoritesHtml(
          '<html><body>Just a moment... cf-challenge</body></html>',
        );
        expect(challengePage.challenge, isTrue);

        final unknown = parseEhFavoritesHtml(
          '<html><body>Unexpected maintenance text</body></html>',
        );
        expect(unknown.recognized, isFalse);
        expect(unknown.authExpired, isFalse);

        final empty = parseEhFavoritesHtml(
          '<html><body><div class="itg">No hits found</div></body></html>',
        );
        expect(empty.recognized, isTrue);
        expect(empty.galleries, isEmpty);

        final client403 = MockClient(
          (_) async => http.Response('forbidden', 403),
        );
        final eh = EhFavoritesClient(client: client403);
        await expectLater(
          () => eh.fetch(cookie: 'ipb_member_id=1; ipb_pass_hash=x'),
          throwsA(
            isA<EhFavoritesException>()
                .having((e) => e.statusCode, 'statusCode', 403)
                .having((e) => e.authExpired, 'authExpired', isFalse),
          ),
        );
      },
    );

    test(
      'credential store supports EhCredentials, igneous, legacy JSON and corrupt JSON',
      () async {
        final storage = _MemorySecureStorage();
        final store = ExternalCredentialStore(storage: storage);

        await store.writePicaToken('  pica-tok  ');
        await store.writeEhCookie('ipb_member_id=1; ipb_pass_hash=abc');
        expect(
          storage.data[ExternalCredentialStore.picaKey],
          '{"token":"pica-tok"}',
        );
        expect(
          storage.data[ExternalCredentialStore.ehKey],
          '{"ipb_member_id":"1","ipb_pass_hash":"abc"}',
        );
        expect(await store.readPicaToken(), 'pica-tok');
        expect(
          await store.readEhCookie(),
          'ipb_member_id=1; ipb_pass_hash=abc',
        );

        // Backward compatible with legacy {"cookie": "..."} format without igneous.
        storage.data[ExternalCredentialStore.ehKey] =
            '{"cookie":"ipb_member_id=42; ipb_pass_hash=legacyhash"}';
        final legacy = await store.readEhCredentials();
        expect(legacy, isNotNull);
        expect(legacy!.ipbMemberId, '42');
        expect(legacy.ipbPassHash, 'legacyhash');
        expect(legacy.igneous, isNull);
        expect(
          await store.readEhCookie(),
          'ipb_member_id=42; ipb_pass_hash=legacyhash',
        );

        // Empty igneous is treated as unset.
        await store.writeEhCredentials(
          const EhCredentials(
            ipbMemberId: '7',
            ipbPassHash: 'hash7',
            igneous: '   ',
          ),
        );
        expect(
          await store.readEhCookie(),
          'ipb_member_id=7; ipb_pass_hash=hash7',
        );
        expect((await store.readEhCredentials())!.igneous, isNull);

        // Non-empty igneous is stored and included in the Cookie header.
        await store.writeEhCredentials(
          const EhCredentials(
            ipbMemberId: '7',
            ipbPassHash: 'hash7',
            igneous: 'ig777',
          ),
        );
        expect(
          await store.readEhCookie(),
          'ipb_member_id=7; ipb_pass_hash=hash7; igneous=ig777',
        );
        expect((await store.readEhCredentials())!.igneous, 'ig777');

        // Corrupt JSON safely returns null.
        storage.data[ExternalCredentialStore.picaKey] = '{not-json';
        expect(await store.readPicaToken(), isNull);
        storage.data[ExternalCredentialStore.ehKey] = '{not-json';
        expect(await store.readEhCredentials(), isNull);

        // Clearing removes both required fields and igneous.
        await store.writeEhCredentials(
          const EhCredentials(
            ipbMemberId: '7',
            ipbPassHash: 'hash7',
            igneous: 'ig777',
          ),
        );
        await store.clearEhCredentials();
        expect(
          storage.data.containsKey(ExternalCredentialStore.ehKey),
          isFalse,
        );
        expect(await store.readEhCookie(), isNull);

        await store.writeEhCookie('   ');
        expect(
          storage.data.containsKey(ExternalCredentialStore.ehKey),
          isFalse,
        );
      },
    );

    test(
      'parses multi-line key:value and semicolon key=value cookie formats',
      () {
        const multiline = '''
        IPB_MEMBER_ID： "12345"
        ipb_pass_hash: 'abcdef123456'
        igneous : “ig_val”
        unrelated_field: ignore_me
      ''';
        final fromLines = EhCredentials.tryParse(multiline);
        expect(fromLines, isNotNull);
        expect(fromLines!.ipbMemberId, '12345');
        expect(fromLines.ipbPassHash, 'abcdef123456');
        expect(fromLines.igneous, 'ig_val');
        expect(
          fromLines.toCookieHeader(),
          'ipb_member_id=12345; ipb_pass_hash=abcdef123456; igneous=ig_val',
        );

        const semicolon =
            'foo=bar; ipb_member_id=98765; IPB_PASS_HASH=xyz789; igneous=ig99; other=1';
        final fromSemi = EhCredentials.tryParse(semicolon);
        expect(fromSemi, isNotNull);
        expect(fromSemi!.ipbMemberId, '98765');
        expect(fromSemi.ipbPassHash, 'xyz789');
        expect(fromSemi.igneous, 'ig99');

        // Missing required field returns null.
        expect(
          EhCredentials.tryParse('ipb_member_id: 12345\nigneous: abc'),
          isNull,
        );
        expect(
          EhCredentials.tryParse('ipb_pass_hash=abc; igneous=xyz'),
          isNull,
        );
        expect(
          EhCredentials.tryFromFields(ipbMemberId: '', ipbPassHash: 'x'),
          isNull,
        );
        expect(
          EhCredentials.tryFromFields(ipbMemberId: '1', ipbPassHash: ' '),
          isNull,
        );
      },
    );
  });

  group('bilingual title split and fallback search', () {
    String fold(String text) => text.replaceAll('測', '测').replaceAll('試', '试');

    test(
      'splits half-width and full-width bars and prioritizes CJK segments',
      () {
        expect(
          favoriteSearchQueries('[作者] Romaji Title | 測試標題 [汉化]', fold: fold),
          ['测试標題', 'Romaji Title'],
        );
        expect(
          favoriteSearchQueries('[作者] 中文标题｜Romaji Title [汉化]', fold: fold),
          ['中文标题', 'Romaji Title'],
        );
        expect(favoriteSearchQueries('Single Title [汉化]', fold: fold), [
          'Single Title',
        ]);
        expect(
          favoriteSearchQueries(
            'A | English One | 中文标题 | 中文标题 |  ',
            fold: fold,
          ),
          ['中文标题', 'English One'],
        );
        expect(favoriteSearchQueries('Part One | Part Two', fold: fold), [
          'Part One',
          'Part Two',
        ]);
      },
    );

    test(
      'ranks bilingual E-Hentai title as high confidence against monolingual WNACG title',
      () {
        final match = rankSearchHits(
          externalTitle: '[Author] Haru no Tabi | 測試之春 [汉化]',
          hits: const <({int id, String title})>[
            (id: 101, title: '[汉化] 测试之春'),
            (id: 102, title: '无关作品'),
          ],
          fold: fold,
        );
        expect(match.confidence, MatchConfidence.high);
        expect(match.query, '测试之春');
        expect(match.hits.first.exact, isTrue);
        expect(match.hits.last.exact, isFalse);
      },
    );

    test(
      'matchPending stops on first hit and falls back serially on empty hits',
      () async {
        final searches = <String>[];
        final waits = <Duration>[];
        final checkpoint = ImportCheckpoint(
          source: 'eh',
          listName: '外部收藏',
          nextPage: 0,
          items: const <ImportItem>[
            ImportItem(
              externalId: '1/aaaaaaaaaa',
              title: '[Author] Romaji Name | 中文作品 [汉化]',
            ),
          ],
        );

        // First query (CJK) hits -> no fallback request issued.
        final firstHit = await matchPending(
          checkpoint: checkpoint,
          search: (query) async {
            searches.add(query);
            return <({int id, String title})>[(id: 55, title: '中文作品')];
          },
          wait: (delay) async => waits.add(delay),
          fold: fold,
        );
        expect(firstHit.paused, isFalse);
        expect(searches, ['中文作品']);
        expect(waits, isEmpty);
        expect(firstHit.checkpoint.items.single.phase, ImportItemPhase.high);
        expect(firstHit.checkpoint.items.single.wnacgId, 55);

        // First query misses -> falls back to second segment after gap.
        searches.clear();
        final fallbackHit = await matchPending(
          checkpoint: checkpoint,
          search: (query) async {
            searches.add(query);
            if (query == '中文作品') {
              return const <({int id, String title})>[];
            }
            return <({int id, String title})>[(id: 66, title: 'Romaji Name')];
          },
          wait: (delay) async => waits.add(delay),
          fold: fold,
        );
        expect(fallbackHit.paused, isFalse);
        expect(searches, ['中文作品', 'Romaji Name']);
        expect(waits, [favoriteImportGap]);
        expect(fallbackHit.checkpoint.items.single.phase, ImportItemPhase.high);
        expect(fallbackHit.checkpoint.items.single.wnacgId, 66);
      },
    );

    test(
      'matchPending pauses before bilingual fallback search when cancelled',
      () async {
        final searches = <String>[];
        var cancel = false;
        final checkpoint = ImportCheckpoint(
          source: 'eh',
          listName: '外部收藏',
          nextPage: 0,
          items: const <ImportItem>[
            ImportItem(
              externalId: '2/bbbbbbbbbb',
              title: '[Author] Romaji Name | 中文作品 [汉化]',
            ),
          ],
        );

        final result = await matchPending(
          checkpoint: checkpoint,
          search: (query) async {
            searches.add(query);
            return const <({int id, String title})>[];
          },
          wait: (_) async {
            cancel = true;
          },
          cancelled: () => cancel,
          fold: fold,
        );
        expect(result.paused, isTrue);
        expect(searches, ['中文作品']);
        expect(result.checkpoint.items.single.phase, ImportItemPhase.pending);
      },
    );
  });

  group('streaming progress callbacks', () {
    test(
      'matchPending emits per-item MatchProgress snapshots for pending items',
      () async {
        final checkpoint = ImportCheckpoint(
          source: 'pica',
          listName: '外部收藏',
          items: const <ImportItem>[
            ImportItem(
              externalId: '0',
              title: '已匹配作品',
              phase: ImportItemPhase.high,
              wnacgId: 100,
            ),
            ImportItem(externalId: '1', title: '第一本'),
            ImportItem(externalId: '2', title: '第二本'),
            ImportItem(externalId: '3', title: '失败本'),
          ],
        );
        final events = <MatchProgress>[];
        final run = await matchPending(
          checkpoint: checkpoint,
          wait: (_) async {},
          search: (query) async {
            if (query == '失败本') {
              throw Exception('network boom');
            }
            return <({int id, String title})>[
              (id: query.length * 10, title: query),
            ];
          },
          onProgress: (progress) {
            events.add(progress);
          },
        );

        expect(run.paused, isFalse);
        expect(events.length, 3);
        expect(events.map((e) => e.completed), [1, 2, 3]);
        expect(events.map((e) => e.total), [3, 3, 3]);
        expect(events.map((e) => e.currentTitle), ['第一本', '第二本', '失败本']);

        // Earlier snapshots are isolated from later mutations.
        expect(events[0].checkpoint.items[1].phase, ImportItemPhase.high);
        expect(events[0].checkpoint.items[2].phase, ImportItemPhase.pending);
        expect(events[1].checkpoint.items[2].phase, ImportItemPhase.high);
        expect(events[1].checkpoint.items[3].phase, ImportItemPhase.pending);
        expect(events[2].checkpoint.items[3].phase, ImportItemPhase.failed);
      },
    );

    test(
      'runBatchFavorite emits per-item BatchFavoriteProgress including resume',
      () async {
        final events = <BatchFavoriteProgress>[];
        final result = await runBatchFavorite(
          comicIds: const <int>[10, 20, 30, 40],
          existingIds: <int>{10},
          wait: (_) async {},
          favorite: (id) async {
            if (id == 30) {
              throw const AccountException(
                AccountErrorKind.invalidResponse,
                '已收藏',
              );
            }
            if (id == 40) {
              throw Exception('write error');
            }
          },
          onProgress: (progress) => events.add(progress),
        );

        expect(result.paused, isFalse);
        expect(events.length, 4);
        expect(events.map((e) => e.comicId), [10, 20, 30, 40]);
        expect(events.map((e) => e.completed), [1, 2, 3, 4]);
        expect(events.map((e) => e.total), [4, 4, 4, 4]);
        expect(events.map((e) => e.step.kind), [
          BatchWriteKind.skippedExisting,
          BatchWriteKind.added,
          BatchWriteKind.alreadyExists,
          BatchWriteKind.failed,
        ]);

        // Resumed run emits completed counts relative to full list length.
        final resumedEvents = <BatchFavoriteProgress>[];
        await runBatchFavorite(
          comicIds: const <int>[10, 20, 30],
          existingIds: <int>{},
          startIndex: 1,
          wait: (_) async {},
          favorite: (_) async {},
          onProgress: (progress) => resumedEvents.add(progress),
        );
        expect(resumedEvents.map((e) => e.completed), [2, 3]);
        expect(resumedEvents.map((e) => e.total), [3, 3]);
        expect(resumedEvents.map((e) => e.comicId), [20, 30]);
      },
    );
  });

  group('matchSingleItem', () {
    test(
      'uses queryOverride, respects Retry-After pacing, and pauses on challenge',
      () async {
        final waits = <Duration>[];
        var attempts = 0;
        final item = retryWithQuery(
          const ImportItem(
            externalId: 's1',
            title: '星海观测记录',
            phase: ImportItemPhase.miss,
          ),
          '星海观测',
        );
        final matched = await matchSingleItem(
          item: item,
          fold: (text) => text,
          wait: (delay) async => waits.add(delay),
          search: (query) async {
            expect(query, '星海观测');
            attempts++;
            if (attempts == 1) {
              throw const SiteHttpException(
                '429',
                statusCode: 429,
                retryAfter: Duration(seconds: 3),
              );
            }
            return const <({int id, String title})>[(id: 501, title: '星海观测')];
          },
        );
        expect(matched.paused, isFalse);
        expect(matched.searched, isTrue);
        expect(waits, [const Duration(seconds: 3)]);
        expect(matched.item.phase, ImportItemPhase.high);
        expect(matched.item.wnacgId, 501);

        final challenged = await matchSingleItem(
          item: item,
          fold: (text) => text,
          wait: (_) async {},
          search: (_) async {
            throw const SiteChallengeException('Cloudflare challenge');
          },
        );
        expect(challenged.paused, isTrue);
        expect(challenged.pauseReason, contains('站点要求验证'));
        expect(challenged.item.phase, ImportItemPhase.pending);
      },
    );
  });
}
