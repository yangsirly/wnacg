import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/convert.dart';
import 'package:wnacg/backend/jm_bridge.dart' as jm;
import 'package:wnacg/backend/search_query.dart';
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/configs/numeric_search_source.dart';
import 'package:wnacg/configs/pager_column_number.dart';
import 'package:wnacg/configs/pager_controller_mode.dart';
import 'package:wnacg/configs/pager_view_mode.dart';
import 'package:wnacg/configs/search_history.dart';
import 'package:wnacg/configs/show_viewed_mark.dart';
import 'package:wnacg/configs/themes.dart';
import 'package:wnacg/lab/discover/creator_watch.dart';
import 'package:wnacg/lab/discover/discover_matcher.dart';
import 'package:wnacg/lab/recommend/comic_tag_cache.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';
import 'package:wnacg/screens/browser_screen.dart';
import 'package:wnacg/screens/comic_info_screen.dart';
import 'package:wnacg/screens/components/comic_detail_tag_chip.dart';
import 'package:wnacg/screens/components/comic_pager.dart'
    show comicPagerLoadMoreKey;
import 'package:wnacg/screens/search_screen.dart';

class _InMemoryKvStore implements RecommendKvStore {
  final Map<String, String> _values = <String, String>{};

  @override
  Future<String> read(String key) async => _values[key] ?? '';

  @override
  Future<void> write(String key, String value) async {
    _values[key] = value;
  }
}

http.Response _htmlResponse(String body) => http.Response.bytes(
  utf8.encode(body),
  200,
  headers: const {'content-type': 'text/html; charset=utf-8'},
);

String _searchListHtml(
  List<({int id, String title})> items, {
  int page = 1,
  int maxPage = 1,
}) {
  final buffer = StringBuffer()
    ..writeln('<!doctype html><html><body>')
    ..writeln('<div class="gallary_wrap"><ul class="cc">');
  for (final item in items) {
    buffer.writeln('''
  <li class="li gallary_item"><div class="pic_box">
    <a href="/photos-index-aid-${item.id}.html" title="${item.title}">
      <img src="https://t4.cdn.example.test/data/t/${item.id}/cover.webp" />
    </a>
  </div></li>''');
  }
  buffer
    ..writeln('</ul></div>')
    ..write('<div class="f_left paginator">');
  for (var p = 1; p <= maxPage; p++) {
    if (p == page) {
      buffer.write('<span class="thispage">$p</span>');
    } else {
      buffer.write('<a href="/search/?q=test&amp;p=$p">$p</a>');
    }
  }
  buffer
    ..writeln('</div>')
    ..writeln('</body></html>');
  return buffer.toString();
}

const String _detailWithTagHtml = '''
<!doctype html><html><body>
  <div class="uwconn">
    <label>分類：同人誌</label>
    <a class="tagshow" href="/albums-index-tag-NTR.html">NTR</a>
    <p>簡介：測試作品</p>
  </div>
  <div class="uwuinfo"><p>測試作者</p></div>
</body></html>''';

void main() {
  group('parseSearchQuery & local exclusion filtering', () {
    test('parses -tag and -"multi word" tokens and formats back cleanly', () {
      final parsed = parseSearchQuery('纯爱 -NTR -"multi word" -ntr -生肉');
      expect(parsed.positiveQuery, '纯爱');
      expect(parsed.excludedTags, ['NTR', 'multi word', '生肉']);
      expect(
        formatSearchQueryWithExclusions(
          parsed.positiveQuery,
          parsed.excludedTags,
        ),
        '纯爱 -NTR -"multi word" -生肉',
      );

      final pure = parseSearchQuery('-NTR -生肉');
      expect(pure.positiveQuery, isEmpty);
      expect(pure.excludedTags, ['NTR', '生肉']);

      final numeric = parseSearchQuery('123456 -NTR');
      expect(numeric.positiveQuery, '123456');
      expect(numeric.excludedTags, ['NTR']);
      expect(jm.parseJmId(numeric.positiveQuery), '123456');
    });

    test(
      'matches Traditional and Simplified Chinese variants and retains uncached comics',
      () {
        final converter = ZhConverter.fromDictionaries(
          phrasesText: '漢化\t汉化\n純愛\t纯爱\n',
          charactersText: '漢\t汉\n體\t体\n',
        );
        final matcher = DiscoverTextMatcher(t2sConverter: converter);

        const titleMatchComic = ComicSimple(
          id: 1,
          cover: '',
          title: '[個人漢化] 測試漫畫',
          favouriteId: 0,
        );
        const cacheMatchComic = ComicSimple(
          id: 2,
          cover: '',
          title: '普通标题作品',
          favouriteId: 0,
        );
        const uncachedComic = ComicSimple(
          id: 3,
          cover: '',
          title: '未缓存标签作品',
          favouriteId: 0,
        );

        const cachedTagsByComicId = <int, List<String>>{
          2: ['純愛', '全彩'],
        };
        final preparedExcludes = prepareExcludedTagsForMatching(const [
          '汉化',
          '纯爱',
        ], matcher: matcher);
        final visible = <ComicSimple>[];
        var hiddenCount = 0;
        for (final comic in const [
          titleMatchComic,
          cacheMatchComic,
          uncachedComic,
        ]) {
          final matched = comicMatchesPreNormalizedExcludedTags(
            comic: comic,
            normalizedExcludedTags: preparedExcludes,
            cachedTags: cachedTagsByComicId[comic.id],
            matcher: matcher,
          );
          if (matched) {
            hiddenCount++;
          } else {
            visible.add(comic);
          }
        }

        expect(hiddenCount, 2);
        expect(visible.map((c) => c.id), [3]);
      },
    );
  });

  group('SearchScreen tag exclusion widget behavior', () {
    late Directory tempDir;

    setUp(() async {
      await Directory('build').create(recursive: true);
      tempDir = await Directory('build').createTemp('wnacg_search_excl_test_');
      await initStorage(root: tempDir.path);
      await creatorWatchController.load();
      await writeProperty(
        'pager_controller_mode',
        PagerControllerMode.pager.toString(),
      );
      await writeProperty('pager_view_mode', PagerViewMode.info.toString());
      await initPagerControllerMode();
      await initPagerViewMode();
      await initPagerColumnCount();
      await initShowViewedMark();
      await initTheme();
      await writeProperty(
        numericSearchSourcePropertyKey,
        NumericSearchSource.both.toString(),
      );
      await initNumericSearchSource();
      await host_config.initHost();
    });

    tearDown(() async {
      site.setSiteHttpClient(null);
      site.closeSiteHttpClient();
      cache.resetImageCacheForTest();
      await closeStorage();
      if (tempDir.existsSync()) {
        try {
          await tempDir.delete(recursive: true);
        } catch (_) {}
      }
    });

    testWidgets(
      'strips -tag before remote search, filters via title and ComicTagCache, restores without refetch, and supports 查看全部 / 恢复过滤 / 撤销',
      (tester) async {
        final seenQueries = <String?>[];
        var requestCount = 0;
        site.setSiteHttpClient(
          MockClient((request) async {
            requestCount++;
            seenQueries.add(request.url.queryParameters['q']);
            return _htmlResponse(
              _searchListHtml(const [
                (id: 101, title: '[汉化] 纯爱物语'),
                (id: 102, title: '[NTR] 标题命中作品'),
                (id: 103, title: '标签缓存命中作品'),
                (id: 104, title: '无缓存保留作品'),
              ]),
            );
          }),
        );

        final tagCache = ComicTagCache(kv: _InMemoryKvStore());
        await tagCache.putMetadataBatch(host_config.host, const <
          int,
          ({List<String> tags, int? pageCount, int? favoriteCount})
        >{
          103: (tags: <String>['NTR'], pageCount: null, favoriteCount: null),
        });

        await tester.pumpWidget(
          MaterialApp(
            home: SearchScreen(keyword: '纯爱 -NTR', tagCache: tagCache),
          ),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();

        expect(seenQueries, ['纯爱']);
        expect(requestCount, 1);
        expect(find.byKey(searchExclusionChipBarKey), findsOneWidget);
        expect(find.text('-NTR'), findsOneWidget);
        expect(find.text('已隐藏 2 项'), findsOneWidget);
        expect(find.text('[汉化] 纯爱物语'), findsOneWidget);
        expect(find.text('无缓存保留作品'), findsOneWidget);
        expect(find.text('[NTR] 标题命中作品'), findsNothing);
        expect(find.text('标签缓存命中作品'), findsNothing);

        // Toggle 查看全部 -> reveals hidden items and switches to 恢复过滤.
        await tester.tap(find.byKey(searchExclusionShowAllKey));
        await tester.pumpAndSettle();
        expect(find.text('[NTR] 标题命中作品'), findsOneWidget);
        expect(find.text('标签缓存命中作品'), findsOneWidget);
        expect(find.text('恢复过滤'), findsOneWidget);
        expect(requestCount, 1);

        // Toggle back to 恢复过滤.
        await tester.tap(find.byKey(searchExclusionShowAllKey));
        await tester.pumpAndSettle();
        expect(find.text('[NTR] 标题命中作品'), findsNothing);
        expect(find.text('查看全部'), findsOneWidget);

        // Tap -NTR chip to remove exclusion -> restores immediately without refetch.
        await tester.tap(
          find.byKey(const ValueKey<String>('SEARCH_EXCLUSION_CHIP_NTR')),
        );
        await tester.pumpAndSettle();
        expect(requestCount, 1);
        expect(find.text('[NTR] 标题命中作品'), findsOneWidget);
        expect(find.text('标签缓存命中作品'), findsOneWidget);
        expect(find.byKey(searchExclusionUndoKey), findsOneWidget);

        // Tap 撤销 -> restores -NTR chip and hides matching comics again.
        await tester.tap(find.byKey(searchExclusionUndoKey));
        await tester.pumpAndSettle();
        expect(requestCount, 1);
        expect(find.text('-NTR'), findsOneWidget);
        expect(find.text('[NTR] 标题命中作品'), findsNothing);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 11));
      },
    );

    testWidgets(
      'filtered-empty page shows hidden count with 查看全部 and 清除排除 instead of site empty message',
      (tester) async {
        site.setSiteHttpClient(
          MockClient((request) async {
            return _htmlResponse(
              _searchListHtml(const [
                (id: 201, title: '[NTR] 全部被隐藏 1'),
                (id: 202, title: '[NTR] 全部被隐藏 2'),
              ]),
            );
          }),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: SearchScreen(
              keyword: '纯爱 -NTR',
              tagCache: ComicTagCache(kv: _InMemoryKvStore()),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(searchExclusionEmptyViewKey), findsOneWidget);
        expect(find.text('当前页已隐藏 2 项结果'), findsOneWidget);
        expect(find.text('WNACG 暂无匹配结果'), findsNothing);
        expect(find.byKey(searchExclusionEmptyShowAllKey), findsOneWidget);
        expect(find.byKey(searchExclusionEmptyClearKey), findsOneWidget);

        // Tapping 清除排除 clears exclusions and reveals both items.
        await tester.tap(find.byKey(searchExclusionEmptyClearKey));
        await tester.pumpAndSettle();
        expect(find.text('[NTR] 全部被隐藏 1'), findsOneWidget);
        expect(find.text('[NTR] 全部被隐藏 2'), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 11));
      },
    );

    testWidgets(
      'ComicInfoScreen tag long-press opens action sheet and 搜索并排除此标签 opens landing SearchScreen with pre-attached chip',
      (tester) async {
        final copied = <String>[];
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async {
            if (call.method == 'Clipboard.setData') {
              copied.add(
                (call.arguments as Map<Object?, Object?>)['text'] as String,
              );
              return null;
            }
            return null;
          },
        );
        addTearDown(() {
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            SystemChannels.platform,
            null,
          );
        });

        site.setSiteHttpClient(
          MockClient((request) async {
            if (request.url.path.contains('photos-index-aid-')) {
              return _htmlResponse(_detailWithTagHtml);
            }
            return _htmlResponse(_searchListHtml(const []));
          }),
        );

        await tester.pumpWidget(
          const MaterialApp(
            home: ComicInfoScreen(
              ComicSimple(
                id: 318492,
                cover: '',
                title: '测试详情作品',
                favouriteId: 0,
              ),
            ),
          ),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();

        final tagFinder = find.byType(ComicDetailTagChip);
        expect(tagFinder, findsOneWidget);

        // Long-press opens action sheet with all three actions.
        await tester.longPress(tagFinder);
        await tester.pumpAndSettle();
        expect(find.byKey(comicDetailTagSheetKey), findsOneWidget);
        expect(find.text('复制标签'), findsOneWidget);
        expect(find.text('搜索此标签'), findsOneWidget);
        expect(find.text('搜索并排除此标签'), findsOneWidget);

        // Selecting 搜索并排除此标签 opens SearchScreen landing with -NTR chip attached.
        await tester.tap(find.byKey(comicDetailTagSheetExcludeKey));
        await tester.pumpAndSettle();
        expect(find.byType(SearchScreen), findsOneWidget);
        expect(find.byKey(searchLandingInputKey), findsOneWidget);
        expect(find.text('-NTR'), findsOneWidget);

        // Navigate back and verify single tap still opens BrowserScreen.
        tester.state<NavigatorState>(find.byType(Navigator)).pop();
        await tester.pumpAndSettle();
        await tester.tap(tagFinder);
        await tester.pumpAndSettle();
        expect(find.byType(BrowserScreen), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 11));
      },
    );

    testWidgets(
      'search history retains inline -tag tokens and restores exclusion chips on re-selection',
      (tester) async {
        final seenQueries = <String?>[];
        site.setSiteHttpClient(
          MockClient((request) async {
            seenQueries.add(request.url.queryParameters['q']);
            return _htmlResponse(
              _searchListHtml(const [
                (id: 301, title: '[汉化] 纯爱保留'),
                (id: 302, title: '[NTR] 历史恢复隐藏'),
              ]),
            );
          }),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: SearchScreen(
              keyword: '',
              initialExcludedTags: const ['NTR'],
              tagCache: ComicTagCache(kv: _InMemoryKvStore()),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('-NTR'), findsOneWidget);

        await tester.enterText(find.byKey(searchLandingInputKey), '纯爱');
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();

        expect(seenQueries, ['纯爱']);
        expect(find.text('-NTR'), findsOneWidget);
        expect(find.text('[汉化] 纯爱保留'), findsOneWidget);
        expect(find.text('[NTR] 历史恢复隐藏'), findsNothing);

        final saved = await tester.runAsync(loadSearchHistory);
        expect(saved, contains('纯爱 -NTR'));

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 11));
      },
    );

    testWidgets(
      'stream mode filtered-empty view exposes 加载下一页 and pager bar 下一页, prevents duplicate fetches, and transitions to ComicList on page 2 matches',
      (tester) async {
        await tester.runAsync(() async {
          await writeProperty(
            'pager_controller_mode',
            PagerControllerMode.stream.toString(),
          );
          await initPagerControllerMode();
        });

        final seenPages = <int>[];
        final page2Completer = Completer<http.Response>();
        site.setSiteHttpClient(
          MockClient((request) async {
            final page =
                int.tryParse(request.url.queryParameters['p'] ?? '') ?? 1;
            seenPages.add(page);
            if (page == 1) {
              return _htmlResponse(
                _searchListHtml(
                  const [
                    (id: 401, title: '[NTR] 第一页隐藏 1'),
                    (id: 402, title: '[NTR] 第一页隐藏 2'),
                  ],
                  page: 1,
                  maxPage: 3,
                ),
              );
            }
            return page2Completer.future;
          }),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: SearchScreen(
              keyword: '纯爱 -NTR',
              tagCache: ComicTagCache(kv: _InMemoryKvStore()),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(seenPages, [1]);
        expect(find.byKey(searchExclusionEmptyViewKey), findsOneWidget);
        expect(find.text('已加载 1 / 3 页，共隐藏 2 项结果'), findsOneWidget);
        expect(find.byKey(searchExclusionEmptyLoadNextKey), findsOneWidget);
        expect(find.text('加载下一页'), findsOneWidget);
        expect(find.byKey(comicPagerLoadMoreKey), findsOneWidget);
        expect(find.text('下一页'), findsOneWidget);

        // Tap 加载下一页 -> enters inline loading state and ignores duplicate taps.
        await tester.tap(find.byKey(searchExclusionEmptyLoadNextKey));
        await tester.pump();
        expect(find.text('正在加载下一页…'), findsOneWidget);
        expect(seenPages, [1, 2]);

        await tester.tap(
          find.byKey(searchExclusionEmptyLoadNextKey),
          warnIfMissed: false,
        );
        await tester.tap(
          find.byKey(comicPagerLoadMoreKey),
          warnIfMissed: false,
        );
        await tester.pump();
        expect(seenPages, [1, 2]);

        // Resolve page 2 with one visible item and one excluded item.
        page2Completer.complete(
          _htmlResponse(
            _searchListHtml(
              const [
                (id: 403, title: '[NTR] 第二页隐藏'),
                (id: 404, title: '[汉化] 第二页可见纯爱'),
              ],
              page: 2,
              maxPage: 3,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(searchExclusionEmptyViewKey), findsNothing);
        expect(find.text('[汉化] 第二页可见纯爱'), findsOneWidget);
        expect(find.text('[NTR] 第二页隐藏'), findsNothing);
        expect(find.text('-NTR'), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 11));
      },
    );

    testWidgets(
      'stream mode hides 加载下一页 when final page is also filtered empty while keeping 查看全部 and 清除排除',
      (tester) async {
        await tester.runAsync(() async {
          await writeProperty(
            'pager_controller_mode',
            PagerControllerMode.stream.toString(),
          );
          await initPagerControllerMode();
        });

        site.setSiteHttpClient(
          MockClient((request) async {
            final page =
                int.tryParse(request.url.queryParameters['p'] ?? '') ?? 1;
            if (page == 1) {
              return _htmlResponse(
                _searchListHtml(
                  const [
                    (id: 501, title: '[NTR] 末页测试 1'),
                    (id: 502, title: '[NTR] 末页测试 2'),
                  ],
                  page: 1,
                  maxPage: 2,
                ),
              );
            }
            return _htmlResponse(
              _searchListHtml(
                const [
                  (id: 503, title: '[NTR] 末页测试 3'),
                  (id: 504, title: '[NTR] 末页测试 4'),
                ],
                page: 2,
                maxPage: 2,
              ),
            );
          }),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: SearchScreen(
              keyword: '纯爱 -NTR',
              tagCache: ComicTagCache(kv: _InMemoryKvStore()),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('已加载 1 / 2 页，共隐藏 2 项结果'), findsOneWidget);
        expect(find.byKey(searchExclusionEmptyLoadNextKey), findsOneWidget);

        // Load page 2 via pager bar 下一页.
        await tester.tap(find.byKey(comicPagerLoadMoreKey));
        await tester.pumpAndSettle();

        expect(find.byKey(searchExclusionEmptyViewKey), findsOneWidget);
        expect(find.text('已加载 2 / 2 页，共隐藏 4 项结果'), findsOneWidget);
        expect(find.byKey(searchExclusionEmptyLoadNextKey), findsNothing);
        expect(find.byKey(comicPagerLoadMoreKey), findsNothing);
        expect(find.byKey(searchExclusionEmptyShowAllKey), findsOneWidget);
        expect(find.byKey(searchExclusionEmptyClearKey), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 11));
      },
    );

    testWidgets(
      'stream mode shows inline error and 重试加载下一页 on page 2 failure without clearing exclusions',
      (tester) async {
        await tester.runAsync(() async {
          await writeProperty(
            'pager_controller_mode',
            PagerControllerMode.stream.toString(),
          );
          await initPagerControllerMode();
        });

        var page2Attempts = 0;
        site.setSiteHttpClient(
          MockClient((request) async {
            final page =
                int.tryParse(request.url.queryParameters['p'] ?? '') ?? 1;
            if (page == 1) {
              return _htmlResponse(
                _searchListHtml(
                  const [(id: 601, title: '[NTR] 错误测试第一页')],
                  page: 1,
                  maxPage: 2,
                ),
              );
            }
            page2Attempts++;
            if (page2Attempts == 1) {
              return http.Response('server error', 500);
            }
            return _htmlResponse(
              _searchListHtml(
                const [(id: 602, title: '[汉化] 重试成功作品')],
                page: 2,
                maxPage: 2,
              ),
            );
          }),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: SearchScreen(
              keyword: '纯爱 -NTR',
              tagCache: ComicTagCache(kv: _InMemoryKvStore()),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(searchExclusionEmptyLoadNextKey));
        await tester.pumpAndSettle();

        expect(page2Attempts, 1);
        expect(find.byKey(searchExclusionEmptyErrorKey), findsOneWidget);
        expect(find.text('重试加载下一页'), findsOneWidget);
        expect(find.text('-NTR'), findsOneWidget);

        // Retry succeeds without losing exclusions.
        await tester.tap(find.byKey(searchExclusionEmptyLoadNextKey));
        await tester.pumpAndSettle();

        expect(page2Attempts, 2);
        expect(find.text('[汉化] 重试成功作品'), findsOneWidget);
        expect(find.text('[NTR] 错误测试第一页'), findsNothing);
        expect(find.text('-NTR'), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 11));
      },
    );

    testWidgets(
      'pager mode filtered-empty view advances to next page on 加载下一页 while keeping exclusions active',
      (tester) async {
        site.setSiteHttpClient(
          MockClient((request) async {
            final page =
                int.tryParse(request.url.queryParameters['p'] ?? '') ?? 1;
            if (page == 1) {
              return _htmlResponse(
                _searchListHtml(
                  const [(id: 701, title: '[NTR] 分页模式第一页隐藏')],
                  page: 1,
                  maxPage: 2,
                ),
              );
            }
            return _htmlResponse(
              _searchListHtml(
                const [
                  (id: 702, title: '[NTR] 分页模式第二页隐藏'),
                  (id: 703, title: '[汉化] 分页模式第二页可见'),
                ],
                page: 2,
                maxPage: 2,
              ),
            );
          }),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: SearchScreen(
              keyword: '纯爱 -NTR',
              tagCache: ComicTagCache(kv: _InMemoryKvStore()),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(searchExclusionEmptyViewKey), findsOneWidget);
        expect(find.text('已加载 1 / 2 页，共隐藏 1 项结果'), findsOneWidget);
        expect(find.byKey(searchExclusionEmptyLoadNextKey), findsOneWidget);

        await tester.tap(find.byKey(searchExclusionEmptyLoadNextKey));
        await tester.pumpAndSettle();

        expect(find.byKey(searchExclusionEmptyViewKey), findsNothing);
        expect(find.text('[汉化] 分页模式第二页可见'), findsOneWidget);
        expect(find.text('[NTR] 分页模式第二页隐藏'), findsNothing);
        expect(find.text('-NTR'), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 11));
      },
    );

    testWidgets(
      'SearchScreen defaults to sharedComicTagCache and reuses warm in-memory tag entries without SQLite misses',
      (tester) async {
        final origin = host_config.host;
        await tester.runAsync(() async {
          await sharedComicTagCache.clear();
          await sharedComicTagCache.putMetadataBatch(origin, const <
            int,
            ({List<String> tags, int? pageCount, int? favoriteCount})
          >{
            801: (tags: <String>['NTR'], pageCount: 24, favoriteCount: 5),
            802: (tags: <String>['纯爱'], pageCount: 20, favoriteCount: 8),
          });
          resetDebugRecommendTagCacheQueryCount();
        });

        site.setSiteHttpClient(
          MockClient((request) async {
            return _htmlResponse(
              _searchListHtml(const [
                (id: 801, title: '共享缓存隐藏作品'),
                (id: 802, title: '共享缓存保留作品'),
              ]),
            );
          }),
        );

        await tester.pumpWidget(
          const MaterialApp(home: SearchScreen(keyword: '纯爱 -NTR')),
        );
        await tester.pumpAndSettle();

        expect(find.text('共享缓存保留作品'), findsOneWidget);
        expect(find.text('共享缓存隐藏作品'), findsNothing);
        expect(debugRecommendTagCacheQueryCount, 0);

        await tester.runAsync(() => sharedComicTagCache.clear());
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 11));
      },
    );
  });
}
