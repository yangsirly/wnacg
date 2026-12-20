import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/screens/components/ai_overlay.dart';

Future<ui.Image> _createSolidImage(int width, int height, Color color) async {
  final ui.PictureRecorder recorder = ui.PictureRecorder();
  ui.Picture? picture;
  try {
    final Canvas canvas = Canvas(
      recorder,
      Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    );
    canvas.drawRect(
      Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
      Paint()..color = color,
    );
    picture = recorder.endRecording();
    return await picture.toImage(width, height);
  } finally {
    if (picture != null) {
      picture.dispose();
    } else if (recorder.isRecording) {
      recorder.endRecording().dispose();
    }
  }
}

Future<ui.Image> _createSolidImageWithPatch(
  int width,
  int height,
  Color bgColor,
  Rect patchRect,
  Color patchColor,
) async {
  final ui.PictureRecorder recorder = ui.PictureRecorder();
  ui.Picture? picture;
  try {
    final Canvas canvas = Canvas(
      recorder,
      Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    );
    canvas.drawRect(
      Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
      Paint()..color = bgColor,
    );
    canvas.drawRect(patchRect, Paint()..color = patchColor);
    picture = recorder.endRecording();
    return await picture.toImage(width, height);
  } finally {
    if (picture != null) {
      picture.dispose();
    } else if (recorder.isRecording) {
      recorder.endRecording().dispose();
    }
  }
}

Future<Uint8List> _readRgba(ui.Image image) async {
  final ByteData? data = await image.toByteData(
    format: ui.ImageByteFormat.rawRgba,
  );
  expect(data, isNotNull);
  return data!.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
}

class _DiffStats {
  final int count;
  final int minX;
  final int minY;
  final int maxX;
  final int maxY;

  const _DiffStats({
    required this.count,
    required this.minX,
    required this.minY,
    required this.maxX,
    required this.maxY,
  });

  int get width => count == 0 ? 0 : (maxX - minX + 1);
  int get height => count == 0 ? 0 : (maxY - minY + 1);
}

_DiffStats _diffStats(
  Uint8List a,
  Uint8List b,
  int width,
  int height, {
  int tolerance = 4,
}) {
  int count = 0;
  int minX = width;
  int minY = height;
  int maxX = -1;
  int maxY = -1;

  for (int y = 0; y < height; y++) {
    for (int x = 0; x < width; x++) {
      final int i = (y * width + x) * 4;
      final bool changed =
          (a[i] - b[i]).abs() > tolerance ||
          (a[i + 1] - b[i + 1]).abs() > tolerance ||
          (a[i + 2] - b[i + 2]).abs() > tolerance ||
          (a[i + 3] - b[i + 3]).abs() > tolerance;
      if (changed) {
        count++;
        if (x < minX) minX = x;
        if (x > maxX) maxX = x;
        if (y < minY) minY = y;
        if (y > maxY) maxY = y;
      }
    }
  }

  return _DiffStats(
    count: count,
    minX: minX,
    minY: minY,
    maxX: maxX,
    maxY: maxY,
  );
}

int _countDiffInRegion(
  Uint8List a,
  Uint8List b,
  int width,
  int height,
  int left,
  int top,
  int right,
  int bottom, {
  int tolerance = 4,
}) {
  int count = 0;
  final int x0 = left.clamp(0, width);
  final int x1 = right.clamp(0, width);
  final int y0 = top.clamp(0, height);
  final int y1 = bottom.clamp(0, height);
  for (int y = y0; y < y1; y++) {
    for (int x = x0; x < x1; x++) {
      final int i = (y * width + x) * 4;
      if ((a[i] - b[i]).abs() > tolerance ||
          (a[i + 1] - b[i + 1]).abs() > tolerance ||
          (a[i + 2] - b[i + 2]).abs() > tolerance ||
          (a[i + 3] - b[i + 3]).abs() > tolerance) {
        count++;
      }
    }
  }
  return count;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('draws inside normalized box bounds and keeps source owned by caller', () async {
    const int width = 200;
    const int height = 200;
    final ui.Image source = await _createSolidImage(
      width,
      height,
      const Color(0xFFFFFFFF),
    );
    ui.Image? result;
    bool sourceDisposed = false;
    try {
      final Uint8List sourceBefore = await _readRgba(source);
      result = await renderAiTranslation(
        source,
        <Map<String, dynamic>>[
          <String, dynamic>{
            'x': 0.1,
            'y': 0.2,
            'w': 0.4,
            'h': 0.3,
            'v': false,
            'skip': false,
            'zh': '繁體',
            'zs': 'ABCD',
            'c': '#000000',
          },
        ],
        simplified: true,
        scale: 1.0,
      );

      expect(identical(result, source), isFalse);
      expect(result.width, width);
      expect(result.height, height);

      // Source must remain valid and unmodified after rendering.
      final Uint8List sourceAfter = await _readRgba(source);
      expect(_diffStats(sourceBefore, sourceAfter, width, height).count, 0);

      // Disposing source must not invalidate the returned image.
      source.dispose();
      sourceDisposed = true;

      final Uint8List resultBytes = await _readRgba(result);
      final _DiffStats diff = _diffStats(sourceBefore, resultBytes, width, height);
      expect(diff.count, greaterThan(0));
      expect(diff.minX, greaterThanOrEqualTo(20));
      expect(diff.maxX, lessThan(100));
      expect(diff.minY, greaterThanOrEqualTo(40));
      expect(diff.maxY, lessThan(100));
    } finally {
      if (!sourceDisposed) {
        source.dispose();
      }
      result?.dispose();
    }
  });

  test('skips boxes marked with skip flag while still drawing active boxes', () async {
    const int width = 200;
    const int height = 200;
    final ui.Image source = await _createSolidImage(
      width,
      height,
      const Color(0xFFFFFFFF),
    );
    try {
      final Uint8List srcBytes = await _readRgba(source);

      // All skipped boxes -> no pixel changes.
      final ui.Image allSkipped = await renderAiTranslation(
        source,
        <Map<String, dynamic>>[
          <String, dynamic>{
            'x': 0.1,
            'y': 0.1,
            'w': 0.4,
            'h': 0.4,
            'v': false,
            'skip': true,
            'zs': 'AAAA',
            'c': '#000000',
          },
          <String, dynamic>{
            'x': 0.5,
            'y': 0.5,
            'w': 0.4,
            'h': 0.4,
            'v': true,
            'skip': 1,
            'zs': 'BBBB',
            'c': '#000000',
          },
          <String, dynamic>{
            'x': 0.2,
            'y': 0.6,
            'w': 0.3,
            'h': 0.3,
            'skip': 'true',
            'zs': 'CCCC',
            'c': '#000000',
          },
        ],
        simplified: true,
        scale: 1.0,
      );
      try {
        final Uint8List bytes = await _readRgba(allSkipped);
        expect(_diffStats(srcBytes, bytes, width, height).count, 0);
      } finally {
        allSkipped.dispose();
      }

      // Mixed skipped (left) and active (right) boxes.
      final ui.Image mixed = await renderAiTranslation(
        source,
        <Map<String, dynamic>>[
          <String, dynamic>{
            'x': 0.05,
            'y': 0.2,
            'w': 0.4,
            'h': 0.5,
            'skip': true,
            'zs': 'SKIP',
            'c': '#000000',
          },
          <String, dynamic>{
            'x': 0.55,
            'y': 0.2,
            'w': 0.4,
            'h': 0.5,
            'skip': false,
            'zs': 'DRAW',
            'c': '#000000',
          },
        ],
        simplified: true,
        scale: 1.0,
      );
      try {
        final Uint8List bytes = await _readRgba(mixed);
        final int leftChanged = _countDiffInRegion(
          srcBytes,
          bytes,
          width,
          height,
          0,
          0,
          100,
          height,
        );
        final int rightChanged = _countDiffInRegion(
          srcBytes,
          bytes,
          width,
          height,
          110,
          40,
          190,
          140,
        );
        expect(leftChanged, 0);
        expect(rightChanged, greaterThan(0));
      } finally {
        mixed.dispose();
      }
    } finally {
      source.dispose();
    }
  });

  test('renders horizontal wide layout vs vertical tall layout and flows vertical RTL', () async {
    const int width = 200;
    const int height = 200;
    final ui.Image source = await _createSolidImage(
      width,
      height,
      const Color(0xFFFFFFFF),
    );
    try {
      final Uint8List srcBytes = await _readRgba(source);

      // Horizontal single line: wider than tall.
      final ui.Image horizontal = await renderAiTranslation(
        source,
        <Map<String, dynamic>>[
          <String, dynamic>{
            'x': 0.1,
            'y': 0.1,
            'w': 0.8,
            'h': 0.8,
            'v': false,
            'skip': false,
            'zs': 'AAAA',
            'c': '#000000',
          },
        ],
        simplified: true,
        scale: 1.0,
      );
      try {
        final Uint8List hBytes = await _readRgba(horizontal);
        final _DiffStats hDiff = _diffStats(srcBytes, hBytes, width, height);
        expect(hDiff.count, greaterThan(0));
        expect(hDiff.width, greaterThan(hDiff.height));
      } finally {
        horizontal.dispose();
      }

      // Vertical single column: taller than wide.
      final ui.Image vertical = await renderAiTranslation(
        source,
        <Map<String, dynamic>>[
          <String, dynamic>{
            'x': 0.1,
            'y': 0.1,
            'w': 0.8,
            'h': 0.8,
            'v': true,
            'skip': false,
            'zs': 'AAAA',
            'c': '#000000',
          },
        ],
        simplified: true,
        scale: 1.0,
      );
      try {
        final Uint8List vBytes = await _readRgba(vertical);
        final _DiffStats vDiff = _diffStats(srcBytes, vBytes, width, height);
        expect(vDiff.count, greaterThan(0));
        expect(vDiff.height, greaterThan(vDiff.width));
      } finally {
        vertical.dispose();
      }

      // Vertical multi-column RTL: column 0 ('AAAA') on right, column 1 ('B') on left top.
      final ui.Image verticalRtl = await renderAiTranslation(
        source,
        <Map<String, dynamic>>[
          <String, dynamic>{
            'x': 0.1,
            'y': 0.1,
            'w': 0.8,
            'h': 0.8,
            'v': true,
            'skip': false,
            'zs': 'AAAA\nB',
            'c': '#000000',
          },
        ],
        simplified: true,
        scale: 1.0,
      );
      try {
        final Uint8List rtlBytes = await _readRgba(verticalRtl);
        final int rightHalf = _countDiffInRegion(
          srcBytes,
          rtlBytes,
          width,
          height,
          100,
          20,
          180,
          180,
        );
        final int leftHalf = _countDiffInRegion(
          srcBytes,
          rtlBytes,
          width,
          height,
          20,
          20,
          100,
          180,
        );
        final int bottomRight = _countDiffInRegion(
          srcBytes,
          rtlBytes,
          width,
          height,
          100,
          100,
          180,
          180,
        );
        final int bottomLeft = _countDiffInRegion(
          srcBytes,
          rtlBytes,
          width,
          height,
          20,
          100,
          100,
          180,
        );
        expect(leftHalf, greaterThan(0));
        expect(rightHalf, greaterThan(leftHalf));
        expect(bottomRight, greaterThan(0));
        expect(bottomLeft, 0);
      } finally {
        verticalRtl.dispose();
      }
    } finally {
      source.dispose();
    }
  });

  test('wraps long horizontal and vertical text cleanly inside box bounds', () async {
    const int width = 200;
    const int height = 200;
    final ui.Image source = await _createSolidImage(
      width,
      height,
      const Color(0xFFFFFFFF),
    );
    try {
      final Uint8List srcBytes = await _readRgba(source);

      for (final bool isVertical in <bool>[false, true]) {
        final ui.Image rendered = await renderAiTranslation(
          source,
          <Map<String, dynamic>>[
            <String, dynamic>{
              'x': 0.2,
              'y': 0.2,
              'w': 0.5,
              'h': 0.5,
              'v': isVertical,
              'skip': false,
              'zs': 'ABCDEFGHIJKLMNOPQRSTUVWX',
              'c': '#000000',
            },
          ],
          simplified: true,
          scale: 1.0,
        );
        try {
          final Uint8List bytes = await _readRgba(rendered);
          final _DiffStats diff = _diffStats(srcBytes, bytes, width, height);
          expect(diff.count, greaterThan(0));
          expect(diff.minX, greaterThanOrEqualTo(40));
          expect(diff.maxX, lessThan(140));
          expect(diff.minY, greaterThanOrEqualTo(40));
          expect(diff.maxY, lessThan(140));
        } finally {
          rendered.dispose();
        }
      }
    } finally {
      source.dispose();
    }
  });

  test('selects simplified zs vs traditional zh with fallback and respects scale', () async {
    const int width = 200;
    const int height = 200;
    final ui.Image source = await _createSolidImage(
      width,
      height,
      const Color(0xFFFFFFFF),
    );
    try {
      final Uint8List srcBytes = await _readRgba(source);

      final List<Map<String, dynamic>> variantBoxes = <Map<String, dynamic>>[
        <String, dynamic>{
          'x': 0.1,
          'y': 0.1,
          'w': 0.8,
          'h': 0.8,
          'v': false,
          'skip': false,
          'zs': 'AA',
          'zh': 'AAAAAAAA',
          'c': '#000000',
        },
      ];

      final ui.Image simplifiedImg = await renderAiTranslation(
        source,
        variantBoxes,
        simplified: true,
        scale: 1.0,
      );
      final ui.Image traditionalImg = await renderAiTranslation(
        source,
        variantBoxes,
        simplified: false,
        scale: 1.0,
      );
      try {
        final int simplifiedPixels = _diffStats(
          srcBytes,
          await _readRgba(simplifiedImg),
          width,
          height,
        ).count;
        final int traditionalPixels = _diffStats(
          srcBytes,
          await _readRgba(traditionalImg),
          width,
          height,
        ).count;
        expect(simplifiedPixels, greaterThan(0));
        expect(traditionalPixels, greaterThan(simplifiedPixels));
      } finally {
        simplifiedImg.dispose();
        traditionalImg.dispose();
      }

      // Fallback when preferred variant is empty.
      final ui.Image fallbackImg = await renderAiTranslation(
        source,
        <Map<String, dynamic>>[
          <String, dynamic>{
            'x': 0.2,
            'y': 0.2,
            'w': 0.6,
            'h': 0.6,
            'zs': '',
            'zh': 'FALLBACK',
            'c': '#000000',
          },
        ],
        simplified: true,
        scale: 1.0,
      );
      try {
        expect(
          _diffStats(srcBytes, await _readRgba(fallbackImg), width, height).count,
          greaterThan(0),
        );
      } finally {
        fallbackImg.dispose();
      }

      // Font scale monotonically adjusts rendered glyph area when box has space.
      final ui.Image smallScale = await renderAiTranslation(
        source,
        variantBoxes,
        simplified: true,
        scale: 0.5,
      );
      final ui.Image normalScale = await renderAiTranslation(
        source,
        variantBoxes,
        simplified: true,
        scale: 1.0,
      );
      final ui.Image largeScale = await renderAiTranslation(
        source,
        variantBoxes,
        simplified: true,
        scale: 2.0,
      );
      try {
        final int smallCount = _diffStats(
          srcBytes,
          await _readRgba(smallScale),
          width,
          height,
        ).count;
        final int normalCount = _diffStats(
          srcBytes,
          await _readRgba(normalScale),
          width,
          height,
        ).count;
        final int largeCount = _diffStats(
          srcBytes,
          await _readRgba(largeScale),
          width,
          height,
        ).count;
        expect(smallCount, greaterThan(0));
        expect(normalCount, greaterThan(smallCount));
        expect(largeCount, greaterThan(normalCount));
      } finally {
        smallScale.dispose();
        normalScale.dispose();
        largeScale.dispose();
      }
    } finally {
      source.dispose();
    }
  });

  test('covers original content with sampled background and enforces readable contrast', () async {
    const int width = 200;
    const int height = 200;

    // 1. Original red mark inside box is completely covered by sampled white background.
    final ui.Image patched = await _createSolidImageWithPatch(
      width,
      height,
      const Color(0xFFFFFFFF),
      const Rect.fromLTWH(80, 80, 40, 40),
      const Color(0xFFFF0000),
    );
    try {
      final ui.Image covered = await renderAiTranslation(
        patched,
        <Map<String, dynamic>>[
          <String, dynamic>{
            'x': 0.2,
            'y': 0.2,
            'w': 0.6,
            'h': 0.6,
            'zs': 'A',
            'c': '#000000',
          },
        ],
        simplified: true,
        scale: 1.0,
      );
      try {
        final Uint8List bytes = await _readRgba(covered);
        int redPixels = 0;
        for (int i = 0; i < bytes.length; i += 4) {
          if (bytes[i] > 200 && bytes[i + 1] < 50 && bytes[i + 2] < 50) {
            redPixels++;
          }
        }
        expect(redPixels, 0);
      } finally {
        covered.dispose();
      }
    } finally {
      patched.dispose();
    }

    // 2. White text color on solid white background is auto-adjusted for contrast.
    final ui.Image whiteBg = await _createSolidImage(
      width,
      height,
      const Color(0xFFFFFFFF),
    );
    try {
      final Uint8List whiteSrc = await _readRgba(whiteBg);
      final ui.Image rendered = await renderAiTranslation(
        whiteBg,
        <Map<String, dynamic>>[
          <String, dynamic>{
            'x': 0.2,
            'y': 0.2,
            'w': 0.6,
            'h': 0.6,
            'zs': 'ABCD',
            'c': '#FFFFFF',
          },
        ],
        simplified: true,
        scale: 1.0,
      );
      try {
        final Uint8List bytes = await _readRgba(rendered);
        expect(_diffStats(whiteSrc, bytes, width, height).count, greaterThan(0));
      } finally {
        rendered.dispose();
      }
    } finally {
      whiteBg.dispose();
    }

    // 3. Dark text color (or missing color) on dark background switches to high-contrast light ink.
    final ui.Image darkBg = await _createSolidImage(
      width,
      height,
      const Color(0xFF101820),
    );
    try {
      final Uint8List darkSrc = await _readRgba(darkBg);
      final ui.Image rendered = await renderAiTranslation(
        darkBg,
        <Map<String, dynamic>>[
          <String, dynamic>{
            'x': 0.2,
            'y': 0.2,
            'w': 0.6,
            'h': 0.6,
            'zs': 'ABCD',
            'c': '#101820',
          },
        ],
        simplified: true,
        scale: 1.0,
      );
      try {
        final Uint8List bytes = await _readRgba(rendered);
        expect(_diffStats(darkSrc, bytes, width, height).count, greaterThan(0));
      } finally {
        rendered.dispose();
      }
    } finally {
      darkBg.dispose();
    }
  });

  test('handles malformed boxes, out-of-bounds rects, and invalid scale gracefully', () async {
    const int width = 200;
    const int height = 200;
    final ui.Image source = await _createSolidImage(
      width,
      height,
      const Color(0xFFFFFFFF),
    );
    try {
      final Uint8List srcBytes = await _readRgba(source);

      // Completely invalid and out-of-bounds boxes should be ignored without throwing.
      final ui.Image invalidOnly = await renderAiTranslation(
        source,
        <Map<String, dynamic>>[
          <String, dynamic>{},
          <String, dynamic>{
            'x': double.nan,
            'y': 0.1,
            'w': 0.2,
            'h': 0.2,
            'zs': 'NAN',
          },
          <String, dynamic>{
            'x': double.infinity,
            'y': 0.1,
            'w': 0.2,
            'h': 0.2,
            'zs': 'INF',
          },
          <String, dynamic>{
            'x': 0.1,
            'y': 0.1,
            'w': -0.2,
            'h': 0.2,
            'zs': 'NEG_W',
          },
          <String, dynamic>{
            'x': 0.1,
            'y': 0.1,
            'w': 0.0,
            'h': 0.2,
            'zs': 'ZERO_W',
          },
          <String, dynamic>{
            'x': 'invalid',
            'y': null,
            'w': true,
            'h': <int>[],
            'zs': 'BAD_TYPE',
          },
          <String, dynamic>{
            'x': 1.5,
            'y': 0.2,
            'w': 0.3,
            'h': 0.3,
            'zs': 'OOB_RIGHT',
          },
          <String, dynamic>{
            'x': -0.6,
            'y': 0.2,
            'w': 0.3,
            'h': 0.3,
            'zs': 'OOB_LEFT',
          },
          <String, dynamic>{
            'x': 0.1,
            'y': 0.1,
            'w': 0.3,
            'h': 0.3,
            'zs': '   \n\t ',
            'zh': '',
          },
          <String, dynamic>{
            'x': 0.1,
            'y': 0.1,
            'w': 0.3,
            'h': 0.3,
            'zs': 12345,
            'zh': <String, dynamic>{'bad': true},
          },
        ],
        simplified: true,
        scale: 1.0,
      );
      try {
        final Uint8List bytes = await _readRgba(invalidOnly);
        expect(_diffStats(srcBytes, bytes, width, height).count, 0);
      } finally {
        invalidOnly.dispose();
      }

      // Partially out-of-bounds box with invalid color and invalid scale values.
      for (final double badScale in <double>[0.0, -1.5, double.nan, double.infinity]) {
        final ui.Image partial = await renderAiTranslation(
          source,
          <Map<String, dynamic>>[
            <String, dynamic>{
              'x': -0.2,
              'y': -0.2,
              'w': 0.5,
              'h': 0.5,
              'v': 'not-a-bool',
              'skip': null,
              'zs': 'CLIP',
              'c': '#zzzzzz',
            },
          ],
          simplified: true,
          scale: badScale,
        );
        try {
          final Uint8List bytes = await _readRgba(partial);
          final _DiffStats diff = _diffStats(srcBytes, bytes, width, height);
          expect(diff.count, greaterThan(0));
          expect(diff.minX, greaterThanOrEqualTo(0));
          expect(diff.maxX, lessThan(60));
          expect(diff.minY, greaterThanOrEqualTo(0));
          expect(diff.maxY, lessThan(60));
        } finally {
          partial.dispose();
        }
      }
    } finally {
      source.dispose();
    }
  });

  test('applies optional textConverter with real ccConvert for off, s2t, and t2s including single-field zh/zs', () async {
    addTearDown(resetContentConvertForTest);
    resetContentConvertForTest();

    const Map<String, dynamic> onlyZsBox = <String, dynamic>{
      'x': 0.1,
      'y': 0.1,
      'w': 0.8,
      'h': 0.8,
      'zs': '发现头发',
      'c': '#000000',
    };
    const Map<String, dynamic> onlyZhBox = <String, dynamic>{
      'x': 0.1,
      'y': 0.1,
      'w': 0.8,
      'h': 0.8,
      'zh': '發現頭髮',
      'c': '#000000',
    };
    const Map<String, dynamic> bothBox = <String, dynamic>{
      'x': 0.1,
      'y': 0.1,
      'w': 0.8,
      'h': 0.8,
      'zs': '简体中文',
      'zh': '繁體中文',
      'c': '#000000',
    };

    // Global off (raw): no conversion for single-field zs or zh.
    await setContentConvertMode(ContentConvertMode.off, persist: false);
    expect(
      resolveAiOverlayText(onlyZsBox, simplified: true, textConverter: ccConvert),
      '发现头发',
    );
    expect(
      resolveAiOverlayText(onlyZhBox, simplified: true, textConverter: ccConvert),
      '發現頭髮',
    );
    expect(
      resolveAiOverlayText(bothBox, simplified: true, textConverter: ccConvert),
      '简体中文',
    );

    // Global s2t: prefers zh, and converts single-field zs via ccConvert.
    expect(
      await setContentConvertMode(ContentConvertMode.s2t, persist: false),
      isTrue,
    );
    expect(
      resolveAiOverlayText(onlyZsBox, simplified: false, textConverter: ccConvert),
      '發現頭髮',
    );
    expect(
      resolveAiOverlayText(onlyZhBox, simplified: false, textConverter: ccConvert),
      '發現頭髮',
    );
    expect(
      resolveAiOverlayText(bothBox, simplified: false, textConverter: ccConvert),
      '繁體中文',
    );

    // Global t2s: prefers zs, and converts single-field zh via ccConvert.
    expect(
      await setContentConvertMode(ContentConvertMode.t2s, persist: false),
      isTrue,
    );
    expect(
      resolveAiOverlayText(onlyZhBox, simplified: true, textConverter: ccConvert),
      '发现头发',
    );
    expect(
      resolveAiOverlayText(onlyZsBox, simplified: true, textConverter: ccConvert),
      '发现头发',
    );
    expect(
      resolveAiOverlayText(bothBox, simplified: true, textConverter: ccConvert),
      '简体中文',
    );

    // Verify renderAiTranslation invokes textConverter and handles blank results cleanly.
    const int width = 200;
    const int height = 200;
    final ui.Image source = await _createSolidImage(
      width,
      height,
      const Color(0xFFFFFFFF),
    );
    try {
      final Uint8List srcBytes = await _readRgba(source);
      final List<String> seenInputs = <String>[];
      final ui.Image converted = await renderAiTranslation(
        source,
        <Map<String, dynamic>>[
          <String, dynamic>{
            'x': 0.1,
            'y': 0.1,
            'w': 0.8,
            'h': 0.8,
            'zh': 'AA',
            'c': '#000000',
          },
        ],
        simplified: true,
        scale: 1.0,
        textConverter: (String raw) {
          seenInputs.add(raw);
          return 'AAAAAAAA';
        },
      );
      final ui.Image unconverted = await renderAiTranslation(
        source,
        <Map<String, dynamic>>[
          <String, dynamic>{
            'x': 0.1,
            'y': 0.1,
            'w': 0.8,
            'h': 0.8,
            'zh': 'AA',
            'c': '#000000',
          },
        ],
        simplified: true,
        scale: 1.0,
      );
      final ui.Image emptied = await renderAiTranslation(
        source,
        <Map<String, dynamic>>[
          <String, dynamic>{
            'x': 0.1,
            'y': 0.1,
            'w': 0.8,
            'h': 0.8,
            'zh': 'AA',
            'c': '#000000',
          },
        ],
        simplified: true,
        scale: 1.0,
        textConverter: (_) => '   ',
      );
      try {
        expect(seenInputs, equals(<String>['AA']));
        final int convertedPixels =
            _diffStats(srcBytes, await _readRgba(converted), width, height).count;
        final int unconvertedPixels =
            _diffStats(srcBytes, await _readRgba(unconverted), width, height).count;
        final int emptiedPixels =
            _diffStats(srcBytes, await _readRgba(emptied), width, height).count;
        expect(unconvertedPixels, greaterThan(0));
        expect(convertedPixels, greaterThan(unconvertedPixels));
        expect(emptiedPixels, 0);
      } finally {
        converted.dispose();
        unconverted.dispose();
        emptied.dispose();
      }
    } finally {
      source.dispose();
    }
  });
}
