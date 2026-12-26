import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/jm_bridge.dart';
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/configs/numeric_search_source.dart';
import 'package:wnacg/configs/pager_column_number.dart';
import 'package:wnacg/configs/pager_controller_mode.dart';
import 'package:wnacg/configs/pager_view_mode.dart';
import 'package:wnacg/configs/search_history.dart';
import 'package:wnacg/configs/show_viewed_mark.dart';
import 'package:wnacg/configs/themes.dart';
import 'package:wnacg/lab/discover/creator_watch.dart';
import 'package:wnacg/screens/browser_screen.dart';
import 'package:wnacg/screens/comic_info_screen.dart';
import 'package:wnacg/screens/components/jm_bridge_dialog.dart';
import 'package:wnacg/screens/components/main_tab_header.dart';
import 'package:wnacg/screens/home_screen.dart';
import 'package:wnacg/screens/rank_screen.dart';
import 'package:wnacg/screens/search_screen.dart';
import 'package:wnacg/screens/settings_screen.dart';

http.Response _htmlResponse(String body) => http.Response.bytes(
  utf8.encode(body),
  200,
  headers: const {'content-type': 'text/html; charset=utf-8'},
);

String _fakeSearchHtml(int id, String title) =>
    '''
<!doctype html><html><body>
<div class="gallary_wrap"><ul class="cc">
  <li class="li gallary_item"><div class="pic_box">
    <a href="/photos-index-aid-$id.html" title="$title">
      <img src="https://t4.cdn.example.test/data/t/$id/cover.webp" />
    </a>
  </div></li>
</ul></div>
<div class="f_left paginator"><span class="thispage">1</span></div>
</body></html>''';

String _fakeEmptySearchHtml() => '''
<!doctype html><html><body>
<div class="gallary_wrap"><ul class="cc"></ul></div>
<div class="f_left paginator"><span class="thispage">1</span></div>
</body></html>''';

void main() {
  late Directory tempDir;

  setUp(() async {
    await Directory('build').create(recursive: true);
    tempDir = await Directory('build').createTemp('wnacg_search_landing_test_');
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

  group('search_history persistence', () {
    test(
      'ignores blank queries, deduplicates most-recent-first, enforces 20-item limit',
      () async {
        expect(await loadSearchHistory(), isEmpty);

        await addSearchHistory('   ');
        await addSearchHistory('');
        expect(await loadSearchHistory(), isEmpty);

        for (var i = 1; i <= 25; i++) {
          await addSearchHistory('query_$i');
        }
        final loaded = await loadSearchHistory();
        expect(loaded.length, 20);
        expect(loaded.first, 'query_25');
        expect(loaded.last, 'query_6');

        // Re-adding an existing entry moves it to index 0 without duplicating.
        await addSearchHistory('  query_10  ');
        final deduped = await loadSearchHistory();
        expect(deduped.length, 20);
        expect(deduped.first, 'query_10');
        expect(deduped.where((e) => e == 'query_10').length, 1);

        // Single-item removal.
        await removeSearchHistoryItem('query_10');
        final afterRemove = await loadSearchHistory();
        expect(afterRemove.length, 19);
        expect(afterRemove, isNot(contains('query_10')));

        // Clear-all.
        await clearSearchHistory();
        expect(await loadSearchHistory(), isEmpty);
      },
    );
  });

  group('Primary tabs route directly to SearchScreen landing mode', () {
    setUp(() {
      site.setSiteHttpClient(
        MockClient((request) async => _htmlResponse(_fakeEmptySearchHtml())),
      );
    });

    testWidgets(
      'HomeScreen search button opens SearchScreen landing and JM lookup in two taps',
      (tester) async {
        await tester.pumpWidget(const MaterialApp(home: HomeScreen()));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(mainTabSearchActionKey));
        await tester.pumpAndSettle();

        expect(find.byType(SearchScreen), findsOneWidget);
        expect(find.byKey(searchLandingInputKey), findsOneWidget);
        final field = tester.widget<TextField>(
          find.byKey(searchLandingInputKey),
        );
        expect(field.autofocus, isTrue);
        expect(field.decoration?.hintText, '搜索漫画、作者或禁漫号');
        expect(find.byKey(searchExclusionFilterActionKey), findsOneWidget);
        expect(find.byKey(searchJmBridgeActionKey), findsOneWidget);
        expect(find.byKey(searchLandingJmActionKey), findsOneWidget);

        // Second tap opens showJmBridgeDialog immediately without any dummy query.
        await tester.tap(find.byKey(searchLandingJmActionKey));
        await tester.pumpAndSettle();
        expect(find.byKey(jmBridgeDialogKey), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 11));
      },
    );

    testWidgets(
      'BrowserScreen search button opens SearchScreen landing directly',
      (tester) async {
        await tester.pumpWidget(
          const MaterialApp(home: BrowserScreen(inMainTab: true)),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(mainTabSearchActionKey));
        await tester.pumpAndSettle();

        expect(find.byType(SearchScreen), findsOneWidget);
        expect(find.byKey(searchLandingInputKey), findsOneWidget);
        expect(find.byKey(searchExclusionFilterActionKey), findsOneWidget);
        expect(find.byKey(searchLandingJmActionKey), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 11));
      },
    );

    testWidgets(
      'RankScreen search button opens SearchScreen landing directly',
      (tester) async {
        await tester.pumpWidget(
          const MaterialApp(home: RankScreen(inMainTab: true)),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(mainTabSearchActionKey));
        await tester.pumpAndSettle();

        expect(find.byType(SearchScreen), findsOneWidget);
        expect(find.byKey(searchLandingInputKey), findsOneWidget);
        expect(find.byKey(searchExclusionFilterActionKey), findsOneWidget);
        expect(find.byKey(searchLandingJmActionKey), findsOneWidget);

        // Tapping 排除标签 toggles the exclusion chip bar on the landing screen.
        expect(find.byKey(searchExclusionChipBarKey), findsNothing);
        await tester.tap(find.byKey(searchExclusionFilterActionKey));
        await tester.pumpAndSettle();
        expect(find.byKey(searchExclusionChipBarKey), findsOneWidget);
        expect(find.byKey(searchExclusionAddChipKey), findsOneWidget);

        await tester.tap(find.byKey(searchExclusionFilterActionKey));
        await tester.pumpAndSettle();
        expect(find.byKey(searchExclusionChipBarKey), findsNothing);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 11));
      },
    );
  });

  group('SearchScreen landing history and inline NumericSearchSource', () {
    testWidgets(
      'displays persisted history, supports one-tap search, single delete, and clear all',
      (tester) async {
        await tester.runAsync(() async {
          await addSearchHistory('alpha');
          await addSearchHistory('beta');
          await addSearchHistory('gamma');
        });

        final seenQueries = <String?>[];
        site.setSiteHttpClient(
          MockClient((request) async {
            final q = request.url.queryParameters['q'];
            seenQueries.add(q);
            return _htmlResponse(_fakeSearchHtml(101, 'Hit $q'));
          }),
        );

        await tester.pumpWidget(
          const MaterialApp(home: SearchScreen(keyword: '')),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();

        expect(find.text('gamma'), findsOneWidget);
        expect(find.text('beta'), findsOneWidget);
        expect(find.text('alpha'), findsOneWidget);

        // Delete single item 'beta'.
        await tester.tap(
          find.byKey(const ValueKey<String>('SEARCH_HISTORY_REMOVE_beta')),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();
        expect(find.text('beta'), findsNothing);
        expect(find.text('gamma'), findsOneWidget);
        expect(find.text('alpha'), findsOneWidget);

        // Tap 'alpha' to run search directly.
        await tester.tap(find.text('alpha'));
        await tester.pumpAndSettle();
        expect(seenQueries, contains('alpha'));
        expect(find.text('Hit alpha'), findsOneWidget);

        // Reopen landing view: 'alpha' should now be first, then clear all.
        await tester.pumpWidget(
          const MaterialApp(
            key: ValueKey('reopen-landing'),
            home: SearchScreen(keyword: ''),
          ),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();
        final history = await tester.runAsync(loadSearchHistory);
        expect(history, ['alpha', 'gamma']);

        await tester.tap(find.byKey(searchHistoryClearAllKey));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();
        expect(find.text('暂无最近搜索'), findsOneWidget);
        expect(await tester.runAsync(loadSearchHistory), isEmpty);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 11));
      },
    );

    testWidgets(
      'inline NumericSearchSource selector syncs SearchScreen and SettingsScreen in real time',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Row(
              children: const [
                Expanded(child: SearchScreen(keyword: '')),
                Expanded(
                  child: SettingsCategoryScreen(
                    category: SettingsCategory.account,
                  ),
                ),
              ],
            ),
          ),
        );
        await tester.pumpAndSettle();

        final bothLabel = numericSearchSourceLabels[NumericSearchSource.both]!;
        final wnacgLabel =
            numericSearchSourceLabels[NumericSearchSource.wnacgOnly]!;
        expect(find.text(bothLabel), findsNWidgets(2));

        await tester.tap(find.byKey(searchLandingNumericSourceKey));
        await tester.pumpAndSettle();
        final dialog = find.byType(AlertDialog);
        expect(dialog, findsOneWidget);

        await tester.tap(
          find.descendant(of: dialog, matching: find.text(wnacgLabel)),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();

        expect(numericSearchSource, NumericSearchSource.wnacgOnly);
        expect(find.text(wnacgLabel), findsNWidgets(2));

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 11));
      },
    );
  });

  group('Collapsible JM banner and plain-language source chips', () {
    testWidgets(
      'collapses by default in both mode, uses plain-language chips, and expands on tap',
      (tester) async {
        tester.view.physicalSize = const Size(412, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        site.setSiteHttpClient(
          MockClient((request) async {
            final q = request.url.queryParameters['q'];
            return _htmlResponse(_fakeSearchHtml(202, 'Comic for $q'));
          }),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: SearchScreen(
              keyword: '123456',
              jmMetadataFetcher: (id) async => JmAlbumMetadata(
                jmId: id,
                title: 'Resolved Work Title',
                author: 'Work Author',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Banner is collapsed by default and compact (< 18% of 800dp viewport height).
        final bannerFinder = find.byKey(searchJmResolvedBannerKey);
        expect(bannerFinder, findsOneWidget);
        final bannerHeight = tester.getSize(bannerFinder).height;
        expect(bannerHeight, lessThan(800 * 0.18));
        expect(find.byKey(searchJmTitleInputKey), findsNothing);
        expect(find.byKey(searchJmAuthorSubmitKey), findsNothing);

        // Plain-language source chips with no technical jargon.
        expect(find.text('编号匹配 (1)'), findsOneWidget);
        expect(find.text('标题匹配 (1)'), findsOneWidget);
        expect(find.textContaining('WNACG 数字'), findsNothing);
        expect(find.textContaining('JM 标题'), findsNothing);
        expect(find.textContaining('首屏'), findsNothing);

        // Tap to expand reveals title editing and author search controls.
        await tester.tap(find.byKey(searchJmBannerToggleKey));
        await tester.pumpAndSettle();
        expect(find.byKey(searchJmTitleInputKey), findsOneWidget);
        expect(find.byKey(searchJmAuthorSubmitKey), findsOneWidget);
        expect(find.byKey(searchJmTitleSubmitKey), findsOneWidget);

        // Tap again to collapse.
        await tester.tap(find.byKey(searchJmBannerToggleKey));
        await tester.pumpAndSettle();
        expect(find.byKey(searchJmTitleInputKey), findsNothing);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 11));
      },
    );

    testWidgets(
      'auto-expands on JM lookup failure with retry and manual input visible',
      (tester) async {
        site.setSiteHttpClient(
          MockClient((request) async {
            return _htmlResponse(_fakeSearchHtml(203, 'Digit Hit'));
          }),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: SearchScreen(
              keyword: '654321',
              jmMetadataFetcher: (id) async {
                throw const JmBridgeException('network down');
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(searchJmLookupErrorKey), findsOneWidget);
        expect(find.byKey(searchJmLookupRetryKey), findsOneWidget);
        expect(find.byKey(searchJmTitleInputKey), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 11));
      },
    );

    testWidgets(
      'auto-expands on zero title results with recovery actions visible',
      (tester) async {
        site.setSiteHttpClient(
          MockClient((request) async {
            final q = request.url.queryParameters['q'];
            if (q == '123456') {
              return _htmlResponse(_fakeSearchHtml(204, 'Digit Hit'));
            }
            return _htmlResponse(_fakeEmptySearchHtml());
          }),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: SearchScreen(
              keyword: '123456',
              jmMetadataFetcher: (id) async => JmAlbumMetadata(
                jmId: id,
                title: 'Series Name [作者タグ・個人漢化]',
                author: 'Author X',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(searchJmEmptyWnacgKey), findsOneWidget);
        expect(find.byKey(searchJmTitleInputKey), findsOneWidget);
        expect(find.byKey(searchJmAuthorSubmitKey), findsOneWidget);
        expect(find.byKey(searchJmRelatedKey), findsOneWidget);
        expect(find.text('编号匹配 (1)'), findsOneWidget);
        expect(find.text('标题匹配 (0)'), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 11));
      },
    );

    testWidgets(
      'renders landing view without overflow on 320dp narrow screen with 2.0x text scale',
      (tester) async {
        await tester.runAsync(() async {
          await addSearchHistory('这是一个很长的搜索历史关键词用来测试窄屏与大字号下不会发生水平溢出');
        });

        tester.view.physicalSize = const Size(320, 640);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          MaterialApp(
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: const TextScaler.linear(2.0)),
              child: child!,
            ),
            home: const SearchScreen(keyword: ''),
          ),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(searchLandingInputKey), findsOneWidget);
        expect(find.byKey(searchLandingJmActionKey), findsOneWidget);
        expect(find.byKey(searchLandingNumericSourceKey), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 11));
      },
    );
  });

  group('Direct WNACG comic URL and numeric ID jump', () {
    test(
      'parseWnacgComicId handles index, slide, foreign mirrors, query params, and rejects invalid inputs',
      () {
        expect(
          site.parseWnacgComicId(
            'https://www.wnacg.buzz/photos-index-aid-318492.html',
          ),
          318492,
        );
        expect(
          site.parseWnacgComicId(
            'https://foreign.mirror.example/photos-slide-aid-123456-sid-2.html?ref=share#top',
          ),
          123456,
        );
        expect(
          site.parseWnacgComicId('www.wnacg.site/photos-index-aid-777.html'),
          777,
        );
        expect(site.parseWnacgComicId('/photos-index-aid-888.html'), 888);
        expect(site.parseWnacgComicId('aid-999'), 999);
        expect(site.parseWnacgComicId('photos-index-aid-0.html'), isNull);
        expect(site.parseWnacgComicId('aid-0'), isNull);
        expect(
          site.parseWnacgComicId(
            'https://www.wnacg.buzz/albums-index-tag-test.html',
          ),
          isNull,
        );
        expect(
          site.parseWnacgComicId('https://www.wnacg.buzz/search/?q=123456'),
          isNull,
        );
        expect(site.parseWnacgComicId('123456'), isNull);
        expect(site.parseWnacgComicId('random keywords'), isNull);
      },
    );

    testWidgets(
      'explicit paste reads clipboard only on tap, shows direct-jump card, and URL submission opens ComicInfoScreen on active host',
      (tester) async {
        var clipboardReads = 0;
        const pastedUrl =
            'https://foreign.mirror.example/photos-index-aid-318492.html?from=share';
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async {
            if (call.method == 'Clipboard.getData') {
              clipboardReads++;
              return <String, Object?>{'text': pastedUrl};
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

        final seenHosts = <String>[];
        final seenPaths = <String>[];
        site.setSiteHttpClient(
          MockClient((request) async {
            seenHosts.add(request.url.host);
            seenPaths.add(request.url.path);
            return _htmlResponse('''
<!doctype html><html><body>
  <div class="uwconn"><label>分類：同人誌</label><p>簡介：测试</p></div>
  <div class="uwuinfo"><p>测试作者</p></div>
</body></html>''');
          }),
        );

        await tester.pumpWidget(
          const MaterialApp(home: SearchScreen(keyword: '')),
        );
        await tester.pumpAndSettle();

        // Clipboard must never be read automatically on landing open.
        expect(clipboardReads, 0);
        expect(find.byKey(searchLandingDirectJumpCardKey), findsNothing);

        // Explicit paste tap reads clipboard once and shows live direct-jump card.
        await tester.tap(find.byKey(searchLandingPasteActionKey));
        await tester.pumpAndSettle();
        expect(clipboardReads, 1);
        expect(find.byKey(searchLandingDirectJumpCardKey), findsOneWidget);
        expect(find.byKey(searchLandingDirectJumpButtonKey), findsOneWidget);

        // Submitting the pasted URL opens ComicInfoScreen using active host (not foreign mirror).
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await tester.pumpAndSettle();

        expect(find.byType(ComicInfoScreen), findsOneWidget);
        expect(seenPaths, contains('/photos-index-aid-318492.html'));
        expect(seenHosts, everyElement(Uri.parse(host_config.host).host));
        expect(seenHosts, isNot(contains('foreign.mirror.example')));

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 11));
      },
    );

    testWidgets(
      'numeric search results show direct-jump banner while preserving wnacgOnly, jmOnly, and both modes',
      (tester) async {
        site.setSiteHttpClient(
          MockClient((request) async {
            if (request.url.path.contains('photos-index-aid-')) {
              return _htmlResponse('''
<!doctype html><html><body>
  <div class="uwconn"><label>分類：同人誌</label></div>
  <div class="uwuinfo"><p>作者</p></div>
</body></html>''');
            }
            return _htmlResponse(_fakeSearchHtml(205, 'Numeric Hit'));
          }),
        );

        for (final mode in NumericSearchSource.values) {
          await tester.runAsync(() => setNumericSearchSource(mode));
          await tester.pumpWidget(
            MaterialApp(
              key: ValueKey<NumericSearchSource>(mode),
              home: SearchScreen(
                keyword: '123456',
                jmMetadataFetcher: (id) async => JmAlbumMetadata(
                  jmId: id,
                  title: 'Test Title',
                  author: 'Test Author',
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(find.byKey(searchNumericDirectJumpBannerKey), findsOneWidget);
          expect(find.text('直达 WNACG 作品 #123456'), findsOneWidget);
          if (mode == NumericSearchSource.both) {
            expect(find.byKey(searchDigitSourceKey), findsOneWidget);
            expect(find.byKey(searchTitleSourceKey), findsOneWidget);
          } else if (mode == NumericSearchSource.wnacgOnly) {
            expect(find.byKey(searchJmBannerToggleKey), findsNothing);
          } else {
            expect(find.byKey(searchJmBannerToggleKey), findsOneWidget);
          }
        }

        // Tapping the banner opens ComicInfoScreen directly.
        await tester.tap(find.byKey(searchNumericDirectJumpBannerKey));
        await tester.pumpAndSettle();
        expect(find.byType(ComicInfoScreen), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 11));
      },
    );
  });

  group('Results-mode native AppBar search', () {
    testWidgets(
      'opens search bar, clears input, closes via back without popping SearchScreen, and submits a new query',
      (tester) async {
        final seenQueries = <String?>[];
        site.setSiteHttpClient(
          MockClient((request) async {
            final q = request.url.queryParameters['q'];
            seenQueries.add(q);
            return _htmlResponse(_fakeSearchHtml(301, 'Result $q'));
          }),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    onPressed: () {
                      Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => const SearchScreen(keyword: 'alpha'),
                        ),
                      );
                    },
                    child: const Text('Open Results'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Open Results'));
        await tester.pumpAndSettle();

        expect(find.byType(SearchScreen), findsOneWidget);
        expect(find.text('alpha'), findsOneWidget);
        expect(find.text('Result alpha'), findsOneWidget);

        // Open results search bar.
        await tester.tap(find.byIcon(Icons.search));
        await tester.pumpAndSettle();

        final searchFieldFinder = find.byKey(const Key('SearchBarTextField'));
        expect(searchFieldFinder, findsOneWidget);
        final searchField = tester.widget<TextField>(searchFieldFinder);
        expect(searchField.autofocus, isTrue);
        expect(searchField.controller?.text, 'alpha');

        final searchAppBar = tester.widget<AppBar>(find.byType(AppBar));
        final theme = Theme.of(tester.element(searchFieldFinder));
        expect(searchAppBar.backgroundColor, theme.canvasColor);

        // Clear button clears text and becomes disabled when empty.
        final clearButtonFinder = find.ancestor(
          of: find.byIcon(Icons.clear),
          matching: find.byType(IconButton),
        );
        expect(
          tester.widget<IconButton>(clearButtonFinder).onPressed,
          isNotNull,
        );
        await tester.tap(clearButtonFinder);
        await tester.pumpAndSettle();
        expect(searchField.controller?.text, isEmpty);
        expect(tester.widget<IconButton>(clearButtonFinder).onPressed, isNull);

        // Enter text then close via back button: closes search bar without popping SearchScreen.
        await tester.enterText(searchFieldFinder, 'temporary');
        await tester.pumpAndSettle();
        expect(
          tester.widget<IconButton>(clearButtonFinder).onPressed,
          isNotNull,
        );

        await tester.tap(find.byType(BackButtonIcon));
        await tester.pumpAndSettle();
        expect(find.byType(SearchScreen), findsOneWidget);
        expect(searchFieldFinder, findsNothing);
        expect(find.text('alpha'), findsOneWidget);

        // Reopen search bar: active query is restored with cursor at end.
        await tester.tap(find.byIcon(Icons.search));
        await tester.pumpAndSettle();
        expect(searchFieldFinder, findsOneWidget);
        final reopenedController = tester
            .widget<TextField>(searchFieldFinder)
            .controller;
        expect(reopenedController?.text, 'alpha');
        expect(
          reopenedController?.selection,
          const TextSelection.collapsed(offset: 5),
        );

        // Submit a new query replaces the results screen with the submitted keyword.
        await tester.enterText(searchFieldFinder, 'beta');
        await tester.pumpAndSettle();
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await tester.pumpAndSettle();

        expect(find.byType(SearchScreen), findsOneWidget);
        expect(searchFieldFinder, findsNothing);
        expect(seenQueries, contains('beta'));
        expect(find.text('beta'), findsOneWidget);
        expect(find.text('Result beta'), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 11));
      },
    );

    testWidgets(
      'system back discards abandoned draft and re-syncs query with exclusions',
      (tester) async {
        site.setSiteHttpClient(
          MockClient((request) async {
            final q = request.url.queryParameters['q'];
            return _htmlResponse(_fakeSearchHtml(302, 'Result $q'));
          }),
        );

        await tester.pumpWidget(
          const MaterialApp(home: SearchScreen(keyword: 'alpha -ntr')),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byIcon(Icons.search));
        await tester.pumpAndSettle();

        final searchFieldFinder = find.byKey(const Key('SearchBarTextField'));
        expect(
          tester.widget<TextField>(searchFieldFinder).controller?.text,
          'alpha -ntr',
        );

        await tester.enterText(searchFieldFinder, 'abandoned draft');
        await tester.pumpAndSettle();

        // Simulate Android system back popping the LocalHistoryEntry.
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(searchFieldFinder, findsNothing);

        // Reopening restores the formatted active query with cursor at end.
        await tester.tap(find.byIcon(Icons.search));
        await tester.pumpAndSettle();
        final controller = tester
            .widget<TextField>(searchFieldFinder)
            .controller;
        expect(controller?.text, 'alpha -ntr');
        expect(
          controller?.selection,
          const TextSelection.collapsed(offset: 'alpha -ntr'.length),
        );

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 11));
      },
    );

    testWidgets(
      'preserves query after empty and direct-ID submits and re-syncs exclusion-only submit',
      (tester) async {
        site.setSiteHttpClient(
          MockClient((request) async {
            final q = request.url.queryParameters['q'];
            return _htmlResponse(_fakeSearchHtml(303, 'Result $q'));
          }),
        );

        await tester.pumpWidget(
          const MaterialApp(home: SearchScreen(keyword: 'alpha')),
        );
        await tester.pumpAndSettle();

        final searchFieldFinder = find.byKey(const Key('SearchBarTextField'));

        // Empty submit closes search bar and preserves active query on reopen.
        await tester.tap(find.byIcon(Icons.search));
        await tester.pumpAndSettle();
        await tester.enterText(searchFieldFinder, '   ');
        await tester.pumpAndSettle();
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await tester.pumpAndSettle();
        expect(searchFieldFinder, findsNothing);

        await tester.tap(find.byIcon(Icons.search));
        await tester.pumpAndSettle();
        expect(
          tester.widget<TextField>(searchFieldFinder).controller?.text,
          'alpha',
        );

        // Direct WNACG comic ID submit pushes ComicInfoScreen and preserves query on return.
        await tester.enterText(
          searchFieldFinder,
          'https://www.wnacg.com/photos-index-aid-123456.html',
        );
        await tester.pumpAndSettle();
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await tester.pumpAndSettle();
        expect(find.byType(ComicInfoScreen), findsOneWidget);

        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.byType(SearchScreen), findsOneWidget);

        await tester.tap(find.byIcon(Icons.search));
        await tester.pumpAndSettle();
        expect(
          tester.widget<TextField>(searchFieldFinder).controller?.text,
          'alpha',
        );

        // Exclusion-only submit updates active exclusions and re-syncs on reopen.
        await tester.enterText(searchFieldFinder, '-ntr');
        await tester.pumpAndSettle();
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await tester.pumpAndSettle();
        expect(searchFieldFinder, findsNothing);

        await tester.tap(find.byIcon(Icons.search));
        await tester.pumpAndSettle();
        final controller = tester
            .widget<TextField>(searchFieldFinder)
            .controller;
        expect(controller?.text, 'alpha -ntr');
        expect(
          controller?.selection,
          const TextSelection.collapsed(offset: 'alpha -ntr'.length),
        );

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 11));
      },
    );

    testWidgets(
      'uses CcText, Chinese tooltips, and onSurfaceVariant hint color',
      (tester) async {
        site.setSiteHttpClient(
          MockClient((request) async {
            final q = request.url.queryParameters['q'];
            return _htmlResponse(_fakeSearchHtml(304, 'Result $q'));
          }),
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.light(useMaterial3: false).copyWith(
              colorScheme: const ColorScheme.light(
                onSurfaceVariant: Color(0xFF594045),
              ),
            ),
            home: SearchScreen(
              keyword: '东方同人',
              jmMetadataFetcher: (id) async => const JmAlbumMetadata(
                jmId: '422866',
                title: '桥接标题',
                author: '测试作者',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Default results AppBar uses CcText and Chinese tooltip '搜索'.
        final appBarFinder = find.byType(AppBar);
        final ccTextFinder = find.descendant(
          of: appBarFinder,
          matching: find.byType(CcText),
        );
        expect(ccTextFinder, findsOneWidget);
        expect(tester.widget<CcText>(ccTextFinder).data, '东方同人');

        final searchButtonFinder = find.ancestor(
          of: find.byIcon(Icons.search),
          matching: find.byType(IconButton),
        );
        expect(tester.widget<IconButton>(searchButtonFinder).tooltip, '搜索');
        expect(
          tester.widget<Icon>(find.byIcon(Icons.search)).semanticLabel,
          isNull,
        );

        // Search AppBar uses onSurfaceVariant hint color and Chinese tooltip '清空输入'.
        await tester.tap(searchButtonFinder);
        await tester.pumpAndSettle();

        final searchFieldFinder = find.byKey(const Key('SearchBarTextField'));
        final searchField = tester.widget<TextField>(searchFieldFinder);
        final theme = Theme.of(tester.element(searchFieldFinder));
        expect(
          searchField.decoration?.hintStyle?.color,
          theme.colorScheme.onSurfaceVariant,
        );

        final clearButtonFinder = find.ancestor(
          of: find.byIcon(Icons.clear),
          matching: find.byType(IconButton),
        );
        expect(tester.widget<IconButton>(clearButtonFinder).tooltip, '清空输入');
        expect(
          tester.widget<Icon>(find.byIcon(Icons.clear)).semanticLabel,
          isNull,
        );

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 11));
      },
    );

    testWidgets('syncs manual bridge title query when reopening results search', (
      tester,
    ) async {
      site.setSiteHttpClient(
        MockClient((request) async {
          final q = request.url.queryParameters['q'];
          return _htmlResponse(_fakeSearchHtml(305, 'Result $q'));
        }),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: SearchScreen(
            jmMetadataFetcher: (id) async => const JmAlbumMetadata(
              jmId: '422866',
              title: '桥接作品标题',
              author: '作者',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Open JM bridge from landing and confirm bridged title search.
      await tester.tap(find.byKey(searchJmBridgeActionKey));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(jmBridgeIdInputKey), '422866');
      await tester.tap(find.byKey(jmBridgeLookupButtonKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(jmBridgeSearchWnacgButtonKey));
      await tester.pumpAndSettle();

      // Now in manual bridge results mode (_positiveKeyword is empty, _titleQuery is set).
      await tester.tap(find.byIcon(Icons.search));
      await tester.pumpAndSettle();

      final searchFieldFinder = find.byKey(const Key('SearchBarTextField'));
      final controller = tester.widget<TextField>(searchFieldFinder).controller;
      expect(controller?.text, '桥接作品标题');
      expect(
        controller?.selection,
        const TextSelection.collapsed(offset: '桥接作品标题'.length),
      );

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 11));
    });
  });
}
