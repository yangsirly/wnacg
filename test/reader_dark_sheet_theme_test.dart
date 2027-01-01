import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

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
import 'package:wnacg/configs/appearance.dart';
import 'package:wnacg/configs/comic_reader_override.dart';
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
import 'package:wnacg/configs/reader_tap_zone.dart';
import 'package:wnacg/configs/reader_two_page_direction.dart';
import 'package:wnacg/configs/reader_type.dart';
import 'package:wnacg/configs/reader_wheel.dart';
import 'package:wnacg/configs/reader_wide_page.dart';
import 'package:wnacg/configs/reader_zoom_scale.dart';
import 'package:wnacg/configs/two_page_direction.dart';
import 'package:wnacg/configs/two_page_single_cover.dart';
import 'package:wnacg/configs/volume_controller.dart';
import 'package:wnacg/configs/webtoon_scroll_mode.dart';
import 'package:wnacg/screens/comic_reader_screen.dart';
import 'package:wnacg/screens/components/ai_reader.dart';
import 'package:wnacg/screens/components/images.dart';
import 'package:wnacg/screens/components/reader_dark_sheet.dart';
import 'package:wnacg/screens/components/reader_tap_zone_overlay.dart';

class _StubAiClient implements AiReaderClient {
  @override
  Future<Map<String, dynamic>> status(AiKind kind) async {
    return <String, dynamic>{
      'state': 'none',
      'quota': 80,
      'pages': 24,
      'need': 24,
      'styles': <Map<String, dynamic>>[
        <String, dynamic>{'key': 'default', 'label': '默认风格'},
        <String, dynamic>{'key': 'vivid', 'label': '鲜艳风格'},
      ],
    };
  }

  @override
  Future<Map<String, dynamic>> request(
    AiKind kind, {
    String? style = 'default',
    bool pool = false,
  }) async {
    return const <String, dynamic>{'state': 'queued'};
  }

  @override
  Future<Map<String, dynamic>> result(AiKind kind) async {
    return const <String, dynamic>{'pages': <dynamic>[]};
  }

  @override
  void close() {}
}

ThemeData _monochromeLightTheme() {
  final scheme =
      ColorScheme.fromSeed(
        seedColor: const Color(0xFF777777),
        brightness: Brightness.light,
        dynamicSchemeVariant: DynamicSchemeVariant.monochrome,
      ).copyWith(
        primary: Colors.black,
        onPrimary: Colors.white,
        surface: Colors.white,
        onSurface: Colors.black,
      );
  return ThemeData(useMaterial3: false, colorScheme: scheme);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('buildReaderDarkSheetTheme tokens', () {
    test(
      'falls back to high-contrast white under default monochrome light theme',
      () {
        final dark = buildReaderDarkSheetTheme(_monochromeLightTheme());
        expect(dark.brightness, Brightness.dark);
        expect(dark.useMaterial3, isFalse);
        expect(dark.colorScheme.primary, Colors.white);
        expect(dark.colorScheme.onPrimary, Colors.black);
        expect(dark.colorScheme.onSurface, Colors.white);
        expect(dark.chipTheme.selectedColor, Colors.white);
        expect(dark.chipTheme.labelStyle?.color, Colors.white);
        expect(dark.chipTheme.secondaryLabelStyle?.color, Colors.black);
        expect(dark.progressIndicatorTheme.color, Colors.white);
        expect(
          dark.elevatedButtonTheme.style?.backgroundColor?.resolve(
            <WidgetState>{},
          ),
          Colors.white,
        );
        expect(
          dark.elevatedButtonTheme.style?.foregroundColor?.resolve(
            <WidgetState>{},
          ),
          Colors.black,
        );
        expect(
          dark.textButtonTheme.style?.foregroundColor?.resolve(<WidgetState>{}),
          Colors.white,
        );
      },
    );

    test(
      'preserves bright custom accent (> 0.2 luminance) and falls back for dark accents (<= 0.2)',
      () {
        const brightPink = Color(0xFFF48FB1);
        expect(brightPink.computeLuminance(), greaterThan(0.2));
        final brightBase = _monochromeLightTheme().copyWith(
          colorScheme: _monochromeLightTheme().colorScheme.copyWith(
            primary: brightPink,
          ),
          extensions: const <ThemeExtension<dynamic>>[
            AppAppearanceTheme(accentColor: brightPink),
          ],
        );
        final brightSheet = buildReaderDarkSheetTheme(brightBase);
        expect(brightSheet.colorScheme.primary, brightPink);
        expect(brightSheet.chipTheme.selectedColor, brightPink);
        expect(brightSheet.progressIndicatorTheme.color, brightPink);

        const darkNavy = Color(0xFF0D1B4C);
        expect(darkNavy.computeLuminance(), lessThanOrEqualTo(0.2));
        final darkAccentBase = _monochromeLightTheme().copyWith(
          colorScheme: _monochromeLightTheme().colorScheme.copyWith(
            primary: darkNavy,
          ),
          extensions: const <ThemeExtension<dynamic>>[
            AppAppearanceTheme(accentColor: darkNavy),
          ],
        );
        final darkAccentSheet = buildReaderDarkSheetTheme(darkAccentBase);
        expect(darkAccentSheet.colorScheme.primary, Colors.white);
      },
    );

    test(
      'honors pureBlackDarkMode with pure black surfaces, OLED container tiers, and outlined chips',
      () {
        final pureBlackBase = _monochromeLightTheme().copyWith(
          extensions: const <ThemeExtension<dynamic>>[
            AppAppearanceTheme(pureBlackDarkMode: true),
          ],
        );
        final sheet = buildReaderDarkSheetTheme(pureBlackBase);
        expect(sheet.brightness, Brightness.dark);
        expect(sheet.useMaterial3, isFalse);
        expect(sheet.colorScheme.surface, Colors.black);
        expect(sheet.colorScheme.surfaceContainerLowest, Colors.black);
        expect(sheet.colorScheme.surfaceContainerLow, Colors.black);
        expect(
          sheet.colorScheme.surfaceContainer.computeLuminance(),
          lessThan(0.01),
        );
        expect(
          sheet.colorScheme.surfaceContainerHigh.computeLuminance(),
          lessThan(0.01),
        );
        expect(
          sheet.colorScheme.surfaceContainerHighest.computeLuminance(),
          lessThan(0.01),
        );
        expect(sheet.canvasColor, Colors.black);
        expect(sheet.cardColor, Colors.black);
        expect(sheet.chipTheme.backgroundColor, Colors.black);
        expect(sheet.chipTheme.side?.color.a, greaterThan(0));

        // Bright custom accent is preserved alongside pureBlackDarkMode.
        const brightPink = Color(0xFFF48FB1);
        final accentedPureBlackBase = _monochromeLightTheme().copyWith(
          colorScheme: _monochromeLightTheme().colorScheme.copyWith(
            primary: brightPink,
          ),
          extensions: const <ThemeExtension<dynamic>>[
            AppAppearanceTheme(
              accentColor: brightPink,
              pureBlackDarkMode: true,
            ),
          ],
        );
        final accentedSheet = buildReaderDarkSheetTheme(accentedPureBlackBase);
        expect(accentedSheet.colorScheme.primary, brightPink);
        expect(accentedSheet.colorScheme.surface, Colors.black);
        expect(accentedSheet.chipTheme.backgroundColor, Colors.black);
        expect(accentedSheet.chipTheme.selectedColor, brightPink);
      },
    );
  });

  group(
    'ReaderDarkSheetChrome and ReaderTapZoneMiniPreview pureBlackDarkMode',
    () {
      testWidgets(
        'switches sheet surface, hairline border, and tap-zone preview background to pure black when pureBlackDarkMode is enabled',
        (tester) async {
          const previewKey = ValueKey<String>('pure_black_tap_zone_preview');

          Future<void> pumpSheet({required bool pureBlack}) async {
            final theme = _monochromeLightTheme().copyWith(
              extensions: <ThemeExtension<dynamic>>[
                AppAppearanceTheme(pureBlackDarkMode: pureBlack),
              ],
            );
            await tester.pumpWidget(
              MaterialApp(
                theme: theme,
                home: const Scaffold(
                  body: ReaderDarkSheetChrome(
                    child: Padding(
                      padding: EdgeInsets.all(16),
                      child: ReaderTapZoneMiniPreview(
                        key: previewKey,
                        preset: ReaderTapZonePreset.lShaped,
                        invert: ReaderTapZoneInvert.none,
                        direction: ReaderDirection.leftToRight,
                      ),
                    ),
                  ),
                ),
              ),
            );
            await tester.pumpAndSettle();
          }

          await pumpSheet(pureBlack: false);
          final defaultMaterial = tester.widget<Material>(
            find
                .descendant(
                  of: find.byType(ReaderDarkSheetChrome),
                  matching: find.byType(Material),
                )
                .first,
          );
          expect(defaultMaterial.color, kReaderDarkSheetSurfaceColor);
          expect(
            (defaultMaterial.shape as RoundedRectangleBorder).side,
            BorderSide.none,
          );
          final defaultPreviewBox = tester.widget<Container>(
            find
                .descendant(
                  of: find.byKey(previewKey),
                  matching: find.byType(Container),
                )
                .first,
          );
          expect(
            (defaultPreviewBox.decoration as BoxDecoration).color,
            const Color(0xFF141416),
          );

          await pumpSheet(pureBlack: true);
          final pureBlackMaterial = tester.widget<Material>(
            find
                .descendant(
                  of: find.byType(ReaderDarkSheetChrome),
                  matching: find.byType(Material),
                )
                .first,
          );
          expect(pureBlackMaterial.color, kReaderPureBlackSheetSurfaceColor);
          expect(pureBlackMaterial.color, Colors.black);
          final pureBlackShape =
              pureBlackMaterial.shape as RoundedRectangleBorder;
          expect(pureBlackShape.side.width, greaterThan(0));
          expect(pureBlackShape.side.color.a, greaterThan(0));

          final pureBlackPreviewBox = tester.widget<Container>(
            find
                .descendant(
                  of: find.byKey(previewKey),
                  matching: find.byType(Container),
                )
                .first,
          );
          expect(
            (pureBlackPreviewBox.decoration as BoxDecoration).color,
            Colors.black,
          );
        },
      );
    },
  );

  group('_AiReaderPanel shared dark-sheet chrome under default light theme', () {
    testWidgets(
      'opens with ReaderDarkSheetChrome, Brightness.dark, legible controls, and light confirmation dialog',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: _monochromeLightTheme(),
            home: AiReaderScope(
              aid: 1001,
              clientFactory: (_) => _StubAiClient(),
              isLoggedIn: () => true,
              child: const Scaffold(body: Center(child: AiReaderButton())),
            ),
          ),
        );

        await tester.tap(find.byType(AiReaderButton));
        await tester.pumpAndSettle();

        expect(find.byType(ReaderDarkSheetChrome), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('ai_reader_drag_handle')),
          findsOneWidget,
        );

        // Verify shared surface color and 24px top radius on ReaderDarkSheetChrome Material.
        final chromeMaterial = tester.widget<Material>(
          find
              .descendant(
                of: find.byType(ReaderDarkSheetChrome),
                matching: find.byType(Material),
              )
              .first,
        );
        expect(chromeMaterial.color, kReaderDarkSheetSurfaceColor);
        final shape = chromeMaterial.shape as RoundedRectangleBorder;
        expect(
          shape.borderRadius,
          const BorderRadius.vertical(
            top: Radius.circular(kReaderDarkSheetTopRadius),
          ),
        );

        // Verify dark Theme inside panel despite light MaterialApp theme.
        final colorSwitchContext = tester.element(
          find.byKey(const ValueKey<String>('ai_switch_color')),
        );
        final panelTheme = Theme.of(colorSwitchContext);
        expect(panelTheme.brightness, Brightness.dark);
        expect(panelTheme.colorScheme.primary, Colors.white);
        expect(panelTheme.colorScheme.onSurface, Colors.white);
        expect(panelTheme.sliderTheme.activeTrackColor, Colors.white);

        // Enable AI translation & color to show style ChoiceChips and primary ElevatedButton.
        await tester.tap(
          find.byKey(const ValueKey<String>('ai_switch_translation')),
        );
        await tester.pumpAndSettle();
        final colorSwitch = find.byKey(
          const ValueKey<String>('ai_switch_color'),
        );
        await tester.ensureVisible(colorSwitch);
        await tester.pump();
        await tester.tap(colorSwitch);
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey<String>('ai_color_style_default')),
          findsOneWidget,
        );
        final requestBtn = find.byKey(
          const ValueKey<String>('ai_request_translation'),
        );
        expect(requestBtn, findsOneWidget);

        // Open confirmation dialog and verify it inherits the light app theme (not dark sheet).
        await tester.ensureVisible(requestBtn);
        await tester.pump();
        await tester.tap(requestBtn);
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsOneWidget);
        final dialogTheme = Theme.of(tester.element(find.byType(AlertDialog)));
        expect(dialogTheme.brightness, Brightness.light);
      },
    );
  });

  group('_SettingPanel wide-page, zoom-start, and tap-zone gating', () {
    final tempDirs = <Directory>[];
    HttpOverrides? previousHttpOverrides;

    Future<Directory> createTempRoot(WidgetTester tester, String suffix) async {
      final dir = await tester.runAsync(
        () => Directory.systemTemp.createTemp('wnacg_sheet_gate_$suffix'),
      );
      tempDirs.add(dir!);
      return dir;
    }

    Future<void> initGalleryConfigs() async {
      await methods.saveProperty(
        k: 'readerDirection',
        v: ReaderDirection.rightToLeft.toString(),
      );
      await methods.saveProperty(
        k: readerTypePropertyKey(ReaderDirection.rightToLeft),
        v: ReaderType.gallery.toString(),
      );
      await methods.saveProperty(
        k: 'readerType',
        v: ReaderType.gallery.toString(),
      );
      await methods.saveProperty(
        k: 'reader_controller_type',
        v: ReaderControllerType.touchOnce.toString(),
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
      await initComicReaderOverrides();
      await initWebToonScrollMode();
      await initReaderScrollByScreenPercentage();
      await initReaderZoomScale();
      await initReaderSideInset();
      await initReaderWheel();
      await initReaderWidePageConfig();
      await initReaderTapZoneConfig();
      await initDragRegionLock();
      await initGestureSpeed();
      await initFullScreenPageNumber();
      await setFullScreenShowPageNumber(true);
      await initTwoPageDirection();
      await initTwoPageSingleCover();
      await initReaderTwoPageDirection();
      await initVolumeController();
      await initNoReaderAnime();
      await setNoReaderAnime(true);
      await initContentConvert();
    }

    Future<void> scrollSheetTo(WidgetTester tester, Finder target) async {
      final sheet = find.byKey(const ValueKey<String>('reader_setting_sheet'));
      final scrollable = find.descendant(
        of: find.descendant(of: sheet, matching: find.byType(ListView)),
        matching: find.byType(Scrollable),
      );
      for (var i = 0; i < 20; i++) {
        if (target.evaluate().isNotEmpty) return;
        await tester.drag(scrollable, const Offset(0, -240));
        await tester.pump();
      }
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
      resetComicReaderOverridesForTest();
      resetReaderWidePageConfigForTest();
      resetReaderScaleConfigForTest();
      resetReaderControllerTypeForTest();
      resetReaderTapZoneConfigForTest();
    });

    tearDown(() async {
      await downloads_backend.stopDownloads();
      downloads_backend.resetDownloadManagerConfig();
      cache.resetImageCacheForTest();
      resetContentConvertForTest();
      resetComicReaderOverridesForTest();
      resetReaderWidePageConfigForTest();
      resetReaderScaleConfigForTest();
      resetReaderControllerTypeForTest();
      resetReaderTapZoneConfigForTest();
      site.setSiteHttpClient(null);
      site.closeSiteHttpClient();
      await closeStorage();
      HttpOverrides.global = previousHttpOverrides;
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
      clearResolvedImageMemoryCache();
      for (final dir in tempDirs) {
        try {
          if (dir.existsSync()) {
            await dir.delete(recursive: true);
          }
        } catch (_) {}
      }
      tempDirs.clear();
    });

    testWidgets(
      'gates wide-page invert, zoom-start, and tap-zone controls with inline preview in _SettingPanel',
      (tester) async {
        const comic = ComicSimple(
          id: 99201,
          cover: '',
          title: '设置门控测试漫画',
          favouriteId: 0,
        );
        const pages = <ComicPage>[
          ComicPage(
            caption: '1.png',
            url: 'https://img4.wnimg2.cfd/data/gate/1.png',
          ),
          ComicPage(
            caption: '2.png',
            url: 'https://img4.wnimg2.cfd/data/gate/2.png',
          ),
        ];

        final root = await createTempRoot(tester, 'panel_gate_');
        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await initGalleryConfigs();
          for (final page in pages) {
            await _seedDiskCacheImage(url: page.url);
          }
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: _monochromeLightTheme(),
            home: ComicReaderScreen(
              comic: comic,
              initRank: 0,
              loadResult: () async => const ComicPagesResult(pages: pages),
            ),
          ),
        );
        await _pumpUntil(
          tester,
          () => find.byIcon(Icons.more_horiz).evaluate().isNotEmpty,
        );
        await tester.tap(find.byIcon(Icons.more_horiz));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await _pumpUntil(
          tester,
          () => find
              .byKey(const ValueKey<String>('reader_setting_sheet'))
              .evaluate()
              .isNotEmpty,
        );

        // 1. Shared ReaderDarkSheetChrome present.
        expect(find.byType(ReaderDarkSheetChrome), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('reader_setting_drag_handle')),
          findsOneWidget,
        );

        // 2. Wide-page 3-way control & invert gating.
        final wideModeFinder = find.byKey(
          const ValueKey<String>('reader_setting_wide_page_mode'),
        );
        await scrollSheetTo(tester, wideModeFinder);
        expect(wideModeFinder, findsOneWidget);

        final invertTileFinder = find.byKey(
          const ValueKey<String>('reader_setting_invert_wide_split'),
        );
        await scrollSheetTo(tester, invertTileFinder);
        expect(tester.widget<ListTile>(invertTileFinder).enabled, isFalse);
        expect(find.text('开启“切分跨页”后可用'), findsOneWidget);

        // Switch to 切分跨页 -> enables invert and clears rotate.
        await tester.tap(find.text('切分跨页'));
        await _pumpUntil(
          tester,
          () => tester.widget<ListTile>(invertTileFinder).enabled,
        );
        expect(readerSplitWidePages.value, isTrue);
        expect(readerRotateWidePages.value, isFalse);
        expect(tester.widget<ListTile>(invertTileFinder).enabled, isTrue);
        expect(find.text('开启“切分跨页”后可用'), findsNothing);

        // Switch to 竖屏自动旋转 -> clears split and disables invert.
        await tester.tap(find.text('竖屏自动旋转'));
        await _pumpUntil(
          tester,
          () => !tester.widget<ListTile>(invertTileFinder).enabled,
        );
        expect(readerSplitWidePages.value, isFalse);
        expect(readerRotateWidePages.value, isTrue);
        expect(tester.widget<ListTile>(invertTileFinder).enabled, isFalse);

        // 3. Tap-zone mode gating + one-tap enable + inline preview + fullscreen preview.
        await tester.tap(
          find.byKey(const ValueKey<String>('reader_setting_tab_controls')),
        );
        await tester.pumpAndSettle();
        final bannerFinder = find.byKey(
          const ValueKey<String>('reader_setting_tap_zone_mode_banner'),
        );
        await scrollSheetTo(tester, bannerFinder);
        expect(bannerFinder, findsOneWidget);

        final fullscreenBtnFinder = find.byKey(
          const ValueKey<String>('reader_setting_tap_zone_fullscreen_preview'),
        );
        await scrollSheetTo(tester, fullscreenBtnFinder);
        expect(
          tester.widget<OutlinedButton>(fullscreenBtnFinder).onPressed,
          isNull,
        );
        expect(
          find.byKey(
            const ValueKey<String>('reader_setting_tap_zone_mini_preview'),
          ),
          findsOneWidget,
        );

        // Tap one-tap enable -> unlocks tap zones and hides banner.
        await tester.tap(
          find.byKey(
            const ValueKey<String>('reader_setting_enable_three_area'),
          ),
        );
        await _pumpUntil(
          tester,
          () =>
              bannerFinder.evaluate().isEmpty &&
              tester.widget<OutlinedButton>(fullscreenBtnFinder).onPressed !=
                  null,
        );
        expect(currentReaderControllerType, ReaderControllerType.threeArea);
        expect(bannerFinder, findsNothing);
        expect(
          tester.widget<OutlinedButton>(fullscreenBtnFinder).onPressed,
          isNotNull,
        );

        // Select L 形单手 chip -> updates inline description without closing sheet.
        final lShapedChip = find.byKey(
          const ValueKey<String>('reader_tap_zone_preset_lShaped'),
        );
        await scrollSheetTo(tester, lShapedChip);
        await tester.ensureVisible(lShapedChip);
        await tester.pump();
        await tester.tap(lShapedChip);
        await _pumpUntil(
          tester,
          () => find
              .text(readerTapZonePresetDescription(ReaderTapZonePreset.lShaped))
              .evaluate()
              .isNotEmpty,
        );
        expect(currentReaderTapZonePreset, ReaderTapZonePreset.lShaped);
        expect(
          find.text(
            readerTapZonePresetDescription(ReaderTapZonePreset.lShaped),
          ),
          findsOneWidget,
        );

        // 4. Zoom-start gating under fitScreen (active while landscape zoom is on; disabled when off) -> fitWidth.
        final landscapeZoomFinder = find.byKey(
          const ValueKey<String>('reader_setting_landscape_zoom'),
        );
        final zoomStartFinder = find.byKey(
          const ValueKey<String>('reader_setting_zoom_start'),
        );
        await scrollSheetTo(tester, zoomStartFinder);
        expect(
          tester
              .widget<SegmentedButton<ReaderZoomStart>>(zoomStartFinder)
              .onSelectionChanged,
          isNotNull,
        );
        await tester.ensureVisible(landscapeZoomFinder);
        await tester.pump();
        await tester.tap(
          find.descendant(
            of: landscapeZoomFinder,
            matching: find.byType(Switch),
          ),
        );
        await _pumpUntil(
          tester,
          () =>
              tester
                  .widget<SegmentedButton<ReaderZoomStart>>(zoomStartFinder)
                  .onSelectionChanged ==
              null,
        );
        expect(
          tester
              .widget<SegmentedButton<ReaderZoomStart>>(zoomStartFinder)
              .onSelectionChanged,
          isNull,
        );
        expect(
          find.text(readerZoomStartInactiveReason(ReaderScaleType.fitScreen)),
          findsOneWidget,
        );

        final fitWidthChip = find.byKey(
          const ValueKey<String>('reader_scale_type_fitWidth'),
        );
        await tester.ensureVisible(fitWidthChip);
        await tester.pump();
        await tester.tap(fitWidthChip);
        await _pumpUntil(
          tester,
          () =>
              tester
                  .widget<SegmentedButton<ReaderZoomStart>>(zoomStartFinder)
                  .onSelectionChanged !=
              null,
        );
        expect(currentReaderScaleType, ReaderScaleType.fitWidth);
        expect(
          tester
              .widget<SegmentedButton<ReaderZoomStart>>(zoomStartFinder)
              .onSelectionChanged,
          isNotNull,
        );
        expect(
          find.text(readerZoomStartInactiveReason(ReaderScaleType.fitScreen)),
          findsNothing,
        );

        // 5. Scroll back up and tap 全屏预览分区 -> dismisses sheet and shows unoccluded overlay.
        final sheet = find.byKey(
          const ValueKey<String>('reader_setting_sheet'),
        );
        final scrollable = find.descendant(
          of: find.descendant(of: sheet, matching: find.byType(ListView)),
          matching: find.byType(Scrollable),
        );
        for (var i = 0; i < 20; i++) {
          if (fullscreenBtnFinder.evaluate().isNotEmpty) break;
          await tester.drag(scrollable, const Offset(0, 240));
          await tester.pump();
        }
        await tester.ensureVisible(fullscreenBtnFinder);
        await tester.pump();
        await tester.tap(fullscreenBtnFinder);
        await _pumpUntil(tester, () => sheet.evaluate().isEmpty);
        expect(sheet, findsNothing);
        await _pumpUntil(
          tester,
          () =>
              tester
                  .widget<AnimatedOpacity>(find.byKey(kReaderTapZoneOverlayKey))
                  .opacity ==
              1.0,
        );
        final overlayAnim = tester.widget<AnimatedOpacity>(
          find.byKey(kReaderTapZoneOverlayKey),
        );
        expect(overlayAnim.opacity, 1.0);
        // Let the 2-second preview timer expire cleanly.
        await tester.pump(const Duration(seconds: 3));

        // Clean unmount.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
      },
    );
  });
}

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() predicate, {
  int maxPumps = 80,
}) async {
  for (var i = 0; i < maxPumps; i++) {
    if (predicate()) return;
    await tester.pump(const Duration(milliseconds: 25));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
  }
}

Future<void> _seedDiskCacheImage({required String url}) async {
  final uri = Uri.parse(url);
  final canonical = 'https://${uri.host.toLowerCase()}${uri.path}';
  final cacheKey = sha256.convert(utf8.encode(canonical)).toString();
  final cacheDir = Directory(
    p.normalize(p.join(dataDir.path, cache.imageCacheDirName)),
  );
  if (!await cacheDir.exists()) {
    await cacheDir.create(recursive: true);
  }
  final fileName = '$cacheKey.png';
  final dataFile = File(p.join(cacheDir.path, fileName));
  await dataFile.writeAsBytes(_tinyPngBytes, flush: true);
  final stat = await dataFile.stat();
  final nowMs = DateTime.now().millisecondsSinceEpoch;
  final metaFile = File(p.join(cacheDir.path, '$cacheKey.meta.json'));
  await metaFile.writeAsString(
    jsonEncode(<String, Object>{
      'file': fileName,
      'width': 1,
      'height': 1,
      'size': _tinyPngBytes.length,
      'updatedAt': nowMs,
      'accessedAt': nowMs,
      'fileMtime': stat.modified.millisecondsSinceEpoch,
    }),
    flush: true,
  );
}

final Uint8List _tinyPngBytes = Uint8List.fromList(const <int>[
  0x89,
  0x50,
  0x4E,
  0x47,
  0x0D,
  0x0A,
  0x1A,
  0x0A,
  0x00,
  0x00,
  0x00,
  0x0D,
  0x49,
  0x48,
  0x44,
  0x52,
  0x00,
  0x00,
  0x00,
  0x01,
  0x00,
  0x00,
  0x00,
  0x01,
  0x08,
  0x02,
  0x00,
  0x00,
  0x00,
  0x90,
  0x77,
  0x53,
  0xDE,
  0x00,
  0x00,
  0x00,
  0x0C,
  0x49,
  0x44,
  0x41,
  0x54,
  0x08,
  0xD7,
  0x63,
  0xF8,
  0xCF,
  0xC0,
  0x00,
  0x00,
  0x03,
  0x01,
  0x01,
  0x00,
  0x18,
  0xDD,
  0x8D,
  0xB4,
  0x00,
  0x00,
  0x00,
  0x00,
  0x49,
  0x45,
  0x4E,
  0x44,
  0xAE,
  0x42,
  0x60,
  0x82,
]);

class _BlockAllHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw const SocketException('Network disabled in test');
  }
}
