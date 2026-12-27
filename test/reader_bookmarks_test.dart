import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/configs/appearance.dart';
import 'package:wnacg/configs/config_reload.dart';
import 'package:wnacg/configs/host.dart';
import 'package:wnacg/configs/no_reader_anime.dart';
import 'package:wnacg/configs/reader_type.dart';
import 'package:wnacg/screens/comic_reader_screen.dart';
import 'package:wnacg/screens/components/images.dart'
    show clearResolvedImageMemoryCache;
import 'package:wnacg/screens/components/reader_dark_sheet.dart';

final class _BlockAllHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw const SocketException('Offline test forbids HTTP.');
  }
}

ComicSimple _sampleComic(int id) => ComicSimple(
  id: id,
  title: '页码书签测试 $id',
  cover: 'wnacg-download://cover-$id',
  favouriteId: 0,
);

ComicPagesResult _samplePages(int count) => ComicPagesResult(
  pages: List<ComicPage>.generate(
    count,
    (index) => ComicPage(
      caption: 'Page ${index + 1}',
      url: 'wnacg-download://page-${index + 1}',
    ),
  ),
);

Future<void> _flushIo(WidgetTester tester) async {
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 60)),
  );
  await tester.pump();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final tempDirs = <Directory>[];
  HttpOverrides? previousOverrides;

  Future<Directory> setupFreshStorage([WidgetTester? tester]) async {
    late Directory root;
    Future<void> init() async {
      root = await Directory.systemTemp.createTemp('wnacg_bookmarks_test_');
      tempDirs.add(root);
      await initStorage(root: p.join(root.path, 'storage'));
      await initHost();
      await initRestorablePreferenceConfigs();
      await setNoReaderAnime(true);
      await setReaderType(ReaderType.gallery);
      await loadAppearance();
      await saveReduceAnimations(true);
    }

    if (tester != null) {
      await tester.runAsync(init);
    } else {
      await init();
    }
    return root;
  }

  Future<void> teardownStorage([WidgetTester? tester]) async {
    Future<void> close() async {
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await closeStorage();
    }

    if (tester != null) {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await tester.runAsync(close);
    } else {
      await close();
    }
  }

  setUpAll(() {
    previousOverrides = HttpOverrides.current;
    HttpOverrides.global = _BlockAllHttpOverrides();
  });

  tearDownAll(() async {
    HttpOverrides.global = previousOverrides;
    for (final dir in tempDirs) {
      try {
        if (dir.existsSync()) {
          await dir.delete(recursive: true);
        }
      } catch (_) {}
    }
  });

  setUp(() {
    clearResolvedImageMemoryCache();
  });

  group('SQLite reader_bookmarks CRUD & view_log independence', () {
    test(
      'supports toggle, ascending load, note update, delete, restart persistence, and broadcast stream without touching view_log.last_page',
      () async {
        final root = await setupFreshStorage();
        final events = <int>[];
        final sub = methods.readerBookmarkChanges.listen(events.add);
        try {
          await methods.saveViewInfo(_sampleComic(501), initialRank: 11);
          expect(await methods.loadViewLog(501), 11);

          expect(await methods.toggleReaderBookmark(501, 8), isTrue);
          expect(
            await methods.toggleReaderBookmark(501, 2, note: '开篇彩页'),
            isTrue,
          );
          expect(await methods.isPageBookmarked(501, 2), isTrue);
          expect(await methods.isPageBookmarked(501, 8), isTrue);
          expect(await methods.isPageBookmarked(501, 5), isFalse);

          var list = await methods.loadReaderBookmarks(501);
          expect(list.map((b) => b.pageIndex).toList(), <int>[2, 8]);
          expect(list.first.note, '开篇彩页');

          await methods.saveReaderBookmarkNote(501, 8, '名场面');
          list = await methods.loadReaderBookmarks(501);
          expect(list.last.note, '名场面');

          // view_log.last_page must stay untouched.
          expect(await methods.loadViewLog(501), 11);

          // Persist across storage restart.
          await closeStorage();
          await initStorage(root: p.join(root.path, 'storage'));
          list = await methods.loadReaderBookmarks(501);
          expect(list.map((b) => b.pageIndex).toList(), <int>[2, 8]);
          expect(list.first.note, '开篇彩页');
          expect(list.last.note, '名场面');

          // Toggle off and delete.
          expect(await methods.toggleReaderBookmark(501, 2), isFalse);
          await methods.deleteReaderBookmark(501, 8);
          expect(await methods.loadReaderBookmarks(501), isEmpty);
          expect(await methods.loadViewLog(501), 11);

          await Future<void>.delayed(Duration.zero);
          expect(events, everyElement(501));
          expect(events.length, greaterThanOrEqualTo(5));
        } finally {
          await sub.cancel();
          await teardownStorage();
        }
      },
    );
  });

  group('Reader bookmark top bar, slider ticks, and dark bottom sheet', () {
    testWidgets(
      'toggles bookmark in top bar, shows slider ticks, and supports jump/note/delete/return-chip on narrow Android viewport',
      (tester) async {
        tester.view.physicalSize = const Size(360, 640);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await setupFreshStorage(tester);
        try {
          await tester.runAsync(() async {
            await methods.toggleReaderBookmark(601, 1, note: '伏笔页');
          });

          await tester.pumpWidget(
            MaterialApp(
              home: ComicReaderScreen(
                comic: _sampleComic(601),
                initRank: 4,
                fullScreenOnInit: false,
                loadResult: () async => _samplePages(10),
              ),
            ),
          );
          await _flushIo(tester);
          await tester.pumpAndSettle();
          await _flushIo(tester);
          await tester.pump();

          // On page 5 (index 4), bookmark toggle starts unfilled, slider ticks exist for index 1.
          final toggleFinder = find.byKey(
            const ValueKey<String>('reader_appbar_bookmark_toggle'),
          );
          expect(toggleFinder, findsOneWidget);
          expect(
            find.descendant(
              of: toggleFinder,
              matching: find.byIcon(Icons.bookmark_border),
            ),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey<String>('reader_slider_bookmark_ticks')),
            findsOneWidget,
          );

          // One tap bookmarks current page (index 4).
          await tester.tap(toggleFinder);
          await _flushIo(tester);
          await tester.pumpAndSettle();
          expect(
            find.descendant(
              of: toggleFinder,
              matching: find.byIcon(Icons.bookmark),
            ),
            findsOneWidget,
          );

          // Open dark bookmark sheet via top bar button.
          await tester.tap(
            find.byKey(const ValueKey<String>('reader_appbar_bookmark_list')),
          );
          await _flushIo(tester);
          await tester.pumpAndSettle();

          final sheetFinder = find.byType(ReaderDarkSheetChrome);
          expect(sheetFinder, findsOneWidget);
          expect(
            find.descendant(of: sheetFinder, matching: find.text('第 2 页')),
            findsOneWidget,
          );
          expect(
            find.descendant(of: sheetFinder, matching: find.text('伏笔页')),
            findsOneWidget,
          );
          expect(
            find.descendant(of: sheetFinder, matching: find.text('第 5 页')),
            findsOneWidget,
          );

          // Edit note on page 5 (index 4).
          await tester.tap(
            find.byKey(const ValueKey<String>('reader_bookmark_edit_4')),
          );
          await tester.pumpAndSettle();
          await tester.enterText(
            find.byKey(const ValueKey<String>('reader_bookmark_note_input')),
            '高能分镜',
          );
          await tester.tap(
            find.byKey(const ValueKey<String>('reader_bookmark_note_save')),
          );
          await _flushIo(tester);
          await tester.pumpAndSettle();
          expect(find.text('高能分镜'), findsOneWidget);

          // Jump to bookmarked page 2 (index 1).
          await tester.tap(
            find.byKey(const ValueKey<String>('reader_bookmark_row_1')),
          );
          await _flushIo(tester);
          await tester.pumpAndSettle();
          expect(find.text('2/10'), findsOneWidget);

          // Reopen sheet via long-press on bookmark toggle and verify return-to-progress chip.
          await tester.longPress(toggleFinder);
          await _flushIo(tester);
          await tester.pumpAndSettle();

          final returnChip = find.byKey(
            const ValueKey<String>('reader_bookmark_return_chip'),
          );
          expect(returnChip, findsOneWidget);
          expect(find.text('返回原进度 · 第 5 页'), findsOneWidget);

          // Delete page 2 bookmark from sheet.
          await tester.tap(
            find.byKey(const ValueKey<String>('reader_bookmark_delete_1')),
          );
          await _flushIo(tester);
          await tester.pumpAndSettle();
          expect(
            find.byKey(const ValueKey<String>('reader_bookmark_row_1')),
            findsNothing,
          );

          // Tap return-to-progress chip to jump back to page 5 (index 4).
          await tester.tap(returnChip);
          await _flushIo(tester);
          await tester.pumpAndSettle();
          expect(find.text('5/10'), findsOneWidget);

          // Zero overflow errors on 360x640 narrow viewport.
          expect(tester.takeException(), isNull);
        } finally {
          await teardownStorage(tester);
        }
      },
    );
  });
}
