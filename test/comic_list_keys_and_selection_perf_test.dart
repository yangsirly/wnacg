import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/host.dart';
import 'package:wnacg/configs/pager_column_number.dart';
import 'package:wnacg/configs/pager_controller_mode.dart';
import 'package:wnacg/configs/pager_view_mode.dart';
import 'package:wnacg/configs/show_viewed_mark.dart';
import 'package:wnacg/screens/components/comic_list.dart';
import 'package:wnacg/screens/components/comic_pager.dart';

void main() {
  group('ComicList version-gated keys and set-based selection', () {
    late Directory temp;

    Future<void> initPagerEnv(PagerControllerMode mode) async {
      temp = await Directory.systemTemp.createTemp(
        'comic_list_perf_${mode.name}_',
      );
      await initStorage(root: temp.path);
      await writeProperty('pager_controller_mode', mode.toString());
      await writeProperty('pager_view_mode', PagerViewMode.info.toString());
      await writeProperty('showViewedMark', 'false');
      await initHost();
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
        '${mode.name}: selection toggles cause 0 key rebuilds and keep allSelected accurate across filter changes',
        (tester) async {
          await tester.runAsync(() => initPagerEnv(mode));

          final comics = List<ComicSimple>.generate(
            4,
            (i) => ComicSimple(
              id: i + 1,
              cover: '',
              title: 'Comic ${i + 1}',
              favouriteId: 0,
            ),
          );

          bool Function(ComicSimple)? activeFilter;
          late StateSetter setHostState;

          await tester.pumpWidget(
            MaterialApp(
              home: StatefulBuilder(
                builder: (context, setState) {
                  setHostState = setState;
                  return Scaffold(
                    body: ComicPager(
                      showViewedMark: false,
                      showDownloadedMark: false,
                      itemFilter: activeFilter,
                      onPage: (page) async => FetchComicResult(
                        comics: page == 1 ? comics : const <ComicSimple>[],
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

          final listState = tester.state(find.byType(ComicList));
          final rebuildsAfterLoad = debugComicListFullKeyRebuildCount(
            listState,
          );
          expect(rebuildsAfterLoad, greaterThanOrEqualTo(1));

          // Enter selection mode via the multi-select action in the pager bar.
          await tester.tap(find.text('选择'));
          await tester.pump();
          expect(find.text('已选 0'), findsOneWidget);
          expect(find.text('全选'), findsOneWidget);
          expect(
            debugComicListFullKeyRebuildCount(listState),
            rebuildsAfterLoad,
          );

          // Select all -> allSelected becomes true ('全不选'), still 0 key rebuilds.
          await tester.tap(find.text('全选'));
          await tester.pump();
          expect(find.text('已选 4'), findsOneWidget);
          expect(find.text('全不选'), findsOneWidget);
          expect(
            debugComicListFullKeyRebuildCount(listState),
            rebuildsAfterLoad,
          );

          // Deselect one item -> allSelected flips back to false ('全选'), 0 key rebuilds.
          await tester.tap(find.text('Comic 1'));
          await tester.pump();
          expect(find.text('已选 3'), findsOneWidget);
          expect(find.text('全选'), findsOneWidget);
          expect(
            debugComicListFullKeyRebuildCount(listState),
            rebuildsAfterLoad,
          );

          // Reselect that item -> allSelected flips back to true ('全不选'), 0 key rebuilds.
          await tester.tap(find.text('Comic 1'));
          await tester.pump();
          expect(find.text('已选 4'), findsOneWidget);
          expect(find.text('全不选'), findsOneWidget);
          expect(
            debugComicListFullKeyRebuildCount(listState),
            rebuildsAfterLoad,
          );

          // Deselect Comic 1, then apply filter keeping only even IDs (2 and 4).
          // Both visible items are selected, so allSelected must be true!
          await tester.tap(find.text('Comic 1'));
          await tester.pump();
          expect(find.text('全选'), findsOneWidget);

          setHostState(() {
            activeFilter = (c) => c.id.isEven;
          });
          await tester.pump();
          expect(find.text('Comic 1'), findsNothing);
          expect(find.text('Comic 2'), findsOneWidget);
          expect(find.text('Comic 4'), findsOneWidget);
          expect(find.text('全不选'), findsOneWidget);
          // Filter change must resync keys cleanly.
          expect(
            debugComicListFullKeyRebuildCount(listState),
            rebuildsAfterLoad + 1,
          );
          expect(debugComicListTileKeys(listState), hasLength(2));

          // Toggling after filter change causes 0 extra key rebuilds.
          await tester.tap(find.text('Comic 2'));
          await tester.pump();
          expect(find.text('全选'), findsOneWidget);
          expect(
            debugComicListFullKeyRebuildCount(listState),
            rebuildsAfterLoad + 1,
          );
        },
      );
    }

    testWidgets(
      'stream mode: appending a page syncs keys incrementally without full rebuild',
      (tester) async {
        await tester.runAsync(() => initPagerEnv(PagerControllerMode.stream));

        final page1 = List<ComicSimple>.generate(
          20,
          (i) => ComicSimple(
            id: i + 1,
            cover: '',
            title: 'Stream Comic ${i + 1}',
            favouriteId: 0,
          ),
        );
        final page2 = List<ComicSimple>.generate(
          6,
          (i) => ComicSimple(
            id: 21 + i,
            cover: '',
            title: 'Stream Comic ${21 + i}',
            favouriteId: 0,
          ),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ComicPager(
                showViewedMark: false,
                showDownloadedMark: false,
                onPage: (page) async {
                  if (page == 1) {
                    return FetchComicResult(
                      comics: page1,
                      currentPage: 1,
                      maxPage: 2,
                    );
                  }
                  return FetchComicResult(
                    comics: page2,
                    currentPage: 2,
                    maxPage: 2,
                  );
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final listState = tester.state(find.byType(ComicList));
        final rebuildsAfterPage1 = debugComicListFullKeyRebuildCount(listState);
        final keysAfterPage1 = debugComicListTileKeys(listState);
        expect(keysAfterPage1, hasLength(20));

        // Scroll to bottom to trigger page 2 append.
        final scrollable = find.byType(Scrollable).first;
        await tester.drag(scrollable, const Offset(0, -4000));
        await tester.pumpAndSettle();

        final keysAfterPage2 = debugComicListTileKeys(listState);
        expect(keysAfterPage2, hasLength(26));
        // Incremental append happened; no full key rebuild occurred.
        expect(
          debugComicListFullKeyRebuildCount(listState),
          rebuildsAfterPage1,
        );
        expect(
          debugComicListIncrementalKeyAppendCount(listState),
          greaterThanOrEqualTo(1),
        );
        // Existing keys are unchanged and all 26 indices map accurately.
        for (var i = 0; i < 20; i++) {
          expect(keysAfterPage2[i], keysAfterPage1[i]);
        }
        for (var i = 0; i < 26; i++) {
          expect(debugComicListIndexForKey(listState, keysAfterPage2[i]), i);
        }
      },
    );

    testWidgets(
      'duplicate comic.id with distinct shelfTargetKey preserves exact selection identity',
      (tester) async {
        await tester.runAsync(() => initPagerEnv(PagerControllerMode.pager));

        const recordA = ComicSimple(
          id: 99,
          cover: '',
          title: 'Same Comic Record A',
          favouriteId: 10,
          favouriteRecordId: 101,
        );
        const recordB = ComicSimple(
          id: 99,
          cover: '',
          title: 'Same Comic Record B',
          favouriteId: 10,
          favouriteRecordId: 202,
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ComicPager(
                showViewedMark: false,
                showDownloadedMark: false,
                onPage: (page) async => const FetchComicResult(
                  comics: <ComicSimple>[recordA, recordB],
                  currentPage: 1,
                  maxPage: 1,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('选择'));
        await tester.pump();
        expect(find.text('全选'), findsOneWidget);

        // Select only recordA -> still not allSelected because recordB has distinct shelfTargetKey.
        await tester.tap(find.text('Same Comic Record A'));
        await tester.pump();
        expect(find.text('已选 1'), findsOneWidget);
        expect(find.text('全选'), findsOneWidget);
        expect(find.byIcon(Icons.check_circle_sharp), findsOneWidget);
        expect(find.byIcon(Icons.circle_outlined), findsOneWidget);

        // Select recordB -> now allSelected becomes true.
        await tester.tap(find.text('Same Comic Record B'));
        await tester.pump();
        expect(find.text('已选 2'), findsOneWidget);
        expect(find.text('全不选'), findsOneWidget);
        expect(find.byIcon(Icons.check_circle_sharp), findsNWidgets(2));

        // Deselect recordA -> recordB stays selected, allSelected flips back to false.
        await tester.tap(find.text('Same Comic Record A'));
        await tester.pump();
        expect(find.text('已选 1'), findsOneWidget);
        expect(find.text('全选'), findsOneWidget);
        expect(find.byIcon(Icons.check_circle_sharp), findsOneWidget);
        expect(find.byIcon(Icons.circle_outlined), findsOneWidget);
      },
    );

    testWidgets(
      'standalone ComicList without dataVersion always resyncs keys safely on in-place mutation',
      (tester) async {
        await tester.runAsync(() => initPagerEnv(PagerControllerMode.pager));

        final data = <ComicSimple>[
          const ComicSimple(id: 1, cover: '', title: 'A', favouriteId: 0),
          const ComicSimple(id: 2, cover: '', title: 'B', favouriteId: 0),
        ];
        late StateSetter setHostState;

        await tester.pumpWidget(
          MaterialApp(
            home: StatefulBuilder(
              builder: (context, setState) {
                setHostState = setState;
                return Scaffold(body: ComicList(data: data));
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        final listState = tester.state(find.byType(ComicList));
        final initialRebuilds = debugComicListFullKeyRebuildCount(listState);
        expect(debugComicListTileKeys(listState), hasLength(2));

        // Mutate data in place without passing dataVersion.
        data[0] = const ComicSimple(
          id: 3,
          cover: '',
          title: 'C',
          favouriteId: 0,
        );
        setHostState(() {});
        await tester.pump();

        expect(
          debugComicListFullKeyRebuildCount(listState),
          initialRebuilds + 1,
        );
        expect(find.text('C'), findsOneWidget);
        expect(find.text('A'), findsNothing);
      },
    );
  });
}
