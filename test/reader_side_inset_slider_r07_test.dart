import 'dart:convert' show ascii, jsonEncode, utf8;
import 'dart:io' hide BytesBuilder;
import 'dart:typed_data' show BytesBuilder, Uint8List;

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:wnacg/backend/cache.dart' as cache;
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
import 'package:wnacg/configs/themes.dart';
import 'package:wnacg/configs/two_page_direction.dart';
import 'package:wnacg/configs/volume_controller.dart';
import 'package:wnacg/configs/webtoon_scroll_mode.dart';
import 'package:wnacg/screens/comic_reader_screen.dart';
import 'package:wnacg/screens/components/images.dart'
    show clearResolvedImageMemoryCache;

const String _kPortraitKey = 'readerSideInsetPortrait';
const String _kLandscapeKey = 'readerSideInsetLandscape';

final class _RejectAllHttpOverrides extends HttpOverrides {
  int attempts = 0;

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    attempts++;
    throw StateError('Offline R07 test forbids raw HTTP.');
  }
}

Future<void> _initReaderConfigs() async {
  // The side inset sliders are only listed in the settings sheet for
  // webtoon-like reader types (see `_SettingPanelState.build`).
  await methods.saveProperty(k: 'readerType', v: ReaderType.webtoon.toString());
  await methods.saveProperty(
    k: 'reader_controller_type',
    v: ReaderControllerType.controller.toString(),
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
  await initTwoPageDirection();
  await initReaderTwoPageDirection();
  await initVolumeController();
  await initNoReaderAnime();
  await setNoReaderAnime(true);
  await initContentConvert();
}

Future<void> _installPropertyWriteLog() async {
  await db.execute('''
    CREATE TABLE IF NOT EXISTS test_prop_writes (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      k TEXT NOT NULL,
      v TEXT NOT NULL
    )
  ''');
  await db.execute('DELETE FROM test_prop_writes');
  await db.execute('''
    CREATE TRIGGER IF NOT EXISTS trg_test_prop_insert
    AFTER INSERT ON properties
    BEGIN
      INSERT INTO test_prop_writes (k, v) VALUES (NEW.k, NEW.v);
    END
  ''');
  await db.execute('''
    CREATE TRIGGER IF NOT EXISTS trg_test_prop_update
    AFTER UPDATE ON properties
    BEGIN
      INSERT INTO test_prop_writes (k, v) VALUES (NEW.k, NEW.v);
    END
  ''');
}

Future<List<String>> _readRecordedWrites(String key) async {
  final rows = await db.query(
    'test_prop_writes',
    columns: const <String>['v'],
    where: 'k = ?',
    whereArgs: <Object?>[key],
    orderBy: 'id ASC',
  );
  return rows.map((row) => row['v'] as String).toList(growable: false);
}

Future<List<String>> _waitForWriteCount(
  WidgetTester tester,
  String key,
  int expectedCount,
) async {
  final deadline = DateTime.now().add(const Duration(seconds: 3));
  var current = const <String>[];
  while (DateTime.now().isBefore(deadline)) {
    await tester.pump();
    current =
        await tester.runAsync(() => _readRecordedWrites(key)) ??
        const <String>[];
    if (current.length >= expectedCount) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 40)),
      );
      await tester.pump();
      return await tester.runAsync(() => _readRecordedWrites(key)) ??
          const <String>[];
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 15)),
    );
  }
  await tester.pump();
  return await tester.runAsync(() => _readRecordedWrites(key)) ?? current;
}

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() condition, {
  int maxPumps = 80,
}) async {
  for (var i = 0; i < maxPumps; i++) {
    await tester.pump();
    if (condition()) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 30));
    if (condition()) return;
  }
  expect(condition(), isTrue, reason: 'Timed out waiting for widget state.');
}

Future<void> _seedDiskCacheImage({
  required String url,
  required Uint8List pngBytes,
  required int width,
  required int height,
}) async {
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
}

Uint8List _createTinyPng() {
  final output = BytesBuilder(copy: false);
  output.add(const <int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
  _writeChunk(output, 'IHDR', const <int>[
    0,
    0,
    0,
    1,
    0,
    0,
    0,
    1,
    8,
    2,
    0,
    0,
    0,
  ]);
  _writeChunk(output, 'IDAT', zlib.encode(const <int>[0, 40, 120, 200]));
  _writeChunk(output, 'IEND', const <int>[]);
  return output.takeBytes();
}

void _writeChunk(BytesBuilder output, String type, List<int> data) {
  final typeBytes = ascii.encode(type);
  _writeU32(output, data.length);
  output.add(typeBytes);
  output.add(data);
  var crc = 0xFFFFFFFF;
  for (final byte in <int>[...typeBytes, ...data]) {
    crc ^= byte & 0xFF;
    for (var i = 0; i < 8; i++) {
      crc = (crc & 1) != 0 ? (crc >>> 1) ^ 0xEDB88320 : crc >>> 1;
    }
  }
  _writeU32(output, (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF);
}

void _writeU32(BytesBuilder output, int value) {
  output.add(<int>[
    (value >>> 24) & 0xFF,
    (value >>> 16) & 0xFF,
    (value >>> 8) & 0xFF,
    value & 0xFF,
  ]);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final tempDirs = <Directory>[];
  late _RejectAllHttpOverrides httpGuard;
  HttpOverrides? previousHttp;

  const comic = ComicSimple(
    id: 94701,
    cover: '',
    title: 'R07 Side Inset Slider',
    favouriteId: 0,
  );
  const page = ComicPage(
    caption: '1.png',
    url: 'https://img4.wnimg2.cfd/data/r07/p0.png',
  );

  setUp(() {
    previousHttp = HttpOverrides.current;
    httpGuard = _RejectAllHttpOverrides();
    HttpOverrides.global = httpGuard;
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
    cache.resetImageCacheForTest();
    resetContentConvertForTest();
    site.setSiteHttpClient(null);
    site.closeSiteHttpClient();
    await closeStorage();
    HttpOverrides.global = previousHttp;
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    clearResolvedImageMemoryCache();
    expect(httpGuard.attempts, 0);
    for (final dir in tempDirs) {
      try {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      } catch (_) {}
    }
    tempDirs.clear();
  });

  Future<void> prepareAndOpenReader(WidgetTester tester, String prefix) async {
    final dir = await tester.runAsync(
      () => Directory.systemTemp.createTemp(prefix),
    );
    if (dir == null) fail('Failed to create temp directory.');
    tempDirs.add(dir);
    await tester.runAsync(() async {
      await initStorage(root: dir.path);
      await _initReaderConfigs();
      await _seedDiskCacheImage(
        url: page.url,
        pngBytes: _createTinyPng(),
        width: 1,
        height: 1,
      );
      await _installPropertyWriteLog();
    });

    await tester.pumpWidget(
      MaterialApp(
        home: ComicReaderScreen(
          comic: comic,
          initRank: 0,
          loadResult: () async =>
              const ComicPagesResult(pages: <ComicPage>[page]),
        ),
      ),
    );
    await _pumpUntil(tester, () => find.byTooltip('更多').evaluate().isNotEmpty);
  }

  Future<Finder> scrollToSliderInOpenSettings(
    WidgetTester tester,
    String title, {
    double delta = 120,
  }) async {
    final sheetScrollable = find.descendant(
      of: find.byType(ListView),
      matching: find.byType(Scrollable),
    );
    await tester.scrollUntilVisible(
      find.text(title),
      delta,
      scrollable: sheetScrollable,
    );
    final slider = find.descendant(
      of: find.ancestor(of: find.text(title), matching: find.byType(ListTile)),
      matching: find.byType(Slider),
    );
    await tester.ensureVisible(slider);
    await tester.pump();
    return slider;
  }

  Future<Finder> openSettingsAndFindSlider(
    WidgetTester tester,
    String title,
  ) async {
    await tester.tap(find.byTooltip('更多'));
    await _pumpUntil(tester, () => find.byType(ListView).evaluate().isNotEmpty);
    // Let the sheet slide fully into the viewport before scrolling inside it.
    await tester.pump(const Duration(seconds: 1));
    return scrollToSliderInOpenSettings(tester, title);
  }

  Future<void> unmountReader(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 60)),
    );
    await tester.pump();
  }

  testWidgets('R07: live drag updates smoothly with zero mid-drag DB writes, '
      'persists once on release, and skips no-op drags', (tester) async {
    await prepareAndOpenReader(tester, 'wnacg_r07_drag_');
    final portraitSlider = await openSettingsAndFindSlider(tester, '竖屏留白');
    final rect = tester.getRect(portraitSlider);

    // 1. No-op drag: drag away and back to initial 0 -> live preview, 0 DB writes.
    final noopGesture = await tester.startGesture(
      Offset(rect.left + 24, rect.center.dy),
    );
    await tester.pump();
    await noopGesture.moveTo(Offset(rect.center.dx, rect.center.dy));
    await tester.pump();
    expect(readerSideInsetPortrait, greaterThan(0));
    await noopGesture.moveTo(Offset(rect.left + 4, rect.center.dy));
    await tester.pump();
    await noopGesture.up();
    await tester.pump();
    expect(readerSideInsetPortrait, 0);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    expect(
      await tester.runAsync(() => _readRecordedWrites(_kPortraitKey)),
      isEmpty,
    );

    // 2. Multi-step drag: live updates on every step, 0 DB writes until release.
    final initialStamp = readerSideInsetListenable.value;
    final seenValues = <double>{};
    final drag = await tester.startGesture(
      Offset(rect.left + 24, rect.center.dy),
    );
    await tester.pump();
    final usableWidth = rect.width - 48;
    for (var step = 1; step <= 6; step++) {
      final x = rect.left + 24 + usableWidth * (step / 8);
      await drag.moveTo(Offset(x, rect.center.dy));
      await tester.pump();
      seenValues.add(readerSideInsetPortrait);
    }

    expect(seenValues.length, greaterThanOrEqualTo(3));
    expect(readerSideInsetListenable.value, greaterThan(initialStamp));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    expect(
      await tester.runAsync(() => _readRecordedWrites(_kPortraitKey)),
      isEmpty,
    );

    // Release commits exactly once.
    await drag.up();
    await tester.pump();
    final expectedFinal = readerSideInsetPortrait;
    expect(expectedFinal, greaterThan(0));
    final writesAfterUp = await _waitForWriteCount(tester, _kPortraitKey, 1);
    expect(writesAfterUp, equals(<String>[expectedFinal.toStringAsFixed(0)]));

    // Closing the settings panel does not write a duplicate entry.
    Navigator.of(tester.element(portraitSlider)).pop();
    await _pumpUntil(tester, () => find.byType(ListView).evaluate().isEmpty);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    expect(
      await tester.runAsync(() => _readRecordedWrites(_kPortraitKey)),
      equals(<String>[expectedFinal.toStringAsFixed(0)]),
    );

    // Reload from storage confirms persisted value.
    await tester.runAsync(initReaderSideInset);
    expect(readerSideInsetPortrait, expectedFinal);
    expect(tester.takeException(), isNull);
    await unmountReader(tester);
  });

  testWidgets('R07: accessibility increase, drag cancel, and mid-drag panel close '
      'each persist reliably once', (tester) async {
    final semantics = tester.ensureSemantics();
    try {
      await prepareAndOpenReader(tester, 'wnacg_r07_edges_');

      // 1. Accessibility increase on landscape slider persists once.
      final landscapeSlider = await openSettingsAndFindSlider(tester, '横屏留白');
      final node = tester.getSemantics(landscapeSlider);
      expect(
        node.getSemanticsData().hasAction(SemanticsAction.increase),
        isTrue,
      );
      node.owner!.performAction(node.id, SemanticsAction.increase);
      await tester.pump();
      final afterA11y = readerSideInsetLandscape;
      expect(afterA11y, greaterThan(0));
      final a11yWrites = await _waitForWriteCount(tester, _kLandscapeKey, 1);
      expect(a11yWrites, equals(<String>[afterA11y.toStringAsFixed(0)]));

      // 2. Pointer cancel mid-drag persists the cancelled value once.
      // Scroll back up so the portrait slider row is onstage in the lazy sheet.
      final portraitSlider = await scrollToSliderInOpenSettings(
        tester,
        '竖屏留白',
        delta: -120,
      );
      final pRect = tester.getRect(portraitSlider);
      final cancelDrag = await tester.startGesture(
        Offset(pRect.left + 24, pRect.center.dy),
      );
      await tester.pump();
      await cancelDrag.moveTo(Offset(pRect.center.dx, pRect.center.dy));
      await tester.pump();
      final cancelledVal = readerSideInsetPortrait;
      expect(cancelledVal, greaterThan(0));
      expect(
        await tester.runAsync(() => _readRecordedWrites(_kPortraitKey)),
        isEmpty,
      );
      await cancelDrag.cancel();
      await tester.pump();
      final cancelWrites = await _waitForWriteCount(tester, _kPortraitKey, 1);
      expect(cancelWrites, equals(<String>[cancelledVal.toStringAsFixed(0)]));

      // 3. Closing settings sheet mid-drag (before up/cancel) flushes once on dispose.
      await scrollToSliderInOpenSettings(tester, '横屏留白', delta: 120);
      final lRect = tester.getRect(landscapeSlider);
      final closeDrag = await tester.startGesture(
        Offset(lRect.center.dx, lRect.center.dy),
      );
      await tester.pump();
      await closeDrag.moveTo(Offset(lRect.right - 4, lRect.center.dy));
      await tester.pump();
      final midDragVal = readerSideInsetLandscape;
      expect(midDragVal, greaterThan(afterA11y));
      expect(
        await tester.runAsync(() => _readRecordedWrites(_kLandscapeKey)),
        equals(<String>[afterA11y.toStringAsFixed(0)]),
      );

      Navigator.of(tester.element(landscapeSlider)).pop();
      await _pumpUntil(tester, () => find.byType(ListView).evaluate().isEmpty);
      await closeDrag.cancel();
      await tester.pump();

      final closeWrites = await _waitForWriteCount(tester, _kLandscapeKey, 2);
      expect(
        closeWrites,
        equals(<String>[
          afterA11y.toStringAsFixed(0),
          midDragVal.toStringAsFixed(0),
        ]),
      );

      // Reload from storage confirms both final values persisted cleanly.
      await tester.runAsync(initReaderSideInset);
      expect(readerSideInsetPortrait, cancelledVal);
      expect(readerSideInsetLandscape, midDragVal);
      expect(tester.takeException(), isNull);
      await unmountReader(tester);
    } finally {
      semantics.dispose();
    }
  });

  testWidgets(
    'settings panel uses high-contrast dark theme under light monochrome app theme',
    (tester) async {
      await prepareAndOpenReader(tester, 'wnacg_r07_mono_contrast_');
      await tester.runAsync(() async {
        await writeProperty('theme.light', '');
        await initTheme();
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: lightTheme,
          home: ComicReaderScreen(
            comic: comic,
            initRank: 0,
            loadResult: () async =>
                const ComicPagesResult(pages: <ComicPage>[page]),
          ),
        ),
      );
      await _pumpUntil(
        tester,
        () => find.byTooltip('更多').evaluate().isNotEmpty,
      );
      await tester.tap(find.byTooltip('更多'));
      await _pumpUntil(
        tester,
        () => find.byType(ListView).evaluate().isNotEmpty,
      );
      await tester.pump(const Duration(seconds: 1));

      final sheetScrollable = find.descendant(
        of: find.byType(ListView),
        matching: find.byType(Scrollable),
      );
      final trimTitle = find.text('自动裁切漫画页亮色或暗色边缘');
      await tester.scrollUntilVisible(
        trimTitle,
        120,
        scrollable: sheetScrollable,
      );
      expect(trimTitle, findsOneWidget);
      final trimTheme = Theme.of(tester.element(trimTitle));
      expect(trimTheme.brightness, Brightness.dark);
      expect(trimTheme.colorScheme.onSurface, Colors.white);
      expect(trimTheme.listTileTheme.textColor, Colors.white);

      final scrollSlider = await scrollToSliderInOpenSettings(
        tester,
        '按距离翻页长度',
        delta: 120,
      );
      final sliderTheme = Theme.of(tester.element(scrollSlider)).sliderTheme;
      expect(sliderTheme.activeTrackColor, Colors.white);
      expect(sliderTheme.thumbColor, Colors.white);
      expect(sliderTheme.inactiveTrackColor, Colors.white30);

      expect(tester.takeException(), isNull);
      await unmountReader(tester);
    },
  );
}
