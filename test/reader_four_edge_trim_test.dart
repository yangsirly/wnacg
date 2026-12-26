import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/configs/reader_trim.dart';
import 'package:wnacg/screens/components/images.dart';
import 'package:wnacg/screens/components/reader_trim_detector.dart';

Uint8List _makeGrayscaleImage({
  required int width,
  required int height,
  required int bg,
  required int leftMargin,
  required int rightMargin,
  required int topMargin,
  required int bottomMargin,
  int content = 80,
}) {
  final luma = Uint8List(width * height);
  luma.fillRange(0, luma.length, bg);
  for (var y = topMargin; y < height - bottomMargin; y++) {
    for (var x = leftMargin; x < width - rightMargin; x++) {
      luma[y * width + x] = content;
    }
  }
  return luma;
}

Uint8List _lumaToRgba(Uint8List luma) {
  final rgba = Uint8List(luma.length * 4);
  for (var i = 0; i < luma.length; i++) {
    final v = luma[i];
    final off = i * 4;
    rgba[off] = v;
    rgba[off + 1] = v;
    rgba[off + 2] = v;
    rgba[off + 3] = 255;
  }
  return rgba;
}

Future<void> _writeRgbaPng(
  File file,
  Uint8List rgba,
  int width,
  int height,
) async {
  final completer = Completer<ui.Image>();
  ui.decodeImageFromPixels(
    rgba,
    width,
    height,
    ui.PixelFormat.rgba8888,
    completer.complete,
  );
  final image = await completer.future;
  try {
    final pngBytes = await image.toByteData(format: ui.ImageByteFormat.png);
    if (pngBytes == null) {
      throw StateError('Failed to encode test PNG');
    }
    await file.writeAsBytes(
      pngBytes.buffer.asUint8List(
        pngBytes.offsetInBytes,
        pngBytes.lengthInBytes,
      ),
      flush: true,
    );
  } finally {
    image.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Four-edge independent border crop detector', () {
    test(
      'detects symmetric and asymmetric white borders across all 4 edges',
      () {
        // Detector expects thumbnail dimensions <= 64x128.
        final gray = _makeGrayscaleImage(
          width: 50,
          height: 100,
          bg: 252,
          leftMargin: 5, // 10%
          rightMargin: 3, // 6%
          topMargin: 10, // 10%
          bottomMargin: 5, // 5%
        );

        final edges = detectReaderTrimMargins(
          grayscale: gray,
          width: 50,
          height: 100,
        );
        expect(edges, isNotNull);
        expect(edges!.left, closeTo(5 / 50, 0.02));
        expect(edges.right, closeTo(3 / 50, 0.02));
        expect(edges.top, closeTo(10 / 100, 0.02));
        expect(edges.bottom, closeTo(5 / 100, 0.02));
        expect(edges.hasTrim, isTrue);
      },
    );

    test('detects black borders across independent edges', () {
      final gray = _makeGrayscaleImage(
        width: 50,
        height: 100,
        bg: 4,
        leftMargin: 4, // 8%
        rightMargin: 4, // 8%
        topMargin: 12, // 12%
        bottomMargin: 0,
        content: 180,
      );

      final edges = detectReaderTrimMargins(
        grayscale: gray,
        width: 50,
        height: 100,
      );
      expect(edges, isNotNull);
      expect(edges!.left, closeTo(4 / 50, 0.02));
      expect(edges.right, closeTo(4 / 50, 0.02));
      expect(edges.top, closeTo(12 / 100, 0.02));
      expect(edges.bottom, 0.0);
    });

    test('returns null for full-bleed artwork and solid blank pages', () {
      final fullBleed = _makeGrayscaleImage(
        width: 50,
        height: 100,
        bg: 250,
        leftMargin: 0,
        rightMargin: 0,
        topMargin: 0,
        bottomMargin: 0,
        content: 120,
      );
      expect(
        detectReaderTrimMargins(grayscale: fullBleed, width: 50, height: 100),
        isNull,
      );

      final solidWhite = Uint8List(50 * 100)..fillRange(0, 50 * 100, 255);
      expect(
        detectReaderTrimMargins(grayscale: solidWhite, width: 50, height: 100),
        isNull,
      );
    });

    test('detectReaderTrimFromRgba matches detectReaderTrimMargins', () {
      final gray = _makeGrayscaleImage(
        width: 50,
        height: 100,
        bg: 250,
        leftMargin: 5,
        rightMargin: 3,
        topMargin: 10,
        bottomMargin: 5,
      );
      final rgba = _lumaToRgba(gray);
      final fromRgba = detectReaderTrimFromRgba(<String, Object>{
        'rgba': rgba,
        'width': 50,
        'height': 100,
      });
      final direct = detectReaderTrimMargins(
        grayscale: gray,
        width: 50,
        height: 100,
      );
      expect(fromRgba, direct);
    });

    test('readerTrimmedSize accounts for all four edges', () {
      const edges = ReaderTrimEdges(
        left: 0.1,
        right: 0.1,
        top: 0.1,
        bottom: 0.1,
      );
      final size = readerTrimmedSize(const Size(1000, 2000), edges);
      expect(size.width, closeTo(800, 1e-6));
      expect(size.height, closeTo(1600, 1e-6));

      final heightOnly = readerTrimmedSize(
        const Size(1000, 2000),
        const ReaderTrimEdges(left: 0.0, right: 0.0, top: 0.2, bottom: 0.0),
      );
      expect(heightOnly.width, closeTo(1000, 1e-6));
      expect(heightOnly.height, closeTo(1600, 1e-6));
    });
  });

  group('Paged and webtoon border crop config persistence', () {
    Directory? tempDir;

    setUp(() async {
      resetReaderTrimConfigForTest();
      tempDir = await Directory.systemTemp.createTemp('wnacg_trim_cfg_test_');
      await initStorage(root: tempDir!.path);
    });

    tearDown(() async {
      resetReaderTrimConfigForTest();
      await closeStorage();
      if (tempDir != null && tempDir!.existsSync()) {
        await tempDir!.delete(recursive: true);
      }
    });

    test('persists webtoon and paged trim flags independently', () async {
      await loadAllReaderTrimSettings();
      expect(readerTrimEnabled.value, isFalse);
      expect(readerPagedTrimEnabled.value, isFalse);

      await setReaderPagedTrimEnabled(true);
      expect(readerTrimEnabled.value, isFalse);
      expect(readerPagedTrimEnabled.value, isTrue);

      await setReaderTrimEnabled(true);
      await setReaderPagedTrimEnabled(false);

      await reloadAllReaderTrimSettings();
      expect(readerTrimEnabled.value, isTrue);
      expect(readerPagedTrimEnabled.value, isFalse);
    });

    test('rolls back notifier and cached load future on save error', () async {
      await loadAllReaderTrimSettings();
      await setReaderTrimEnabled(true);
      expect(readerTrimEnabled.value, isTrue);
      expect(readerPagedTrimEnabled.value, isFalse);

      await closeStorage();

      await expectLater(setReaderTrimEnabled(false), throwsStateError);
      expect(readerTrimEnabled.value, isTrue);
      expect(await loadReaderTrimEnabled(), isTrue);

      await expectLater(setReaderPagedTrimEnabled(true), throwsStateError);
      expect(readerPagedTrimEnabled.value, isFalse);
      expect(await loadReaderPagedTrimEnabled(), isFalse);
    });
  });

  group('ReaderTrimSetting and ReaderPagedTrimSetting widgets', () {
    testWidgets('toggles readerTrimEnabled', (tester) async {
      resetReaderTrimConfigForTest();
      final dir = await tester.runAsync(
        () => Directory.systemTemp.createTemp('wnacg_trim_webtoon_widget_'),
      );
      await tester.runAsync(() async {
        await initStorage(root: dir!.path);
        await loadAllReaderTrimSettings();
      });
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: ReaderTrimSetting())),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
      expect(
        find.byKey(const ValueKey<String>('reader_setting_trim_webtoon')),
        findsOneWidget,
      );
      expect(find.text('长图模式自动裁切四边白边/黑边'), findsOneWidget);
      await tester.tap(find.byType(SwitchListTile));
      await tester.pump();
      expect(readerTrimEnabled.value, isTrue);
      await tester.runAsync(() async {
        resetReaderTrimConfigForTest();
        await closeStorage();
        if (dir != null && dir.existsSync()) {
          await dir.delete(recursive: true);
        }
      });
    });

    testWidgets('toggles readerPagedTrimEnabled', (tester) async {
      resetReaderTrimConfigForTest();
      final dir = await tester.runAsync(
        () => Directory.systemTemp.createTemp('wnacg_trim_widget_test_'),
      );
      await tester.runAsync(() async {
        await initStorage(root: dir!.path);
        await loadAllReaderTrimSettings();
      });
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: ReaderPagedTrimSetting())),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
      expect(find.text('翻页模式自动裁切四边白边/黑边'), findsOneWidget);
      await tester.tap(find.byType(SwitchListTile));
      await tester.pump();
      expect(readerPagedTrimEnabled.value, isTrue);
      await tester.runAsync(() async {
        resetReaderTrimConfigForTest();
        await closeStorage();
        if (dir != null && dir.existsSync()) {
          await dir.delete(recursive: true);
        }
      });
    });
  });

  group('Root-isolate thumbnail margin detection and cache invalidation', () {
    Directory? tempDir;

    setUp(() async {
      clearResolvedImageMemoryCache();
      debugReaderTrimRgbaScanner = null;
      tempDir = await Directory.systemTemp.createTemp('wnacg_trim_root_test_');
    });

    tearDown(() async {
      debugReaderTrimRgbaScanner = null;
      clearResolvedImageMemoryCache();
      if (tempDir != null && tempDir!.existsSync()) {
        await tempDir!.delete(recursive: true);
      }
    });

    test(
      'runs directly on root isolate without spawning per-page isolates and invalidates on clearResolvedImageMemoryCache',
      () async {
        const width = 50;
        const height = 100;
        final gray = _makeGrayscaleImage(
          width: width,
          height: height,
          bg: 252,
          leftMargin: 5,
          rightMargin: 3,
          topMargin: 10,
          bottomMargin: 5,
        );
        final expected = detectReaderTrimMargins(
          grayscale: gray,
          width: width,
          height: height,
        );
        final pageFile = File('${tempDir!.path}/page_1.png');
        await _writeRgbaPng(pageFile, _lumaToRgba(gray), width, height);

        final rootIsolate = Isolate.current;
        var scanCount = 0;
        Isolate? scannerIsolate;
        debugReaderTrimRgbaScanner = (args) {
          scanCount++;
          scannerIsolate = Isolate.current;
          return detectReaderTrimFromRgba(args);
        };

        final first = await debugDetectReaderTrimForPath(pageFile.path);
        expect(first, expected);
        expect(scanCount, 1);
        expect(identical(scannerIsolate, rootIsolate), isTrue);

        // Second call should hit _readerTrimCache without re-scanning.
        final cached = await debugDetectReaderTrimForPath(pageFile.path);
        expect(cached, expected);
        expect(scanCount, 1);

        // Clearing the memory cache must invalidate _readerTrimCache and re-scan.
        final updatedGray = _makeGrayscaleImage(
          width: width,
          height: height,
          bg: 252,
          leftMargin: 6,
          rightMargin: 6,
          topMargin: 8,
          bottomMargin: 8,
        );
        final updatedExpected = detectReaderTrimMargins(
          grayscale: updatedGray,
          width: width,
          height: height,
        );
        await _writeRgbaPng(pageFile, _lumaToRgba(updatedGray), width, height);

        clearResolvedImageMemoryCache();
        final afterClear = await debugDetectReaderTrimForPath(pageFile.path);
        expect(afterClear, updatedExpected);
        expect(scanCount, 2);
        expect(identical(scannerIsolate, rootIsolate), isTrue);
      },
    );

    test(
      'handles missing files safely and completes an 18-page burst without drops',
      () async {
        expect(
          await debugDetectReaderTrimForPath('${tempDir!.path}/missing.png'),
          isNull,
        );

        const width = 50;
        const height = 100;
        final gray = _makeGrayscaleImage(
          width: width,
          height: height,
          bg: 252,
          leftMargin: 5,
          rightMargin: 5,
          topMargin: 10,
          bottomMargin: 10,
        );
        final expected = detectReaderTrimMargins(
          grayscale: gray,
          width: width,
          height: height,
        );
        final rgba = _lumaToRgba(gray);

        // 2 active slots + 16 queued waiters = 18 concurrent requests.
        final files = <File>[];
        for (var i = 0; i < 18; i++) {
          final file = File('${tempDir!.path}/burst_$i.png');
          await _writeRgbaPng(file, rgba, width, height);
          files.add(file);
        }

        final results = await Future.wait(
          files.map((f) => debugDetectReaderTrimForPath(f.path)),
        );
        expect(results, everyElement(expected));
      },
    );
  });
}
