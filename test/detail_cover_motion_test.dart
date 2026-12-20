import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/configs/appearance.dart' show AppAppearanceTheme;
import 'package:wnacg/screens/components/detail_cover_motion.dart';

class _SyntheticCoverImageProvider
    extends ImageProvider<_SyntheticCoverImageProvider> {
  _SyntheticCoverImageProvider(this.id, this.image);

  final String id;
  final ui.Image image;
  int loadCount = 0;

  @override
  Future<_SyntheticCoverImageProvider> obtainKey(
    ImageConfiguration configuration,
  ) {
    return SynchronousFuture<_SyntheticCoverImageProvider>(this);
  }

  @override
  ImageStreamCompleter loadImage(
    _SyntheticCoverImageProvider key,
    ImageDecoderCallback decode,
  ) {
    loadCount++;
    return OneFrameImageStreamCompleter(
      SynchronousFuture<ImageInfo>(ImageInfo(image: image.clone())),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _SyntheticCoverImageProvider && other.id == id;

  @override
  int get hashCode => id.hashCode;
}

class _TwoStateSyntheticDetail extends StatelessWidget {
  const _TwoStateSyntheticDetail({
    required this.loaded,
    required this.cover,
    required this.destRect,
    this.popResult = 'closed',
  });

  final ValueNotifier<bool> loaded;
  final Widget cover;
  final Rect destRect;
  final String popResult;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Synthetic Detail'),
        leading: IconButton(
          key: const Key('DETAIL_BACK_BUTTON'),
          icon: const Icon(Icons.arrow_back),
          onPressed: () => Navigator.of(context).pop(popResult),
        ),
      ),
      body: ValueListenableBuilder<bool>(
        valueListenable: loaded,
        builder: (BuildContext context, bool isLoaded, Widget? _) {
          final topOffset = destRect.top - kToolbarHeight;
          if (!isLoaded) {
            return Stack(
              children: <Widget>[
                Positioned(
                  left: destRect.left,
                  top: topOffset,
                  width: destRect.width,
                  height: destRect.height,
                  child: ComicDetailCoverTarget(
                    child: Material(
                      key: const Key('DETAIL_LOADING_COVER'),
                      borderRadius: kComicDetailCoverTargetRadius,
                      clipBehavior: Clip.antiAlias,
                      child: cover,
                    ),
                  ),
                ),
                const Positioned(
                  left: 16,
                  top: 340,
                  child: Text('Loading State'),
                ),
              ],
            );
          }
          return CustomScrollView(
            slivers: <Widget>[
              SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.only(left: destRect.left, top: topOffset),
                  child: Align(
                    alignment: Alignment.topLeft,
                    child: SizedBox(
                      width: destRect.width,
                      height: destRect.height,
                      child: ComicDetailCoverTarget(
                        child: Material(
                          key: const Key('DETAIL_LOADED_COVER'),
                          borderRadius: kComicDetailCoverTargetRadius,
                          clipBehavior: Clip.antiAlias,
                          child: cover,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              const SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.all(16),
                  child: Text('Loaded State'),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _MountProbe extends StatefulWidget {
  const _MountProbe({required this.onMount, required this.child});

  final VoidCallback onMount;
  final Widget child;

  @override
  State<_MountProbe> createState() => _MountProbeState();
}

class _MountProbeState extends State<_MountProbe> {
  @override
  void initState() {
    super.initState();
    widget.onMount();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class _PushCounter extends NavigatorObserver {
  int pushes = 0;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    pushes++;
    super.didPush(route, previousRoute);
  }
}

// Phone-sized feed/detail layouts with a status bar, toolbar, scroll clipping,
// and lazy children. No application storage, HTTP, or platform data is used.
Widget _motionTestApp({
  required GlobalKey<NavigatorState> navigatorKey,
  required ValueNotifier<List<int>> order,
  required ImageProvider provider,
  required WidgetBuilder detailBuilder,
  bool grid = true,
  bool proxy = false,
  NavigatorObserver? observer,
  ScrollController? sourceController,
  VoidCallback? onSourceMount,
}) {
  return MaterialApp(
    navigatorKey: navigatorKey,
    navigatorObservers: <NavigatorObserver>[?observer],
    theme: ThemeData.light(
      useMaterial3: false,
    ).copyWith(scaffoldBackgroundColor: Colors.white),
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(
        padding: const EdgeInsets.only(top: 24, bottom: 24),
        viewPadding: const EdgeInsets.only(top: 24, bottom: 24),
      ),
      child: child!,
    ),
    home: Scaffold(
      appBar: AppBar(title: const Text('Feed')),
      body: ValueListenableBuilder<List<int>>(
        valueListenable: order,
        builder: (context, ids, _) {
          final occurrences = <int, int>{};
          final keys = <Key>[];
          final labels = <String>[];
          for (final id in ids) {
            final occurrence = occurrences[id] ?? 0;
            occurrences[id] = occurrence + 1;
            keys.add(ValueKey<(int, int)>((id, occurrence)));
            labels.add('${id}_$occurrence');
          }
          final indices = <Key, int>{
            for (var i = 0; i < keys.length; i++) keys[i]: i,
          };
          Widget buildItem(BuildContext context, int index) {
            final label = labels[index];
            Widget buildTile(
              BuildContext context,
              ComicDetailCoverSourceHandle handle,
            ) {
              Widget image = Image(
                key: Key('MOTION_COVER_$label'),
                image: provider,
                fit: BoxFit.cover,
              );
              if (onSourceMount != null) {
                image = _MountProbe(onMount: onSourceMount, child: image);
              }
              final cover = proxy
                  ? image
                  : ComicDetailCoverSource(handle: handle, child: image);
              return GestureDetector(
                key: Key('MOTION_TILE_$label'),
                behavior: HitTestBehavior.opaque,
                onTap: () {
                  pushComicDetailRoute<void>(
                    context,
                    source: handle,
                    builder: detailBuilder,
                  );
                },
                child: grid
                    ? cover
                    : Padding(
                        padding: const EdgeInsets.all(8),
                        child: Row(
                          children: <Widget>[
                            SizedBox(width: 75, height: 100, child: cover),
                            const SizedBox(width: 12),
                            Expanded(child: Text('Comic ${ids[index]}')),
                          ],
                        ),
                      ),
              );
            }

            return proxy
                ? ComicDetailCoverProxySource(
                    key: keys[index],
                    builder: buildTile,
                  )
                : ComicDetailCoverRegion(key: keys[index], builder: buildTile);
          }

          if (!grid) {
            return ListView.builder(
              controller: sourceController,
              itemCount: ids.length,
              itemExtent: 128,
              findChildIndexCallback: (key) => indices[key],
              itemBuilder: buildItem,
            );
          }
          return GridView.builder(
            controller: sourceController,
            padding: const EdgeInsets.all(16),
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 2,
              mainAxisSpacing: 16,
              crossAxisSpacing: 16,
              childAspectRatio: 0.75,
            ),
            itemCount: ids.length,
            findChildIndexCallback: (key) => indices[key],
            itemBuilder: buildItem,
          );
        },
      ),
    ),
  );
}

class _ScrollableMotionDetail extends StatelessWidget {
  const _ScrollableMotionDetail({
    required this.controller,
    required this.provider,
    this.showTarget,
    this.onCoverMount,
  });

  final ScrollController controller;
  final ImageProvider provider;
  final ValueNotifier<bool>? showTarget;
  final VoidCallback? onCoverMount;

  @override
  Widget build(BuildContext context) {
    Widget cover = Image(image: provider, fit: BoxFit.cover);
    if (onCoverMount != null) {
      cover = _MountProbe(onMount: onCoverMount!, child: cover);
    }
    final target = ComicDetailCoverTarget(child: cover);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Detail'),
        leading: IconButton(
          key: const Key('DETAIL_BACK_BUTTON'),
          icon: const Icon(Icons.arrow_back),
          onPressed: () => Navigator.of(context).pop(),
        ),
      ),
      body: CustomScrollView(
        controller: controller,
        slivers: <Widget>[
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  SizedBox(
                    width: 164,
                    height: 164 * 4 / 3,
                    child: showTarget == null
                        ? target
                        : ValueListenableBuilder<bool>(
                            valueListenable: showTarget!,
                            builder: (_, visible, _) =>
                                visible ? target : const SizedBox.expand(),
                          ),
                  ),
                  const SizedBox(width: 16),
                  const Expanded(child: Text('Title and metadata')),
                ],
              ),
            ),
          ),
          SliverFixedExtentList(
            itemExtent: 64,
            delegate: SliverChildBuilderDelegate(
              (_, index) => Text('Chapter $index'),
              childCount: 50,
            ),
          ),
        ],
      ),
    );
  }
}

void _expectMotionRect(Rect actual, Rect expected, String phase) {
  expect(actual.left, closeTo(expected.left, 0.01), reason: '$phase left');
  expect(actual.top, closeTo(expected.top, 0.01), reason: '$phase top');
  expect(actual.width, closeTo(expected.width, 0.01), reason: '$phase width');
  expect(
    actual.height,
    closeTo(expected.height, 0.01),
    reason: '$phase height',
  );
}

void main() {
  late ui.Image sampleImage;

  setUpAll(() async {
    sampleImage = await createTestImage(width: 24, height: 32, cache: false);
  });

  tearDownAll(() {
    sampleImage.dispose();
  });

  setUp(() {
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  });

  group('computeComicDetailPopTransition', () {
    test(
      'fades non-cover detail content out in place before cover begins gliding',
      () {
        final start = computeComicDetailPopTransition(routeAnimationValue: 1.0);
        expect(start.contentOpacity, closeTo(1.0, 0.001));
        expect(start.coverGlideProgress, closeTo(0.0, 0.001));

        // Early pop (20% elapsed): non-cover content is mostly gone while the
        // cover has not started moving off its detail position yet.
        final early = computeComicDetailPopTransition(routeAnimationValue: 0.8);
        expect(early.contentOpacity, lessThan(0.25));
        expect(early.contentOpacity, greaterThan(0.0));
        expect(early.coverGlideProgress, closeTo(0.0, 0.001));

        // At content fade completion (28% elapsed): content is fully invisible
        // while the cover has barely launched its glide.
        final handoff = computeComicDetailPopTransition(
          routeAnimationValue: 1.0 - kComicDetailPopContentFadeEnd,
        );
        expect(handoff.contentOpacity, closeTo(0.0, 0.001));
        expect(handoff.coverGlideProgress, lessThan(0.05));

        // Midpoint (50% elapsed): content remains fully hidden while only the
        // cover glides cleanly across the revealed list.
        final mid = computeComicDetailPopTransition(routeAnimationValue: 0.5);
        expect(mid.contentOpacity, closeTo(0.0, 0.001));
        expect(mid.coverGlideProgress, inExclusiveRange(0.4, 0.8));

        final end = computeComicDetailPopTransition(routeAnimationValue: 0.0);
        expect(end.contentOpacity, closeTo(0.0, 0.001));
        expect(end.coverGlideProgress, closeTo(1.0, 0.001));
      },
    );
  });

  group('phone viewport motion and navigation races', () {
    testWidgets('keeps source and target image state mounted through flights', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final navigatorKey = GlobalKey<NavigatorState>();
      final order = ValueNotifier<List<int>>(<int>[1]);
      final scroll = ScrollController();
      final provider = _SyntheticCoverImageProvider('mounts', sampleImage);
      var sourceMounts = 0;
      var targetMounts = 0;
      await tester.pumpWidget(
        _motionTestApp(
          navigatorKey: navigatorKey,
          order: order,
          provider: provider,
          onSourceMount: () => sourceMounts++,
          detailBuilder: (_) => _ScrollableMotionDetail(
            controller: scroll,
            provider: provider,
            onCoverMount: () => targetMounts++,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('MOTION_TILE_1_0')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      expect(find.byKey(comicDetailCoverShuttleKey), findsOneWidget);
      expect(sourceMounts, 1);
      expect(targetMounts, 1);
      await tester.pumpAndSettle();
      navigatorKey.currentState!.pop();
      await tester.pumpAndSettle();
      expect(sourceMounts, 1);
      expect(targetMounts, 1);
      expect(provider.loadCount, 1);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      order.dispose();
      scroll.dispose();
    });

    for (final grid in <bool>[true, false]) {
      testWidgets(
        'returns to reordered exact duplicate tile in ${grid ? 'grid' : 'list'}',
        (tester) async {
          tester.view.physicalSize = const Size(400, 800);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          final navigatorKey = GlobalKey<NavigatorState>();
          final order = ValueNotifier<List<int>>(<int>[1, 1, 2, 3]);
          final detailScroll = ScrollController();
          final provider = _SyntheticCoverImageProvider(
            'reorder_$grid',
            sampleImage,
          );
          await tester.pumpWidget(
            _motionTestApp(
              navigatorKey: navigatorKey,
              order: order,
              provider: provider,
              grid: grid,
              proxy: !grid,
              detailBuilder: (_) => _ScrollableMotionDetail(
                controller: detailScroll,
                provider: provider,
              ),
            ),
          );
          await tester.pumpAndSettle();
          final sourceFinder = find.byKey(const Key('MOTION_COVER_1_1'));
          final retainedSourceFinder = find.byKey(
            const Key('MOTION_COVER_1_1'),
            skipOffstage: false,
          );
          final sourceRect = tester.getRect(sourceFinder);
          final sourceRoute = ModalRoute.of(tester.element(sourceFinder))!;
          await tester.tap(find.byKey(const Key('MOTION_TILE_1_1')));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 150));
          final pushRect = tester.getRect(
            find.byKey(comicDetailCoverShuttleKey),
          );
          // Destination is below the real 24dp status bar + 56dp toolbar.
          const destRect = Rect.fromLTWH(16, 96, 164, 164 * 4 / 3);
          final route = ModalRoute.of(
            tester.element(find.byKey(const Key('DETAIL_BACK_BUTTON'))),
          )!;
          expect(sourceRoute.secondaryAnimation!.value, 0.0);
          _expectMotionRect(
            tester.getRect(retainedSourceFinder),
            sourceRect,
            'source during push',
          );
          _expectMotionRect(
            pushRect,
            Rect.lerp(
              sourceRect,
              destRect,
              Curves.fastOutSlowIn.transform(route.animation!.value),
            )!,
            'normalized push shuttle',
          );
          expect(
            pushRect.width,
            inInclusiveRange(
              sourceRect.width < destRect.width
                  ? sourceRect.width
                  : destRect.width,
              sourceRect.width > destRect.width
                  ? sourceRect.width
                  : destRect.width,
            ),
          );
          await tester.pumpAndSettle();
          final actualDestination = tester.getRect(
            find.byType(ComicDetailCoverTarget),
          );
          expect(actualDestination.left, closeTo(destRect.left, 0.01));
          expect(actualDestination.top, closeTo(destRect.top, 0.01));
          expect(actualDestination.width, closeTo(destRect.width, 0.01));
          expect(actualDestination.height, closeTo(destRect.height, 0.01));
          expect(sourceRoute.secondaryAnimation!.value, 0.0);
          _expectMotionRect(
            tester.getRect(retainedSourceFinder),
            sourceRect,
            'source after push settles',
          );
          order.value = <int>[2, 1, 3, 1];
          await tester.pump();
          final liveRect = tester.getRect(
            find.byKey(const Key('MOTION_COVER_1_1'), skipOffstage: false),
          );
          expect(liveRect, isNot(sourceRect));
          // Duplicate occurrence moves from index 1 to 3: down one grid row or
          // two fixed-height list rows, with no horizontal route displacement.
          _expectMotionRect(
            liveRect,
            sourceRect.translate(0, grid ? sourceRect.height + 16 : 256),
            'reordered source before pop',
          );
          final detailScaffoldFinder = find.ancestor(
            of: find.byKey(const Key('DETAIL_BACK_BUTTON')),
            matching: find.byType(Scaffold),
          );
          final settledDetailTextRect = tester.getRect(
            find.text('Title and metadata'),
          );
          navigatorKey.currentState!.pop();
          await tester.pump();
          // Early pop (50ms): non-cover content fades rapidly in place with no
          // whole-page scaling while the cover stays anchored at destRect.
          await tester.pump(const Duration(milliseconds: 50));
          final earlyPopFade = tester.widget<FadeTransition>(
            find.byKey(comicDetailPopContentKey),
          );
          expect(
            earlyPopFade.opacity.value,
            closeTo(
              computeComicDetailPopContentOpacity(route.animation!.value),
              0.001,
            ),
          );
          expect(earlyPopFade.opacity.value, lessThan(0.25));
          _expectMotionRect(
            tester.getRect(find.byKey(comicDetailCoverShuttleKey)),
            destRect,
            'early pop shuttle holds before content fade finishes',
          );
          _expectMotionRect(
            tester.getRect(detailScaffoldFinder),
            const Rect.fromLTWH(0, 0, 400, 800),
            'unscaled detail scaffold during early pop',
          );
          _expectMotionRect(
            tester.getRect(find.text('Title and metadata')),
            settledDetailTextRect,
            'stationary detail text during early pop',
          );

          // Midpoint pop (130ms): non-cover content is completely faded out in
          // place while ONLY the cover glides cleanly toward liveRect.
          await tester.pump(const Duration(milliseconds: 80));
          final midPopFade = tester.widget<FadeTransition>(
            find.byKey(comicDetailPopContentKey),
          );
          expect(midPopFade.opacity.value, closeTo(0.0, 0.001));
          expect(find.byKey(comicDetailPopFallbackKey), findsNothing);
          _expectMotionRect(
            tester.getRect(detailScaffoldFinder),
            const Rect.fromLTWH(0, 0, 400, 800),
            'unscaled detail scaffold at midpoint pop',
          );
          _expectMotionRect(
            tester.getRect(find.text('Title and metadata')),
            settledDetailTextRect,
            'stationary detail text at midpoint pop',
          );
          final progress = computeComicDetailPopCoverProgress(
            1 - route.animation!.value,
          );
          expect(progress, inExclusiveRange(0.4, 0.8));
          expect(sourceRoute.secondaryAnimation!.value, 0.0);
          _expectMotionRect(
            tester.getRect(retainedSourceFinder),
            liveRect,
            'source during pop',
          );
          _expectMotionRect(
            tester.getRect(find.byKey(comicDetailCoverShuttleKey)),
            Rect.lerp(destRect, liveRect, progress)!,
            'normalized pop shuttle',
          );
          // Sample just before removal as well as halfway: the cover must approach
          // the same stationary tile, not jump there after a shifted flight.
          await tester.pump(const Duration(milliseconds: 110));
          final landingProgress = computeComicDetailPopCoverProgress(
            1 - route.animation!.value,
          );
          expect(landingProgress, greaterThan(progress));
          _expectMotionRect(
            tester.getRect(find.byKey(comicDetailCoverShuttleKey)),
            Rect.lerp(destRect, liveRect, landingProgress)!,
            'near landing shuttle',
          );
          _expectMotionRect(
            tester.getRect(retainedSourceFinder),
            liveRect,
            'source near landing',
          );
          await tester.pumpAndSettle();
          expect(sourceRoute.secondaryAnimation!.value, 0.0);
          expect(tester.getRect(sourceFinder), liveRect);
          expect(find.byKey(comicDetailCoverShuttleKey), findsNothing);
          expect(find.byKey(comicDetailCoverProxyMaskKey), findsNothing);
          expect(provider.loadCount, 1);
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox.shrink());
          order.dispose();
          detailScroll.dispose();
        },
      );
    }

    for (final scenario in <String>[
      'cached target behind toolbar',
      'unmounted target',
      'removed target',
      'scrolled source',
    ]) {
      testWidgets('uses safe fade for $scenario', (tester) async {
        tester.view.physicalSize = const Size(400, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final navigatorKey = GlobalKey<NavigatorState>();
        final order = ValueNotifier<List<int>>(
          List<int>.generate(30, (i) => i),
        );
        final showTarget = ValueNotifier<bool>(true);
        final detailScroll = ScrollController();
        final sourceScroll = ScrollController();
        final provider = _SyntheticCoverImageProvider(scenario, sampleImage);
        await tester.pumpWidget(
          _motionTestApp(
            navigatorKey: navigatorKey,
            order: order,
            provider: provider,
            sourceController: sourceScroll,
            detailBuilder: (_) => _ScrollableMotionDetail(
              controller: detailScroll,
              provider: provider,
              showTarget: showTarget,
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('MOTION_TILE_0_0')));
        await tester.pumpAndSettle();
        if (scenario == 'cached target behind toolbar') {
          // Its bottom remains at screen y=65 (under the toolbar), and the
          // sliver is retained in cache. A screen-only visibility check is wrong.
          detailScroll.jumpTo(250);
        } else if (scenario == 'unmounted target') {
          detailScroll.jumpTo(1600);
        } else if (scenario == 'removed target') {
          showTarget.value = false;
        } else {
          sourceScroll.jumpTo(1600);
        }
        await tester.pump();
        if (scenario == 'cached target behind toolbar') {
          expect(find.byType(ComicDetailCoverTarget), findsOneWidget);
          expect(
            tester.getRect(find.byType(ComicDetailCoverTarget)).bottom,
            lessThan(80),
          );
        }
        if (scenario == 'unmounted target' || scenario == 'removed target') {
          expect(find.byType(ComicDetailCoverTarget), findsNothing);
        }
        navigatorKey.currentState!.pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.byKey(comicDetailPopFallbackKey), findsOneWidget);
        expect(find.byKey(comicDetailPopContentKey), findsNothing);
        expect(find.byKey(comicDetailCoverShuttleKey), findsNothing);
        await tester.pumpAndSettle();
        expect(navigatorKey.currentState!.canPop(), isFalse);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        order.dispose();
        showTarget.dispose();
        detailScroll.dispose();
        sourceScroll.dispose();
      });
    }

    testWidgets(
      'keeps source hero armed when an internal local-history pop closes with target offscreen, then glides on the real pop',
      (tester) async {
        tester.view.physicalSize = const Size(400, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final navigatorKey = GlobalKey<NavigatorState>();
        final order = ValueNotifier<List<int>>(<int>[1]);
        final detailScroll = ScrollController();
        final provider = _SyntheticCoverImageProvider(
          'internal_pop',
          sampleImage,
        );
        var entryRemoved = false;
        await tester.pumpWidget(
          _motionTestApp(
            navigatorKey: navigatorKey,
            order: order,
            provider: provider,
            detailBuilder: (_) => _ScrollableMotionDetail(
              controller: detailScroll,
              provider: provider,
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('MOTION_TILE_1_0')));
        await tester.pumpAndSettle();

        final route = ModalRoute.of(
          tester.element(find.byKey(const Key('DETAIL_BACK_BUTTON'))),
        )!;
        expect(route, isA<ComicDetailCoverRoute<void>>());
        // The feed route sits offstage below the opaque detail route, so the
        // source hero must be located with skipOffstage disabled.
        final sourceCoverFinder = find.byKey(
          const Key('MOTION_COVER_1_0'),
          skipOffstage: false,
        );
        Hero sourceHero() => tester.widget<Hero>(
          find.ancestor(
            of: sourceCoverFinder,
            matching: find.byType(Hero, skipOffstage: false),
          ),
        );
        HeroMode sourceHeroMode() => tester.widget<HeroMode>(
          find.ancestor(
            of: sourceCoverFinder,
            matching: find.byType(HeroMode, skipOffstage: false),
          ),
        );
        expect(sourceHeroMode().enabled, isTrue);
        final armedTag = sourceHero().tag;
        expect(armedTag, isNotNull);
        route.addLocalHistoryEntry(
          LocalHistoryEntry(onRemove: () => entryRemoved = true),
        );

        // Hide the destination cover/unmount it while an internal pop closes.
        detailScroll.jumpTo(1600);
        await tester.pump();
        expect(find.byType(ComicDetailCoverTarget), findsNothing);
        await navigatorKey.currentState!.maybePop();
        await tester.pump();
        expect(entryRemoved, isTrue);
        expect(navigatorKey.currentState!.canPop(), isTrue);
        expect(find.byKey(const Key('DETAIL_BACK_BUTTON')), findsOneWidget);
        expect(route.isCurrent, isTrue);
        expect(
          tester
              .widget<FadeTransition>(find.byKey(comicDetailPopContentKey))
              .opacity
              .value,
          closeTo(1.0, 0.001),
        );
        expect(find.byKey(comicDetailPopFallbackKey), findsNothing);
        expect(find.byKey(comicDetailCoverShuttleKey), findsNothing);
        expect(sourceHeroMode().enabled, isTrue);
        expect(sourceHero().tag, same(armedTag));

        // Reveal the target again, then perform the real route pop.
        detailScroll.jumpTo(0);
        await tester.pump();
        expect(find.byType(ComicDetailCoverTarget), findsOneWidget);
        final targetHeroTag = tester
            .widget<Hero>(
              find.descendant(
                of: find.byType(ComicDetailCoverTarget),
                matching: find.byType(Hero),
              ),
            )
            .tag;
        expect(targetHeroTag, same(armedTag));
        await tester.tap(find.byKey(const Key('DETAIL_BACK_BUTTON')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.byKey(comicDetailPopContentKey), findsOneWidget);
        expect(find.byKey(comicDetailPopFallbackKey), findsNothing);
        expect(find.byKey(comicDetailCoverShuttleKey), findsOneWidget);
        await tester.pumpAndSettle();
        expect(navigatorKey.currentState!.canPop(), isFalse);
        expect(find.byKey(comicDetailCoverShuttleKey), findsNothing);
        expect(find.byKey(comicDetailPopFallbackKey), findsNothing);
        expect(find.byKey(comicDetailCoverProxyMaskKey), findsNothing);
        expect(sourceHeroMode().enabled, isFalse);
        expect(sourceHero().tag, isNot(same(armedTag)));
        expect(provider.loadCount, 1);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        order.dispose();
        detailScroll.dispose();
      },
    );

    testWidgets(
      'reverses interrupted push without opacity jump and blocks retaps until removal',
      (tester) async {
        tester.view.physicalSize = const Size(400, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final navigatorKey = GlobalKey<NavigatorState>();
        final observer = _PushCounter();
        final order = ValueNotifier<List<int>>(<int>[1]);
        final detailScroll = ScrollController();
        final provider = _SyntheticCoverImageProvider(
          'interrupted',
          sampleImage,
        );
        await tester.pumpWidget(
          _motionTestApp(
            navigatorKey: navigatorKey,
            observer: observer,
            order: order,
            provider: provider,
            detailBuilder: (_) => _ScrollableMotionDetail(
              controller: detailScroll,
              provider: provider,
            ),
          ),
        );
        await tester.pumpAndSettle();
        final sourceTap = tester
            .widget<GestureDetector>(find.byKey(const Key('MOTION_TILE_1_0')))
            .onTap!;
        final basePushes = observer.pushes;
        sourceTap();
        sourceTap();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(observer.pushes, basePushes + 1);
        final before = tester
            .widget<FadeTransition>(find.byKey(comicDetailPushContentKey))
            .opacity
            .value;
        navigatorKey.currentState!.pop();
        await tester.pump();
        final after = tester
            .widget<FadeTransition>(find.byKey(comicDetailPushContentKey))
            .opacity
            .value;
        expect(after, closeTo(before, 0.001));
        expect(find.byKey(comicDetailPopContentKey), findsNothing);
        expect(find.byKey(comicDetailPopFallbackKey), findsNothing);
        sourceTap();
        expect(observer.pushes, basePushes + 1);
        await tester.pump(const Duration(milliseconds: 30));
        expect(
          tester
              .widget<FadeTransition>(find.byKey(comicDetailPushContentKey))
              .opacity
              .value,
          lessThanOrEqualTo(after),
        );
        await tester.pumpAndSettle();
        sourceTap();
        await tester.pumpAndSettle();
        expect(observer.pushes, basePushes + 2);
        navigatorKey.currentState!.pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 70));
        sourceTap();
        expect(observer.pushes, basePushes + 2);
        await tester.pumpAndSettle();
        expect(provider.loadCount, 1);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        order.dispose();
        detailScroll.dispose();
      },
    );

    testWidgets(
      'handles Android back gesture cancel with clean re-arm and back gesture commit without hero snap or ghost mask',
      (tester) async {
        tester.view.physicalSize = const Size(400, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final navigatorKey = GlobalKey<NavigatorState>();
        final order = ValueNotifier<List<int>>(<int>[1, 2, 3]);
        final detailScroll = ScrollController();
        final provider = _SyntheticCoverImageProvider(
          'back_gesture',
          sampleImage,
        );
        await tester.pumpWidget(
          _motionTestApp(
            navigatorKey: navigatorKey,
            order: order,
            provider: provider,
            grid: false,
            proxy: true,
            detailBuilder: (_) => _ScrollableMotionDetail(
              controller: detailScroll,
              provider: provider,
            ),
          ),
        );
        await tester.pumpAndSettle();

        const destRect = Rect.fromLTWH(16, 96, 164, 164 * 4 / 3);
        await tester.tap(find.byKey(const Key('MOTION_TILE_1_0')));
        await tester.pumpAndSettle();

        final firstRoute =
            ModalRoute.of(
                  tester.element(find.byKey(const Key('DETAIL_BACK_BUTTON'))),
                )!
                as ComicDetailCoverRoute<void>;

        // Start predictive back gesture and drag partway: clean fallback fade
        // without ghost proxy mask or stuck Hero shuttle.
        firstRoute.handleStartBackGesture(progress: 1.0);
        await tester.pump();
        firstRoute.handleUpdateBackGestureProgress(progress: 0.65);
        await tester.pump();
        expect(find.byKey(comicDetailPopFallbackKey), findsOneWidget);
        expect(find.byKey(comicDetailCoverShuttleKey), findsNothing);
        expect(
          find.byKey(comicDetailCoverProxyMaskKey, skipOffstage: false),
          findsNothing,
        );

        // Cancel back gesture: detail restores smoothly and re-arms cover Hero.
        firstRoute.handleCancelBackGesture();
        await tester.pumpAndSettle();
        expect(navigatorKey.currentState!.canPop(), isTrue);
        expect(
          tester
              .widget<FadeTransition>(find.byKey(comicDetailPopContentKey))
              .opacity
              .value,
          closeTo(1.0, 0.001),
        );
        expect(find.byKey(comicDetailCoverShuttleKey), findsNothing);

        // Subsequent normal Back still performs full staged fade-then-glide.
        await tester.tap(find.byKey(const Key('DETAIL_BACK_BUTTON')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(
          tester
              .widget<FadeTransition>(find.byKey(comicDetailPopContentKey))
              .opacity
              .value,
          lessThan(0.25),
        );
        _expectMotionRect(
          tester.getRect(find.byKey(comicDetailCoverShuttleKey)),
          destRect,
          'post-cancel pop holds cover during content fade',
        );
        await tester.pump(const Duration(milliseconds: 80));
        expect(
          tester
              .widget<FadeTransition>(find.byKey(comicDetailPopContentKey))
              .opacity
              .value,
          closeTo(0.0, 0.001),
        );
        expect(find.byKey(comicDetailCoverShuttleKey), findsOneWidget);
        expect(
          find.byKey(comicDetailCoverProxyMaskKey, skipOffstage: false),
          findsOneWidget,
        );
        await tester.pumpAndSettle();
        expect(navigatorKey.currentState!.canPop(), isFalse);
        expect(find.byKey(comicDetailCoverShuttleKey), findsNothing);
        expect(find.byKey(comicDetailCoverProxyMaskKey), findsNothing);

        // Re-enter and commit a predictive back gesture: exits cleanly.
        await tester.tap(find.byKey(const Key('MOTION_TILE_1_0')));
        await tester.pumpAndSettle();
        final secondRoute =
            ModalRoute.of(
                  tester.element(find.byKey(const Key('DETAIL_BACK_BUTTON'))),
                )!
                as ComicDetailCoverRoute<void>;
        secondRoute.handleStartBackGesture(progress: 1.0);
        await tester.pump();
        secondRoute.handleUpdateBackGestureProgress(progress: 0.5);
        await tester.pump();
        secondRoute.handleCommitBackGesture();
        await tester.pumpAndSettle();
        expect(navigatorKey.currentState!.canPop(), isFalse);
        expect(find.byKey(comicDetailCoverShuttleKey), findsNothing);
        expect(find.byKey(comicDetailCoverProxyMaskKey), findsNothing);
        expect(provider.loadCount, 1);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        order.dispose();
        detailScroll.dispose();
      },
    );
  });

  group('ComicDetailCoverRoute & ComicDetailCoverTarget widget motion', () {
    testWidgets(
      'expands cover through midpoint bounds, reveals surface before content, and fades non-cover detail out in place before gliding only the cover back on pop',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(400, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        const sourceRect = Rect.fromLTWH(250, 540, 110, 148);
        const destRect = Rect.fromLTWH(16, 72, 200, 266);
        final provider = _SyntheticCoverImageProvider('cover_1', sampleImage);
        final loaded = ValueNotifier<bool>(true);
        addTearDown(loaded.dispose);
        String? routeResult;

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.light(useMaterial3: false),
            home: Scaffold(
              body: Stack(
                children: <Widget>[
                  Positioned.fromRect(
                    rect: sourceRect,
                    child: ComicDetailCoverRegion(
                      builder:
                          (
                            BuildContext context,
                            ComicDetailCoverSourceHandle coverHandle,
                          ) {
                            return GestureDetector(
                              key: const Key('SOURCE_TILE'),
                              onTap: () async {
                                routeResult =
                                    await pushComicDetailRoute<String>(
                                      context,
                                      source: coverHandle,
                                      builder: (_) => _TwoStateSyntheticDetail(
                                        loaded: loaded,
                                        destRect: destRect,
                                        popResult: 'detail_ok',
                                        cover: Image(
                                          image: provider,
                                          fit: BoxFit.cover,
                                        ),
                                      ),
                                    );
                              },
                              child: ComicDetailCoverSource(
                                handle: coverHandle,
                                borderRadius: BorderRadius.circular(10),
                                child: Image(
                                  image: provider,
                                  fit: BoxFit.cover,
                                ),
                              ),
                            );
                          },
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pump();
        expect(provider.loadCount, 1);

        // Tap source tile to start push transition.
        await tester.tap(find.byKey(const Key('SOURCE_TILE')));
        await tester.pump();

        // Early push (60ms): light surface is already revealing while non-cover
        // content stays hidden until after the background establishes.
        await tester.pump(const Duration(milliseconds: 60));
        final earlySurface = tester.widget<FadeTransition>(
          find.byKey(comicDetailPushSurfaceKey),
        );
        final earlyContent = tester.widget<FadeTransition>(
          find.byKey(comicDetailPushContentKey),
        );
        expect(earlySurface.opacity.value, greaterThan(0.4));
        expect(earlyContent.opacity.value, closeTo(0.0, 0.001));

        // Midpoint push (150ms of 300ms): shuttle rect is strictly between
        // sourceRect and destRect, and uses cached pixels without re-decoding.
        await tester.pump(const Duration(milliseconds: 90));
        final midPushShuttle = find.byKey(comicDetailCoverShuttleKey);
        expect(midPushShuttle, findsOneWidget);
        final midPushRect = tester.getRect(midPushShuttle);
        expect(
          midPushRect.left,
          inExclusiveRange(destRect.left, sourceRect.left),
        );
        expect(midPushRect.top, inExclusiveRange(destRect.top, sourceRect.top));
        expect(
          midPushRect.width,
          inExclusiveRange(sourceRect.width, destRect.width),
        );
        expect(
          midPushRect.height,
          inExclusiveRange(sourceRect.height, destRect.height),
        );
        expect(provider.loadCount, 1);

        // Settle push.
        await tester.pumpAndSettle();
        expect(find.byKey(comicDetailCoverShuttleKey), findsNothing);
        expect(find.byKey(comicDetailPushSurfaceKey), findsNothing);
        expect(
          tester.getRect(find.byKey(const Key('DETAIL_LOADED_COVER'))),
          destRect,
        );

        // Read the real route clock, not an assumed elapsed-time curve.
        final detailRoute = ModalRoute.of(
          tester.element(find.byKey(const Key('DETAIL_BACK_BUTTON'))),
        )!;
        final detailScaffoldFinder = find.ancestor(
          of: find.byKey(const Key('DETAIL_BACK_BUTTON')),
          matching: find.byType(Scaffold),
        );
        final settledBodyTextRect = tester.getRect(find.text('Loaded State'));

        // Pop detail route: non-cover detail content/background must fade out
        // in place first (zero whole-page scaling or moving text), then ONLY
        // the detail cover glides back into the exact bottom-right sourceRect.
        await tester.tap(find.byKey(const Key('DETAIL_BACK_BUTTON')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        final earlyPopContent = tester.widget<FadeTransition>(
          find.byKey(comicDetailPopContentKey),
        );
        expect(earlyPopContent.opacity.value, lessThan(0.25));
        _expectMotionRect(
          tester.getRect(find.byKey(comicDetailCoverShuttleKey)),
          destRect,
          'early pop cover holds before gliding',
        );
        _expectMotionRect(
          tester.getRect(detailScaffoldFinder),
          const Rect.fromLTWH(0, 0, 400, 800),
          'detail scaffold remains unscaled on early pop',
        );
        _expectMotionRect(
          tester.getRect(find.text('Loaded State')),
          settledBodyTextRect,
          'detail text stays stationary on early pop',
        );

        await tester.pump(const Duration(milliseconds: 80));
        final midPopContent = tester.widget<FadeTransition>(
          find.byKey(comicDetailPopContentKey),
        );
        expect(midPopContent.opacity.value, closeTo(0.0, 0.001));
        expect(find.byKey(comicDetailPopFallbackKey), findsNothing);
        _expectMotionRect(
          tester.getRect(detailScaffoldFinder),
          const Rect.fromLTWH(0, 0, 400, 800),
          'detail scaffold remains unscaled at midpoint pop',
        );
        _expectMotionRect(
          tester.getRect(find.text('Loaded State')),
          settledBodyTextRect,
          'detail text stays stationary at midpoint pop',
        );

        final midPopShuttle = find.byKey(comicDetailCoverShuttleKey);
        expect(midPopShuttle, findsOneWidget);
        final midPopRect = tester.getRect(midPopShuttle);
        expect(
          midPopRect.center.dx,
          inExclusiveRange(destRect.center.dx, sourceRect.center.dx),
        );
        expect(
          midPopRect.center.dy,
          inExclusiveRange(destRect.center.dy, sourceRect.center.dy),
        );

        final expectedGlide = computeComicDetailPopCoverProgress(
          1.0 - detailRoute.animation!.value,
        );
        expect(expectedGlide, inExclusiveRange(0.4, 0.8));
        _expectMotionRect(
          midPopRect,
          Rect.lerp(destRect, sourceRect, expectedGlide)!,
          'staged midpoint pop cover shuttle',
        );
        expect(provider.loadCount, 1);

        await tester.pumpAndSettle();
        expect(routeResult, 'detail_ok');
        expect(find.byKey(comicDetailCoverShuttleKey), findsNothing);
        expect(find.byKey(comicDetailPopContentKey), findsNothing);
        expect(find.byKey(comicDetailPopFallbackKey), findsNothing);
        expect(
          tester.getRect(find.byKey(const Key('SOURCE_TILE'))),
          sourceRect,
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'survives loading-to-loaded cover target switch mid-flight without duplicate hero crash',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(400, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        const sourceRect = Rect.fromLTWH(20, 460, 110, 148);
        const destRect = Rect.fromLTWH(16, 72, 190, 254);
        final provider = _SyntheticCoverImageProvider('cover_mid', sampleImage);
        final loaded = ValueNotifier<bool>(false);
        addTearDown(loaded.dispose);

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark(useMaterial3: false),
            home: Scaffold(
              body: Stack(
                children: <Widget>[
                  Positioned.fromRect(
                    rect: sourceRect,
                    child: ComicDetailCoverRegion(
                      builder: (context, coverHandle) {
                        return GestureDetector(
                          key: const Key('SOURCE_MID_TILE'),
                          onTap: () {
                            pushComicDetailRoute<void>(
                              context,
                              source: coverHandle,
                              builder: (_) => _TwoStateSyntheticDetail(
                                loaded: loaded,
                                destRect: destRect,
                                cover: Image(
                                  image: provider,
                                  fit: BoxFit.cover,
                                ),
                              ),
                            );
                          },
                          child: ComicDetailCoverSource(
                            handle: coverHandle,
                            child: Image(image: provider, fit: BoxFit.cover),
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pump();

        await tester.tap(find.byKey(const Key('SOURCE_MID_TILE')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        expect(find.byKey(comicDetailCoverShuttleKey), findsOneWidget);

        // Dark theme push surface matches ThemeData.dark scaffold surface.
        final darkSurfaceBox = tester.widget<ColoredBox>(
          find.descendant(
            of: find.byKey(comicDetailPushSurfaceKey),
            matching: find.byType(ColoredBox),
          ),
        );
        expect(
          darkSurfaceBox.color,
          ThemeData.dark(useMaterial3: false).scaffoldBackgroundColor,
        );

        // Switch from loading target to loaded target mid-flight.
        loaded.value = true;
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 70));
        expect(find.byKey(comicDetailCoverShuttleKey), findsOneWidget);

        await tester.pumpAndSettle();
        expect(find.byKey(const Key('DETAIL_LOADED_COVER')), findsOneWidget);
        expect(find.text('Loaded State'), findsOneWidget);

        // Pop still flies cleanly back to source.
        await tester.tap(find.byKey(const Key('DETAIL_BACK_BUTTON')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.byKey(comicDetailCoverShuttleKey), findsOneWidget);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'handles duplicate comic tiles across visible and offstage lists plus proxy card covers without duplicate-tag crash',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(400, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        const destRect = Rect.fromLTWH(16, 72, 180, 240);
        final provider = _SyntheticCoverImageProvider('dup_comic', sampleImage);
        final loaded = ValueNotifier<bool>(true);
        addTearDown(loaded.dispose);

        Widget buildDirectTile(Key key) {
          return ComicDetailCoverRegion(
            builder: (context, coverHandle) {
              return GestureDetector(
                key: key,
                onTap: () {
                  pushComicDetailRoute<void>(
                    context,
                    source: coverHandle,
                    builder: (_) => _TwoStateSyntheticDetail(
                      loaded: loaded,
                      destRect: destRect,
                      cover: Image(image: provider, fit: BoxFit.cover),
                    ),
                  );
                },
                child: SizedBox(
                  width: 90,
                  height: 120,
                  child: ComicDetailCoverSource(
                    handle: coverHandle,
                    child: Image(image: provider, fit: BoxFit.cover),
                  ),
                ),
              );
            },
          );
        }

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: IndexedStack(
                index: 0,
                children: <Widget>[
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      const SizedBox(height: 60),
                      Row(
                        children: <Widget>[
                          buildDirectTile(const Key('DUP_VISIBLE_1')),
                          const SizedBox(width: 24),
                          buildDirectTile(const Key('DUP_VISIBLE_2')),
                        ],
                      ),
                      const SizedBox(height: 40),
                      ComicDetailCoverProxySource(
                        builder: (context, coverHandle) {
                          return GestureDetector(
                            key: const Key('PROXY_ROW_TILE'),
                            onTap: () {
                              pushComicDetailRoute<void>(
                                context,
                                source: coverHandle,
                                builder: (_) => _TwoStateSyntheticDetail(
                                  loaded: loaded,
                                  destRect: destRect,
                                  cover: Image(
                                    image: provider,
                                    fit: BoxFit.cover,
                                  ),
                                ),
                              );
                            },
                            child: Container(
                              width: 360,
                              height: 112,
                              padding: const EdgeInsets.all(6),
                              child: Row(
                                children: <Widget>[
                                  SizedBox(
                                    key: const Key('PROXY_INNER_COVER'),
                                    width: 75,
                                    height: 100,
                                    child: Image(
                                      image: provider,
                                      fit: BoxFit.cover,
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  const Expanded(
                                    child: Text('Composite Info Row'),
                                  ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
                    ],
                  ),
                  // Offstage tab holding duplicate tiles of the same comic.
                  Column(
                    children: <Widget>[
                      buildDirectTile(const Key('DUP_OFFSTAGE_1')),
                      buildDirectTile(const Key('DUP_OFFSTAGE_2')),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pump();

        // Tap second visible duplicate tile while offstage duplicates exist.
        await tester.tap(find.byKey(const Key('DUP_VISIBLE_2')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 140));
        expect(find.byKey(comicDetailCoverShuttleKey), findsOneWidget);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('DETAIL_BACK_BUTTON')));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // Tap proxy composite row: Hero flies from inner cover width (75),
        // not the full 360px row width.
        final innerCoverRect = tester.getRect(
          find.byKey(const Key('PROXY_INNER_COVER')),
        );
        final proxySourceRoute = ModalRoute.of(
          tester.element(find.byKey(const Key('PROXY_ROW_TILE'))),
        )!;
        await tester.tap(find.byKey(const Key('PROXY_ROW_TILE')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 140));
        final proxyShuttleRect = tester.getRect(
          find.byKey(comicDetailCoverShuttleKey),
        );
        expect(
          proxyShuttleRect.width,
          inExclusiveRange(innerCoverRect.width, destRect.width),
        );
        // The existing row remains mounted, but its cover is masked while the
        // single shuttle flies. An empty proxy Hero alone leaves a ghost image.
        final proxyMask = find.byKey(
          comicDetailCoverProxyMaskKey,
          skipOffstage: false,
        );
        expect(tester.getRect(proxyMask), innerCoverRect);
        expect(proxySourceRoute.secondaryAnimation!.value, 0.0);
        _expectMotionRect(
          tester.getRect(
            find.byKey(const Key('PROXY_INNER_COVER'), skipOffstage: false),
          ),
          innerCoverRect,
          'proxy source during push',
        );
        expect(tester.widget<ColoredBox>(proxyMask).color.a, 1.0);
        expect(provider.loadCount, 1);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('DETAIL_BACK_BUTTON')));
        await tester.pumpAndSettle();
        expect(find.byKey(comicDetailCoverProxyMaskKey), findsNothing);
        expect(proxySourceRoute.secondaryAnimation!.value, 0.0);
        expect(
          tester.getRect(find.byKey(const Key('PROXY_INNER_COVER'))),
          innerCoverRect,
        );
        expect(provider.loadCount, 1);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'skips hero and shrink motion when disableAnimations or AppAppearanceTheme.reduceAnimations is enabled',
      (WidgetTester tester) async {
        const destRect = Rect.fromLTWH(16, 72, 180, 240);
        final loaded = ValueNotifier<bool>(true);
        addTearDown(loaded.dispose);

        Future<void> verifyReducedMotion({
          required bool systemDisableAnimations,
          required bool appReduceAnimations,
        }) async {
          await tester.pumpWidget(
            MediaQuery(
              data: MediaQueryData(disableAnimations: systemDisableAnimations),
              child: MaterialApp(
                key: UniqueKey(),
                theme: ThemeData.light(useMaterial3: false).copyWith(
                  extensions: <ThemeExtension<dynamic>>[
                    AppAppearanceTheme(reduceAnimations: appReduceAnimations),
                  ],
                ),
                home: Scaffold(
                  body: ComicDetailCoverRegion(
                    builder: (context, coverHandle) {
                      return GestureDetector(
                        key: const Key('REDUCED_SOURCE'),
                        onTap: () {
                          pushComicDetailRoute<void>(
                            context,
                            source: coverHandle,
                            builder: (_) => _TwoStateSyntheticDetail(
                              loaded: loaded,
                              destRect: destRect,
                              cover: const ColoredBox(color: Colors.teal),
                            ),
                          );
                        },
                        child: SizedBox(
                          width: 100,
                          height: 133,
                          child: ComicDetailCoverSource(
                            handle: coverHandle,
                            child: const ColoredBox(color: Colors.teal),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),
          );
          await tester.pump();

          await tester.tap(find.byKey(const Key('REDUCED_SOURCE')));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 30));
          expect(find.byKey(const Key('DETAIL_LOADED_COVER')), findsOneWidget);
          expect(find.byKey(comicDetailCoverShuttleKey), findsNothing);
          expect(find.byKey(comicDetailPushSurfaceKey), findsNothing);

          await tester.tap(find.byKey(const Key('DETAIL_BACK_BUTTON')));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 30));
          expect(find.byKey(comicDetailPopContentKey), findsNothing);
          expect(find.byKey(comicDetailPopFallbackKey), findsNothing);
          expect(find.byKey(comicDetailCoverShuttleKey), findsNothing);
          expect(find.byKey(const Key('REDUCED_SOURCE')), findsOneWidget);
          expect(tester.takeException(), isNull);
        }

        await verifyReducedMotion(
          systemDisableAnimations: true,
          appReduceAnimations: false,
        );
        await verifyReducedMotion(
          systemDisableAnimations: false,
          appReduceAnimations: true,
        );
      },
    );

    testWidgets(
      'falls back cleanly when source disappears before pop, cover is non-image, or target mounts without cover route',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(400, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        const destRect = Rect.fromLTWH(16, 72, 180, 240);
        final loaded = ValueNotifier<bool>(true);
        final showSource = ValueNotifier<bool>(true);
        addTearDown(loaded.dispose);
        addTearDown(showSource.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ValueListenableBuilder<bool>(
                valueListenable: showSource,
                builder: (BuildContext context, bool visible, Widget? _) {
                  if (!visible) {
                    return const Center(child: Text('Source Removed'));
                  }
                  return Align(
                    alignment: Alignment.bottomRight,
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: ComicDetailCoverRegion(
                        builder: (context, coverHandle) {
                          return GestureDetector(
                            key: const Key('NON_IMAGE_SOURCE'),
                            onTap: () {
                              pushComicDetailRoute<void>(
                                context,
                                source: coverHandle,
                                builder: (_) => _TwoStateSyntheticDetail(
                                  loaded: loaded,
                                  destRect: destRect,
                                  cover: const ColoredBox(color: Colors.amber),
                                ),
                              );
                            },
                            child: SizedBox(
                              width: 100,
                              height: 133,
                              child: ComicDetailCoverSource(
                                handle: coverHandle,
                                child: const ColoredBox(color: Colors.amber),
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        );
        await tester.pump();

        // Push non-image source cover cleanly.
        await tester.tap(find.byKey(const Key('NON_IMAGE_SOURCE')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.byKey(comicDetailCoverShuttleKey), findsOneWidget);
        await tester.pumpAndSettle();

        // Remove source tile before pop: pop must fall back without shrinking
        // to stale bounds or throwing.
        showSource.value = false;
        await tester.pump();

        await tester.tap(find.byKey(const Key('DETAIL_BACK_BUTTON')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.byKey(comicDetailPopFallbackKey), findsOneWidget);
        expect(find.byKey(comicDetailPopContentKey), findsNothing);
        expect(find.byKey(comicDetailCoverShuttleKey), findsNothing);
        await tester.pumpAndSettle();
        expect(find.text('Source Removed'), findsOneWidget);
        expect(tester.takeException(), isNull);

        // Direct mount of ComicDetailCoverTarget without ComicDetailCoverRoute.
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: ComicDetailCoverTarget(
                child: SizedBox(
                  key: Key('DIRECT_TARGET_CHILD'),
                  width: 120,
                  height: 160,
                ),
              ),
            ),
          ),
        );
        expect(find.byKey(const Key('DIRECT_TARGET_CHILD')), findsOneWidget);
        expect(find.byType(Hero), findsNothing);
      },
    );

    test('staged pop cover glide starts only after content fade ends', () {
      expect(computeComicDetailPopCoverProgress(0.26), 0.0);
      expect(
        computeComicDetailPopCoverProgress(kComicDetailPopCoverGlideStart),
        0.0,
      );
      expect(
        computeComicDetailPopCoverProgress(
          kComicDetailPopCoverGlideStart + 0.01,
        ),
        greaterThan(0.0),
      );
    });
  });
}
