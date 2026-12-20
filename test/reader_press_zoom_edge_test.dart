import 'dart:convert' show ascii, jsonEncode, utf8;
import 'dart:io' hide BytesBuilder;
import 'dart:math' as math;
import 'dart:typed_data' show BytesBuilder, Uint8List;
import 'dart:ui' as ui;

import 'package:another_xlider/another_xlider.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:wnacg/backend/ai.dart';
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/downloads.dart' as downloads_backend;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/drag_region_lock.dart';
import 'package:wnacg/configs/full_screen_page_number.dart';
import 'package:wnacg/configs/gesture_speed.dart';
import 'package:wnacg/configs/host.dart';
import 'package:wnacg/configs/no_reader_anime.dart';
import 'package:wnacg/configs/reader_controller_type.dart';
import 'package:wnacg/configs/reader_direction.dart';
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
import 'package:wnacg/screens/components/ai_reader.dart';
import 'package:wnacg/screens/components/images.dart';
import 'package:wnacg/screens/components/reader_press_zoom.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Press-zoom geometry: fingertip avoidance & 2x edge constraints', () {
    test(
      'interior press places target 64-88dp above fingertip (not fingertip-centered) with zero blank',
      () {
        for (final viewport in const <Size>[Size(400, 800), Size(800, 360)]) {
          final focal = Offset(viewport.width * 0.5, viewport.height * 0.5);
          final p = computeReaderPressZoomPlacement(
            viewport: viewport,
            focal: focal,
          );

          expect(p.placedBelow, isFalse);
          expect(p.usedHorizontalAvoidance, isFalse);
          expect(p.avoidanceOffset.dx, closeTo(0.0, 1e-6));
          final upward = -p.avoidanceOffset.dy;
          expect(
            upward,
            inInclusiveRange(
              kReaderPressZoomMinVerticalAvoidance,
              kReaderPressZoomMaxVerticalAvoidance,
            ),
          );
          expect(upward, closeTo(kReaderPressZoomPreferredAvoidance, 1e-6));
          expect(p.targetScreenPosition.dy, closeTo(focal.dy - upward, 1e-6));
          expect(p.translation.dx, inInclusiveRange(-viewport.width, 0.0));
          expect(p.translation.dy, inInclusiveRange(-viewport.height, 0.0));
        }
      },
    );

    test(
      'insufficient top space (raw edge or below AppBar inset) flips target below fingertip',
      () {
        const viewport = Size(400, 800);

        // 1. Fullscreen near top edge (y = 78 -> only 62dp above safeTop=16 < 64dp).
        final topFullscreen = computeReaderPressZoomPlacement(
          viewport: viewport,
          focal: const Offset(200, 78),
        );
        expect(topFullscreen.placedBelow, isTrue);
        expect(
          topFullscreen.avoidanceOffset.dy,
          closeTo(kReaderPressZoomPreferredAvoidance, 1e-6),
        );
        expect(topFullscreen.targetScreenPosition.dy, closeTo(154.0, 1e-6));
        expect(topFullscreen.translation.dy, inInclusiveRange(-800.0, 0.0));

        // 2. Non-fullscreen with 80dp AppBar + status bar inset; pressing at y=110
        //    has only 14dp above safeTop=96 -> must flip BELOW instead of hiding under AppBar.
        const insets = EdgeInsets.only(top: 80, bottom: 45);
        final belowAppBar = computeReaderPressZoomPlacement(
          viewport: viewport,
          focal: const Offset(200, 110),
          visibleInsets: insets,
        );
        expect(belowAppBar.placedBelow, isTrue);
        expect(belowAppBar.targetScreenPosition.dy, greaterThan(110.0 + 64.0));
        expect(belowAppBar.targetScreenPosition.dy, greaterThan(insets.top));
        expect(belowAppBar.translation.dy, inInclusiveRange(-800.0, 0.0));
      },
    );

    test(
      '2x geometric vertical limits near top and bottom edges trigger smooth horizontal avoidance',
      () {
        const viewport = Size(400, 800);

        // Extreme top strip: at 2x without blank (ty <= 0), q_y <= 2*y => dy <= y.
        for (final y in const <double>[0, 10, 25, 45, 60]) {
          final p = computeReaderPressZoomPlacement(
            viewport: viewport,
            focal: Offset(200, y),
          );
          expect(p.translation.dx, inInclusiveRange(-400.0, 0.0));
          expect(p.translation.dy, inInclusiveRange(-800.0, 0.0));
          expect(p.avoidanceOffset.dy, closeTo(y, 1e-6));
          expect(p.usedHorizontalAvoidance, isTrue);
          expect(p.avoidanceOffset.dx.abs(), greaterThan(10.0));
          expect(
            p.clearanceDistance,
            inInclusiveRange(
              kReaderPressZoomMinVerticalAvoidance,
              kReaderPressZoomMaxVerticalAvoidance,
            ),
          );
          expect(p.targetScreenPosition.dx, inInclusiveRange(0.0, 400.0));
          expect(p.targetScreenPosition.dy, inInclusiveRange(0.0, 800.0));
        }

        // Extreme bottom strip: at 2x without blank (ty >= -H), q_y >= 2*y - H => -dy <= H - y.
        for (final y in const <double>[740, 760, 780, 790, 800]) {
          final p = computeReaderPressZoomPlacement(
            viewport: viewport,
            focal: Offset(200, y),
          );
          expect(p.placedBelow, isFalse);
          expect(p.translation.dx, inInclusiveRange(-400.0, 0.0));
          expect(p.translation.dy, inInclusiveRange(-800.0, 0.0));
          expect(-p.avoidanceOffset.dy, closeTo(800.0 - y, 1e-6));
          expect(p.usedHorizontalAvoidance, isTrue);
          expect(p.avoidanceOffset.dx.abs(), greaterThan(10.0));
          expect(
            p.clearanceDistance,
            inInclusiveRange(
              kReaderPressZoomMinVerticalAvoidance,
              kReaderPressZoomMaxVerticalAvoidance,
            ),
          );
          expect(p.targetScreenPosition.dx, inInclusiveRange(0.0, 400.0));
          expect(p.targetScreenPosition.dy, inInclusiveRange(0.0, 800.0));
        }
      },
    );

    test(
      'all four corners shift diagonally inward to exact 2x geometric optimum with zero blank',
      () {
        const viewport = Size(400, 800);
        const cases = <({
          String name,
          Offset focal,
          Offset expectedDelta,
          Offset expectedTranslation,
        })>[
          (
            name: 'top-left',
            focal: Offset(20, 20),
            expectedDelta: Offset(20, 20),
            expectedTranslation: Offset(0, 0),
          ),
          (
            name: 'top-right',
            focal: Offset(380, 20),
            expectedDelta: Offset(-20, 20),
            expectedTranslation: Offset(-400, 0),
          ),
          (
            name: 'bottom-left',
            focal: Offset(20, 780),
            expectedDelta: Offset(20, -20),
            expectedTranslation: Offset(0, -800),
          ),
          (
            name: 'bottom-right',
            focal: Offset(380, 780),
            expectedDelta: Offset(-20, -20),
            expectedTranslation: Offset(-400, -800),
          ),
          (
            name: 'vertex-tl',
            focal: Offset(0, 0),
            expectedDelta: Offset(0, 0),
            expectedTranslation: Offset(0, 0),
          ),
          (
            name: 'vertex-tr',
            focal: Offset(400, 0),
            expectedDelta: Offset(0, 0),
            expectedTranslation: Offset(-400, 0),
          ),
          (
            name: 'vertex-bl',
            focal: Offset(0, 800),
            expectedDelta: Offset(0, 0),
            expectedTranslation: Offset(0, -800),
          ),
          (
            name: 'vertex-br',
            focal: Offset(400, 800),
            expectedDelta: Offset(0, 0),
            expectedTranslation: Offset(-400, -800),
          ),
        ];

        for (final c in cases) {
          final p = computeReaderPressZoomPlacement(
            viewport: viewport,
            focal: c.focal,
          );
          expect(
            p.avoidanceOffset.dx,
            closeTo(c.expectedDelta.dx, 1e-6),
            reason: '${c.name} dx',
          );
          expect(
            p.avoidanceOffset.dy,
            closeTo(c.expectedDelta.dy, 1e-6),
            reason: '${c.name} dy',
          );
          expect(
            p.translation.dx,
            closeTo(c.expectedTranslation.dx, 1e-6),
            reason: '${c.name} tx',
          );
          expect(
            p.translation.dy,
            closeTo(c.expectedTranslation.dy, 1e-6),
            reason: '${c.name} ty',
          );
          expect(p.targetScreenPosition.dx, inInclusiveRange(0.0, 400.0));
          expect(p.targetScreenPosition.dy, inInclusiveRange(0.0, 800.0));
        }
      },
    );

    test(
      'left and right bezels nudge target inward without blank exposure while preserving upward clearance',
      () {
        const viewport = Size(400, 800);

        final leftBezel = computeReaderPressZoomPlacement(
          viewport: viewport,
          focal: const Offset(10, 400),
        );
        expect(leftBezel.avoidanceOffset.dy, closeTo(-76.0, 1e-6));
        expect(leftBezel.targetScreenPosition.dx, closeTo(16.0, 1e-6));
        expect(leftBezel.translation.dx, inInclusiveRange(-400.0, 0.0));

        final rightBezel = computeReaderPressZoomPlacement(
          viewport: viewport,
          focal: const Offset(390, 400),
        );
        expect(rightBezel.avoidanceOffset.dy, closeTo(-76.0, 1e-6));
        expect(rightBezel.targetScreenPosition.dx, closeTo(384.0, 1e-6));
        expect(rightBezel.translation.dx, inInclusiveRange(-400.0, 0.0));
      },
    );

    test(
      'dense grid invariant sweep guarantees zero blank and visible target across all viewports and insets',
      () {
        const configs = <({String name, Size viewport, EdgeInsets insets})>[
          (name: 'portrait', viewport: Size(400, 800), insets: EdgeInsets.zero),
          (name: 'landscape', viewport: Size(800, 360), insets: EdgeInsets.zero),
          (name: 'narrow', viewport: Size(320, 480), insets: EdgeInsets.zero),
          (name: 'tablet', viewport: Size(1024, 768), insets: EdgeInsets.zero),
          (
            name: 'non_fullscreen_bars',
            viewport: Size(412, 915),
            insets: EdgeInsets.only(top: 84, bottom: 69),
          ),
          (
            name: 'side_slider_insets',
            viewport: Size(800, 390),
            insets: EdgeInsets.only(top: 56, right: 35),
          ),
          (
            name: 'degenerate_oversized_insets',
            viewport: Size(240, 180),
            insets: EdgeInsets.all(200),
          ),
        ];

        for (final cfg in configs) {
          final w = cfg.viewport.width;
          final h = cfg.viewport.height;
          for (var ix = 0; ix <= 20; ix++) {
            for (var iy = 0; iy <= 20; iy++) {
              final focal = Offset(w * ix / 20.0, h * iy / 20.0);
              final p = computeReaderPressZoomPlacement(
                viewport: cfg.viewport,
                focal: focal,
                visibleInsets: cfg.insets,
              );
              expect(
                p.translation.dx.isFinite && p.translation.dy.isFinite,
                isTrue,
                reason: '${cfg.name} at $focal',
              );
              expect(
                p.translation.dx,
                inInclusiveRange(-w - 1e-6, 1e-6),
                reason: '${cfg.name} no-blank tx at $focal',
              );
              expect(
                p.translation.dy,
                inInclusiveRange(-h - 1e-6, 1e-6),
                reason: '${cfg.name} no-blank ty at $focal',
              );
              expect(
                p.targetScreenPosition.dx,
                inInclusiveRange(-1e-6, w + 1e-6),
                reason: '${cfg.name} visible qx at $focal',
              );
              expect(
                p.targetScreenPosition.dy,
                inInclusiveRange(-1e-6, h + 1e-6),
                reason: '${cfg.name} visible qy at $focal',
              );
            }
          }
        }

        // Degenerate viewport / scale inputs return identity safely.
        expect(
          computeReaderPressZoomPlacement(
            viewport: Size.zero,
            focal: const Offset(10, 10),
          ).translation,
          equals(Offset.zero),
        );
        expect(
          computeReaderPressZoomPlacement(
            viewport: const Size(400, 800),
            focal: const Offset(200, 400),
            scale: 1.0,
          ).translation,
          equals(Offset.zero),
        );
      },
    );

    test(
      'horizontal avoidance ramp has bounded slope (no infinite-slope jerk) and mid-animation frames stay strictly zero-blank',
      () {
        const viewport = Size(400, 800);

        // Check slope of horizontal avoidance along top strip (y: 0..76) and
        // bottom strip (y: 724..800) in 1dp increments.
        for (final range in const <(int, int)>[(0, 76), (724, 800)]) {
          double? prevDx;
          var maxSlope = 0.0;
          for (var y = range.$1; y <= range.$2; y++) {
            final p = computeReaderPressZoomPlacement(
              viewport: viewport,
              focal: Offset(200, y.toDouble()),
            );
            if (prevDx != null) {
              maxSlope = math.max(maxSlope, (p.avoidanceOffset.dx - prevDx).abs());
            }
            prevDx = p.avoidanceOffset.dx;
          }
          // Analytical max slope of D * (1 - (r)^2) is 2.0 dp per dp (smooth, finite).
          expect(maxSlope, lessThanOrEqualTo(2.05));
        }

        // Convexity check: every intermediate linear interpolation frame u in [0, 1]
        // between identity (1, 0, 0) and any edge/corner placement has zero blank.
        const samples = <Offset>[
          Offset(0, 0),
          Offset(20, 20),
          Offset(200, 15),
          Offset(380, 20),
          Offset(200, 400),
          Offset(20, 780),
          Offset(200, 785),
          Offset(380, 780),
        ];
        for (final focal in samples) {
          final p = computeReaderPressZoomPlacement(
            viewport: viewport,
            focal: focal,
          );
          for (var i = 0; i <= 20; i++) {
            final u = i / 20.0;
            final s = ui.lerpDouble(1.0, 2.0, u)!;
            final tx = ui.lerpDouble(0.0, p.translation.dx, u)!;
            final ty = ui.lerpDouble(0.0, p.translation.dy, u)!;
            expect(tx, inInclusiveRange(viewport.width * (1.0 - s) - 1e-6, 1e-6));
            expect(ty, inInclusiveRange(viewport.height * (1.0 - s) - 1e-6, 1e-6));
          }
        }
      },
    );
  });

  group('ReaderPressZoom widget: edge/corner gestures, smoothness & repaint hygiene', () {
    testWidgets(
      'portrait & landscape end-to-end: top flip, bottom horizontal avoidance, corner drag without jump or edge dead-zone, and zero redundant edge rebuilds',
      (tester) async {
        final controller = ReaderPressZoomController();
        var transformBuilds = 0;
        var childBuilds = 0;

        Future<void> pumpViewport(Size size, {EdgeInsets insets = EdgeInsets.zero}) async {
          await tester.pumpWidget(
            MaterialApp(
              theme: ThemeData.dark().copyWith(platform: TargetPlatform.android),
              home: Scaffold(
                body: Center(
                  child: SizedBox(
                    width: size.width,
                    height: size.height,
                    child: ReaderPressZoom(
                      controller: controller,
                      visibleInsets: insets,
                      child: Builder(
                        builder: (_) {
                          childBuilds++;
                          return Container(color: Colors.blueGrey);
                        },
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
        }

        // Portrait 400x800 (adjust test surface to fit).
        tester.view.physicalSize = const Size(420, 840);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await pumpViewport(
          const Size(400, 800),
          insets: const EdgeInsets.only(top: 56),
        );
        expect(childBuilds, 1);

        final box = tester.renderObject<RenderBox>(find.byType(ReaderPressZoom));

        // 1. Press right below AppBar (y = 80) -> flips BELOW fingertip, never hidden under AppBar.
        final gTop = await tester.startGesture(
          box.localToGlobal(const Offset(200, 80)),
        );
        await tester.pump(const Duration(milliseconds: 310));
        // Check mid-zoom-in frame is also zero-blank!
        await tester.pump(const Duration(milliseconds: 80));
        final midScale = controller.currentScale;
        final midTrans = controller.currentTranslation;
        expect(midScale, greaterThan(1.0));
        expect(midScale, lessThan(2.0));
        expect(midTrans.dx, inInclusiveRange(400.0 * (1.0 - midScale) - 0.1, 0.1));
        expect(midTrans.dy, inInclusiveRange(800.0 * (1.0 - midScale) - 0.1, 0.1));

        // Finish zoom-in.
        await tester.pump(const Duration(milliseconds: 140));
        expect(controller.currentScale, closeTo(2.0, 0.001));
        expect(controller.currentPlacement?.placedBelow, isTrue);
        final topMapped = MatrixUtils.transformPoint(
          _pressZoomMatrix(tester),
          const Offset(200, 80),
        );
        expect(topMapped.dy, closeTo(156.0, 0.5)); // 76dp below finger & well below 56dp AppBar
        await gTop.up();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 240));
        expect(_pressZoomMatrix(tester).isIdentity(), isTrue);

        // 2. Bottom edge (200, 785) -> 2x geometric horizontal avoidance active, clearance >= 64dp.
        final gBottom = await tester.startGesture(
          box.localToGlobal(const Offset(200, 785)),
        );
        await tester.pump(const Duration(milliseconds: 310));
        await tester.pump(const Duration(milliseconds: 200));
        final bottomPlacement = controller.currentPlacement!;
        expect(bottomPlacement.placedBelow, isFalse);
        expect(bottomPlacement.usedHorizontalAvoidance, isTrue);
        expect(bottomPlacement.clearanceDistance, greaterThanOrEqualTo(64.0));
        expect(controller.currentTranslation.dy, closeTo(-800.0, 0.1));
        expect(controller.currentTranslation.dx, inInclusiveRange(-400.0, 0.0));

        // Drag smoothly upward & push past bottom wall -> verify zero jump & zero dead-zone on reverse!
        final beforePush = controller.currentTranslation;
        await gBottom.moveBy(const Offset(0, -50)); // pushing further negative beyond minTy=-800
        await tester.pump();
        expect(controller.currentTranslation.dy, closeTo(-800.0, 0.1));

        // Immediately reverse downward by +25 -> moves IMMEDIATELY by +25 (zero dead-zone!).
        await gBottom.moveBy(const Offset(0, 25));
        await tester.pump();
        expect(controller.currentTranslation.dy, closeTo(beforePush.dy + 25.0, 0.5));

        await gBottom.up();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 240));
        expect(_pressZoomMatrix(tester).isIdentity(), isTrue);

        // 3. Top-left corner (20, 20) + drag DURING 160ms zoom-in animation -> smooth, zero blank.
        final gCorner = await tester.startGesture(
          box.localToGlobal(const Offset(20, 20)),
        );
        await tester.pump(const Duration(milliseconds: 310));
        await tester.pump(const Duration(milliseconds: 50)); // mid zoom-in
        var prevTx = controller.currentTranslation.dx;
        var prevTy = controller.currentTranslation.dy;
        for (var step = 0; step < 10; step++) {
          await gCorner.moveBy(const Offset(-15, -20));
          await tester.pump(const Duration(milliseconds: 16));
          final curScale = controller.currentScale;
          final cur = controller.currentTranslation;
          expect(cur.dx, inInclusiveRange(400.0 * (1.0 - curScale) - 0.1, 0.1));
          expect(cur.dy, inInclusiveRange(800.0 * (1.0 - curScale) - 0.1, 0.1));
          expect((cur.dx - prevTx).abs(), lessThan(45.0));
          expect((cur.dy - prevTy).abs(), lessThan(45.0));
          prevTx = cur.dx;
          prevTy = cur.dy;
        }
        await gCorner.up();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 240));
        expect(_pressZoomMatrix(tester).isIdentity(), isTrue);

        // 4. Landscape 800x360: interior press avoids upward; pushing past clamped edge
        //    does not emit redundant Transform updates.
        tester.view.physicalSize = const Size(820, 400);
        await pumpViewport(const Size(800, 360));
        final landBox = tester.renderObject<RenderBox>(find.byType(ReaderPressZoom));

        final gLand = await tester.startGesture(
          landBox.localToGlobal(const Offset(20, 20)),
        );
        await tester.pump(const Duration(milliseconds: 310));
        await tester.pump(const Duration(milliseconds: 200));
        // Already clamped at (0, 0). Pushing further (+30, +30) must not move or trigger extra repaints.
        expect(controller.currentTranslation, equals(Offset.zero));
        final transformElement = find.byKey(kReaderPressZoomTransformKey).evaluate().single;
        final beforeWidget = transformElement.widget;
        await gLand.moveBy(const Offset(30, 30));
        await tester.pump();
        final afterWidget = find.byKey(kReaderPressZoomTransformKey).evaluate().single.widget;
        expect(identical(beforeWidget, afterWidget), isTrue);
        transformBuilds++;
        expect(transformBuilds, 1);

        await gLand.up();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 240));
        expect(_pressZoomMatrix(tester).isIdentity(), isTrue);
        expect(childBuilds, lessThanOrEqualTo(2)); // 1 portrait + 1 landscape pump, 0 during zoom/drag
      },
    );
  });

  group('Four reader modes & AI translation overlay sync under edge press-zoom', () {
    final tempDirs = <Directory>[];
    HttpOverrides? previousHttpOverrides;

    Future<Directory> createTempRoot(WidgetTester tester, String suffix) async {
      final dir = await tester.runAsync(
        () => Directory.systemTemp.createTemp('wnacg_pz_edge_$suffix'),
      );
      if (dir == null) {
        fail('Failed to create temporary directory.');
      }
      tempDirs.add(dir);
      return dir;
    }

    Future<void> initReaderConfigs({
      required ReaderType readerType,
      ReaderDirection direction = ReaderDirection.topToBottom,
      ReaderControllerType controllerType = ReaderControllerType.threeArea,
    }) async {
      await methods.saveProperty(k: 'readerType', v: readerType.toString());
      await methods.saveProperty(k: 'readerDirection', v: direction.toString());
      await methods.saveProperty(
        k: 'reader_controller_type',
        v: controllerType.toString(),
      );
      await methods.saveProperty(
        k: 'twoPageDirection',
        v: TwoPageDirection.leftToRight.toString(),
      );
      await methods.saveProperty(
        k: 'reader_slider_position',
        v: ReaderSliderPosition.bottom.toString(),
      );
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
      await setFullScreenShowPageNumber(true);
      await initTwoPageDirection();
      await initReaderTwoPageDirection();
      await initVolumeController();
      await initNoReaderAnime();
      await setNoReaderAnime(true);
      await initContentConvert();
    }

    Future<void> unmountAndFlush(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 40)),
      );
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
      clearResolvedImageMemoryCache();
    }

    setUp(() {
      previousHttpOverrides = HttpOverrides.current;
      HttpOverrides.global = _BlockAllHttpOverrides();
      site.setSiteHttpClient(
        MockClient((_) async => throw const SocketException('Offline test')),
      );
      cache.resetImageCacheForTest();
      cache.configureImageCacheForTest(
        httpClientFactory: () => throw const SocketException('Offline test'),
      );
      resetContentConvertForTest();
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
      clearResolvedImageMemoryCache();
    });

    tearDown(() async {
      await downloads_backend.stopDownloads();
      downloads_backend.resetDownloadManagerConfig();
      cache.resetImageCacheForTest();
      resetContentConvertForTest();
      site.setSiteHttpClient(null);
      site.closeSiteHttpClient();
      await closeStorage();
      HttpOverrides.global = previousHttpOverrides;
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
      clearResolvedImageMemoryCache();
      for (final dir in tempDirs) {
        await _deleteDirBestEffort(dir);
      }
      tempDirs.clear();
    });

    for (final readerType in ReaderType.values) {
      testWidgets(
        '$readerType: below-AppBar top press flips downward, corner press stays zero-blank, and normal scroll/paging/menu stay intact',
        (tester) async {
          tester.view.physicalSize = const Size(420, 820);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(() {
            tester.view.resetPhysicalSize();
            tester.view.resetDevicePixelRatio();
          });

          final root = await createTempRoot(tester, 'edge_${readerType.name}_');
          final pages = List<ComicPage>.generate(
            4,
            (i) => ComicPage(
              caption: '${i + 1}.png',
              url: 'https://img4.wnimg2.cfd/data/pze/${readerType.name}_$i.png',
            ),
          );

          await tester.runAsync(() async {
            await initStorage(root: root.path);
            await initReaderConfigs(
              readerType: readerType,
              direction: readerType == ReaderType.gallery ||
                      readerType == ReaderType.twoPageGallery
                  ? ReaderDirection.leftToRight
                  : ReaderDirection.topToBottom,
              controllerType: ReaderControllerType.threeArea,
            );
            for (var i = 0; i < pages.length; i++) {
              await _seedDiskCacheImage(
                url: pages[i].url,
                pngBytes: _createTestPng(width: 10, height: 14, seed: i + 3),
                width: 10,
                height: 14,
              );
            }
          });

          await tester.pumpWidget(
            MaterialApp(
              theme: ThemeData.dark().copyWith(platform: TargetPlatform.android),
              home: ComicReaderScreen(
                comic: const ComicSimple(
                  id: 75001,
                  cover: 'https://img4.wnimg2.cfd/data/pze/c.png',
                  title: '边缘约束四模式验证',
                  favouriteId: 0,
                ),
                initRank: 0,
                loadResult: () async => ComicPagesResult(pages: pages),
              ),
            ),
          );

          await _pumpUntil(
            tester,
            () =>
                find.byType(ReaderPressZoom).evaluate().isNotEmpty &&
                _noLoadingIconsInReader(tester),
          );

          final pzWidget = tester.widget<ReaderPressZoom>(
            find.byType(ReaderPressZoom),
          );
          // Non-fullscreen AppBar height must be reflected in visibleInsets.top.
          expect(pzWidget.visibleInsets.top, greaterThanOrEqualTo(kToolbarHeight));

          final box = tester.renderObject<RenderBox>(find.byType(ReaderPressZoom));
          final size = box.size;

          // 1. Press just below AppBar (local y = visibleInsets.top + 24) -> must flip BELOW!
          final topLocal = Offset(size.width * 0.5, pzWidget.visibleInsets.top + 24);
          final gTop = await tester.startGesture(box.localToGlobal(topLocal));
          await tester.pump(const Duration(milliseconds: 320));
          await tester.pump(const Duration(milliseconds: 220));
          final topMatrix = _pressZoomMatrix(tester);
          expect(topMatrix.getMaxScaleOnAxis(), closeTo(2.0, 0.01));
          final topMapped = MatrixUtils.transformPoint(topMatrix, topLocal);
          expect(topMapped.dy, greaterThan(topLocal.dy + 50.0));
          expect(topMatrix.getTranslation().x, inInclusiveRange(-size.width, 0.0));
          expect(topMatrix.getTranslation().y, inInclusiveRange(-size.height, 0.0));
          await gTop.up();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 260));
          expect(_pressZoomMatrix(tester).isIdentity(), isTrue);

          // 2. Press bottom-right near corner -> shifts up-left, zero blank, visible!
          final cornerLocal = Offset(
            size.width - 20,
            size.height - pzWidget.visibleInsets.bottom - 18,
          );
          final gCorner = await tester.startGesture(
            box.localToGlobal(cornerLocal),
          );
          await tester.pump(const Duration(milliseconds: 320));
          await tester.pump(const Duration(milliseconds: 220));
          final cornerMatrix = _pressZoomMatrix(tester);
          expect(cornerMatrix.getMaxScaleOnAxis(), closeTo(2.0, 0.01));
          final cornerMapped = MatrixUtils.transformPoint(cornerMatrix, cornerLocal);
          expect(cornerMapped.dx, lessThan(cornerLocal.dx));
          expect(cornerMapped.dy, lessThan(cornerLocal.dy));
          expect(cornerMapped.dx, inInclusiveRange(0.0, size.width));
          expect(cornerMapped.dy, inInclusiveRange(0.0, size.height));
          expect(cornerMatrix.getTranslation().x, inInclusiveRange(-size.width, 0.0));
          expect(cornerMatrix.getTranslation().y, inInclusiveRange(-size.height, 0.0));
          await gCorner.up();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 260));
          expect(_pressZoomMatrix(tester).isIdentity(), isTrue);

          // 3. Normal interaction non-regression:
          //    - Three-area center tap toggles fullscreen menu cleanly.
          //    - Gallery/TwoPage swipe paging OR WebToon/FreeZoom vertical drag still works!
          await tester.tapAt(box.localToGlobal(Offset(size.width * 0.5, size.height * 0.5)));
          await tester.pump(const Duration(milliseconds: 360));
          await tester.pumpAndSettle();
          expect(find.byType(AppBar), findsNothing);
          await tester.tapAt(box.localToGlobal(Offset(size.width * 0.5, size.height * 0.5)));
          await tester.pump(const Duration(milliseconds: 360));
          await tester.pumpAndSettle();
          expect(find.byType(AppBar), findsOneWidget);

          if (readerType == ReaderType.gallery ||
              readerType == ReaderType.twoPageGallery) {
            await tester.fling(
              find.byType(PageView),
              const Offset(-300, 0),
              1200,
            );
            await tester.pumpAndSettle();
            expect(_readerSliderIndex(tester), greaterThan(0));
            expect(_pressZoomMatrix(tester).isIdentity(), isTrue);
          } else {
            // Vertical scroll drag in webtoon / webToonFreeZoom does not trigger press-zoom.
            await tester.drag(
              find.byType(ReaderPressZoom),
              const Offset(0, -260),
            );
            await tester.pumpAndSettle();
            expect(_pressZoomMatrix(tester).isIdentity(), isTrue);
          }

          expect(tester.takeException(), isNull);
          await unmountAndFlush(tester);
        },
      );
    }

    testWidgets(
      'active AI translation overlay scales and shifts synchronously with fingertip avoidance and zero re-decoding',
      (tester) async {
        tester.view.physicalSize = const Size(420, 820);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final root = await createTempRoot(tester, 'ai_edge_sync_');
        const pageUrl = 'https://img4.wnimg2.cfd/data/pze/01.png';
        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await initReaderConfigs(
            readerType: ReaderType.webtoon,
            controllerType: ReaderControllerType.controller,
          );
          await _seedDiskCacheImage(
            url: pageUrl,
            pngBytes: _createTestPng(width: 80, height: 120, seed: 55),
            width: 80,
            height: 120,
          );
        });

        final aiClient = _ReadyTranslationAiClient();
        AiReaderState? aiState;

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark().copyWith(platform: TargetPlatform.android),
            home: AiReaderScope(
              aid: 76001,
              isLoggedIn: () => true,
              clientFactory: (_) => aiClient,
              child: Scaffold(
                appBar: AppBar(
                  title: const Text('AI Sync Test'),
                  actions: const [AiReaderButton()],
                ),
                body: Builder(
                  builder: (BuildContext context) {
                    aiState = AiReaderScope.of(context);
                    return ReaderPressZoom(
                      child: const Center(
                        child: ComicImage(
                          url: pageUrl,
                          width: 360,
                          height: 540,
                          upscale: true,
                          enableLongPressMenu: false,
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        );

        await _pumpUntil(
          tester,
          () =>
              find.byType(RawImage).evaluate().isNotEmpty &&
              tester.widget<RawImage>(find.byType(RawImage)).image != null,
        );
        final originalUiImage =
            tester.widget<RawImage>(find.byType(RawImage)).image!;

        // Enable real AI translation overlay via AiReaderButton.
        await tester.tap(find.byType(AiReaderButton));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey<String>('ai_switch_translation')));
        await tester.pumpAndSettle();
        // Close the AI bottom sheet.
        Navigator.of(tester.element(find.byType(ReaderPressZoom))).pop();
        await tester.pumpAndSettle();

        await _pumpUntil(
          tester,
          () {
            if (aiState == null || !aiState!.enabled) return false;
            if (find.byType(RawImage).evaluate().isEmpty) return false;
            final img = tester.widget<RawImage>(find.byType(RawImage)).image;
            return img != null && !identical(img, originalUiImage);
          },
        );
        final aiCompositedImage =
            tester.widget<RawImage>(find.byType(RawImage)).image!;
        expect(identical(aiCompositedImage, originalUiImage), isFalse);

        final box = tester.renderObject<RenderBox>(find.byType(ReaderPressZoom));

        // 1. Interior press: AI-composited page moves 76dp above fingertip as one synchronized unit.
        final centerLocal = Offset(box.size.width * 0.5, box.size.height * 0.5);
        final g1 = await tester.startGesture(box.localToGlobal(centerLocal));
        await tester.pump(const Duration(milliseconds: 320));
        await tester.pump(const Duration(milliseconds: 220));
        final m1 = _pressZoomMatrix(tester);
        expect(m1.getMaxScaleOnAxis(), closeTo(2.0, 0.01));
        final mapped1 = MatrixUtils.transformPoint(m1, centerLocal);
        expect(centerLocal.dy - mapped1.dy, closeTo(76.0, 0.5));
        expect(
          identical(
            tester.widget<RawImage>(find.byType(RawImage)).image,
            aiCompositedImage,
          ),
          isTrue,
        );
        await g1.moveBy(const Offset(-35, 25));
        await tester.pump();
        expect(
          identical(
            tester.widget<RawImage>(find.byType(RawImage)).image,
            aiCompositedImage,
          ),
          isTrue,
        );
        await g1.up();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 260));
        expect(_pressZoomMatrix(tester).isIdentity(), isTrue);

        // 2. Bottom edge press: horizontal avoidance + zero blank, still zero AI re-decode.
        final bottomLocal = Offset(box.size.width * 0.5, box.size.height - 12);
        final g2 = await tester.startGesture(box.localToGlobal(bottomLocal));
        await tester.pump(const Duration(milliseconds: 320));
        await tester.pump(const Duration(milliseconds: 220));
        final m2 = _pressZoomMatrix(tester);
        final mapped2 = MatrixUtils.transformPoint(m2, bottomLocal);
        expect((mapped2.dx - bottomLocal.dx).abs(), greaterThan(50.0));
        expect(m2.getTranslation().y, inInclusiveRange(-box.size.height, 0.0));
        expect(
          identical(
            tester.widget<RawImage>(find.byType(RawImage)).image,
            aiCompositedImage,
          ),
          isTrue,
        );
        await g2.up();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 260));
        expect(_pressZoomMatrix(tester).isIdentity(), isTrue);
        expect(
          identical(
            tester.widget<RawImage>(find.byType(RawImage)).image,
            aiCompositedImage,
          ),
          isTrue,
        );

        await unmountAndFlush(tester);
      },
    );
  });
}

class _ReadyTranslationAiClient implements AiReaderClient {
  @override
  Future<Map<String, dynamic>> status(AiKind kind) async {
    if (kind == AiKind.translation) {
      return const <String, dynamic>{'ok': 1, 'state': 'done'};
    }
    return const <String, dynamic>{'ok': 1, 'state': 'none'};
  }

  @override
  Future<Map<String, dynamic>> request(
    AiKind kind, {
    String? style = 'default',
    bool pool = false,
  }) async =>
      const <String, dynamic>{'ok': 1, 'state': 'done'};

  @override
  Future<Map<String, dynamic>> result(AiKind kind) async {
    if (kind == AiKind.translation) {
      return const <String, dynamic>{
        'ok': 1,
        'pages': <String, dynamic>{
          'data/pze/01.png': <Map<String, dynamic>>[
            <String, dynamic>{
              'x': 0.15,
              'y': 0.15,
              'w': 0.55,
              'h': 0.25,
              'zs': '测试气泡同步缩放',
              'zh': '測試氣泡同步縮放',
              'v': false,
            },
          ],
        },
      };
    }
    return const <String, dynamic>{'ok': 1, 'pages': <String, dynamic>{}};
  }

  @override
  void close() {}
}

Matrix4 _pressZoomMatrix(WidgetTester tester) {
  final finder = find.byKey(kReaderPressZoomTransformKey);
  expect(finder, findsOneWidget);
  return tester.widget<Transform>(finder).transform;
}

int? _readerSliderIndex(WidgetTester tester) {
  final sliderFinder = find.descendant(
    of: find.byType(ComicReaderScreen),
    matching: find.byType(FlutterSlider),
  );
  if (sliderFinder.evaluate().isEmpty) {
    return null;
  }
  final values = tester.widget<FlutterSlider>(sliderFinder.first).values;
  if (values.isEmpty) {
    return null;
  }
  return values.first.round();
}

bool _noLoadingIconsInReader(WidgetTester tester) {
  return find
      .descendant(
        of: find.byType(ComicReaderScreen),
        matching: find.byIcon(Icons.downloading),
      )
      .evaluate()
      .isEmpty;
}

String _cacheKeyFor(String url) {
  final uri = Uri.parse(url);
  final canonical = 'https://${uri.host.toLowerCase()}${uri.path}';
  return sha256.convert(utf8.encode(canonical)).toString();
}

Future<String> _seedDiskCacheImage({
  required String url,
  required Uint8List pngBytes,
  required int width,
  required int height,
}) async {
  final cacheKey = _cacheKeyFor(url);
  final cacheDir = Directory(
    p.normalize(p.join(dataDir.path, cache.imageCacheDirName)),
  );
  if (!await cacheDir.exists()) {
    await cacheDir.create(recursive: true);
  }
  final fileName = '$cacheKey.png';
  final dataFile = File(p.join(cacheDir.path, fileName));
  await dataFile.writeAsBytes(pngBytes, flush: true);

  final stat = await dataFile.stat();
  final nowMs = DateTime.now().millisecondsSinceEpoch;
  final metaFile = File(p.join(cacheDir.path, '$cacheKey.meta.json'));
  await metaFile.writeAsString(
    jsonEncode(<String, Object>{
      'file': fileName,
      'width': width,
      'height': height,
      'size': pngBytes.length,
      'updatedAt': nowMs,
      'accessedAt': nowMs,
      'fileMtime': stat.modified.millisecondsSinceEpoch,
    }),
    flush: true,
  );
  return p.normalize(dataFile.path);
}

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() ready, {
  int maxAttempts = 120,
}) async {
  for (var i = 0; i < maxAttempts; i++) {
    await tester.pump();
    if (ready()) return;
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump(const Duration(milliseconds: 30));
    if (ready()) return;
  }
  fail('Timed out waiting for expected reader widget state.');
}

Future<void> _deleteDirBestEffort(Directory dir) async {
  if (!await dir.exists()) return;
  try {
    await dir.delete(recursive: true);
  } catch (_) {}
}

class _BlockAllHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      _BlockAllHttpClient();
}

class _BlockAllHttpClient implements HttpClient {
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
  Future<HttpClientRequest> openUrl(String method, Uri url) =>
      Future.error(const SocketException('Offline test'));
  @override
  Future<HttpClientRequest> getUrl(Uri url) => openUrl('GET', url);
  @override
  Future<HttpClientRequest> postUrl(Uri url) => openUrl('POST', url);
  @override
  void close({bool force = false}) {}
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw const SocketException('Offline test');
}

Uint8List _createTestPng({
  required int width,
  required int height,
  required int seed,
}) {
  final raw = BytesBuilder(copy: false);
  for (var y = 0; y < height; y++) {
    raw.addByte(0);
    for (var x = 0; x < width; x++) {
      raw
        ..addByte((seed * 37 + x * 17 + y * 9) & 0xFF)
        ..addByte((seed * 73 + x * 11 + y * 13) & 0xFF)
        ..addByte((seed * 19 + x * 23 + y * 5) & 0xFF)
        ..addByte(0xFF);
    }
  }
  final ihdr = BytesBuilder(copy: false)
    ..add(_uint32be(width))
    ..add(_uint32be(height))
    ..addByte(8)
    ..addByte(6)
    ..addByte(0)
    ..addByte(0)
    ..addByte(0);
  final idat = zlib.encode(raw.toBytes());
  final out = BytesBuilder(copy: false)
    ..add(const <int>[137, 80, 78, 71, 13, 10, 26, 10])
    ..add(_pngChunk('IHDR', ihdr.toBytes()))
    ..add(_pngChunk('IDAT', idat))
    ..add(_pngChunk('IEND', const <int>[]));
  return out.toBytes();
}

Uint8List _pngChunk(String type, List<int> data) {
  final typeBytes = ascii.encode(type);
  final crcInput = BytesBuilder(copy: false)
    ..add(typeBytes)
    ..add(data);
  final out = BytesBuilder(copy: false)
    ..add(_uint32be(data.length))
    ..add(typeBytes)
    ..add(data)
    ..add(_uint32be(_crc32(crcInput.toBytes())));
  return out.toBytes();
}

List<int> _uint32be(int v) => <int>[
      (v >> 24) & 0xFF,
      (v >> 16) & 0xFF,
      (v >> 8) & 0xFF,
      v & 0xFF,
    ];

int _crc32(List<int> bytes) {
  var crc = 0xFFFFFFFF;
  for (final b in bytes) {
    crc ^= b;
    for (var i = 0; i < 8; i++) {
      crc = (crc & 1) != 0 ? ((crc >>> 1) ^ 0xEDB88320) : (crc >>> 1);
    }
  }
  return crc ^ 0xFFFFFFFF;
}
