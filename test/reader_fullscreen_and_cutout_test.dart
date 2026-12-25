import 'dart:io';

import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/android_version.dart';
import 'package:wnacg/configs/appearance.dart';
import 'package:wnacg/configs/config_reload.dart';
import 'package:wnacg/configs/host.dart';
import 'package:wnacg/configs/no_reader_anime.dart';
import 'package:wnacg/configs/reader_display_cutout.dart';
import 'package:wnacg/screens/comic_reader_screen.dart';
import 'package:wnacg/screens/components/images.dart'
    show clearResolvedImageMemoryCache;
import 'package:wnacg/screens/settings_screen.dart';

final class _BlockAllHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw const SocketException('Offline test forbids HTTP.');
  }
}

ComicSimple _sampleComic(int id) => ComicSimple(
  id: id,
  title: '全屏与挖孔测试 $id',
  cover: 'wnacg-download://cover-$id',
  favouriteId: 0,
);

ComicPagesResult _samplePages() => ComicPagesResult(
  pages: const <ComicPage>[
    ComicPage(caption: 'Page 1', url: 'wnacg-download://page-1'),
    ComicPage(caption: 'Page 2', url: 'wnacg-download://page-2'),
  ],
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

  const methodsChannel = MethodChannel('methods');
  final tempDirs = <Directory>[];
  HttpOverrides? previousOverrides;

  Future<void> setupFreshStorage([WidgetTester? tester]) async {
    Future<void> init() async {
      final dir = await Directory.systemTemp.createTemp('wnacg_cutout_test_');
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
      await setReaderFullscreen(true);
      await setReaderShowInCutout(true);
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

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    debugAndroidVersionOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(methodsChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });

  group('Reader fullscreen & display cutout config', () {
    test('defaults to true and persists across re-init', () async {
      await setupFreshStorage();
      try {
        expect(readerFullscreen, isTrue);
        expect(readerShowInCutout, isTrue);

        await setReaderFullscreen(false);
        await setReaderShowInCutout(false);
        readerFullscreenNotifier.value = true;
        readerShowInCutoutNotifier.value = true;

        await initReaderFullscreen();
        await initReaderShowInCutout();
        expect(readerFullscreen, isFalse);
        expect(readerShowInCutout, isFalse);
      } finally {
        await teardownStorage();
      }
    });
  });

  group('Reader fullscreen & Android cutout runtime behavior', () {
    testWidgets(
      'disabling 全屏阅读 keeps system overlays visible when toolbar hides',
      (tester) async {
        await setupFreshStorage(tester);
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        debugAndroidVersionOverride = 34;
        try {
          final overlayCalls = <List<dynamic>>[];
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(SystemChannels.platform, (call) async {
                if (call.method == 'SystemChrome.setEnabledSystemUIOverlays') {
                  overlayCalls.add(List<dynamic>.from(call.arguments as List));
                }
                return null;
              });

          await tester.runAsync(() async {
            await setReaderFullscreen(false);
          });

          await tester.pumpWidget(
            MaterialApp(
              home: ComicReaderScreen(
                comic: _sampleComic(901),
                fullScreenOnInit: false,
                loadResult: () async => _samplePages(),
              ),
            ),
          );
          await _flushIo(tester);
          await tester.pumpAndSettle();

          // Hide reader toolbar via fullscreen button in bottom bar.
          await tester.tap(find.byTooltip('全屏'));
          await tester.pumpAndSettle();

          // Toolbar hides, but system bars remain visible (overlays non-empty).
          expect(find.byType(AppBar), findsNothing);
          expect(overlayCalls, isNotEmpty);
          expect(overlayCalls.last, isNotEmpty);
        } finally {
          debugDefaultTargetPlatformOverride = null;
          debugAndroidVersionOverride = null;
          await teardownStorage(tester);
        }
      },
    );

    testWidgets(
      'toggling 在挖孔区域显示内容 invokes androidSetDisplayCutoutMode and restores shortEdges on exit',
      (tester) async {
        await setupFreshStorage(tester);
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        debugAndroidVersionOverride = 33;
        try {
          final cutoutCalls = <bool>[];
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(methodsChannel, (call) async {
                if (call.method == 'androidSetDisplayCutoutMode') {
                  cutoutCalls.add(
                    (call.arguments as Map)['showInCutout'] as bool,
                  );
                }
                return null;
              });

          await tester.pumpWidget(
            MaterialApp(
              home: ComicReaderScreen(
                comic: _sampleComic(902),
                fullScreenOnInit: false,
                loadResult: () async => _samplePages(),
              ),
            ),
          );
          await _flushIo(tester);
          await tester.pumpAndSettle();
          expect(cutoutCalls, isNotEmpty);
          expect(cutoutCalls.last, isTrue);

          await tester.tap(find.byTooltip('更多'));
          await tester.pumpAndSettle();

          final cutoutTile = find.byKey(
            const ValueKey<String>('reader_setting_display_cutout'),
          );
          await _scrollSettingsUntilVisible(tester, cutoutTile);
          expect(cutoutTile, findsOneWidget);
          await tester.tap(
            find.descendant(of: cutoutTile, matching: find.byType(Switch)),
          );
          await _flushIo(tester);
          await tester.pumpAndSettle();

          expect(readerShowInCutout, isFalse);
          expect(cutoutCalls.last, isFalse);

          // Leaving reader restores shortEdges (showInCutout: true).
          await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
          await tester.pumpAndSettle();
          expect(cutoutCalls.last, isTrue);
        } finally {
          debugDefaultTargetPlatformOverride = null;
          debugAndroidVersionOverride = null;
          await teardownStorage(tester);
        }
      },
    );

    testWidgets(
      'SettingsScreen reading category hides cutout toggle below API 28 and shows it on API 28+',
      (tester) async {
        await setupFreshStorage(tester);
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        try {
          debugAndroidVersionOverride = 27;
          await tester.pumpWidget(
            const MaterialApp(
              home: SettingsCategoryScreen(category: SettingsCategory.reading),
            ),
          );
          await tester.pumpAndSettle();

          final fullscreenTile = find.byKey(
            const ValueKey<String>('settings_reader_fullscreen'),
          );
          await _scrollSettingsUntilVisible(tester, fullscreenTile);
          expect(fullscreenTile, findsOneWidget);
          expect(
            find.byKey(
              const ValueKey<String>('settings_reader_display_cutout'),
            ),
            findsNothing,
          );

          debugAndroidVersionOverride = 28;
          await tester.pumpWidget(
            const MaterialApp(
              home: SettingsCategoryScreen(
                key: ValueKey<String>('api28'),
                category: SettingsCategory.reading,
              ),
            ),
          );
          await tester.pumpAndSettle();

          final cutoutTile = find.byKey(
            const ValueKey<String>('settings_reader_display_cutout'),
          );
          await _scrollSettingsUntilVisible(tester, cutoutTile);
          expect(cutoutTile, findsOneWidget);
        } finally {
          debugDefaultTargetPlatformOverride = null;
          debugAndroidVersionOverride = null;
          await teardownStorage(tester);
        }
      },
    );
  });
}
