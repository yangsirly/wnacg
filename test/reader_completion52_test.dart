import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/basic/commons.dart' show routeObserver;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/configs/full_screen_page_number.dart';
import 'package:wnacg/configs/host.dart';
import 'package:wnacg/configs/no_reader_anime.dart';
import 'package:wnacg/configs/reader_controller_type.dart';
import 'package:wnacg/configs/reader_direction.dart';
import 'package:wnacg/configs/reader_side_inset.dart';
import 'package:wnacg/configs/reader_slider_position.dart';
import 'package:wnacg/configs/reader_type.dart';
import 'package:wnacg/configs/reader_wheel.dart';
import 'package:wnacg/configs/reader_zoom_scale.dart';
import 'package:wnacg/configs/volume_controller.dart';
import 'package:wnacg/screens/comic_reader_screen.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final tempDirs = <Directory>[];
  HttpOverrides? previousHttpOverrides;

  Future<void> init(WidgetTester tester) async {
    previousHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = _OfflineHttpOverrides();
    final root = await tester.runAsync(
      () => Directory.systemTemp.createTemp('wnacg_reader_completion_'),
    );
    if (root == null) fail('Could not create temporary storage.');
    tempDirs.add(root);
    await tester.runAsync(() async {
      await initStorage(root: root.path);
      await methods.saveProperty(
        k: 'readerType',
        v: ReaderType.gallery.toString(),
      );
      await methods.saveProperty(
        k: 'reader_controller_type',
        v: ReaderControllerType.controller.toString(),
      );
      await initHost();
      await initReaderControllerType();
      await initReaderDirection();
      await initReaderSliderPosition();
      await initReaderType();
      await initNoReaderAnime();
      await initVolumeController();
      await initFullScreenPageNumber();
      await initReaderWheel();
      await initReaderZoomScale();
      await initReaderSideInset();
    });
  }

  tearDown(() async {
    await closeStorage();
    HttpOverrides.global = previousHttpOverrides;
    for (final dir in tempDirs) {
      if (await dir.exists()) await dir.delete(recursive: true);
    }
    tempDirs.clear();
  });

  const comic = ComicSimple(
    id: 95201,
    cover: 'https://offline.invalid/cover.png',
    title: 'Completion callback test',
    favouriteId: 0,
  );
  const pages = <ComicPage>[
    ComicPage(caption: '1.png', url: 'https://offline.invalid/1.png'),
    ComicPage(caption: '2.png', url: 'https://offline.invalid/2.png'),
  ];

  testWidgets('only explicit terminal end records eligible completion',
      (tester) async {
    await init(tester);
    try {
      var completions = 0;
      await _openReader(
        tester,
        ComicReaderScreen(
          comic: comic,
          chapters: const <ComicSimple>[comic],
          chapterIndex: 0,
          initRank: 1,
          completionWorkId: comic.id,
          onCompletion: () => completions++,
          loadResult: () async => const ComicPagesResult(pages: pages),
        ),
      );
      await _waitForViewLog(tester, comic.id, expectedRank: 1);

      // Swipe past the last page onto the inline chapter transition page.
      await tester.fling(
        find.byType(ComicReaderScreen),
        const Offset(0, -400),
        1200,
      );
      await tester.pumpAndSettle();
      expect(find.text('结束阅读'), findsOneWidget);
      expect(completions, 0);
      await tester.tap(find.text('结束阅读'));
      await tester.pumpAndSettle();
      expect(completions, 1);
    } finally {
      await _unmountAndFlush(tester);
    }
  });

  testWidgets('last-page display and ordinary back do not record completion',
      (tester) async {
    await init(tester);
    try {
      var completions = 0;
      await _openReader(
        tester,
        ComicReaderScreen(
          comic: comic,
          chapters: const <ComicSimple>[comic],
          chapterIndex: 0,
          initRank: 1,
          completionWorkId: comic.id,
          onCompletion: () => completions++,
          loadResult: () async => const ComicPagesResult(pages: pages),
        ),
      );
      await _waitForViewLog(tester, comic.id, expectedRank: 1);

      // Swipe past the last page onto the inline chapter transition page.
      await tester.fling(
        find.byType(ComicReaderScreen),
        const Offset(0, -400),
        1200,
      );
      await tester.pumpAndSettle();
      expect(find.text('结束阅读'), findsOneWidget);
      expect(completions, 0); // Reaching/displaying the terminal page is inert.
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(completions, 0);
    } finally {
      await _unmountAndFlush(tester);
    }
  });
}

Future<void> _openReader(WidgetTester tester, Widget reader) async {
  await tester.pumpWidget(
    MaterialApp(
      navigatorObservers: <NavigatorObserver>[routeObserver],
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () => Navigator.of(context).push<void>(
              MaterialPageRoute<void>(builder: (_) => reader),
            ),
            child: const Text('OPEN_READER'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('OPEN_READER'));
  await tester.pumpAndSettle();
}

Future<void> _waitForViewLog(
  WidgetTester tester,
  int comicId, {
  required int expectedRank,
  int maxAttempts = 80,
}) async {
  int? lastValue;
  for (var i = 0; i < maxAttempts; i++) {
    lastValue = await tester.runAsync(() => methods.loadViewLog(comicId));
    if (lastValue == expectedRank) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 25)),
    );
    await tester.pump();
  }
  expect(
    lastValue,
    expectedRank,
    reason: 'Timed out waiting for view_log($comicId) to become $expectedRank.',
  );
}

Future<void> _unmountAndFlush(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump();
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 60)),
  );
}

class _OfflineHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw const SocketException('Offline completion test: HTTP disabled');
  }
}
