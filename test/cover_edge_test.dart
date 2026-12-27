import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/storage.dart'
    show closeStorage, initStorage, writeProperty;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/pager_column_number.dart';
import 'package:wnacg/configs/pager_view_mode.dart';
import 'package:wnacg/screens/components/comic_list.dart';

void main() {
  late Directory storageRoot;

  setUpAll(() async {
    storageRoot = await Directory.systemTemp.createTemp('cover-edge-test-');
    await initStorage(root: storageRoot.path);
    await writeProperty('pager_view_mode', PagerViewMode.cover.toString());
    await initPagerColumnCount();
    await initPagerViewMode();
  });

  tearDownAll(() async {
    await closeStorage();
    if (await storageRoot.exists()) {
      await storageRoot.delete(recursive: true);
    }
  });

  const comic = ComicSimple(
    id: 1,
    cover: '',
    title: 'cover edge',
    favouriteId: 0,
  );

  Widget buildList({List<ComicSimple>? selected, bool showViewedMark = false}) {
    return MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 400,
          height: 300,
          child: ComicList(
            data: const [comic],
            selected: selected,
            showViewedMark: showViewedMark,
            viewedMap: const {'1': true},
          ),
        ),
      ),
    );
  }

  testWidgets('compact cover clips to Card shape and retains viewed badge', (
    tester,
  ) async {
    await tester.pumpWidget(buildList(showViewedMark: true));

    final card = tester.widget<Card>(find.byType(Card));
    final grid = tester.widget<GridView>(find.byType(GridView));
    final delegate =
        grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount;
    expect(card.clipBehavior, Clip.antiAlias);
    // The supported compact grid default is three columns; legacy 4+ values
    // are normalized rather than reintroduced by the cover view.
    expect(delegate.crossAxisCount, 3);
    expect(find.byIcon(Icons.visibility), findsOneWidget);
  });

  testWidgets('compact cover selection indicator remains visible', (
    tester,
  ) async {
    final selected = <ComicSimple>[];
    await tester.pumpWidget(buildList(selected: selected));

    expect(find.byIcon(Icons.circle_outlined), findsOneWidget);
    expect(find.byIcon(Icons.visibility), findsNothing);

    await tester.tap(find.byIcon(Icons.circle_outlined));
    await tester.pump();

    expect(selected, contains(comic));
    expect(find.byIcon(Icons.check_circle_sharp), findsOneWidget);
  });
}
