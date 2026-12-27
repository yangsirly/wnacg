import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/search_query.dart';
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/pager_column_number.dart';
import 'package:wnacg/configs/pager_controller_mode.dart';
import 'package:wnacg/configs/pager_view_mode.dart';
import 'package:wnacg/configs/show_viewed_mark.dart';
import 'package:wnacg/lab/discover/discover_matcher.dart';
import 'package:wnacg/screens/components/comic_pager.dart';

class _CountingMatcher extends DiscoverTextMatcher {
  int normalizeCalls = 0;

  @override
  String normalizeFolded(String input) {
    normalizeCalls++;
    return super.normalizeFolded(input);
  }
}

void main() {
  group('search_query pre-normalized exclusion matching', () {
    test(
      'prepareExcludedTagsForMatching normalizes excluded tags once across 200 comics x 10 tags',
      () {
        final matcher = _CountingMatcher();
        final excludedTags = List<String>.generate(10, (i) => 'Tag-$i');
        final comics = List<ComicSimple>.generate(
          200,
          (i) => ComicSimple(
            id: i + 1,
            cover: '',
            title: i % 20 == 0 ? 'Comic $i Tag-3' : 'Comic $i Pure',
            favouriteId: 0,
          ),
        );

        final prepared = prepareExcludedTagsForMatching(
          excludedTags,
          matcher: matcher,
        );
        final visible = <ComicSimple>[
          for (final comic in comics)
            if (!comicMatchesPreNormalizedExcludedTags(
              comic: comic,
              normalizedExcludedTags: prepared,
              matcher: matcher,
            ))
              comic,
        ];

        expect(visible.length, 190);
        // 10 excluded tags normalized ONCE + 200 comic titles normalized once each = 210.
        // Without pre-normalization, this would be 200 * (1 + 10) = 2200 calls.
        expect(matcher.normalizeCalls, 210);
      },
    );

    test(
      'comicMatchesPreNormalizedExcludedTags matches cached tags and titles consistently',
      () {
        final matcher = _CountingMatcher();
        final prepared = prepareExcludedTagsForMatching(const <String>[
          'NTR',
          '生肉',
          '',
        ], matcher: matcher);
        expect(prepared, hasLength(2));
        expect(matcher.normalizeCalls, 3);

        const byTitle = ComicSimple(
          id: 1,
          cover: '',
          title: '[NTR] Sample',
          favouriteId: 0,
        );
        const byTag = ComicSimple(
          id: 2,
          cover: '',
          title: 'Clean Title',
          favouriteId: 0,
        );
        const clean = ComicSimple(
          id: 3,
          cover: '',
          title: 'Pure Story',
          favouriteId: 0,
        );

        expect(
          comicMatchesPreNormalizedExcludedTags(
            comic: byTitle,
            normalizedExcludedTags: prepared,
            matcher: matcher,
          ),
          isTrue,
        );
        expect(
          comicMatchesPreNormalizedExcludedTags(
            comic: byTag,
            normalizedExcludedTags: prepared,
            cachedTags: const <String>['生肉'],
            matcher: matcher,
          ),
          isTrue,
        );
        expect(
          comicMatchesPreNormalizedExcludedTags(
            comic: clean,
            normalizedExcludedTags: prepared,
            cachedTags: const <String>['纯爱'],
            matcher: matcher,
          ),
          isFalse,
        );
      },
    );
  });

  group('ComicPager _visibleData memoization', () {
    late Directory temp;

    Future<void> initPagerEnv(PagerControllerMode mode) async {
      temp = await Directory.systemTemp.createTemp('pager_memo_${mode.name}_');
      await initStorage(root: temp.path);
      await writeProperty('pager_controller_mode', mode.toString());
      await writeProperty('showViewedMark', 'false');
      await initPagerControllerMode();
      await initPagerViewMode();
      await initPagerColumnCount();
      await initShowViewedMark();
    }

    tearDown(() async {
      await closeStorage();
      if (temp.existsSync()) {
        await temp.delete(recursive: true);
      }
    });

    for (final mode in PagerControllerMode.values) {
      testWidgets(
        '${mode.name}: memoizes itemFilter across unrelated parent rebuilds and recomputes on filter change',
        (tester) async {
          await tester.runAsync(() => initPagerEnv(mode));

          var filterCalls = 0;
          bool filterKeepEven(ComicSimple c) {
            filterCalls++;
            return c.id.isEven;
          }

          bool filterKeepOdd(ComicSimple c) {
            filterCalls++;
            return c.id.isOdd;
          }

          var currentFilter = filterKeepEven;
          var tick = 0;
          late StateSetter setHostState;

          final page1 = List<ComicSimple>.generate(
            6,
            (i) => ComicSimple(
              id: i + 1,
              cover: '',
              title: 'Work ${i + 1}',
              favouriteId: 0,
            ),
          );

          await tester.pumpWidget(
            MaterialApp(
              home: StatefulBuilder(
                builder: (context, setState) {
                  setHostState = setState;
                  return Scaffold(
                    appBar: AppBar(title: Text('Tick $tick')),
                    body: ComicPager(
                      showViewedMark: false,
                      showDownloadedMark: false,
                      itemFilter: currentFilter,
                      onPage: (page) async => FetchComicResult(
                        comics: page == 1 ? page1 : const <ComicSimple>[],
                        currentPage: page,
                        maxPage: 1,
                      ),
                    ),
                  );
                },
              ),
            ),
          );
          await tester.pumpAndSettle();

          // Initial load evaluated itemFilter once per item (6 items, not 12+).
          expect(filterCalls, 6);
          expect(find.text('Work 2'), findsOneWidget);
          expect(find.text('Work 1'), findsNothing);

          // 5 unrelated parent rebuilds with identical filter closure & data -> 0 extra evaluations.
          for (var i = 0; i < 5; i++) {
            setHostState(() => tick++);
            await tester.pump();
          }
          expect(filterCalls, 6);

          // Changing itemFilter closure recomputes exactly once across the 6 items.
          setHostState(() => currentFilter = filterKeepOdd);
          await tester.pump();
          expect(filterCalls, 12);
          expect(find.text('Work 1'), findsOneWidget);
          expect(find.text('Work 2'), findsNothing);

          // Unrelated rebuild after filter change -> still 0 extra evaluations.
          setHostState(() => tick++);
          await tester.pump();
          expect(filterCalls, 12);
        },
      );
    }
  });
}
