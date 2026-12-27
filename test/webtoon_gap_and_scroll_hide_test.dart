import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:wnacg/backend/portable_property_registry.dart';
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/configs/appearance.dart';
import 'package:wnacg/configs/config_reload.dart';
import 'package:wnacg/configs/host.dart';
import 'package:wnacg/configs/no_reader_anime.dart';
import 'package:wnacg/configs/reader_controller_type.dart';
import 'package:wnacg/configs/reader_direction.dart';
import 'package:wnacg/configs/reader_type.dart';
import 'package:wnacg/configs/webtoon_reading_options.dart';
import 'package:wnacg/screens/comic_reader_screen.dart';
import 'package:wnacg/screens/components/images.dart'
    show clearResolvedImageMemoryCache;

final class _BlockAllHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw const SocketException('Offline test forbids HTTP.');
  }
}

ComicSimple _sampleComic(int id) => ComicSimple(
  id: id,
  title: '测试漫画 $id',
  cover: 'wnacg-download://cover-$id',
  favouriteId: 0,
);

ComicPagesResult _samplePages(int count) => ComicPagesResult(
  pages: List<ComicPage>.generate(
    count,
    (index) => ComicPage(
      caption: 'Page ${index + 1}',
      url: 'wnacg-download://page-$index',
    ),
  ),
);

Future<void> _flushIo(WidgetTester tester) async {
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 60)),
  );
  await tester.pump();
}

Future<void> _scrollSettingsUntilVisible(
  WidgetTester tester,
  Finder target,
) async {
  final listView = find.descendant(
    of: find.byType(ListView),
    matching: find.byType(Scrollable),
  );
  await tester.scrollUntilVisible(target, 180, scrollable: listView.last);
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final tempDirs = <Directory>[];
  HttpOverrides? previousOverrides;

  Future<void> setupFreshStorage([WidgetTester? tester]) async {
    Future<void> init() async {
      final dir = await Directory.systemTemp.createTemp('wnacg_webtoon_gap_');
      tempDirs.add(dir);
      await initStorage(root: p.join(dir.path, 'storage'));
      await initHost();
      await initRestorablePreferenceConfigs();
      await setNoReaderAnime(true);
      await loadAppearance();
      await saveReduceAnimations(true);
    }

    if (tester != null) {
      await tester.runAsync(init);
    } else {
      await init();
    }
  }

  Future<void> teardownStorage([WidgetTester? tester]) async {
    Future<void> close() async {
      await setWebToonPageGap(WebToonPageGap.none);
      await setWebToonScrollHideToolbar(WebToonScrollHideToolbar.off);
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

  group('WebToon page gap & scroll-hide config', () {
    test(
      'defaults, extents, thresholds, persistence, and backup registry',
      () async {
        await setupFreshStorage();
        try {
          expect(currentWebToonPageGap, WebToonPageGap.none);
          expect(webtoonPageGapExtent, 0.0);
          expect(webtoonPageGapExtentFor(WebToonPageGap.small), 8.0);
          expect(webtoonPageGapExtentFor(WebToonPageGap.medium), 16.0);
          expect(webtoonPageGapExtentFor(WebToonPageGap.large), 24.0);

          expect(currentWebToonScrollHideToolbar, WebToonScrollHideToolbar.off);
          expect(webtoonScrollHideToolbarThreshold, isNull);
          expect(
            webtoonScrollHideToolbarThresholdFor(WebToonScrollHideToolbar.low),
            120.0,
          );
          expect(
            webtoonScrollHideToolbarThresholdFor(
              WebToonScrollHideToolbar.medium,
            ),
            64.0,
          );
          expect(
            webtoonScrollHideToolbarThresholdFor(WebToonScrollHideToolbar.high),
            28.0,
          );

          expect(portableSettingsKeys, contains(webtoonPageGapProperty));
          expect(
            portableSettingsKeys,
            contains(webtoonScrollHideToolbarProperty),
          );

          await setWebToonPageGap(WebToonPageGap.medium);
          await setWebToonScrollHideToolbar(WebToonScrollHideToolbar.high);
          webtoonPageGapNotifier.value = WebToonPageGap.none;
          webtoonScrollHideToolbarNotifier.value = WebToonScrollHideToolbar.off;

          await initWebToonPageGap();
          await initWebToonScrollHideToolbar();
          expect(currentWebToonPageGap, WebToonPageGap.medium);
          expect(
            currentWebToonScrollHideToolbar,
            WebToonScrollHideToolbar.high,
          );
        } finally {
          await teardownStorage();
        }
      },
    );
  });

  group('WebToon page gap & scroll-hide widget behavior', () {
    testWidgets(
      'applies trailing gap between pages with zero gap on final page',
      (tester) async {
        await setupFreshStorage(tester);
        try {
          await tester.runAsync(() async {
            await methods.saveProperty(
              k: 'readerDirection',
              v: ReaderDirection.topToBottom.toString(),
            );
            await methods.saveProperty(
              k: 'readerType',
              v: ReaderType.webtoon.toString(),
            );
            await methods.saveProperty(
              k: 'reader_controller_type',
              v: ReaderControllerType.controller.toString(),
            );
            await initReaderDirection();
            await initReaderType();
            await initReaderControllerType();
            await setWebToonPageGap(WebToonPageGap.medium);
          });

          await tester.pumpWidget(
            MaterialApp(
              home: ComicReaderScreen(
                comic: _sampleComic(701),
                fullScreenOnInit: false,
                loadResult: () async => _samplePages(3),
              ),
            ),
          );
          await _flushIo(tester);
          await tester.pumpAndSettle();

          final gap0 = tester.widget<Padding>(
            find.byKey(const ValueKey<String>('webtoon_page_gap_0')),
          );
          expect(gap0.padding, const EdgeInsets.only(bottom: 16.0));
          expect(
            find.byKey(const ValueKey<String>('webtoon_page_gap_2')),
            findsNothing,
          );
        } finally {
          await teardownStorage(tester);
        }
      },
    );

    testWidgets(
      'dismisses open toolbar on user drag threshold and never opens hidden toolbar on scroll',
      (tester) async {
        await setupFreshStorage(tester);
        try {
          await tester.runAsync(() async {
            await methods.saveProperty(
              k: 'readerDirection',
              v: ReaderDirection.topToBottom.toString(),
            );
            await methods.saveProperty(
              k: 'readerType',
              v: ReaderType.webtoon.toString(),
            );
            await methods.saveProperty(
              k: 'reader_controller_type',
              v: ReaderControllerType.controller.toString(),
            );
            await initReaderDirection();
            await initReaderType();
            await initReaderControllerType();
            await setWebToonScrollHideToolbar(WebToonScrollHideToolbar.high);
          });

          await tester.pumpWidget(
            MaterialApp(
              home: ComicReaderScreen(
                comic: _sampleComic(702),
                fullScreenOnInit: false,
                loadResult: () async => _samplePages(6),
              ),
            ),
          );
          await _flushIo(tester);
          await tester.pumpAndSettle();

          // Toolbar starts visible.
          expect(find.byType(AppBar), findsOneWidget);

          // Dragging vertically past 28 dp dismisses toolbar.
          await tester.drag(
            find.byType(ComicReaderScreen),
            const Offset(0, -80),
          );
          await tester.pumpAndSettle();
          expect(find.byType(AppBar), findsNothing);

          // Further scrolling while hidden must never re-open toolbar.
          await tester.drag(
            find.byType(ComicReaderScreen),
            const Offset(0, -100),
          );
          await tester.pumpAndSettle();
          expect(find.byType(AppBar), findsNothing);
        } finally {
          await teardownStorage(tester);
        }
      },
    );

    testWidgets(
      '_SettingPanel shows WebToon gap/scroll-hide tiles in continuous mode and hides them in gallery mode',
      (tester) async {
        await setupFreshStorage(tester);
        try {
          await tester.runAsync(() async {
            await methods.saveProperty(
              k: 'readerDirection',
              v: ReaderDirection.topToBottom.toString(),
            );
            await methods.saveProperty(
              k: 'readerType',
              v: ReaderType.webtoon.toString(),
            );
            await initReaderDirection();
            await initReaderType();
          });

          await tester.pumpWidget(
            MaterialApp(
              home: ComicReaderScreen(
                comic: _sampleComic(703),
                fullScreenOnInit: false,
                loadResult: () async => _samplePages(3),
              ),
            ),
          );
          await _flushIo(tester);
          await tester.pumpAndSettle();

          await tester.tap(find.byTooltip('更多'));
          await tester.pumpAndSettle();

          final gapTile = find.byKey(
            const ValueKey<String>('reader_setting_webtoon_page_gap'),
          );
          final scrollHideTile = find.byKey(
            const ValueKey<String>(
              'reader_setting_webtoon_scroll_hide_toolbar',
            ),
          );
          await _scrollSettingsUntilVisible(tester, gapTile);
          expect(gapTile, findsOneWidget);
          await tester.tap(
            find.byKey(const ValueKey<String>('reader_setting_tab_controls')),
          );
          await tester.pumpAndSettle();
          await _scrollSettingsUntilVisible(tester, scrollHideTile);
          expect(scrollHideTile, findsOneWidget);

          Navigator.of(tester.element(scrollHideTile)).pop();
          await tester.pumpAndSettle();

          // Switch to paged gallery mode and confirm continuous-scroll tiles are hidden.
          await tester.runAsync(() async {
            await methods.saveProperty(
              k: 'readerDirection',
              v: ReaderDirection.leftToRight.toString(),
            );
            await methods.saveProperty(
              k: 'readerType',
              v: ReaderType.gallery.toString(),
            );
            await initReaderDirection();
            await initReaderType();
          });

          await tester.pumpWidget(
            MaterialApp(
              home: ComicReaderScreen(
                comic: _sampleComic(704),
                fullScreenOnInit: false,
                loadResult: () async => _samplePages(3),
              ),
            ),
          );
          await _flushIo(tester);
          await tester.pumpAndSettle();

          await tester.tap(find.byTooltip('更多'));
          await tester.pumpAndSettle();
          expect(gapTile, findsNothing);
          expect(scrollHideTile, findsNothing);
        } finally {
          await teardownStorage(tester);
        }
      },
    );
  });
}
