import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/entities.dart';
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
import 'package:wnacg/screens/components/content_error.dart';
import 'package:wnacg/screens/components/images.dart';

final class _RejectHttp extends HttpOverrides {
  int attempts = 0;

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    attempts++;
    throw StateError('Offline regression fixture forbids HTTP.');
  }
}

Future<void> _initReaderConfigs() async {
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
  await initNoReaderAnime();
  await setNoReaderAnime(true);
  await initContentConvert();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final tempDirs = <Directory>[];
  late _RejectHttp guard;
  HttpOverrides? previousHttp;

  setUp(() {
    previousHttp = HttpOverrides.current;
    guard = _RejectHttp();
    HttpOverrides.global = guard;
    cache.resetImageCacheForTest();
  });

  tearDown(() async {
    cache.resetImageCacheForTest();
    resetContentConvertForTest();
    await closeStorage();
    HttpOverrides.global = previousHttp;
    expect(guard.attempts, 0);
    for (final dir in tempDirs) {
      try {
        if (dir.existsSync()) {
          dir.deleteSync(recursive: true);
        }
      } catch (_) {}
    }
    tempDirs.clear();
  });

  for (final replacementFails in <bool>[false, true]) {
    testWidgets(
      'M02: reader retry hides stale error while pending, then shows '
      '${replacementFails ? 'new error' : 'reader'}',
      (tester) async {
        final dir = await tester.runAsync(
          () => Directory.systemTemp.createTemp('wnacg_m02_retry_'),
        );
        if (dir == null) {
          fail('Failed to create temp directory.');
        }
        tempDirs.add(dir);
        await tester.runAsync(() async {
          await initStorage(root: dir.path);
          await _initReaderConfigs();
        });

        final first = Completer<ComicPagesResult>();
        final second = Completer<ComicPagesResult>();
        var loadCalls = 0;

        const comic = ComicSimple(
          id: 92001,
          cover: '',
          title: 'Reader Retry M02',
          favouriteId: 0,
        );

        await tester.pumpWidget(
          MaterialApp(
            home: ComicReaderScreen(
              comic: comic,
              initRank: 2,
              loadResult: () {
                loadCalls++;
                return loadCalls == 1 ? first.future : second.future;
              },
            ),
          ),
        );
        await tester.pump();
        expect(find.byType(ReaderPageLoading), findsOneWidget);
        expect(find.text('第 3 页'), findsOneWidget);
        expect(find.byType(ContentError), findsNothing);

        first.completeError(StateError('permission denied'));
        await tester.pumpAndSettle();
        expect(find.byType(ContentError), findsOneWidget);
        expect(find.text('没有权限或路径不可用'), findsOneWidget);
        expect(find.text('(点击刷新)'), findsOneWidget);

        await tester.tap(find.text('(点击刷新)'));
        await tester.pump();

        expect(loadCalls, 2);
        expect(second.isCompleted, isFalse);
        expect(find.byType(ContentError), findsNothing);
        expect(find.text('没有权限或路径不可用'), findsNothing);
        expect(find.text('(点击刷新)'), findsNothing);
        expect(find.byType(ReaderPageLoading), findsOneWidget);
        expect(find.text('第 3 页'), findsOneWidget);

        if (replacementFails) {
          second.completeError(StateError('time is not synchronize'));
          await tester.pumpAndSettle();
          expect(find.byType(ContentError), findsOneWidget);
          expect(find.text('请检查设备时间'), findsOneWidget);
          expect(find.text('没有权限或路径不可用'), findsNothing);
        } else {
          second.complete(
            const ComicPagesResult(
              pages: <ComicPage>[
                ComicPage(
                  caption: '1.png',
                  url: '${offlineDownloadUrlPrefix}m02_page1.png',
                ),
              ],
            ),
          );
          await tester.pumpAndSettle();
          expect(find.byType(ContentError), findsNothing);
          expect(find.byType(ReaderPageLoading), findsNothing);
          expect(find.text('Reader Retry M02'), findsOneWidget);
          expect(find.byTooltip('更多'), findsOneWidget);
        }

        expect(loadCalls, 2);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      },
    );
  }
}
