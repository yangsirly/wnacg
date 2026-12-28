import 'dart:io';

import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:photo_view/photo_view_gallery.dart';
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/configs/app_orientation.dart';
import 'package:wnacg/configs/appearance.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/drag_region_lock.dart';
import 'package:wnacg/configs/full_screen_page_number.dart';
import 'package:wnacg/configs/gesture_speed.dart';
import 'package:wnacg/configs/host.dart';
import 'package:wnacg/configs/no_reader_anime.dart';
import 'package:wnacg/configs/reader_background.dart';
import 'package:wnacg/configs/reader_chapter_transition.dart';
import 'package:wnacg/configs/reader_controller_type.dart';
import 'package:wnacg/configs/reader_dim_overlay.dart';
import 'package:wnacg/configs/reader_direction.dart';
import 'package:wnacg/configs/reader_keep_screen_on.dart';
import 'package:wnacg/configs/reader_orientation.dart';
import 'package:wnacg/configs/reader_scroll_by_screen_percentage.dart';
import 'package:wnacg/configs/reader_side_inset.dart';
import 'package:wnacg/configs/reader_slider_position.dart';
import 'package:wnacg/configs/reader_two_page_direction.dart';
import 'package:wnacg/configs/reader_type.dart';
import 'package:wnacg/configs/reader_wheel.dart';
import 'package:wnacg/configs/reader_zoom_scale.dart';
import 'package:wnacg/configs/two_page_direction.dart';
import 'package:wnacg/configs/volume_controller.dart';
import 'package:wnacg/configs/webtoon_scroll_mode.dart';
import 'package:wnacg/screens/comic_reader_screen.dart';
import 'package:wnacg/screens/components/images.dart'
    show ReaderPageLoading, buildError, clearResolvedImageMemoryCache;

final class _BlockAllHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw const SocketException('Offline test forbids HTTP.');
  }
}

Future<void> _initAllReaderConfigs({
  ReaderType readerType = ReaderType.gallery,
  ReaderDirection direction = ReaderDirection.leftToRight,
  ReaderControllerType controllerType = ReaderControllerType.controller,
  bool keepScreenOn = true,
  ReaderBackgroundColor background = ReaderBackgroundColor.black,
  bool dimEnabled = false,
  double dimOpacity = readerDimOverlayDefaultOpacity,
  bool dimWarm = false,
  bool enableVolume = false,
  bool invertVolume = false,
  AppOrientation orientation = AppOrientation.normal,
}) async {
  await methods.saveProperty(k: 'readerType', v: readerType.toString());
  await methods.saveProperty(k: 'readerDirection', v: direction.toString());
  await methods.saveProperty(
    k: 'reader_controller_type',
    v: controllerType.toString(),
  );
  await methods.saveProperty(
    k: 'reader_slider_position',
    v: ReaderSliderPosition.bottom.toString(),
  );
  await methods.saveProperty(
    k: readerKeepScreenOnProperty,
    v: keepScreenOn ? 'true' : 'false',
  );
  await methods.saveProperty(k: readerBackgroundProperty, v: background.name);
  await methods.saveProperty(
    k: readerDimOverlayEnabledProperty,
    v: dimEnabled ? 'true' : 'false',
  );
  await methods.saveProperty(
    k: readerDimOverlayOpacityProperty,
    v: dimOpacity.toStringAsFixed(2),
  );
  await methods.saveProperty(
    k: readerDimOverlayWarmProperty,
    v: dimWarm ? 'true' : 'false',
  );
  await methods.saveProperty(
    k: 'volumeController',
    v: enableVolume ? 'true' : 'false',
  );
  await methods.saveProperty(
    k: 'volumeControllerInvert',
    v: invertVolume ? 'true' : 'false',
  );
  await methods.saveProperty(k: 'appOrientation', v: orientation.toString());

  await initHost();
  await initReaderControllerType();
  await initReaderDirection();
  await initReaderSliderPosition();
  await initReaderType();
  await initWebToonScrollMode();
  await initReaderScrollByScreenPercentage();
  await initReaderZoomScale();
  await initReaderSideInset();
  await initReaderWheel();
  await initDragRegionLock();
  await initGestureSpeed();
  await initFullScreenPageNumber();
  await initTwoPageDirection();
  await initReaderTwoPageDirection();
  await initVolumeController();
  await initReaderKeepScreenOn();
  await initReaderBackground();
  await initReaderShowChapterTransition();
  await initReaderDimOverlay();
  await initAppOrientation();
  await initNoReaderAnime();
  await setNoReaderAnime(true);
  await loadAppearance();
  await saveReduceAnimations(true);
  await initContentConvert();
}

ComicSimple _sampleComic([int id = 9001]) => ComicSimple(
  id: id,
  title: 'Test Comic $id',
  cover: 'wnacg-download://cover-$id',
  favouriteId: 0,
);

ComicPagesResult _samplePages([int count = 4]) => ComicPagesResult(
  pages: List<ComicPage>.generate(
    count,
    (index) => ComicPage(
      url: 'wnacg-download://page-$index',
      caption: 'Page ${index + 1}',
    ),
  ),
);

Future<void> _flushIo(WidgetTester tester) async {
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 60)),
  );
  await tester.pump();
}

Future<void> _openSettingsSheet(WidgetTester tester) async {
  await tester.tap(find.byTooltip('更多'));
  await tester.pumpAndSettle();
}

Future<void> _scrollSettingsUntilVisible(
  WidgetTester tester,
  Finder target,
) async {
  const tabKeys = <String>[
    'reader_setting_tab_layout',
    'reader_setting_tab_display',
    'reader_setting_tab_controls',
  ];
  for (var i = 0; i < tabKeys.length; i++) {
    final listView = find.descendant(
      of: find.byType(ListView),
      matching: find.byType(Scrollable),
    );
    try {
      await tester.scrollUntilVisible(
        target,
        180,
        scrollable: listView.last,
        maxScrolls: 20,
      );
      await tester.pumpAndSettle();
      return;
    } catch (_) {
      if (i + 1 < tabKeys.length) {
        final nextTab = find.byKey(ValueKey<String>(tabKeys[i + 1]));
        if (nextTab.evaluate().isNotEmpty) {
          await tester.tap(nextTab);
          await tester.pumpAndSettle();
        }
      }
    }
  }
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
      final dir = await Directory.systemTemp.createTemp('wnacg_live_controls_');
      tempDirs.add(dir);
      await initStorage(root: p.join(dir.path, 'storage'));
      await _initAllReaderConfigs();
    }

    if (tester != null) {
      await tester.runAsync(init);
    } else {
      await init();
    }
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

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('methods'), null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockStreamHandler(const EventChannel('volume_button'), null);
  });

  group('Keep-screen-on channel and lifecycle', () {
    test('defaults to enabled when unset and persists changes', () async {
      await setupFreshStorage();
      try {
        await db.delete(
          'properties',
          where: 'k = ?',
          whereArgs: <Object>[readerKeepScreenOnProperty],
        );
        await initReaderKeepScreenOn();
        expect(readerKeepScreenOn, isTrue);

        await setReaderKeepScreenOn(false);
        expect(readerKeepScreenOn, isFalse);

        await initReaderKeepScreenOn();
        expect(readerKeepScreenOn, isFalse);

        await setReaderKeepScreenOn(true);
        await initReaderKeepScreenOn();
        expect(readerKeepScreenOn, isTrue);
      } finally {
        await teardownStorage();
      }
    });

    test(
      'methods.setKeepScreenOn invokes channel on Android/iOS and no-ops on desktop',
      () async {
        final calls = <MethodCall>[];
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(const MethodChannel('methods'), (
              call,
            ) async {
              calls.add(call);
              return null;
            });

        debugDefaultTargetPlatformOverride = TargetPlatform.linux;
        await methods.setKeepScreenOn(true);
        expect(calls, isEmpty);

        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        await methods.setKeepScreenOn(true);
        await methods.setKeepScreenOn(false);

        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        await methods.setKeepScreenOn(true);
        await methods.setKeepScreenOn(false);

        expect(calls.length, 4);
        expect(calls[0].method, 'keepScreenOn');
        expect(calls[0].arguments, <String, dynamic>{'flag': true});
        expect(calls[1].arguments, <String, dynamic>{'flag': false});
        expect(calls[2].arguments, <String, dynamic>{'flag': true});
        expect(calls[3].arguments, <String, dynamic>{'flag': false});
      },
    );

    testWidgets(
      'ComicReaderScreen enables keep-screen-on, releases on pause/dispose, and clears on load failure',
      (tester) async {
        await setupFreshStorage(tester);
        try {
          debugDefaultTargetPlatformOverride = TargetPlatform.android;
          final flags = <bool>[];
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(const MethodChannel('methods'), (
                call,
              ) async {
                if (call.method == 'keepScreenOn') {
                  flags.add((call.arguments as Map)['flag'] == true);
                }
                return null;
              });

          await tester.pumpWidget(
            MaterialApp(
              home: ComicReaderScreen(
                comic: _sampleComic(101),
                loadResult: () async => _samplePages(),
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(flags, <bool>[true]);
          expect(debugKeepScreenOnCount, 1);

          // App pause clears keep-screen-on immediately.
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.paused,
          );
          await tester.pump();
          expect(flags, <bool>[true, false]);
          expect(debugKeepScreenOnCount, 0);

          // App resume re-enables keep-screen-on.
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          await tester.pump();
          expect(flags, <bool>[true, false, true]);
          expect(debugKeepScreenOnCount, 1);

          // Toggling off inside _SettingPanel clears keep-screen-on immediately.
          await _openSettingsSheet(tester);
          final keepOnTile = find.byKey(
            const ValueKey<String>('reader_setting_keep_screen_on'),
          );
          await _scrollSettingsUntilVisible(tester, keepOnTile);
          await tester.tap(
            find.descendant(of: keepOnTile, matching: find.byType(Switch)),
          );
          await _flushIo(tester);

          expect(readerKeepScreenOn, isFalse);
          expect(flags, <bool>[true, false, true, false]);
          expect(debugKeepScreenOnCount, 0);

          // Toggling back on re-acquires keep-screen-on.
          await tester.tap(
            find.descendant(of: keepOnTile, matching: find.byType(Switch)),
          );
          await _flushIo(tester);
          expect(readerKeepScreenOn, isTrue);
          expect(flags, <bool>[true, false, true, false, true]);
          expect(debugKeepScreenOnCount, 1);

          // Close sheet and dispose reader -> clears flag cleanly.
          await tester.tapAt(const Offset(10, 10));
          await tester.pumpAndSettle();
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pumpAndSettle();

          expect(flags, <bool>[true, false, true, false, true, false]);
          expect(debugKeepScreenOnCount, 0);

          // Load failure still clears keep-screen-on on dispose.
          flags.clear();
          await tester.pumpWidget(
            MaterialApp(
              home: ComicReaderScreen(
                comic: _sampleComic(102),
                loadResult: () => Future<ComicPagesResult>.error(
                  Exception('simulated load failure'),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(flags, <bool>[true]);

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pumpAndSettle();
          expect(flags, <bool>[true, false]);
          expect(debugKeepScreenOnCount, 0);
        } finally {
          debugDefaultTargetPlatformOverride = null;
          await teardownStorage(tester);
        }
      },
    );
  });

  group('Reader background color', () {
    test('persists Black, Gray, White, and Automatic across re-init', () async {
      await setupFreshStorage();
      try {
        for (final mode in ReaderBackgroundColor.values) {
          await setReaderBackground(mode);
          await initReaderBackground();
          expect(currentReaderBackground, mode);
        }
      } finally {
        await teardownStorage();
      }
    });

    testWidgets(
      'selecting background colors in _SettingPanel updates reader canvas immediately and syncs with Settings',
      (tester) async {
        await setupFreshStorage(tester);
        try {
          const customLightBg = Color(0xFFF3EFE6);
          await tester.pumpWidget(
            MaterialApp(
              theme: ThemeData.light().copyWith(
                scaffoldBackgroundColor: customLightBg,
              ),
              home: Column(
                children: [
                  SizedBox(
                    height: 72,
                    child: Material(child: readerBackgroundSetting()),
                  ),
                  Expanded(
                    child: ComicReaderScreen(
                      comic: _sampleComic(201),
                      loadResult: () async => _samplePages(),
                    ),
                  ),
                ],
              ),
            ),
          );
          await tester.pumpAndSettle();

          Scaffold readerScaffold() =>
              tester.widgetList<Scaffold>(find.byType(Scaffold)).last;

          expect(readerScaffold().backgroundColor, Colors.black);

          // Open _SettingPanel and switch to Gray.
          await _openSettingsSheet(tester);
          final bgTile = find.byKey(
            const ValueKey<String>('reader_setting_background'),
          );
          await _scrollSettingsUntilVisible(tester, bgTile);
          await tester.tap(bgTile);
          await tester.pumpAndSettle();
          await tester.tap(find.text('灰色'));
          await _flushIo(tester);
          await tester.pumpAndSettle();

          expect(currentReaderBackground, ReaderBackgroundColor.gray);
          expect(readerScaffold().backgroundColor, readerBackgroundGrayColor);
          expect(
            find.descendant(
              of: find.byKey(
                const ValueKey<String>('settings_reader_background'),
              ),
              matching: find.text('灰色'),
            ),
            findsOneWidget,
          );

          // Switch to White.
          await tester.tap(bgTile);
          await tester.pumpAndSettle();
          await tester.tap(find.text('纯白'));
          await _flushIo(tester);
          await tester.pumpAndSettle();
          expect(readerScaffold().backgroundColor, Colors.white);

          // Switch to Automatic (matches Theme.scaffoldBackgroundColor).
          await tester.tap(bgTile);
          await tester.pumpAndSettle();
          await tester.tap(find.text('跟随主题'));
          await _flushIo(tester);
          await tester.pumpAndSettle();
          expect(readerScaffold().backgroundColor, customLightBg);

          // Persistence across restart.
          await tester.runAsync(initReaderBackground);
          expect(currentReaderBackground, ReaderBackgroundColor.automatic);
        } finally {
          await teardownStorage(tester);
        }
      },
    );
  });

  group('Software dim overlay', () {
    test(
      'persists enabled and opacity across re-init with neutral tint',
      () async {
        await setupFreshStorage();
        try {
          await setReaderDimOverlayEnabled(true);
          await commitReaderDimOverlayOpacity(0.55);

          await initReaderDimOverlay();
          expect(readerDimOverlayEnabled, isTrue);
          expect(readerDimOverlayOpacity, closeTo(0.55, 1e-6));
          expect(
            resolveReaderDimOverlayColor(),
            Colors.black.withValues(alpha: 0.55),
          );
        } finally {
          await teardownStorage();
        }
      },
    );

    testWidgets(
      'dim overlay renders below HUD, stays non-blocking, and updates live via _SettingPanel',
      (tester) async {
        await setupFreshStorage(tester);
        try {
          await tester.pumpWidget(
            MaterialApp(
              home: ComicReaderScreen(
                comic: _sampleComic(301),
                loadResult: () async => _samplePages(),
              ),
            ),
          );
          await tester.pumpAndSettle();

          final overlayFinder = find.byKey(
            const ValueKey<String>('reader_dim_overlay'),
          );
          expect(overlayFinder, findsNothing);

          // Open _SettingPanel and enable dim overlay.
          await _openSettingsSheet(tester);
          final dimSwitchTile = find.byKey(
            const ValueKey<String>('reader_setting_dim_enabled'),
          );
          await _scrollSettingsUntilVisible(tester, dimSwitchTile);
          await tester.tap(
            find.descendant(of: dimSwitchTile, matching: find.byType(Switch)),
          );
          await _flushIo(tester);

          expect(overlayFinder, findsOneWidget);
          final initialOverlay = tester.widget<ColoredBox>(overlayFinder);
          expect(
            initialOverlay.color,
            Colors.black.withValues(alpha: readerDimOverlayDefaultOpacity),
          );

          // Verify IgnorePointer wraps the dim overlay so touches pass through.
          final ignorePointerFinder = find.ancestor(
            of: overlayFinder,
            matching: find.byType(IgnorePointer),
          );
          expect(ignorePointerFinder, findsWidgets);
          expect(
            tester.widget<IgnorePointer>(ignorePointerFinder.first).ignoring,
            isTrue,
          );

          // Adjust opacity via slider preview + commit.
          final opacityTile = find.byKey(
            const ValueKey<String>('reader_setting_dim_opacity'),
          );
          await _scrollSettingsUntilVisible(tester, opacityTile);
          final slider = tester.widget<Slider>(
            find.descendant(of: opacityTile, matching: find.byType(Slider)),
          );
          slider.onChanged!(0.60);
          await tester.pump();
          expect(
            tester.widget<ColoredBox>(overlayFinder).color,
            Colors.black.withValues(alpha: 0.60),
          );
          slider.onChangeEnd!(0.60);
          await _flushIo(tester);

          // Duplicate warm toggle under dim overlay is removed.
          expect(
            find.byKey(const ValueKey<String>('reader_setting_dim_warm')),
            findsNothing,
          );
          expect(find.text('暖色调护眼'), findsNothing);

          // Close sheet and verify HUD controls (AppBar '更多' button) remain tappable.
          await tester.tapAt(const Offset(10, 10));
          await tester.pumpAndSettle();

          // Verify layering: in the controller Stack, dim overlay precedes the HUD bar.
          final controllerStack = tester.widget<Stack>(
            find
                .ancestor(of: overlayFinder, matching: find.byType(Stack))
                .first,
          );
          expect(controllerStack.children.length, 4);
          // Viewer, dim overlay, non-interactive e-ink flash, HUD bar.
          expect(controllerStack.children[1], isA<Positioned>());
          final flash = controllerStack.children[2] as Positioned;
          expect((flash.child as IgnorePointer).ignoring, isTrue);
          expect(controllerStack.children[3], isA<Column>());

          // Re-opening '更多' confirms HUD is not blocked by dim overlay.
          await tester.tap(find.byTooltip('更多'));
          await tester.pumpAndSettle();
          expect(find.text('阅读方向'), findsOneWidget);
        } finally {
          await teardownStorage(tester);
        }
      },
    );
  });

  group('Reactive volume-key paging and inversion', () {
    testWidgets(
      'toggling volume-key paging in _SettingPanel updates listener live with balanced ref counts and supports inversion',
      (tester) async {
        await setupFreshStorage(tester);
        try {
          debugDefaultTargetPlatformOverride = TargetPlatform.android;
          var streamListenCount = 0;
          var streamCancelCount = 0;
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockStreamHandler(
                const EventChannel('volume_button'),
                MockStreamHandler.inline(
                  onListen: (arguments, events) {
                    streamListenCount++;
                  },
                  onCancel: (arguments) {
                    streamCancelCount++;
                  },
                ),
              );

          await tester.pumpWidget(
            MaterialApp(
              home: Column(
                children: [
                  SizedBox(
                    height: 60,
                    child: Material(child: volumeControllerSetting()),
                  ),
                  Expanded(
                    child: ComicReaderScreen(
                      comic: _sampleComic(401),
                      loadResult: () async => _samplePages(5),
                    ),
                  ),
                ],
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(debugVolumeListenCount, 0);
          expect(streamListenCount, 0);
          expect(find.text('1/5'), findsOneWidget);

          // Enable volume-key paging inside _SettingPanel.
          await _openSettingsSheet(tester);
          final volumeTile = find.byKey(
            const ValueKey<String>('reader_setting_volume_controller'),
          );
          await _scrollSettingsUntilVisible(tester, volumeTile);
          await tester.tap(
            find.descendant(of: volumeTile, matching: find.byType(Switch)),
          );
          await _flushIo(tester);

          expect(volumeController, isTrue);
          expect(debugVolumeListenCount, 1);
          expect(streamListenCount, 1);
          expect(streamCancelCount, 0);

          // SettingsScreen tile stays synced.
          final globalSwitch = tester.widget<SwitchListTile>(
            find.byKey(const ValueKey<String>('settings_volume_controller')),
          );
          expect(globalSwitch.value, isTrue);

          // Toggle OFF then ON again -> ref count stays balanced.
          await tester.tap(
            find.descendant(of: volumeTile, matching: find.byType(Switch)),
          );
          await _flushIo(tester);
          expect(debugVolumeListenCount, 0);
          expect(streamCancelCount, 1);

          await tester.tap(
            find.descendant(of: volumeTile, matching: find.byType(Switch)),
          );
          await _flushIo(tester);
          expect(debugVolumeListenCount, 1);
          expect(streamListenCount, 2);

          // Close sheet and verify volume DOWN advances from page 1 -> 2.
          await tester.tapAt(const Offset(10, 10));
          await tester.pumpAndSettle();

          debugDispatchVolumeEvent('DOWN');
          await tester.pumpAndSettle();
          expect(find.text('2/5'), findsOneWidget);

          // Enable invert-volume-keys in _SettingPanel.
          await _openSettingsSheet(tester);
          final invertTile = find.byKey(
            const ValueKey<String>('reader_setting_volume_invert'),
          );
          await _scrollSettingsUntilVisible(tester, invertTile);
          await tester.tap(
            find.descendant(of: invertTile, matching: find.byType(Switch)),
          );
          await _flushIo(tester);
          expect(volumeControllerInvert, isTrue);

          // Close sheet: now volume DOWN goes backward (page 2 -> 1), UP goes forward (1 -> 2).
          await tester.tapAt(const Offset(10, 10));
          await tester.pumpAndSettle();

          debugDispatchVolumeEvent('DOWN');
          await tester.pumpAndSettle();
          expect(find.text('1/5'), findsOneWidget);

          debugDispatchVolumeEvent('UP');
          await tester.pumpAndSettle();
          expect(find.text('2/5'), findsOneWidget);

          // Disposing reader releases volume listener cleanly.
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pumpAndSettle();
          expect(debugVolumeListenCount, 0);
          expect(streamCancelCount, 2);
        } finally {
          debugDefaultTargetPlatformOverride = null;
          await teardownStorage(tester);
        }
      },
    );
  });

  group('Live orientation lock in _SettingPanel and Settings sync', () {
    test(
      'all six ReaderOrientation modes map to expected DeviceOrientation lists',
      () {
        expect(
          preferredOrientationsForReaderOrientation(ReaderOrientation.free),
          isEmpty,
        );
        expect(
          preferredOrientationsForReaderOrientation(ReaderOrientation.portrait),
          const <DeviceOrientation>[
            DeviceOrientation.portraitUp,
            DeviceOrientation.portraitDown,
          ],
        );
        expect(
          preferredOrientationsForReaderOrientation(
            ReaderOrientation.landscape,
          ),
          const <DeviceOrientation>[
            DeviceOrientation.landscapeLeft,
            DeviceOrientation.landscapeRight,
          ],
        );
        expect(
          preferredOrientationsForReaderOrientation(
            ReaderOrientation.lockedPortrait,
          ),
          const <DeviceOrientation>[DeviceOrientation.portraitUp],
        );
        expect(
          preferredOrientationsForReaderOrientation(
            ReaderOrientation.lockedLandscape,
          ),
          const <DeviceOrientation>[DeviceOrientation.landscapeLeft],
        );
        expect(
          preferredOrientationsForReaderOrientation(
            ReaderOrientation.reversePortrait,
          ),
          const <DeviceOrientation>[DeviceOrientation.portraitDown],
        );
      },
    );

    testWidgets(
      'changing orientation in _SettingPanel scopes to reader, leaves appOrientation untouched, and restores appOrientation on exit',
      (tester) async {
        await setupFreshStorage(tester);
        try {
          debugDefaultTargetPlatformOverride = TargetPlatform.android;
          await tester.runAsync(() async {
            await setAppOrientation(AppOrientation.portrait);
            await setReaderOrientation(ReaderOrientation.free);
          });
          final orientationCalls = <List<dynamic>>[];
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(SystemChannels.platform, (call) async {
                if (call.method == 'SystemChrome.setPreferredOrientations') {
                  orientationCalls.add(
                    List<dynamic>.from(call.arguments as List),
                  );
                }
                return null;
              });

          await tester.pumpWidget(
            MaterialApp(
              home: Column(
                children: [
                  SizedBox(
                    height: 72,
                    child: Material(child: appOrientationWidget()),
                  ),
                  Expanded(
                    child: ComicReaderScreen(
                      comic: _sampleComic(501),
                      loadResult: () async => _samplePages(),
                    ),
                  ),
                ],
              ),
            ),
          );
          await tester.pumpAndSettle();

          await _openSettingsSheet(tester);
          final orientationTile = find.byKey(
            const ValueKey<String>('reader_setting_orientation'),
          );
          await _scrollSettingsUntilVisible(tester, orientationTile);
          expect(find.byType(SimpleDialog), findsNothing);
          await tester.tap(
            find.descendant(of: orientationTile, matching: find.text('锁定横屏')),
          );
          await _flushIo(tester);
          await tester.pumpAndSettle();

          expect(currentReaderOrientation, ReaderOrientation.lockedLandscape);
          expect(currentAppOrientation, AppOrientation.portrait);
          expect(orientationCalls, isNotEmpty);
          expect(orientationCalls.last, <String>[
            'DeviceOrientation.landscapeLeft',
          ]);

          // Global appOrientationWidget remains untouched at portrait.
          expect(
            find.descendant(
              of: find.byKey(
                const ValueKey<String>('settings_app_orientation'),
              ),
              matching: find.text('竖屏'),
            ),
            findsOneWidget,
          );

          // Persisted across re-init.
          await tester.runAsync(initReaderOrientation);
          expect(currentReaderOrientation, ReaderOrientation.lockedLandscape);

          // Disposing reader restores global AppOrientation (portrait).
          await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
          await tester.pumpAndSettle();
          expect(orientationCalls.last, <String>[
            'DeviceOrientation.portraitUp',
            'DeviceOrientation.portraitDown',
          ]);
        } finally {
          debugDefaultTargetPlatformOverride = null;
          await tester.runAsync(() async {
            await setAppOrientation(AppOrientation.normal);
            await setReaderOrientation(ReaderOrientation.free);
          });
          await teardownStorage(tester);
        }
      },
    );

    testWidgets(
      'chapter pushReplacement skips restoring global appOrientation between chapters',
      (tester) async {
        await setupFreshStorage(tester);
        try {
          debugDefaultTargetPlatformOverride = TargetPlatform.android;
          await tester.runAsync(() async {
            await setAppOrientation(AppOrientation.portrait);
            await setReaderOrientation(ReaderOrientation.lockedLandscape);
          });
          final orientationCalls = <List<dynamic>>[];
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(SystemChannels.platform, (call) async {
                if (call.method == 'SystemChrome.setPreferredOrientations') {
                  orientationCalls.add(
                    List<dynamic>.from(call.arguments as List),
                  );
                }
                return null;
              });

          final ch1 = _sampleComic(502);
          final ch2 = _sampleComic(503);
          await tester.pumpWidget(
            MaterialApp(
              home: ComicReaderScreen(
                comic: ch1,
                chapters: <ComicSimple>[ch1, ch2],
                chapterIndex: 0,
                fullScreenOnInit: false,
                loadResult: () async => _samplePages(),
              ),
            ),
          );
          await tester.pumpAndSettle();
          orientationCalls.clear();

          await tester.tap(
            find.byKey(const ValueKey<String>('reader_bottom_next_chapter')),
          );
          await tester.pumpAndSettle();

          // No portrait restore occurred during chapter transition.
          expect(
            orientationCalls.any(
              (call) => call.contains('DeviceOrientation.portraitUp'),
            ),
            isFalse,
          );
          expect(orientationCalls.last, <String>[
            'DeviceOrientation.landscapeLeft',
          ]);
        } finally {
          debugDefaultTargetPlatformOverride = null;
          await tester.runAsync(() async {
            await setAppOrientation(AppOrientation.normal);
            await setReaderOrientation(ReaderOrientation.free);
          });
          await teardownStorage(tester);
        }
      },
    );
  });

  group('Reader canvas palette & live background updates', () {
    testWidgets(
      'single-page and two-page galleries update canvas background live without recreating PhotoViewGallery',
      (tester) async {
        await setupFreshStorage(tester);
        await tester.runAsync(
          () => _initAllReaderConfigs(readerType: ReaderType.gallery),
        );
        try {
          await tester.pumpWidget(
            MaterialApp(
              theme: ThemeData.light(),
              home: ComicReaderScreen(
                comic: _sampleComic(601),
                initRank: 1,
                loadResult: () async => _samplePages(),
              ),
            ),
          );
          await tester.pumpAndSettle();

          final beforeGallery = tester.widget<PhotoViewGallery>(
            find.byType(PhotoViewGallery),
          );
          expect(
            tester
                .widget<ColoredBox>(
                  find.byKey(
                    const ValueKey<String>('reader_gallery_canvas_bg'),
                  ),
                )
                .color,
            Colors.black,
          );

          await tester.runAsync(
            () => setReaderBackground(ReaderBackgroundColor.white),
          );
          await tester.pump();
          await tester.pump();

          final afterGallery = tester.widget<PhotoViewGallery>(
            find.byType(PhotoViewGallery),
          );
          expect(identical(beforeGallery, afterGallery), isTrue);
          expect(
            tester
                .widget<ColoredBox>(
                  find.byKey(
                    const ValueKey<String>('reader_gallery_canvas_bg'),
                  ),
                )
                .color,
            Colors.white,
          );
          expect(find.text('2/4'), findsOneWidget);

          // Also verify automatic resolves to light scaffold color.
          await tester.runAsync(
            () => setReaderBackground(ReaderBackgroundColor.automatic),
          );
          await tester.pump();
          expect(
            tester
                .widget<ColoredBox>(
                  find.byKey(
                    const ValueKey<String>('reader_gallery_canvas_bg'),
                  ),
                )
                .color,
            ThemeData.light().scaffoldBackgroundColor,
          );
        } finally {
          await teardownStorage(tester);
        }

        // Two-page gallery live background switch without recreating gallery.
        await setupFreshStorage(tester);
        await tester.runAsync(() async {
          await _initAllReaderConfigs(readerType: ReaderType.twoPageGallery);
          await setReaderType(ReaderType.twoPageGallery);
        });
        try {
          await tester.pumpWidget(
            MaterialApp(
              theme: ThemeData.light(),
              home: ComicReaderScreen(
                comic: _sampleComic(602),
                initRank: 0,
                loadResult: () async => _samplePages(),
              ),
            ),
          );
          await tester.pumpAndSettle();

          final beforeTwoPage = tester.widget<PhotoViewGallery>(
            find.byType(PhotoViewGallery),
          );
          await tester.runAsync(
            () => setReaderBackground(ReaderBackgroundColor.gray),
          );
          await tester.pump();

          final afterTwoPage = tester.widget<PhotoViewGallery>(
            find.byType(PhotoViewGallery),
          );
          expect(identical(beforeTwoPage, afterTwoPage), isTrue);
          expect(
            tester
                .widget<ColoredBox>(
                  find.byKey(
                    const ValueKey<String>('reader_two_page_gallery_canvas_bg'),
                  ),
                )
                .color,
            readerBackgroundGrayColor,
          );
        } finally {
          await teardownStorage(tester);
        }
      },
    );

    testWidgets(
      'ReaderCanvasScope adapts WebToon next-ep button, ReaderPageLoading, and reader-mode buildError contrast for light vs dark backgrounds',
      (tester) async {
        final lightPalette = ReaderCanvasPalette.fromBackground(Colors.white);
        final darkPalette = ReaderCanvasPalette.fromBackground(Colors.black);
        expect(lightPalette.isLight, isTrue);
        expect(darkPalette.isLight, isFalse);
        expect(lightPalette.foreground.computeLuminance(), lessThan(0.2));
        expect(darkPalette.foreground.computeLuminance(), greaterThan(0.8));

        // Verify ReaderPageLoading & reader-mode buildError read ReaderCanvasScope.
        await tester.pumpWidget(
          MaterialApp(
            home: ReaderCanvasScope(
              palette: lightPalette,
              child: Scaffold(
                body: Column(
                  children: [
                    const SizedBox(
                      height: 80,
                      child: ReaderPageLoading(pageNumber: 3),
                    ),
                    SizedBox(
                      height: 100,
                      child: buildError(
                        120,
                        100,
                        readerPageNumber: 3,
                        onRetry: () {},
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );

        final loadingText = tester.widget<Text>(
          find.descendant(
            of: find.byType(ReaderPageLoading),
            matching: find.text('第 3 页'),
          ),
        );
        expect(loadingText.style?.color, lightPalette.placeholderForeground);

        final errorIcon = tester.widget<Icon>(find.byIcon(Icons.error_outline));
        expect(errorIcon.color, lightPalette.placeholderForeground);

        // Verify legacy WebToon next-ep pill button adapts on white background
        // when chapter transitions are disabled.
        await setupFreshStorage(tester);
        await tester.runAsync(() async {
          await _initAllReaderConfigs(
            readerType: ReaderType.webtoon,
            direction: ReaderDirection.topToBottom,
            background: ReaderBackgroundColor.white,
          );
          await setReaderShowChapterTransition(false);
        });
        try {
          await tester.pumpWidget(
            MaterialApp(
              theme: ThemeData.light(),
              home: ComicReaderScreen(
                comic: _sampleComic(603),
                initRank: 0,
                loadResult: () async => _samplePages(1),
              ),
            ),
          );
          await tester.pumpAndSettle();

          final nextBtn = find.byKey(
            const ValueKey<String>('reader_webtoon_next_ep_button'),
          );
          for (var i = 0; i < 6 && nextBtn.evaluate().isEmpty; i++) {
            await tester.drag(
              find.byType(ComicReaderScreen),
              const Offset(0, -400),
            );
            await tester.pumpAndSettle();
          }
          expect(nextBtn, findsOneWidget);
          final label = tester.widget<Text>(
            find.descendant(of: nextBtn, matching: find.byType(Text)),
          );
          expect(label.style?.color, lightPalette.foreground);
        } finally {
          await teardownStorage(tester);
        }
      },
    );

    testWidgets(
      'WebToon 结束阅读 footer is a full-width large tap area and tapping far edges exits',
      (tester) async {
        final tapOffsets = <Offset Function(Rect)>[
          (r) => Offset(r.left + 12, r.top + 16),
          (r) => Offset(r.right - 12, r.bottom - 16),
          (r) => r.center,
        ];

        for (final offsetFor in tapOffsets) {
          await setupFreshStorage(tester);
          await tester.runAsync(
            () => _initAllReaderConfigs(
              readerType: ReaderType.webtoon,
              direction: ReaderDirection.topToBottom,
              background: ReaderBackgroundColor.black,
            ),
          );
          try {
            var completed = 0;
            await tester.pumpWidget(
              MaterialApp(
                home: Builder(
                  builder: (context) => Scaffold(
                    body: TextButton(
                      onPressed: () {
                        Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => ComicReaderScreen(
                              comic: _sampleComic(604),
                              initRank: 0,
                              loadResult: () async => _samplePages(1),
                              completionWorkId: 604,
                              onCompletion: () => completed++,
                            ),
                          ),
                        );
                      },
                      child: const Text('OPEN'),
                    ),
                  ),
                ),
              ),
            );
            await tester.tap(find.text('OPEN'));
            await tester.pumpAndSettle();

            final endArea = find.byKey(
              const ValueKey<String>('reader_webtoon_next_ep_button'),
            );
            for (var i = 0; i < 6 && endArea.evaluate().isEmpty; i++) {
              await tester.drag(
                find.byType(ComicReaderScreen),
                const Offset(0, -400),
              );
              await tester.pumpAndSettle();
            }
            expect(endArea, findsOneWidget);
            expect(tester.widget(endArea), isA<InkWell>());
            expect(
              find.descendant(
                of: endArea,
                matching: find.byType(OutlinedButton),
              ),
              findsNothing,
            );

            final screenRect = tester.getRect(find.byType(ComicReaderScreen));
            final areaRect = tester.getRect(endArea);
            expect(areaRect.width, screenRect.width);
            expect(areaRect.height, greaterThanOrEqualTo(140));

            await tester.tapAt(offsetFor(areaRect));
            await tester.pumpAndSettle();

            expect(completed, 1);
            expect(find.byType(ComicReaderScreen), findsNothing);
            expect(find.text('OPEN'), findsOneWidget);
          } finally {
            await teardownStorage(tester);
          }
        }
      },
    );
  });
}
