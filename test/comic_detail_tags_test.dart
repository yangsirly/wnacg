import 'dart:io';
import 'dart:ui' show SemanticsAction;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/configs/appearance.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/screens/components/comic_detail_overview.dart';
import 'package:wnacg/screens/components/comic_detail_tag_chip.dart';
import 'package:wnacg/screens/components/comic_detail_tags.dart';
import 'package:wnacg/screens/components/detail_preview.dart';

const Key _tagsSliverWrapperKey = ValueKey<String>('SYNTHETIC_TAGS_SLIVER');
const Key _detailScrollViewKey = ValueKey<String>('SYNTHETIC_DETAIL_SCROLL');

class _RejectHttp extends HttpOverrides {
  int attempts = 0;

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    attempts++;
    throw StateError('Network access is forbidden in synthetic tag tests.');
  }
}

class _DetailTestHarness {
  final List<String> searches = <String>[];
  final List<String> copied = <String>[];
  final ValueNotifier<bool> coverSettled = ValueNotifier<bool>(false);
  int tagBuildCount = 0;

  void dispose() {
    coverSettled.dispose();
  }

  Future<Object?> handlePlatformCall(MethodCall call) async {
    if (call.method == 'Clipboard.setData') {
      final args = call.arguments as Map<Object?, Object?>;
      copied.add(args['text'] as String);
      return null;
    }
    throw MissingPluginException('Unexpected platform call: ${call.method}');
  }

  Widget buildApp({
    required Size size,
    required List<String> tags,
    bool reservePreview = true,
    bool compactHeader = false,
    int previewTileCount = 6,
    double textScale = 1.0,
    bool appReduceMotion = false,
    bool systemDisableAnimations = false,
    ThemeData? baseTheme,
    String title = '合成详情标题',
    Key? tagsKey,
  }) {
    final coverWidth = compactHeader
        ? detailCoverWidth(size)
        : size.shortestSide / 2.0;
    final preview = site.ComicPreviewResult(
      comicId: 42,
      thumbnails: List<site.ComicPreviewThumbnail>.generate(
        previewTileCount,
        (i) => site.ComicPreviewThumbnail(
          photoId: i + 1,
          url: 'https://thumbs.example.com/synthetic/$i.webp',
        ),
      ),
    );
    final effectiveTheme = (baseTheme ?? ThemeData()).copyWith(
      splashFactory: NoSplash.splashFactory,
      extensions: appReduceMotion
          ? const <ThemeExtension<dynamic>>[
              AppAppearanceTheme(reduceAnimations: true),
            ]
          : const <ThemeExtension<dynamic>>[],
    );

    return MaterialApp(
      theme: effectiveTheme,
      builder: (BuildContext context, Widget? child) {
        return MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(textScale),
            disableAnimations: systemDisableAnimations,
          ),
          child: child!,
        );
      },
      home: Scaffold(
        appBar: AppBar(title: const Text('合成详情')),
        body: Stack(
          children: [
            CustomScrollView(
              key: _detailScrollViewKey,
              slivers: [
                SliverToBoxAdapter(
                  child: ComicDetailOverview(
                    coverWidth: coverWidth,
                    cover: SizedBox(
                      width: coverWidth,
                      height: coverWidth * 4.0 / 3.0,
                      child: const ColoredBox(color: Colors.blueGrey),
                    ),
                    title: Text(
                      title,
                      maxLines: compactHeader ? 4 : null,
                      style: TextStyle(fontSize: compactHeader ? 15.0 : 18.0),
                    ),
                    labels: compactHeader
                        ? const <String>['分类：绘本', '章节：12话', '收藏：3842']
                        : const <String>[],
                    uploader: const Text('上传者：合成作者'),
                  ),
                ),
                ComicDetailTagSliver(
                  key: tagsKey ?? _tagsSliverWrapperKey,
                  tags: tags,
                  reservePreview: reservePreview,
                  tagBuilder: (String rawTag) {
                    tagBuildCount++;
                    return CcBuilder(
                      (BuildContext context) => ComicDetailTagChip(
                        tag: rawTag,
                        label: ccConvert(rawTag),
                        onSearch: searches.add,
                      ),
                    );
                  },
                ),
                if (reservePreview)
                  SliverToBoxAdapter(
                    child: DetailPreview(
                      preview: preview,
                      coverSettled: coverSettled,
                      onOpenPage: (_) {},
                    ),
                  ),
                const SliverToBoxAdapter(child: SizedBox(height: 200.0)),
              ],
            ),
            SafeArea(
              child: Align(
                alignment: Alignment.bottomRight,
                child: Padding(
                  padding: const EdgeInsets.only(right: 20.0, bottom: 24.0),
                  child: FloatingActionButton.extended(
                    heroTag: 'synthetic_read',
                    onPressed: () {},
                    icon: const Icon(Icons.menu_book),
                    label: const Text('开始阅读'),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

List<String> _makeTags(int count, {String prefix = '标签'}) {
  return List<String>.generate(count, (int i) => '$prefix$i');
}

ScrollPosition _scrollPosition(WidgetTester tester) {
  return tester
      .state<ScrollableState>(
        find.descendant(
          of: find.byKey(_detailScrollViewKey),
          matching: find.byType(Scrollable),
        ),
      )
      .position;
}

double _contentSpaceTop(WidgetTester tester, Finder finder) {
  final viewportTop = tester.getTopLeft(find.byKey(_detailScrollViewKey)).dy;
  final globalTop = tester.getTopLeft(finder).dy;
  return (globalTop - viewportTop) + _scrollPosition(tester).pixels;
}

double _tagsBoxHeight(WidgetTester tester) {
  return tester
      .getSize(
        find
            .descendant(
              of: find.byType(ComicDetailTagSliver),
              matching: find.byType(Padding),
            )
            .first,
      )
      .height;
}

LinearGradient _fadeGradient(WidgetTester tester) {
  final decorated = tester.widget<DecoratedBox>(
    find.descendant(
      of: find.byKey(comicDetailTagsFadeRevealKey),
      matching: find.byType(DecoratedBox),
    ),
  );
  return (decorated.decoration as BoxDecoration).gradient! as LinearGradient;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _RejectHttp httpGuard;
  HttpOverrides? priorOverrides;

  setUp(() {
    priorOverrides = HttpOverrides.current;
    httpGuard = _RejectHttp();
    HttpOverrides.global = httpGuard;
    resetContentConvertForTest();
  });

  tearDown(() {
    resetContentConvertForTest();
    try {
      expect(HttpOverrides.current, same(httpGuard));
      expect(httpGuard.attempts, 0);
    } finally {
      HttpOverrides.global = priorOverrides;
    }
  });

  Future<_DetailTestHarness> mount(
    WidgetTester tester, {
    required Size size,
    required List<String> tags,
    bool reservePreview = true,
    bool compactHeader = false,
    int previewTileCount = 6,
    double textScale = 1.0,
    bool appReduceMotion = false,
    bool systemDisableAnimations = false,
    ThemeData? baseTheme,
    String title = '合成详情标题',
    Key? tagsKey,
  }) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = size;
    tester.view.padding = const FakeViewPadding(top: 24.0, bottom: 16.0);
    addTearDown(tester.view.reset);

    final harness = _DetailTestHarness();
    addTearDown(harness.dispose);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      harness.handlePlatformCall,
    );
    addTearDown(() {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      );
    });

    await tester.pumpWidget(
      harness.buildApp(
        size: size,
        tags: tags,
        reservePreview: reservePreview,
        compactHeader: compactHeader,
        previewTileCount: previewTileCount,
        textScale: textScale,
        appReduceMotion: appReduceMotion,
        systemDisableAnimations: systemDisableAnimations,
        baseTheme: baseTheme,
        title: title,
        tagsKey: tagsKey,
      ),
    );
    await tester.pump();
    return harness;
  }

  for (final size in const <Size>[Size(360.0, 640.0), Size(390.0, 844.0)]) {
    testWidgets(
      'first preview row stays visible above safe inset and FAB with last-row fade reveal on $size',
      (WidgetTester tester) async {
        final tags = _makeTags(24, prefix: '长列表标签');
        await mount(tester, size: size, tags: tags);

        final viewport = tester.getRect(find.byKey(_detailScrollViewKey));
        final fadeFinder = find.byKey(comicDetailTagsFadeRevealKey);
        expect(fadeFinder.hitTestable(), findsOneWidget);
        expect(find.byKey(comicDetailTagsToggleKey), findsNothing);
        expect(find.text('展开'), findsNothing);

        final firstTagRect = tester.getRect(find.text(tags.first));
        final fadeRect = tester.getRect(fadeFinder);
        final previewRect = tester.getRect(find.byKey(detailPreviewGridKey));
        expect(firstTagRect.bottom, lessThanOrEqualTo(previewRect.top));
        expect(fadeRect.bottom, lessThanOrEqualTo(previewRect.top));
        expect(fadeRect.width, closeTo(size.width - 40.0, 0.5));
        expect(fadeRect.height, greaterThanOrEqualTo(32.0));

        final surface = Theme.of(
          tester.element(fadeFinder),
        ).scaffoldBackgroundColor;
        final gradient = _fadeGradient(tester);
        expect(gradient.colors.first.a, closeTo(0.0, 0.001));
        expect(gradient.colors.last.toARGB32(), surface.toARGB32());

        // All 3 thumbnails in the first preview row must fit above safe inset (16) + FAB (80).
        final obstructedTop = viewport.bottom - 16.0 - 80.0;
        for (var tileId = 1; tileId <= 3; tileId++) {
          final tileRect = tester.getRect(
            find.byKey(Key('DETAIL_PREVIEW_TILE_$tileId')),
          );
          expect(tileRect.top, greaterThanOrEqualTo(viewport.top));
          expect(tileRect.bottom, lessThanOrEqualTo(obstructedTop));
        }

        // Folded tail tags must not expose hidden interactive hit areas.
        expect(find.text(tags.last).hitTestable(), findsNothing);
      },
    );
  }

  testWidgets(
    'tapping fade row expands smoothly in place, preserves all chip actions, and collapses cleanly',
    (WidgetTester tester) async {
      final tags = _makeTags(24, prefix: '标签项');
      final harness = await mount(
        tester,
        size: const Size(390.0, 844.0),
        tags: tags,
      );

      final fadeFinder = find.byKey(comicDetailTagsFadeRevealKey);
      final collapseFinder = find.byKey(comicDetailTagsToggleKey);
      final previewFinder = find.byKey(detailPreviewGridKey);
      final position = _scrollPosition(tester);

      final semanticsHandle = tester.ensureSemantics();
      try {
        await tester.pump();
        final collapsedSemantics = tester
            .getSemantics(fadeFinder)
            .getSemanticsData();
        expect(collapsedSemantics.flagsCollection.isButton, isTrue);
        expect(collapsedSemantics.hasAction(SemanticsAction.tap), isTrue);
        expect(find.semantics.byLabel('展开全部标签'), findsOneWidget);
        expect(find.semantics.byLabel(tags.first), findsOneWidget);
        expect(find.semantics.byLabel(tags.last), findsNothing);
        expect(find.semantics.byLabel('收起标签'), findsNothing);
      } finally {
        semanticsHandle.dispose();
      }

      // Clear top-row tag stays directly interactive while collapsed.
      await tester.tap(find.text(tags.first));
      await tester.pump();
      expect(harness.searches, <String>[tags.first]);

      await tester.longPress(find.text(tags.first));
      await tester.pumpAndSettle();
      expect(harness.copied, <String>[tags.first]);
      ScaffoldMessenger.of(
        tester.element(find.byType(Scaffold)),
      ).clearSnackBars();
      await tester.pumpAndSettle();

      final collapsedPreviewViewportTop = tester.getTopLeft(previewFinder).dy;
      final collapsedPreviewContentTop = _contentSpaceTop(
        tester,
        previewFinder,
      );
      final collapsedTagsHeight = _tagsBoxHeight(tester);
      final collapsedMaxScroll = position.maxScrollExtent;
      final fadeRect = tester.getRect(fadeFinder);
      expect(find.text(tags.last).hitTestable(), findsNothing);

      // Tap directly on the fading last collapsed row: expands without searching a faded chip.
      await tester.tapAt(fadeRect.center);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      final midTagsHeight = _tagsBoxHeight(tester);
      final midPreviewContentTop = _contentSpaceTop(tester, previewFinder);
      expect(midTagsHeight, greaterThan(collapsedTagsHeight));
      expect(
        midPreviewContentTop - collapsedPreviewContentTop,
        closeTo(midTagsHeight - collapsedTagsHeight, 1.0),
      );
      expect(_fadeGradient(tester).colors.last.a, lessThan(1.0));
      expect(position.pixels, closeTo(0.0, 0.5));
      expect(harness.searches, <String>[tags.first]);

      await tester.pumpAndSettle();
      expect(fadeFinder.hitTestable(), findsNothing);
      expect(collapseFinder.hitTestable(), findsOneWidget);
      expect(find.text('收起').hitTestable(), findsOneWidget);
      expect(
        find.byKey(comicDetailTagsTopToggleKey).hitTestable(),
        findsNothing,
      );

      final expandedTagsHeight = _tagsBoxHeight(tester);
      expect(expandedTagsHeight, greaterThan(midTagsHeight));
      final heightDelta = expandedTagsHeight - collapsedTagsHeight;
      final expandedPreviewContentTop = _contentSpaceTop(tester, previewFinder);
      expect(
        expandedPreviewContentTop - collapsedPreviewContentTop,
        closeTo(heightDelta, 0.5),
      );
      expect(
        position.maxScrollExtent - collapsedMaxScroll,
        closeTo(heightDelta, 1.0),
      );

      final expandedSemanticsHandle = tester.ensureSemantics();
      try {
        await tester.pump();
        final expandedSemantics = tester
            .getSemantics(collapseFinder)
            .getSemanticsData();
        expect(expandedSemantics.flagsCollection.isButton, isTrue);
        expect(expandedSemantics.hasAction(SemanticsAction.tap), isTrue);
        expect(find.semantics.byLabel('收起标签'), findsOneWidget);
        expect(find.semantics.byLabel('展开全部标签'), findsNothing);
      } finally {
        expandedSemanticsHandle.dispose();
      }

      // Expanded chips (including tail tags) keep search & copy without scroll jumps.
      await Scrollable.ensureVisible(
        tester.element(find.text(tags.last)),
        alignment: 0.35,
      );
      await tester.pump();
      final browsedScrollOffset = position.pixels;
      expect(browsedScrollOffset, greaterThan(0.0));
      await tester.tap(find.text(tags.last));
      await tester.pump();
      expect(harness.searches, <String>[tags.first, tags.last]);
      expect(position.pixels, closeTo(browsedScrollOffset, 0.5));

      await tester.longPress(find.text(tags.last));
      await tester.pumpAndSettle();
      expect(harness.copied, <String>[tags.first, tags.last]);
      ScaffoldMessenger.of(
        tester.element(find.byType(Scaffold)),
      ).clearSnackBars();
      await tester.pumpAndSettle();

      // Refold via unobtrusive collapse handle restores exact geometry and semantics.
      await Scrollable.ensureVisible(
        tester.element(collapseFinder),
        alignment: 0.35,
      );
      await tester.pump();
      await tester.tap(collapseFinder);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 90));
      final midCollapseHeight = _tagsBoxHeight(tester);
      expect(midCollapseHeight, lessThan(expandedTagsHeight));
      expect(midCollapseHeight, greaterThan(collapsedTagsHeight));
      await tester.pumpAndSettle();

      expect(fadeFinder.hitTestable(), findsOneWidget);
      expect(collapseFinder, findsNothing);
      expect(position.pixels, lessThanOrEqualTo(0.5));
      expect(_tagsBoxHeight(tester), closeTo(collapsedTagsHeight, 0.5));
      expect(
        _contentSpaceTop(tester, previewFinder),
        closeTo(collapsedPreviewContentTop, 0.5),
      );
      expect(
        tester.getTopLeft(previewFinder).dy,
        closeTo(collapsedPreviewViewportTop, 0.5),
      );
      expect(find.text(tags.last).hitTestable(), findsNothing);

      final refoldedSemanticsHandle = tester.ensureSemantics();
      try {
        await tester.pump();
        expect(find.semantics.byLabel('展开全部标签'), findsOneWidget);
        expect(find.semantics.byLabel(tags.last), findsNothing);
        expect(find.semantics.byLabel('收起标签'), findsNothing);
      } finally {
        refoldedSemanticsHandle.dispose();
      }
    },
  );

  testWidgets(
    'fade gradient matches light and dark scaffold surfaces and supports keyboard focus activation',
    (WidgetTester tester) async {
      final tags = _makeTags(24, prefix: '主题标签');

      // Light scaffold surface.
      await mount(
        tester,
        size: const Size(390.0, 844.0),
        tags: tags,
        baseTheme: ThemeData(
          brightness: Brightness.light,
          scaffoldBackgroundColor: Colors.white,
        ),
        tagsKey: const ValueKey<String>('LIGHT_THEME_TAGS'),
      );
      final lightGradient = _fadeGradient(tester);
      expect(lightGradient.colors.first.a, closeTo(0.0, 0.001));
      expect(lightGradient.colors.first.r, closeTo(Colors.white.r, 0.001));
      expect(lightGradient.colors.last.toARGB32(), Colors.white.toARGB32());

      // Material-2 dark theme where scaffoldBackgroundColor differs from colorScheme.surface.
      final darkTheme = ThemeData.dark(useMaterial3: false);
      await mount(
        tester,
        size: const Size(390.0, 844.0),
        tags: tags,
        baseTheme: darkTheme,
        tagsKey: const ValueKey<String>('DARK_THEME_TAGS'),
      );
      // MaterialApp animates theme changes; wait for the dark theme to settle
      // before sampling the surface-matched fade gradient.
      await tester.pumpAndSettle();
      final darkGradient = _fadeGradient(tester);
      final darkSurface = darkTheme.scaffoldBackgroundColor;
      expect(darkGradient.colors.first.a, closeTo(0.0, 0.001));
      expect(darkGradient.colors.first.r, closeTo(darkSurface.r, 0.001));
      expect(darkGradient.colors.last.toARGB32(), darkSurface.toARGB32());

      // Keyboard focus on the fade overlay activates expansion via Enter.
      final fadeInkWell = tester.widget<InkWell>(
        find.descendant(
          of: find.byKey(comicDetailTagsFadeRevealKey),
          matching: find.byType(InkWell),
        ),
      );
      final focusNode = fadeInkWell.focusNode!;
      expect(focusNode.canRequestFocus, isTrue);
      focusNode.requestFocus();
      await tester.pump();
      expect(focusNode.hasFocus, isTrue);

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(
        find.byKey(comicDetailTagsFadeRevealKey).hitTestable(),
        findsNothing,
      );
      expect(find.byKey(comicDetailTagsToggleKey).hitTestable(), findsOneWidget);
      expect(focusNode.canRequestFocus, isFalse);
    },
  );

  testWidgets(
    'short 320x568 keeps wide first tag compact under fade reveal, preserves preview row, and expands full actions',
    (WidgetTester tester) async {
      final tags = <String>[
        '长篇水彩自然风光手绘连载全彩典藏设定合集',
        '全彩',
        ..._makeTags(22, prefix: '短屏标签'),
      ];
      final harness = await mount(
        tester,
        size: const Size(320.0, 568.0),
        tags: tags,
        compactHeader: true,
        title: '深谷微光与远行旅人的季节观测手记森林与海岸连载典藏版',
        appReduceMotion: true,
      );
      final semanticsHandle = tester.ensureSemantics();
      try {
        await tester.pump();

        final firstLabel = find.text(tags.first);
        final fade = find.byKey(comicDetailTagsFadeRevealKey);
        final foldedHeight = _tagsBoxHeight(tester);
        expect(fade.hitTestable(), findsOneWidget);
        expect(find.text('展开'), findsNothing);
        expect(tester.getSize(firstLabel).height, lessThanOrEqualTo(20.0));
        expect(tester.widget<Text>(firstLabel).maxLines, 1);
        expect(tester.widget<Text>(firstLabel).overflow, TextOverflow.ellipsis);
        expect(find.semantics.byLabel('展开全部标签'), findsOneWidget);
        expect(find.semantics.byLabel(tags[1]), findsNothing);
        expect(find.semantics.byLabel(tags.last), findsNothing);
        expect(find.text(tags.last).hitTestable(), findsNothing);

        final viewport = tester.getRect(find.byKey(_detailScrollViewKey));
        final obstructedTop = viewport.bottom - 16.0 - 80.0;
        for (var tileId = 1; tileId <= 3; tileId++) {
          final rect = tester.getRect(
            find.byKey(Key('DETAIL_PREVIEW_TILE_$tileId')),
          );
          expect(rect.top, greaterThanOrEqualTo(viewport.top));
          expect(rect.bottom, lessThanOrEqualTo(obstructedTop));
        }

        // Expand in one frame under reduceMotion; full multi-line label & chip actions unlock.
        await tester.tap(fade);
        await tester.pump();
        expect(tester.widget<Text>(firstLabel).maxLines, isNull);
        expect(tester.getSize(firstLabel).height, greaterThan(20.0));
        expect(firstLabel.hitTestable(), findsOneWidget);

        await tester.tap(firstLabel);
        await tester.longPress(firstLabel);
        await tester.pumpAndSettle();
        expect(harness.searches, <String>[tags.first]);
        expect(harness.copied, <String>[tags.first]);
        ScaffoldMessenger.of(
          tester.element(find.byType(Scaffold)),
        ).clearSnackBars();
        await tester.pumpAndSettle();

        final collapse = find.byKey(comicDetailTagsToggleKey);
        await Scrollable.ensureVisible(
          tester.element(collapse),
          alignment: 0.35,
        );
        await tester.pumpAndSettle();
        expect(find.semantics.byLabel(tags.last), findsOneWidget);
        await tester.tap(collapse);
        await tester.pump();
        expect(_tagsBoxHeight(tester), closeTo(foldedHeight, 0.5));
        expect(find.semantics.byLabel(tags.last), findsNothing);
        expect(find.semantics.byLabel('收起标签'), findsNothing);
        expect(find.text(tags.last).hitTestable(), findsNothing);
        expect(find.semantics.byLabel('展开全部标签'), findsOneWidget);
        expect(tester.takeException(), isNull);
      } finally {
        semanticsHandle.dispose();
      }
    },
  );

  testWidgets(
    'deep refold restores the nonzero scroll position saved before expansion',
    (WidgetTester tester) async {
      await mount(
        tester,
        size: const Size(390.0, 844.0),
        tags: _makeTags(120, prefix: '滚动标签'),
        previewTileCount: 12,
        appReduceMotion: true,
      );
      final position = _scrollPosition(tester);
      // Start just inside the folded tags, not at the top of the page.
      position.jumpTo(
        tester.getSize(find.byType(ComicDetailOverview)).height + 24.0,
      );
      await tester.pump();
      final savedOffset = position.pixels;
      expect(savedOffset, greaterThan(0.0));
      final fade = find.byKey(comicDetailTagsFadeRevealKey);
      expect(fade.hitTestable(), findsOneWidget);
      await tester.tap(fade);
      await tester.pump();
      final collapse = find.byKey(comicDetailTagsToggleKey);
      await Scrollable.ensureVisible(tester.element(collapse), alignment: 0.35);
      await tester.pump();
      expect(position.pixels, greaterThan(savedOffset + 300.0));
      await tester.tap(collapse);
      await tester.pump();
      expect(position.pixels, closeTo(savedOffset, 0.5));
      expect(fade.hitTestable(), findsOneWidget);
    },
  );

  testWidgets(
    'small tag set shows no gradient, toggle, or focus trap and empty tags collapse to zero',
    (WidgetTester tester) async {
      final smallTags = <String>['短标签1', '短标签2', '短标签3'];
      await mount(tester, size: const Size(390.0, 844.0), tags: smallTags);

      for (final tag in smallTags) {
        expect(find.text(tag).hitTestable(), findsOneWidget);
      }
      final fadeFinder = find.byKey(comicDetailTagsFadeRevealKey);
      expect(fadeFinder.hitTestable(), findsNothing);
      expect(find.byKey(comicDetailTagsToggleKey), findsNothing);
      expect(find.text('展开'), findsNothing);
      expect(find.text('收起'), findsNothing);

      final fadeInkWell = tester.widget<InkWell>(
        find.descendant(of: fadeFinder, matching: find.byType(InkWell)),
      );
      expect(fadeInkWell.focusNode!.canRequestFocus, isFalse);

      final semanticsHandle = tester.ensureSemantics();
      try {
        await tester.pump();
        expect(find.semantics.byLabel('展开全部标签'), findsNothing);
        expect(find.semantics.byLabel('收起标签'), findsNothing);
      } finally {
        semanticsHandle.dispose();
      }

      // Single long tag does not trigger overflow fade or truncation.
      const singleLong = '单条较长标签不会被渐变遮挡也不会折叠';
      await mount(
        tester,
        size: const Size(320.0, 568.0),
        tags: const <String>[singleLong],
        compactHeader: true,
        tagsKey: const ValueKey<String>('SINGLE_TAG'),
      );
      expect(find.text(singleLong).hitTestable(), findsOneWidget);
      expect(
        find.byKey(comicDetailTagsFadeRevealKey).hitTestable(),
        findsNothing,
      );

      // Empty tag list renders nothing and no overlay/toggle.
      await mount(
        tester,
        size: const Size(390.0, 844.0),
        tags: const <String>[],
        tagsKey: const ValueKey<String>('EMPTY_TAGS'),
      );
      expect(find.byKey(comicDetailTagsFadeRevealKey), findsNothing);
      expect(find.byKey(comicDetailTagsToggleKey), findsNothing);
      expect(find.byType(ComicDetailTagChip), findsNothing);
    },
  );

  testWidgets(
    'enlarged text keeps first preview row visible with clear top tag and fade reveal reachable',
    (WidgetTester tester) async {
      final tags = _makeTags(24, prefix: '放大标签');
      await mount(
        tester,
        size: const Size(390.0, 844.0),
        tags: tags,
        textScale: 1.8,
      );

      expect(tester.takeException(), isNull);
      final viewport = tester.getRect(find.byKey(_detailScrollViewKey));
      expect(find.text(tags.first).hitTestable(), findsOneWidget);
      expect(
        find.byKey(comicDetailTagsFadeRevealKey).hitTestable(),
        findsOneWidget,
      );
      expect(find.text('展开'), findsNothing);

      final obstructedTop = viewport.bottom - 16.0 - 80.0;
      for (var tileId = 1; tileId <= 3; tileId++) {
        final tileRect = tester.getRect(
          find.byKey(Key('DETAIL_PREVIEW_TILE_$tileId')),
        );
        expect(tileRect.bottom, lessThanOrEqualTo(obstructedTop));
      }
    },
  );

  testWidgets(
    'handles 100+ tags without rebuilding on scroll, avoids stranding, restores view on deep-scroll fold, and respects reduceMotion',
    (WidgetTester tester) async {
      final tags = _makeTags(120, prefix: '海量标签');
      final harness = await mount(
        tester,
        size: const Size(390.0, 844.0),
        tags: tags,
        previewTileCount: 12,
        appReduceMotion: true,
      );

      final position = _scrollPosition(tester);
      final previewFinder = find.byKey(detailPreviewGridKey);
      final fadeFinder = find.byKey(comicDetailTagsFadeRevealKey);
      final collapseFinder = find.byKey(comicDetailTagsToggleKey);
      final topCollapseFinder = find.byKey(comicDetailTagsTopToggleKey);

      final initialBuilds = harness.tagBuildCount;
      expect(initialBuilds, greaterThan(0));
      expect(initialBuilds, lessThan(tags.length));

      // Scrolling must not trigger tag widget rebuilds or auto-jumps.
      await tester.drag(
        find.byKey(_detailScrollViewKey),
        const Offset(0.0, -240.0),
      );
      await tester.pump();
      expect(position.pixels, greaterThan(100.0));
      await tester.drag(
        find.byKey(_detailScrollViewKey),
        const Offset(0.0, 240.0),
      );
      await tester.pump();
      expect(harness.tagBuildCount, initialBuilds);

      final collapsedTagsHeight = _tagsBoxHeight(tester);
      final collapsedMaxScroll = position.maxScrollExtent;
      final collapsedPreviewContentTop = _contentSpaceTop(
        tester,
        previewFinder,
      );
      final headerHeight = tester
          .getSize(find.byType(ComicDetailOverview))
          .height;
      final viewportHeight = tester
          .getSize(find.byKey(_detailScrollViewKey))
          .height;

      // With reduceMotion enabled, tapping fade reveal expands in a single frame.
      await tester.tap(fadeFinder);
      await tester.pump();
      expect(harness.tagBuildCount, greaterThanOrEqualTo(tags.length));

      final expandedTagsHeight = _tagsBoxHeight(tester);
      expect(expandedTagsHeight, greaterThan(collapsedTagsHeight + 300.0));
      expect(
        position.maxScrollExtent - collapsedMaxScroll,
        closeTo(expandedTagsHeight - collapsedTagsHeight, 1.0),
      );
      expect(
        position.maxScrollExtent,
        greaterThanOrEqualTo(
          headerHeight + expandedTagsHeight - viewportHeight - 1.0,
        ),
      );

      // Tall expanded tag lists expose an unobtrusive top collapse control so the
      // user is never stranded at scrollOffset=0 without scrolling down.
      expect(topCollapseFinder.hitTestable(), findsOneWidget);
      await tester.tap(topCollapseFinder);
      await tester.pump();
      expect(_tagsBoxHeight(tester), closeTo(collapsedTagsHeight, 0.5));
      expect(position.maxScrollExtent, closeTo(collapsedMaxScroll, 1.0));
      expect(fadeFinder.hitTestable(), findsOneWidget);

      // Re-expand, scroll deep to bottom collapse, verify exact content-space
      // shift of the preview sliver, then fold from deep scroll.
      await tester.tap(fadeFinder);
      await tester.pump();
      await Scrollable.ensureVisible(
        tester.element(collapseFinder),
        alignment: 0.35,
      );
      await tester.pump();
      expect(position.pixels, greaterThan(400.0));
      expect(collapseFinder.hitTestable(), findsOneWidget);
      expect(
        _contentSpaceTop(tester, previewFinder) - collapsedPreviewContentTop,
        closeTo(expandedTagsHeight - collapsedTagsHeight, 0.5),
      );

      await tester.tap(collapseFinder);
      await tester.pump();

      expect(position.pixels, lessThanOrEqualTo(1.0));
      expect(_tagsBoxHeight(tester), closeTo(collapsedTagsHeight, 0.5));
      expect(position.maxScrollExtent, closeTo(collapsedMaxScroll, 1.0));
      expect(fadeFinder.hitTestable(), findsOneWidget);
      expect(
        _contentSpaceTop(tester, previewFinder),
        closeTo(collapsedPreviewContentTop, 0.5),
      );
      final viewport = tester.getRect(find.byKey(_detailScrollViewKey));
      final obstructedTop = viewport.bottom - 16.0 - 80.0;
      for (var tileId = 1; tileId <= 3; tileId++) {
        final tileRect = tester.getRect(
          find.byKey(Key('DETAIL_PREVIEW_TILE_$tileId')),
        );
        expect(tileRect.top, greaterThanOrEqualTo(viewport.top));
        expect(tileRect.bottom, lessThanOrEqualTo(obstructedTop));
      }
    },
  );

  testWidgets(
    'narrow width, long tag, Cc conversion, and reservePreview=false stay graceful',
    (WidgetTester tester) async {
      final tags = <String>[
        '标签超级无敌特别长长长长长长长长长长长长长长长长标签内容',
        ..._makeTags(16, prefix: '标签'),
      ];
      final harness = await mount(
        tester,
        size: const Size(280.0, 568.0),
        tags: tags,
        systemDisableAnimations: true,
      );

      final fadeFinder = find.byKey(comicDetailTagsFadeRevealKey);
      expect(tester.takeException(), isNull);
      expect(fadeFinder.hitTestable(), findsOneWidget);
      expect(find.text('展开'), findsNothing);

      // System disableAnimations expands and collapses in a single frame.
      final narrowCollapsedHeight = _tagsBoxHeight(tester);
      await tester.tap(fadeFinder);
      await tester.pump();
      expect(_tagsBoxHeight(tester), greaterThan(narrowCollapsedHeight));
      expect(find.text(tags.first).hitTestable(), findsOneWidget);

      // Cc conversion updates displayed chip text while search stays raw.
      await tester.runAsync(
        () => setContentConvertMode(
          ContentConvertMode.s2t,
          persist: false,
          assetLoader: (String path) async =>
              path.contains('Phrases') ? '标签\t標籤\n' : '标\t標\n签\t籤\n',
        ),
      );
      await tester.pump();

      const convertedFirst = '標籤超级无敌特别长长长长长长长长长长长长长长长长標籤内容';
      expect(find.text(convertedFirst).hitTestable(), findsOneWidget);
      await tester.tap(find.text(convertedFirst));
      await tester.pump();
      expect(harness.searches, <String>[tags.first]);

      await tester.longPress(find.text(convertedFirst));
      await tester.pumpAndSettle();
      expect(harness.copied, <String>[convertedFirst]);
      ScaffoldMessenger.of(
        tester.element(find.byType(Scaffold)),
      ).clearSnackBars();
      await tester.pumpAndSettle();

      final collapseTrigger =
          find
              .byKey(comicDetailTagsTopToggleKey)
              .hitTestable()
              .evaluate()
              .isNotEmpty
          ? find.byKey(comicDetailTagsTopToggleKey)
          : find.byKey(comicDetailTagsToggleKey);
      await tester.tap(collapseTrigger);
      await tester.pump();
      expect(_tagsBoxHeight(tester), closeTo(narrowCollapsedHeight, 0.5));

      // reservePreview=false on compact screen uses normal multi-row cap instead of 1-row squeeze.
      final compactTags = _makeTags(24, prefix: '系列标签');
      await mount(
        tester,
        size: const Size(360.0, 640.0),
        tags: compactTags,
        reservePreview: true,
        tagsKey: const ValueKey<String>('WITH_PREVIEW'),
      );
      final withPreviewFadeBottom = tester.getBottomLeft(fadeFinder).dy;

      await mount(
        tester,
        size: const Size(360.0, 640.0),
        tags: compactTags,
        reservePreview: false,
        tagsKey: const ValueKey<String>('WITHOUT_PREVIEW'),
      );
      expect(fadeFinder.hitTestable(), findsOneWidget);
      final withoutPreviewFadeBottom = tester.getBottomLeft(fadeFinder).dy;
      expect(withoutPreviewFadeBottom, greaterThan(withPreviewFadeBottom));
    },
  );
}
