// Reproducible offline Android Profile frame-budget verification entry point.
// Run on an Android device in Profile mode via:
//   flutter drive --profile \
//     --driver=test_driver/android_motion_driver.dart \
//     --target=integration_test/android_motion_profile_test.dart \
//     -d <android-serial>

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:another_xlider/another_xlider.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/downloads.dart' as downloads;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/configs/android_display_mode.dart';
import 'package:wnacg/configs/full_screen_page_number.dart';
import 'package:wnacg/configs/login_state.dart' as login_state;
import 'package:wnacg/configs/no_reader_anime.dart';
import 'package:wnacg/configs/reader_controller_type.dart';
import 'package:wnacg/configs/reader_direction.dart';
import 'package:wnacg/configs/reader_type.dart';
import 'package:wnacg/main.dart' as app;
import 'package:wnacg/screens/app_screen.dart';
import 'package:wnacg/screens/browser_screen.dart';
import 'package:wnacg/screens/comic_reader_screen.dart';
import 'package:wnacg/screens/components/images.dart'
    show clearResolvedImageMemoryCache;
import 'package:wnacg/screens/components/reader_press_zoom.dart';
import 'package:wnacg/screens/home_screen.dart';
import 'package:wnacg/screens/settings_screen.dart';

import '../tool/motion_metrics.dart';

const String _syntheticHost = 'www.wnacg.buzz';
const String _syntheticImgHost = 'img4.wnimg2.cfd';
const int _coverCount = 24;
const int _coverWidth = 300;
const int _coverHeight = 400;
const int _readerPageCount = 6;
const int _readerPageWidth = 720;
const int _readerPageHeight = 1024;

void main() {
  final binding = Platform.isAndroid && kProfileMode
      ? _RealVsyncIntegrationBinding.ensureRealVsyncInitialized()
      : IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'offline synthetic Android motion and frame-budget verification',
    (WidgetTester tester) async {
      final report = await runOfflineMotionProfileSuite(tester);
      binding.reportData ??= <String, dynamic>{};
      binding.reportData!['androidMotionProfile'] = report;
      debugPrint('WNACG_ANDROID_MOTION_JSON=${jsonEncode(report)}');
    },
  );
}

/// Executes all 7 offline synthetic motion scenarios on real app widgets with
/// isolated temporary storage and pre-seeded textured PNG disk cache entries:
///
/// 1. `route_transition`: HomeScreen <-> SettingsScreen (default 4-tab entry)
/// 2. `list_scroll`: Updates tab (BrowserScreen / ComicList) fling scrolling
/// 3. `reader_page_turn_gallery`: Gallery page turns with decoded 720x1024 PNGs
/// 4. `reader_toolbar_toggle`: Reader toolbar show/hide toggles
/// 5. `reader_press_zoom`: Unified long-press 2x zoom, continuous drag, and release restore
/// 6. `reader_zoom_webtoon`: WebToon free-zoom double-tap animation + vertical scroll
/// 7. `idle_stability`: Settled AppScreen idle stability check
///
/// On an Android Profile device this captures real engine [FrameTiming]s and
/// actual display refresh rate; under host `flutter test` it verifies scenario
/// wiring and real image decoding while reporting `measuredOnRealEngine: false`.
Future<Map<String, Object?>> runOfflineMotionProfileSuite(
  WidgetTester tester,
) async {
  final rawHttpRequests = <String>[];
  final unexpectedSiteRequests = <Uri>[];
  var unexpectedImageNetworkAttempts = 0;

  final previousHttpOverrides = HttpOverrides.current;
  HttpOverrides.global = _RejectHttpOverrides((method, uri) {
    rawHttpRequests.add('$method $uri');
  });

  final coverUrls = List<String>.generate(
    _coverCount,
    (i) =>
        'https://$_syntheticImgHost/motion/cover_${i.toString().padLeft(2, '0')}.png',
  );
  final readerPages = List<ComicPage>.generate(
    _readerPageCount,
    (i) => ComicPage(
      caption: 'page_${i + 1}.png',
      url:
          'https://$_syntheticImgHost/motion/page_${i.toString().padLeft(2, '0')}.png',
    ),
  );
  final homeHtml = _buildSyntheticHomeHtml(coverUrls);
  final albumsHtml = _buildSyntheticAlbumsHtml(coverUrls);

  final siteClient = MockClient((request) async {
    if (request.url.host.toLowerCase() == _syntheticHost) {
      if (request.url.path == '/') {
        return http.Response.bytes(
          utf8.encode(homeHtml),
          200,
          headers: const {'content-type': 'text/html; charset=utf-8'},
        );
      }
      if (request.url.path == '/albums.html' ||
          request.url.path == '/albums-index-page-2.html') {
        return http.Response.bytes(
          utf8.encode(albumsHtml),
          200,
          headers: const {'content-type': 'text/html; charset=utf-8'},
        );
      }
    }
    unexpectedSiteRequests.add(request.url);
    throw _offlineException(request.url);
  });
  site.setSiteHttpClient(siteClient);

  final accountClient = MockClient((request) async {
    unexpectedSiteRequests.add(request.url);
    throw _offlineException(request.url);
  });
  account.configureAccountServiceForTest(
    account.AccountService(
      store: _InMemorySessionStore(),
      client: accountClient,
    ),
  );
  downloads.resetDownloadManagerConfig();
  await tester.runAsync(() async {
    cache.resetImageCacheForTest();
    cache.configureImageCacheForTest(
      httpClientFactory: () {
        unexpectedImageNetworkAttempts++;
        throw const SocketException(
          'Offline motion profile: image HTTP disabled',
        );
      },
    );
  });
  login_state.resetLoginStateForTest();
  clearResolvedImageMemoryCache();
  PaintingBinding.instance.imageCache.clear();
  PaintingBinding.instance.imageCache.clearLiveImages();

  Directory? root;
  final scenarios = <ScenarioMotionSummary>[];
  try {
    root = await tester.runAsync(
      () => Directory.systemTemp.createTemp('wnacg-motion-profile-'),
    );
    if (root == null) {
      fail('Failed to create isolated temp directory.');
    }
    final storageRootPath = root.path;

    await tester.runAsync(() async {
      await initStorage(root: storageRootPath);
      for (var i = 0; i < coverUrls.length; i++) {
        final png = generateSyntheticPng(100 + i, _coverWidth, _coverHeight);
        await seedOfflineDiskCacheImage(
          url: coverUrls[i],
          pngBytes: png,
          width: _coverWidth,
          height: _coverHeight,
        );
      }
      for (var i = 0; i < readerPages.length; i++) {
        final png = generateSyntheticPng(
          200 + i,
          _readerPageWidth,
          _readerPageHeight,
        );
        await seedOfflineDiskCacheImage(
          url: readerPages[i].url,
          pngBytes: png,
          width: _readerPageWidth,
          height: _readerPageHeight,
        );
      }
    });

    await tester.pumpWidget(
      app.MyApp(
        key: UniqueKey(),
        manageDesktopWindow: false,
        ensureStorage: () => initStorage(root: storageRootPath),
      ),
    );
    await tester.pump();
    await _pumpUntil(
      tester,
      () =>
          find.byType(AppScreen).evaluate().isNotEmpty &&
          find.byType(HomeScreen).evaluate().isNotEmpty &&
          find
              .byKey(const PageStorageKey<String>('home_sections_list'))
              .evaluate()
              .isNotEmpty &&
          _countDecodedRawImages(tester, of: find.byType(HomeScreen)) >= 4 &&
          find.byIcon(Icons.downloading).evaluate().isEmpty,
      label:
          'home_ready(imgNet=$unexpectedImageNetworkAttempts,raw=${rawHttpRequests.length})',
    );
    expect(p.isWithin(storageRootPath, dataDir.path), isTrue);
    final appWidth = tester.getSize(find.byType(AppScreen)).width;
    final activeNavKey = appWidth >= 600.0 ? mainNavRailKey : mainBottomNavKey;
    final inactiveNavKey = appWidth >= 600.0
        ? mainBottomNavKey
        : mainNavRailKey;
    expect(find.byKey(activeNavKey), findsOneWidget);
    expect(find.byKey(inactiveNavKey), findsNothing);
    expect(find.byType(BrowserScreen), findsNothing);
    expect(find.byIcon(Icons.error_outline), findsNothing);

    Map<String, dynamic> displayStateBefore = <String, dynamic>{};
    if (Platform.isAndroid) {
      await tester.runAsync(() async {
        await waitForAndroidDisplayModeSyncForTest();
        displayStateBefore = await methods.loadAndroidDisplayState();
      });
    }

    // 1. Navigation transitions from default HomeScreen (HomeScreen <-> SettingsScreen).
    scenarios.add(
      await _measureScenario(
        tester,
        name: 'route_transition',
        action: () async {
          const roundTrips = 3;
          final homeSettingsButton = find.descendant(
            of: find.byType(HomeScreen),
            matching: find.byIcon(Icons.settings),
          );
          for (var i = 0; i < roundTrips; i++) {
            expect(homeSettingsButton, findsOneWidget);
            await tester.tap(homeSettingsButton);
            await _settleMotion(tester);
            expect(find.byType(SettingsScreen), findsOneWidget);

            Navigator.of(tester.element(find.byType(SettingsScreen))).pop();
            await _settleMotion(tester);
            expect(find.byType(SettingsScreen), findsNothing);
            expect(find.byType(HomeScreen), findsOneWidget);
          }
          return <String, Object?>{
            'sourceScreen': 'HomeScreen',
            'roundTrips': roundTrips,
            'disableAnimations': MediaQuery.disableAnimationsOf(
              tester.element(find.byType(HomeScreen)),
            ),
          };
        },
      ),
    );

    // Switch via real 4-tab navigation (rail or bottom bar) from 首页 -> 更新 (BrowserScreen).
    final updatesTab = find.descendant(
      of: find.byKey(activeNavKey),
      matching: find.text('更新'),
    );
    expect(updatesTab, findsOneWidget);
    await tester.tap(updatesTab);
    await _pumpUntil(
      tester,
      () =>
          find.byType(BrowserScreen).evaluate().isNotEmpty &&
          _countDecodedRawImages(tester, of: find.byType(BrowserScreen)) >= 4 &&
          find
              .descendant(
                of: find.byType(BrowserScreen),
                matching: find.byIcon(Icons.downloading),
              )
              .evaluate()
              .isEmpty,
      label:
          'updates_browser_ready(imgNet=$unexpectedImageNetworkAttempts,raw=${rawHttpRequests.length})',
    );
    expect(find.byIcon(Icons.error_outline), findsNothing);

    // 2. List scrolling on real Updates tab BrowserScreen / ComicList with decoded covers.
    scenarios.add(
      await _measureScenario(
        tester,
        name: 'list_scroll',
        action: () async {
          final scrollable = find.descendant(
            of: find.byType(BrowserScreen),
            matching: find.byType(Scrollable),
          );
          expect(scrollable, findsOneWidget);
          final state = tester.state<ScrollableState>(scrollable);
          final startOffset = state.position.pixels;

          await tester.fling(scrollable, const Offset(0, -700), 1800);
          await _settleMotion(tester);
          final midOffset = state.position.pixels;

          await tester.fling(scrollable, const Offset(0, -700), 1800);
          await _settleMotion(tester);
          final deepOffset = state.position.pixels;

          await tester.fling(scrollable, const Offset(0, 1200), 2000);
          await _settleMotion(tester);

          expect(deepOffset, greaterThan(startOffset));
          return <String, Object?>{
            'tab': 'updates',
            'decodedCovers': _countDecodedRawImages(
              tester,
              of: find.byType(BrowserScreen),
            ),
            'startOffset': startOffset.round(),
            'midOffset': midOffset.round(),
            'deepOffset': deepOffset.round(),
          };
        },
      ),
    );

    // 3. Reader Gallery page turns (real 400ms animateToPage with 720x1024 PNGs).
    await _pumpUntil(
      tester,
      () => !hasPendingStorageWriteForTest,
      label: 'storage_idle_before_gallery',
    );
    await tester.runAsync(() async {
      await setNoReaderAnime(false);
      await setFullScreenShowPageNumber(true);
      await setReaderDirection(ReaderDirection.topToBottom);
      await setReaderTypeForDirection(
        ReaderDirection.topToBottom,
        ReaderType.gallery,
      );
      await methods.saveProperty(
        k: 'reader_controller_type',
        v: ReaderControllerType.threeArea.toString(),
      );
      await initReaderDirection();
      await initReaderType();
      await initReaderControllerType();
    });

    await _pushReader(tester, readerPages);
    await _pumpUntil(
      tester,
      () =>
          find.byType(ComicReaderScreen).evaluate().isNotEmpty &&
          find.byType(FlutterSlider).evaluate().isNotEmpty &&
          find.byType(ReaderPressZoom).evaluate().isNotEmpty &&
          _hasDecodedImageSize(tester, _readerPageWidth, _readerPageHeight),
      label: 'gallery_reader_ready',
    );

    scenarios.add(
      await _measureScenario(
        tester,
        name: 'reader_page_turn_gallery',
        action: () async {
          final viewSize =
              tester.view.physicalSize / tester.view.devicePixelRatio;
          final nextTap = Offset(viewSize.width * 0.5, viewSize.height * 0.85);
          final prevTap = Offset(viewSize.width * 0.5, viewSize.height * 0.15);

          var turns = 0;
          for (var target = 1; target <= 3; target++) {
            await tester.tapAt(nextTap);
            await _settleMotion(
              tester,
              minWait: const Duration(milliseconds: 460),
            );
            await _pumpUntil(
              tester,
              () => _readerSliderIndex(tester) == target,
              label: 'gallery_page_$target',
            );
            turns++;
          }
          for (var target = 2; target >= 1; target--) {
            await tester.tapAt(prevTap);
            await _settleMotion(
              tester,
              minWait: const Duration(milliseconds: 460),
            );
            await _pumpUntil(
              tester,
              () => _readerSliderIndex(tester) == target,
              label: 'gallery_page_back_$target',
            );
            turns++;
          }
          expect(find.byIcon(Icons.error_outline), findsNothing);
          return <String, Object?>{
            'turns': turns,
            'finalPageIndex': _readerSliderIndex(tester),
            'pageSize': '${_readerPageWidth}x$_readerPageHeight',
          };
        },
      ),
    );

    // 4. Reader toolbar show/hide toggles while displaying real decoded page.
    scenarios.add(
      await _measureScenario(
        tester,
        name: 'reader_toolbar_toggle',
        action: () async {
          final viewSize =
              tester.view.physicalSize / tester.view.devicePixelRatio;
          final centerTap = Offset(viewSize.width * 0.5, viewSize.height * 0.5);
          const cycles = 3;
          for (var i = 0; i < cycles; i++) {
            await tester.tapAt(centerTap);
            await _settleMotion(tester);
            expect(find.byType(FlutterSlider), findsNothing);

            await tester.tapAt(centerTap);
            await _settleMotion(tester);
            expect(find.byType(FlutterSlider), findsOneWidget);
          }
          return <String, Object?>{'togglePairs': cycles};
        },
      ),
    );

    // 5. Real reader unified press-zoom: ~300ms hold -> 2x zoom -> continuous drag -> release restore.
    scenarios.add(
      await _measureScenario(
        tester,
        name: 'reader_press_zoom',
        action: () async {
          final pressZoomFinder = find.byType(ReaderPressZoom);
          expect(pressZoomFinder, findsOneWidget);
          expect(_pressZoomMatrix(tester).isIdentity(), isTrue);

          final pageBefore = _readerSliderIndex(tester);
          final viewportBox = tester.renderObject<RenderBox>(pressZoomFinder);
          final viewportSize = viewportBox.size;

          const cycleConfigs =
              <
                ({
                  Offset focalFraction,
                  List<({Offset fractionDelta, int steps})> dragSegments,
                })
              >[
                (
                  focalFraction: Offset(0.35, 0.45),
                  dragSegments: <({Offset fractionDelta, int steps})>[
                    (fractionDelta: Offset(0.14, 0.10), steps: 12),
                    (fractionDelta: Offset(-0.24, -0.14), steps: 16),
                    (fractionDelta: Offset(0.12, 0.08), steps: 10),
                  ],
                ),
                (
                  focalFraction: Offset(0.65, 0.52),
                  dragSegments: <({Offset fractionDelta, int steps})>[
                    (fractionDelta: Offset(-0.14, 0.10), steps: 12),
                    (fractionDelta: Offset(0.24, -0.14), steps: 16),
                    (fractionDelta: Offset(-0.12, 0.08), steps: 10),
                  ],
                ),
              ];

          var peakScale = 1.0;
          var maxDragDistancePx = 0.0;
          var totalDragSteps = 0;

          for (final config in cycleConfigs) {
            final localFocal = Offset(
              viewportSize.width * config.focalFraction.dx,
              viewportSize.height * config.focalFraction.dy,
            );
            final globalFocal = viewportBox.localToGlobal(localFocal);

            final gesture = await tester.startGesture(
              globalFocal,
              kind: PointerDeviceKind.touch,
            );
            var released = false;
            try {
              // Hold past the 300ms threshold so press-zoom arms and starts its 160ms zoom-in.
              await _advanceHoldTime(
                tester,
                kReaderPressZoomHoldDuration + const Duration(milliseconds: 30),
              );
              await _settleMotion(
                tester,
                minWait:
                    kReaderPressZoomInDuration +
                    const Duration(milliseconds: 60),
              );

              final zoomedMatrix = _pressZoomMatrix(tester);
              final scale = zoomedMatrix.getMaxScaleOnAxis();
              peakScale = math.max(peakScale, scale);
              expect(scale, closeTo(kReaderPressZoomScale, 0.05));
              expect(find.text('请选择'), findsNothing);
              expect(find.text('预览图片'), findsNothing);

              final initialTx = zoomedMatrix.getTranslation().x;
              final initialTy = zoomedMatrix.getTranslation().y;

              for (final segment in config.dragSegments) {
                final segmentDelta = Offset(
                  viewportSize.width * segment.fractionDelta.dx,
                  viewportSize.height * segment.fractionDelta.dy,
                );
                final stepDelta = segmentDelta / segment.steps.toDouble();
                for (var s = 0; s < segment.steps; s++) {
                  await _moveGestureOnDemandVsync(tester, gesture, stepDelta);
                  totalDragSteps++;
                }
                final curMatrix = _pressZoomMatrix(tester);
                expect(
                  curMatrix.getMaxScaleOnAxis(),
                  closeTo(kReaderPressZoomScale, 0.05),
                );
                final dragOffset = Offset(
                  curMatrix.getTranslation().x - initialTx,
                  curMatrix.getTranslation().y - initialTy,
                );
                maxDragDistancePx = math.max(
                  maxDragDistancePx,
                  dragOffset.distance,
                );
              }

              // Release pointer and measure real 180ms restore animation back to identity.
              await gesture.up();
              released = true;
              await _settleMotion(
                tester,
                minWait:
                    kReaderPressZoomOutDuration +
                    const Duration(milliseconds: 80),
              );
            } finally {
              if (!released) {
                await gesture.cancel();
                await _settleMotion(tester);
              }
            }

            expect(_pressZoomMatrix(tester).isIdentity(), isTrue);
            expect(_readerSliderIndex(tester), equals(pageBefore));
            expect(find.byType(FlutterSlider), findsOneWidget);
          }

          expect(maxDragDistancePx, greaterThan(20.0));
          expect(find.byIcon(Icons.error_outline), findsNothing);
          return <String, Object?>{
            'readerType': 'gallery',
            'cycles': cycleConfigs.length,
            'dragSteps': totalDragSteps,
            'peakScale': (peakScale * 100).round() / 100.0,
            'maxDragDistancePx': maxDragDistancePx.round(),
            'restoredToIdentity': _pressZoomMatrix(tester).isIdentity(),
            'pageSize': '${_readerPageWidth}x$_readerPageHeight',
          };
        },
      ),
    );

    Navigator.of(tester.element(find.byType(ComicReaderScreen))).pop();
    await _settleMotion(tester);
    expect(find.byType(ComicReaderScreen), findsNothing);

    // 6. Reader WebToon free-zoom (double-tap zoom animation + vertical scroll).
    await _pumpUntil(
      tester,
      () => !hasPendingStorageWriteForTest,
      label: 'storage_idle_before_webtoon',
    );
    await tester.runAsync(() async {
      await setReaderDirection(ReaderDirection.topToBottom);
      await setReaderTypeForDirection(
        ReaderDirection.topToBottom,
        ReaderType.webToonFreeZoom,
      );
      await methods.saveProperty(
        k: 'reader_controller_type',
        v: ReaderControllerType.controller.toString(),
      );
      await initReaderDirection();
      await initReaderType();
      await initReaderControllerType();
    });
    await _pushReader(tester, readerPages);
    await _pumpUntil(
      tester,
      () =>
          find.byType(ComicReaderScreen).evaluate().isNotEmpty &&
          _hasDecodedImageSize(tester, _readerPageWidth, _readerPageHeight),
      label: 'webtoon_reader_ready',
    );

    scenarios.add(
      await _measureScenario(
        tester,
        name: 'reader_zoom_webtoon',
        action: () async {
          final viewSize =
              tester.view.physicalSize / tester.view.devicePixelRatio;
          final center = Offset(viewSize.width * 0.5, viewSize.height * 0.5);

          await _doubleTapAt(tester, center);
          await _settleMotion(
            tester,
            minWait: const Duration(milliseconds: 300),
          );

          await tester.flingFrom(center, const Offset(0, -350), 1200);
          await _settleMotion(tester);

          await _doubleTapAt(tester, center);
          await _settleMotion(
            tester,
            minWait: const Duration(milliseconds: 300),
          );

          await tester.flingFrom(center, const Offset(0, -600), 1600);
          await _settleMotion(tester);

          expect(find.byIcon(Icons.error_outline), findsNothing);
          return <String, Object?>{
            'decodedImages': _countDecodedRawImages(tester),
            'pageSize': '${_readerPageWidth}x$_readerPageHeight',
          };
        },
      ),
    );

    Navigator.of(tester.element(find.byType(ComicReaderScreen))).pop();
    await _settleMotion(tester);

    // 7. Idle stability check on settled AppScreen (Updates BrowserScreen active, HomeScreen kept alive).
    scenarios.add(
      await _measureScenario(
        tester,
        name: 'idle_stability',
        action: () async {
          const idleWindow = kProfileMode
              ? Duration(milliseconds: 1500)
              : Duration(milliseconds: 200);
          await tester.runAsync(() => Future<void>.delayed(idleWindow));
          return <String, Object?>{'idleWindowMs': idleWindow.inMilliseconds};
        },
      ),
    );

    expect(rawHttpRequests, isEmpty);
    expect(unexpectedSiteRequests, isEmpty);
    expect(unexpectedImageNetworkAttempts, 0);

    final currentHz = _currentRefreshRateHz();
    Map<String, dynamic> displayStateAfter = <String, dynamic>{};
    if (Platform.isAndroid) {
      await tester.runAsync(() async {
        displayStateAfter = await methods.loadAndroidDisplayState();
      });
    }
    final bindingObj = WidgetsBinding.instance;
    final framePolicyName = bindingObj is _RealVsyncIntegrationBinding
        ? 'demandDrivenHardwareVsync'
        : bindingObj is LiveTestWidgetsFlutterBinding
        ? bindingObj.framePolicy.toString()
        : 'non-live';
    final totalEngineFrames = scenarios.fold<int>(
      0,
      (sum, s) => sum + s.frameCount,
    );
    return <String, Object?>{
      'schemaVersion': 2,
      'timestampUtc': DateTime.now().toUtc().toIso8601String(),
      'platform': Platform.operatingSystem,
      'buildMode': kReleaseMode
          ? 'release'
          : kProfileMode
          ? 'profile'
          : 'debug',
      'framePolicy': framePolicyName,
      'isAndroidProfile': Platform.isAndroid && kProfileMode,
      'frameTimingsCaptured': totalEngineFrames > 0,
      'measuredOnRealEngine':
          bindingObj is LiveTestWidgetsFlutterBinding && totalEngineFrames > 0,
      'validForAndroidAcceptance':
          Platform.isAndroid && kProfileMode && totalEngineFrames > 0,
      'displayRefreshRateHz': currentHz,
      'frameBudgetMs':
          (frameBudgetMsForRefreshRate(currentHz) * 100).round() / 100.0,
      if (displayStateBefore.isNotEmpty)
        'androidDisplayStateBefore': displayStateBefore,
      if (displayStateAfter.isNotEmpty)
        'androidDisplayStateAfter': displayStateAfter,
      'offlineVerified':
          rawHttpRequests.isEmpty &&
          unexpectedSiteRequests.isEmpty &&
          unexpectedImageNetworkAttempts == 0,
      'scenarios': scenarios.map((s) => s.toJson()).toList(),
    };
  } finally {
    try {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    } catch (_) {}
    try {
      await _pumpUntil(
        tester,
        () => !hasPendingStorageWriteForTest,
        label: 'storage_idle_before_cleanup',
        maxAttempts: 120,
      );
    } catch (_) {}
    await tester.runAsync(() async {
      final pendingLogin = login_state.activeLoginCheckFuture;
      if (pendingLogin != null) {
        try {
          await pendingLogin.timeout(const Duration(seconds: 3));
        } catch (_) {}
      }
      try {
        await downloads.stopDownloads().timeout(const Duration(seconds: 3));
      } catch (_) {}
      downloads.resetDownloadManagerConfig();
      cache.resetImageCacheForTest();
      clearResolvedImageMemoryCache();
      login_state.resetLoginStateForTest();
      account.resetAccountServiceForTest();
      site.setSiteHttpClient(null);
      site.closeSiteHttpClient();
      try {
        siteClient.close();
      } catch (_) {}
      try {
        accountClient.close();
      } catch (_) {}
      try {
        await closeStorage().timeout(const Duration(seconds: 5));
      } catch (_) {}
      HttpOverrides.global = previousHttpOverrides;
      final tempRoot = root;
      if (tempRoot != null) {
        try {
          if (await tempRoot.exists()) {
            await tempRoot.delete(recursive: true);
          }
        } catch (_) {}
      }
    });
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  }
}

double _currentRefreshRateHz() {
  final views = PlatformDispatcher.instance.views;
  if (views.isEmpty) return 60.0;
  return normalizeRefreshRateHz(views.first.display.refreshRate);
}

Future<ScenarioMotionSummary> _measureScenario(
  WidgetTester tester, {
  required String name,
  required Future<Map<String, Object?>> Function() action,
}) async {
  await tester.runAsync(
    () => Future<void>.delayed(Duration(milliseconds: kProfileMode ? 250 : 15)),
  );
  final samples = <FrameSample>[];
  void onTimings(List<FrameTiming> timings) {
    final hz = _currentRefreshRateHz();
    for (final t in timings) {
      samples.add(FrameSample.fromTiming(t, refreshRateHz: hz));
    }
  }

  SchedulerBinding.instance.addTimingsCallback(onTimings);
  Map<String, Object?> details;
  try {
    details = await action();
    await tester.runAsync(
      () =>
          Future<void>.delayed(Duration(milliseconds: kProfileMode ? 300 : 15)),
    );
  } finally {
    SchedulerBinding.instance.removeTimingsCallback(onTimings);
  }

  return summarizeMotionScenario(
    name: name,
    samples: samples,
    fallbackRefreshRateHz: _currentRefreshRateHz(),
    details: details,
  );
}

Future<void> _pushReader(WidgetTester tester, List<ComicPage> pages) async {
  final browserEl = tester.element(find.byType(BrowserScreen));
  unawaited(
    Navigator.of(browserEl).push(
      MaterialPageRoute<void>(
        builder: (_) => ComicReaderScreen(
          comic: const ComicSimple(
            id: 990100,
            cover: '',
            title: 'Motion Profile Synthetic Comic',
            favouriteId: 0,
          ),
          initRank: 0,
          fullScreenOnInit: false,
          loadResult: () async => ComicPagesResult(pages: pages),
        ),
      ),
    ),
  );
  await _settleMotion(tester);
}

Future<void> _doubleTapAt(WidgetTester tester, Offset position) async {
  await tester.tapAt(position);
  await tester.pump(const Duration(milliseconds: 60));
  await tester.tapAt(position);
  await tester.pump();
}

Future<void> _advanceHoldTime(WidgetTester tester, Duration duration) async {
  final bindingObj = WidgetsBinding.instance;
  if (bindingObj is _RealVsyncIntegrationBinding) {
    // Let the real Dart Timer and hardware Choreographer vsync run freely.
    await tester.runAsync(() => Future<void>.delayed(duration));
    return;
  }
  if (bindingObj is LiveTestWidgetsFlutterBinding) {
    await tester.runAsync(() => Future<void>.delayed(duration));
    await tester.pump();
    return;
  }
  await tester.pump(duration);
}

Future<void> _moveGestureOnDemandVsync(
  WidgetTester tester,
  TestGesture gesture,
  Offset delta,
) async {
  if (WidgetsBinding.instance is _RealVsyncIntegrationBinding) {
    // Align each drag update with a real hardware Choreographer vsync frame
    // instead of artificially throttling at 16ms intervals.
    final frameDone = Completer<void>();
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (!frameDone.isCompleted) {
        frameDone.complete();
      }
    });
    await gesture.moveBy(delta);
    await tester.runAsync(
      () => frameDone.future.timeout(
        const Duration(milliseconds: 50),
        onTimeout: () {},
      ),
    );
    return;
  }
  await gesture.moveBy(delta);
  await tester.pump(const Duration(milliseconds: 16));
}

Matrix4 _pressZoomMatrix(WidgetTester tester) {
  final transform = tester.widget<Transform>(
    find.byKey(kReaderPressZoomTransformKey),
  );
  return transform.transform;
}

Future<void> _settleMotion(
  WidgetTester tester, {
  Duration minWait = const Duration(milliseconds: 350),
}) async {
  if (WidgetsBinding.instance is _RealVsyncIntegrationBinding) {
    // Under demand-driven hardware vsync (_RealVsyncIntegrationBinding),
    // Choreographer drives every animation frame natively at the true display
    // refresh rate without artificial 16ms pump throttling or idle spin frames.
    await tester.runAsync(() => Future<void>.delayed(minWait));
    final deadline = DateTime.now().add(const Duration(seconds: 4));
    var quietChecks = 0;
    while (DateTime.now().isBefore(deadline)) {
      final scheduler = SchedulerBinding.instance;
      if (scheduler.transientCallbackCount == 0 &&
          !scheduler.hasScheduledFrame) {
        quietChecks++;
        if (quietChecks >= 2) {
          break;
        }
      } else {
        quietChecks = 0;
      }
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
    }
    return;
  }

  final sw = Stopwatch()..start();
  await tester.pump();
  if (kProfileMode) {
    while (sw.elapsed < minWait) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 16)),
      );
      await tester.pump();
    }
  } else {
    const step = Duration(milliseconds: 16);
    var pumped = Duration.zero;
    while (pumped < minWait) {
      await tester.pump(step);
      pumped += step;
    }
  }
  await tester.pumpAndSettle(
    const Duration(milliseconds: 16),
    EnginePhase.sendSemanticsUpdate,
    const Duration(seconds: 4),
  );
}

int? _readerSliderIndex(WidgetTester tester) {
  final sliderFinder = find.descendant(
    of: find.byType(ComicReaderScreen),
    matching: find.byType(FlutterSlider),
  );
  if (sliderFinder.evaluate().isEmpty) return null;
  final values = tester.widget<FlutterSlider>(sliderFinder.first).values;
  return values.isEmpty ? null : values.first.round();
}

int _countDecodedRawImages(WidgetTester tester, {Finder? of}) {
  final finder = of == null
      ? find.byType(RawImage)
      : find.descendant(of: of, matching: find.byType(RawImage));
  var count = 0;
  for (final widget in tester.widgetList<RawImage>(finder)) {
    if (widget.image != null) count++;
  }
  return count;
}

bool _hasDecodedImageSize(WidgetTester tester, int width, int height) {
  for (final widget in tester.widgetList<RawImage>(find.byType(RawImage))) {
    final img = widget.image;
    if (img != null && img.width == width && img.height == height) {
      return true;
    }
  }
  return false;
}

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() ready, {
  String label = 'state',
  int maxAttempts = 800,
}) async {
  final delay = Duration(milliseconds: kProfileMode ? 25 : 5);
  final step = Duration(milliseconds: kProfileMode ? 50 : 16);
  for (var i = 0; i < maxAttempts; i++) {
    await tester.pump();
    if (ready()) return;
    await tester.runAsync(() => Future<void>.delayed(delay));
    await tester.pump(step);
    if (ready()) return;
  }
  final texts = tester
      .widgetList<Text>(find.byType(Text))
      .map((t) => t.data)
      .whereType<String>()
      .take(20)
      .join(' | ');
  fail(
    'Timed out waiting for synthetic motion scenario ($label): '
    'home=${find.byType(HomeScreen).evaluate().length}, '
    'browser=${find.byType(BrowserScreen).evaluate().length}, '
    'reader=${find.byType(ComicReaderScreen).evaluate().length}, '
    'decoded=${_countDecodedRawImages(tester)}, '
    'downloading=${find.byIcon(Icons.downloading).evaluate().length}, '
    'errors=${find.byIcon(Icons.error_outline).evaluate().length}, '
    'texts=[$texts]',
  );
}

String _buildSyntheticHomeHtml(List<String> coverUrls) {
  const sections =
      <
        ({
          String mainTitle,
          String emTitle,
          String moreHref,
          int startAid,
          bool includeBadges,
        })
      >[
        (
          mainTitle: '最新更新',
          emTitle: '',
          moreHref: '/albums.html',
          startAid: 990201,
          includeBadges: false,
        ),
        (
          mainTitle: '同人誌',
          emTitle: 'CG畫集',
          moreHref: '/albums-index-cate-5.html',
          startAid: 990221,
          includeBadges: false,
        ),
        (
          mainTitle: '單行漫畫',
          emTitle: '',
          moreHref: '/albums-index-cate-6.html',
          startAid: 990241,
          includeBadges: false,
        ),
        (
          mainTitle: '雜誌短篇',
          emTitle: '',
          moreHref: '/albums-index-cate-7.html',
          startAid: 990261,
          includeBadges: true,
        ),
        (
          mainTitle: 'Cosplay',
          emTitle: '寫真',
          moreHref: '/albums-index-cate-3.html',
          startAid: 990281,
          includeBadges: false,
        ),
      ];

  final buf = StringBuffer('<!doctype html><html><body>');
  for (var s = 0; s < sections.length; s++) {
    final sec = sections[s];
    final emPart = sec.emTitle.isEmpty ? '' : '<em>${sec.emTitle}</em>';
    buf.write(
      '<div class="title_sort">'
      '<div class="title_h2">${sec.mainTitle}$emPart</div>'
      '<div class="r"><a href="${sec.moreHref}">更多</a></div>'
      '</div>'
      '<div class="bodywrap"><ul class="cc">',
    );
    for (var i = 0; i < 6; i++) {
      final aid = sec.startAid + i;
      final title = 'Motion Home ${sec.mainTitle} #${i + 1}';
      final cover = coverUrls[(s * 4 + i) % coverUrls.length];
      final badges = sec.includeBadges && i == 0
          ? '<span class="sr_tags"><span class="sr_ctag">合集</span>'
                '<span class="sr_stag end">完結</span></span>'
          : '';
      buf.write(
        '<li class="li gallary_item">'
        '<div class="pic_box">'
        '<a href="/photos-index-aid-$aid.html" title="$title">'
        '<img alt="$title" src="$cover" />'
        '</a>$badges</div>'
        '<div class="info">'
        '<div class="title"><a href="/photos-index-aid-$aid.html">$title</a></div>'
        '<div class="info_col">2026-12-13, ${16 + i * 4}P</div>'
        '</div></li>',
      );
    }
    buf.write('</ul></div>');
  }
  buf.write('</body></html>');
  return buf.toString();
}

String _buildSyntheticAlbumsHtml(List<String> coverUrls) {
  final buf = StringBuffer(
    '<!doctype html><html><body><div class="gallary_wrap"><ul class="cc">',
  );
  for (var i = 0; i < coverUrls.length; i++) {
    final aid = 990101 + i;
    final title = 'Motion Synthetic Comic #${i + 1}';
    buf.write(
      '<li class="gallary_item">'
      '<div class="pic_box">'
      '<a href="/photos-index-aid-$aid.html" title="$title">'
      '<img src="${coverUrls[i]}" />'
      '</a></div>'
      '<div class="info"><div class="title">'
      '<a href="/photos-index-aid-$aid.html">$title</a>'
      '</div></div></li>',
    );
  }
  buf.write(
    '</ul></div><div class="paginator">'
    '<span class="thispage">1</span>'
    '<a href="/albums-index-page-2.html">2</a>'
    '</div></body></html>',
  );
  return buf.toString();
}

SocketException _offlineException(Uri uri) => SocketException(
  "Offline motion test blocked: '${uri.host}'",
  osError: const OSError('No such host is known.', 11001),
);

class _InMemorySessionStore implements account.SessionStore {
  final Map<String, String> _entries = <String, String>{};

  @override
  Future<String?> readCookie(String origin) async =>
      _entries[account.normalizeHttpsOrigin(origin)];

  @override
  Future<void> writeCookie(String origin, String cookieHeader) async {
    _entries[account.normalizeHttpsOrigin(origin)] = account
        .sanitizeCookieHeader(cookieHeader);
  }

  @override
  Future<void> deleteCookie(String origin) async {
    _entries.remove(account.normalizeHttpsOrigin(origin));
  }
}

class _RejectHttpOverrides extends HttpOverrides {
  final void Function(String method, Uri uri) onRequest;

  _RejectHttpOverrides(this.onRequest);

  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      _RejectHttpClient(onRequest);
}

class _RejectHttpClient implements HttpClient {
  final void Function(String method, Uri uri) onRequest;

  _RejectHttpClient(this.onRequest);

  @override
  bool autoUncompress = true;
  @override
  Duration? connectionTimeout;
  @override
  Duration idleTimeout = const Duration(seconds: 15);
  @override
  int? maxConnectionsPerHost;
  @override
  String? userAgent;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) {
    onRequest(method, url);
    return Future<HttpClientRequest>.error(_offlineException(url));
  }

  @override
  Future<HttpClientRequest> open(
    String method,
    String host,
    int port,
    String path,
  ) => openUrl(method, Uri(scheme: 'http', host: host, port: port, path: path));

  @override
  Future<HttpClientRequest> getUrl(Uri url) => openUrl('GET', url);
  @override
  Future<HttpClientRequest> postUrl(Uri url) => openUrl('POST', url);
  @override
  Future<HttpClientRequest> headUrl(Uri url) => openUrl('HEAD', url);
  @override
  Future<HttpClientRequest> putUrl(Uri url) => openUrl('PUT', url);
  @override
  Future<HttpClientRequest> deleteUrl(Uri url) => openUrl('DELETE', url);
  @override
  Future<HttpClientRequest> patchUrl(Uri url) => openUrl('PATCH', url);
  @override
  Future<HttpClientRequest> get(String host, int port, String path) =>
      open('GET', host, port, path);
  @override
  Future<HttpClientRequest> post(String host, int port, String path) =>
      open('POST', host, port, path);
  @override
  Future<HttpClientRequest> head(String host, int port, String path) =>
      open('HEAD', host, port, path);
  @override
  Future<HttpClientRequest> put(String host, int port, String path) =>
      open('PUT', host, port, path);
  @override
  Future<HttpClientRequest> delete(String host, int port, String path) =>
      open('DELETE', host, port, path);
  @override
  Future<HttpClientRequest> patch(String host, int port, String path) =>
      open('PATCH', host, port, path);
  @override
  void close({bool force = false}) {}
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnsupportedError(
    'Offline HttpClient does not support ${invocation.memberName}',
  );
}

/// Pure state machine governing demand-driven hardware vsync frame policy
/// transitions for [_RealVsyncIntegrationBinding].
///
/// Exposed for unit testing so idle-spin suppression and active-frame
/// pass-through can be verified offline without touching production code.
@visibleForTesting
class DemandDrivenVsyncGate {
  bool _appRequestedFrame = false;
  bool _skippedCurrentFrame = false;

  LiveTestWidgetsFlutterBindingFramePolicy onScheduleFrame() {
    _appRequestedFrame = true;
    return LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;
  }

  LiveTestWidgetsFlutterBindingFramePolicy onBeginFrame({
    required bool hasScheduledFrame,
  }) {
    final requested = _appRequestedFrame || hasScheduledFrame;
    _appRequestedFrame = false;
    if (requested) {
      _skippedCurrentFrame = false;
      return LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;
    }
    _skippedCurrentFrame = true;
    return LiveTestWidgetsFlutterBindingFramePolicy.onlyPumps;
  }

  /// Returns `benchmark` when the current frame was an unrequested idle spin
  /// so `LiveTestWidgetsFlutterBinding.handleDrawFrame` stops re-scheduling
  /// empty frames; returns `null` to keep the active policy untouched.
  LiveTestWidgetsFlutterBindingFramePolicy? onDrawFrame() {
    final skipped = _skippedCurrentFrame;
    _skippedCurrentFrame = false;
    return skipped ? LiveTestWidgetsFlutterBindingFramePolicy.benchmark : null;
  }
}

/// IntegrationTest binding for Android Profile verification that lets real
/// hardware Choreographer vsync drive every framework-scheduled animation frame
/// while suppressing LiveTestWidgetsFlutterBinding's unconditional idle spin
/// loop so idle checks and percentiles remain undiluted.
class _RealVsyncIntegrationBinding
    extends IntegrationTestWidgetsFlutterBinding {
  final DemandDrivenVsyncGate _gate = DemandDrivenVsyncGate();

  static IntegrationTestWidgetsFlutterBinding ensureRealVsyncInitialized() {
    try {
      return IntegrationTestWidgetsFlutterBinding.instance;
    } catch (_) {
      return _RealVsyncIntegrationBinding();
    }
  }

  @override
  void scheduleFrame() {
    framePolicy = _gate.onScheduleFrame();
    super.scheduleFrame();
  }

  @override
  void scheduleForcedFrame() {
    framePolicy = _gate.onScheduleFrame();
    super.scheduleForcedFrame();
  }

  @override
  void handleBeginFrame(Duration? rawTimeStamp) {
    framePolicy = _gate.onBeginFrame(hasScheduledFrame: hasScheduledFrame);
    super.handleBeginFrame(rawTimeStamp);
  }

  @override
  void handleDrawFrame() {
    final overridePolicy = _gate.onDrawFrame();
    if (overridePolicy != null) {
      framePolicy = overridePolicy;
    }
    super.handleDrawFrame();
  }
}
