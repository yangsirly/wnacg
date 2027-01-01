import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/configs/appearance.dart';
import 'package:wnacg/configs/pager_column_number.dart';
import 'package:wnacg/configs/pager_view_mode.dart';
import 'package:wnacg/lab/shelf/shelf_repository.dart';
import 'package:wnacg/lab/shelf/shelf_screen.dart';
import 'package:wnacg/screens/components/content_loading.dart';
import 'package:wnacg/screens/components/skeleton_loader.dart';

import 'support/shelf_fakes.dart';

class _PendingShelfRepository extends FakeShelfRepository {
  final Completer<ShelfSnapshot> completer;

  _PendingShelfRepository(this.completer);

  @override
  Future<ShelfSnapshot> load({
    int historyLimit = defaultShelfHistoryLimit,
    bool forceReloadMarkers = false,
  }) => completer.future;
}

void main() {
  late Directory temp;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('skeleton-loader-');
    await initStorage(root: temp.path);
    await initPagerViewMode();
    await initPagerColumnCount();
    await saveSimpleMode(false);
    await saveReduceAnimations(false);
  });

  tearDown(() async {
    await saveSimpleMode(false);
    await saveReduceAnimations(false);
    await closeStorage();
    await temp.delete(recursive: true);
  });

  group('Skeleton loaders & motion-aware shimmer', () {
    testWidgets(
      'ComicFeedSkeleton renders grid in titleAndCover/cover modes and list in info mode',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.runAsync(() async {
          await writeProperty(
            'pager_view_mode',
            PagerViewMode.titleAndCover.toString(),
          );
          await initPagerViewMode();
        });

        await tester.pumpWidget(
          const MaterialApp(home: Scaffold(body: ComicFeedSkeleton())),
        );
        await tester.pump();
        expect(find.byKey(comicFeedSkeletonKey), findsOneWidget);
        expect(find.byType(GridView), findsOneWidget);
        expect(find.byType(SkeletonTextBar), findsWidgets);

        await tester.runAsync(() async {
          await writeProperty('pager_view_mode', PagerViewMode.info.toString());
          await initPagerViewMode();
        });

        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(body: ComicFeedSkeleton(key: ValueKey('info_mode'))),
          ),
        );
        await tester.pump();
        expect(find.byType(ListView), findsOneWidget);
        expect(find.byType(SkeletonBox), findsWidgets);
      },
    );

    testWidgets(
      'reduced motion disables shimmer animation via MediaQuery or AppAppearanceTheme',
      (tester) async {
        bool? animatingWhenNormal;
        bool? animatingWhenMediaQueryReduced;
        bool? animatingWhenThemeReduced;

        Widget probe(void Function(bool) capture) {
          return SkeletonShimmerScope(
            child: Builder(
              builder: (context) {
                capture(SkeletonShimmerScope.isAnimatingOf(context));
                return const SkeletonBox(width: 120, height: 80);
              },
            ),
          );
        }

        // 1. Motion enabled -> shimmer animation active.
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(body: probe((v) => animatingWhenNormal = v)),
          ),
        );
        await tester.pump();
        expect(animatingWhenNormal, isTrue);

        // 2. System MediaQuery.disableAnimations -> shimmer animation disabled.
        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(
              size: Size(390, 844),
              disableAnimations: true,
            ),
            child: MaterialApp(
              home: Scaffold(
                body: probe((v) => animatingWhenMediaQueryReduced = v),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(animatingWhenMediaQueryReduced, isFalse);

        // 3. In-app AppAppearanceTheme.reduceAnimations -> shimmer animation disabled.
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.light(useMaterial3: true).copyWith(
              extensions: const <ThemeExtension<dynamic>>[
                AppAppearanceTheme(reduceAnimations: true),
              ],
            ),
            home: Scaffold(body: probe((v) => animatingWhenThemeReduced = v)),
          ),
        );
        await tester.pumpAndSettle();
        expect(animatingWhenThemeReduced, isFalse);
      },
    );

    testWidgets(
      'SkeletonContentSwitcher uses Duration.zero when reduced motion is active',
      (tester) async {
        await tester.pumpWidget(
          const MediaQuery(
            data: MediaQueryData(size: Size(390, 844), disableAnimations: true),
            child: MaterialApp(
              home: Scaffold(
                body: SkeletonContentSwitcher(
                  child: Text('loaded', key: ValueKey('loaded')),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        final switcher = tester.widget<AnimatedSwitcher>(
          find.byType(AnimatedSwitcher),
        );
        expect(switcher.duration, Duration.zero);
        expect(switcher.reverseDuration, Duration.zero);
      },
    );

    testWidgets(
      'HomeScreenSkeleton and ShelfListSkeleton render cleanly on light and dark themes',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(
              size: Size(390, 844),
              disableAnimations: true,
            ),
            child: MaterialApp(
              theme: ThemeData.dark(useMaterial3: true),
              home: const Scaffold(body: HomeScreenSkeleton()),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(homeScreenSkeletonKey), findsOneWidget);
        expect(find.byType(SkeletonBox), findsWidgets);
        expect(tester.takeException(), isNull);

        final pendingCompleter = Completer<ShelfSnapshot>();
        final repo = _PendingShelfRepository(pendingCompleter);
        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(
              size: Size(390, 844),
              disableAnimations: true,
            ),
            child: MaterialApp(home: ShelfScreen(repositoryForTest: repo)),
          ),
        );
        await tester.pump();
        expect(find.byType(ShelfListSkeleton), findsOneWidget);
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'ContentLoading clamps CircularProgressIndicator size within 24-36 dp on phone and tablet viewports',
      (tester) async {
        for (final size in const <Size>[
          Size(390, 844),
          Size(1024, 1366),
          Size(96, 96),
        ]) {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1.0;
          await tester.pumpWidget(
            const MaterialApp(home: Scaffold(body: ContentLoading())),
          );
          await tester.pump();

          final indicatorBox = tester.getSize(
            find.byType(CircularProgressIndicator),
          );
          expect(
            indicatorBox.width,
            inInclusiveRange(24.0, 36.0),
            reason: 'width for viewport $size was ${indicatorBox.width}',
          );
          expect(
            indicatorBox.height,
            inInclusiveRange(24.0, 36.0),
            reason: 'height for viewport $size was ${indicatorBox.height}',
          );
        }
        addTearDown(tester.view.reset);
      },
    );
  });
}
