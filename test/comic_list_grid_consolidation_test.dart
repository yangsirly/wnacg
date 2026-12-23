import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/downloads.dart' as downloads;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/configs/pager_column_number.dart';
import 'package:wnacg/configs/pager_view_mode.dart';
import 'package:wnacg/screens/components/comic_list.dart';
import 'package:wnacg/screens/components/images.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> initEnv(
    WidgetTester tester,
    String prefix, {
    required PagerViewMode mode,
    int columns = 3,
  }) async {
    final root = Directory.systemTemp.createTempSync(prefix);
    addTearDown(() async {
      await tester.runAsync(() async {
        await downloads.stopDownloads();
        await closeStorage();
        if (root.existsSync()) {
          root.deleteSync(recursive: true);
        }
      });
    });
    await tester.runAsync(() async {
      await initStorage(root: root.path);
      await writeProperty('pager_view_mode', mode.toString());
      await initPagerViewMode();
      await writeProperty('pager_column_number', '$columns');
      await initPagerColumnCount();
    });
  }

  final sampleComics = <ComicSimple>[
    const ComicSimple(
      id: 101,
      cover: 'https://img.example.test/101.jpg',
      title: 'First Comic',
      favouriteId: 501,
    ),
    const ComicSimple(
      id: 102,
      cover: 'https://img.example.test/102.jpg',
      title: 'Second Comic',
      favouriteId: 502,
    ),
  ];

  group('ComicList grid consolidation', () {
    for (final mode in const <PagerViewMode>[
      PagerViewMode.cover,
      PagerViewMode.titleInCover,
      PagerViewMode.titleAndCover,
    ]) {
      testWidgets(
        '${mode.name}: preserves Card.clipBehavior, ComicImage.ignoreFormat, append, and selection mode',
        (tester) async {
          await initEnv(tester, 'grid_props_${mode.name}_', mode: mode);
          const appendKey = Key('GRID_APPEND_WIDGET');
          final selected = <ComicSimple>[];
          var selectionChangedCount = 0;

          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: ComicList(
                  data: sampleComics,
                  showViewedMark: true,
                  viewedMap: const {'101': true},
                  showDownloadedMark: true,
                  downloadedIds: const {101},
                  onRequestRemoveFavourite: (_) async {},
                  append: const SizedBox(key: appendKey, child: Text('MORE')),
                ),
              ),
            ),
          );
          await tester.pump();

          expect(find.byType(GridView), findsOneWidget);
          expect(find.byKey(appendKey), findsOneWidget);
          expect(find.byIcon(Icons.visibility), findsOneWidget);
          expect(find.byIcon(Icons.download_done_rounded), findsOneWidget);
          expect(
            find.byKey(comicListShelfRemoveButtonKey(sampleComics.first)),
            findsOneWidget,
          );

          final cards = tester.widgetList<Card>(find.byType(Card)).toList();
          expect(cards, hasLength(sampleComics.length));
          final expectedClip = mode == PagerViewMode.cover
              ? Clip.antiAlias
              : null;
          for (final card in cards) {
            expect(card.clipBehavior, equals(expectedClip));
          }

          final images = tester
              .widgetList<ComicImage>(find.byType(ComicImage))
              .toList();
          expect(images, hasLength(sampleComics.length));
          final expectedIgnoreFormat = mode != PagerViewMode.titleInCover;
          for (final image in images) {
            expect(image.ignoreFormat, equals(expectedIgnoreFormat));
          }

          // Selection mode hides badges and remove overlay and toggles selection on tap.
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: ComicList(
                  data: sampleComics,
                  selected: selected,
                  showViewedMark: true,
                  viewedMap: const {'101': true},
                  showDownloadedMark: true,
                  downloadedIds: const {101},
                  onRequestRemoveFavourite: (_) async {},
                  onSelectionChanged: () => selectionChangedCount++,
                ),
              ),
            ),
          );
          await tester.pump();

          expect(find.byIcon(Icons.visibility), findsNothing);
          expect(find.byIcon(Icons.download_done_rounded), findsNothing);
          expect(
            find.byKey(comicListShelfRemoveButtonKey(sampleComics.first)),
            findsNothing,
          );
          expect(find.byIcon(Icons.circle_outlined), findsNWidgets(2));

          await tester.tap(find.byType(Card).first);
          await tester.pump();
          expect(selectionChangedCount, equals(1));
          expect(selected, contains(sampleComics.first));
          expect(find.byIcon(Icons.check_circle_sharp), findsOneWidget);

          await tester.pumpWidget(const SizedBox.shrink());
        },
      );

      testWidgets('${mode.name}: inScroll renders Wrap and widget.append', (
        tester,
      ) async {
        await initEnv(tester, 'grid_inscroll_${mode.name}_', mode: mode);
        const appendKey = Key('INSCROLL_APPEND_WIDGET');

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: ComicList(
                  inScroll: true,
                  data: sampleComics,
                  append: const SizedBox(
                    key: appendKey,
                    width: 60,
                    height: 60,
                    child: Text('END'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        expect(find.byType(GridView), findsNothing);
        expect(find.byType(Wrap), findsOneWidget);
        expect(find.byType(ComicImage), findsNWidgets(sampleComics.length));
        expect(find.byKey(appendKey), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
      });
    }
  });

  testWidgets(
    'completedDownloadIds returns only completed non-deleting download IDs',
    (tester) async {
      await initEnv(tester, 'completed_dl_ids_', mode: PagerViewMode.info);
      await tester.runAsync(() async {
        Future<void> insertDownload(
          int id, {
          required int status,
          int deleting = 0,
        }) {
          return db.insert('downloads', <String, Object?>{
            'id': id,
            'host': 'https://www.wnacg.buzz',
            'cover': '',
            'title': 'Comic $id',
            'status': status,
            'cover_download': 1,
            'fetched_info': 1,
            'fetch_page': 1,
            'page_count': 10,
            'page_down': 10,
            'deleting': deleting,
            'cover_path': '',
            'created_at': 1000 + id,
          });
        }

        await insertDownload(1, status: downloads.downloadStatusSuccess);
        await insertDownload(2, status: downloads.downloadStatusPending);
        await insertDownload(3, status: downloads.downloadStatusFailed);
        await insertDownload(4, status: downloads.downloadStatusPaused);
        await insertDownload(
          5,
          status: downloads.downloadStatusSuccess,
          deleting: 1,
        );
        await insertDownload(6, status: downloads.downloadStatusSuccess);

        expect(await methods.completedDownloadIds(), equals(<int>{1, 6}));
        expect(
          await methods.completedDownloadIds(ids: const [1, 2, 5]),
          equals(<int>{1}),
        );
        expect(await methods.completedDownloadIds(ids: const []), isEmpty);
      });
    },
  );
}
