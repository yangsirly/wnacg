import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

const double _minBoxDimension = 2.0;
const double _minContrastRatio = 4.5;
const double _minFontScale = 0.4;
const double _maxFontScale = 3.0;
const double _defaultHorizontalLineHeight = 1.15;

/// Resolves the display text for a single AI translation box, preferring `zs`
/// when [simplified] is true and `zh` otherwise, falling back to the other
/// field, and applying [textConverter] when provided.
@visibleForTesting
String? resolveAiOverlayText(
  Map<String, dynamic> raw, {
  required bool simplified,
  String Function(String)? textConverter,
}) {
  final String? primary = _parseText(simplified ? raw['zs'] : raw['zh']);
  final String? fallback = _parseText(simplified ? raw['zh'] : raw['zs']);
  final String? selected = primary ?? fallback;
  if (selected == null) {
    return null;
  }
  if (textConverter == null) {
    return selected;
  }
  return _parseText(textConverter(selected));
}

/// Renders AI translation overlays onto a copy of [source] and returns a new
/// [ui.Image].
///
/// The caller retains ownership of [source] and is responsible for disposing
/// both [source] and the returned [ui.Image].
Future<ui.Image> renderAiTranslation(
  ui.Image source,
  List<Map<String, dynamic>> boxes, {
  required bool simplified,
  required double scale,
  String Function(String)? textConverter,
}) async {
  final int width = source.width;
  final int height = source.height;
  if (width <= 0 || height <= 0) {
    throw ArgumentError('source image must have positive dimensions.');
  }

  final double imgW = width.toDouble();
  final double imgH = height.toDouble();
  final double effectiveScale =
      (scale.isFinite && scale > 0) ? scale.clamp(_minFontScale, _maxFontScale) : 1.0;

  final List<_ParsedBox> parsedBoxes = <_ParsedBox>[];
  for (final Map<String, dynamic> raw in boxes) {
    final _ParsedBox? parsed = _parseBox(
      raw,
      imgW,
      imgH,
      simplified: simplified,
      textConverter: textConverter,
    );
    if (parsed != null) {
      parsedBoxes.add(parsed);
    }
  }

  ByteData? rgbaBytes;
  if (parsedBoxes.isNotEmpty) {
    rgbaBytes = await source.toByteData(format: ui.ImageByteFormat.rawRgba);
  }

  final ui.PictureRecorder recorder = ui.PictureRecorder();
  ui.Picture? picture;
  try {
    final Canvas canvas = Canvas(
      recorder,
      Rect.fromLTWH(0, 0, imgW, imgH),
    );
    canvas.drawImage(source, Offset.zero, Paint());

    for (final _ParsedBox box in parsedBoxes) {
      final Color bgColor = _sampleBackgroundColor(
        rgbaBytes,
        width,
        height,
        box.rect,
      );
      final Color textColor = _resolveTextColor(bgColor, box.color);
      _drawBox(
        canvas,
        box,
        bgColor,
        textColor,
        imgW,
        imgH,
        effectiveScale,
      );
    }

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

class _ParsedBox {
  final Rect rect;
  final bool vertical;
  final String text;
  final Color? color;

  const _ParsedBox({
    required this.rect,
    required this.vertical,
    required this.text,
    required this.color,
  });
}

_ParsedBox? _parseBox(
  Map<String, dynamic> raw,
  double imgW,
  double imgH, {
  required bool simplified,
  String Function(String)? textConverter,
}) {
  if (_parseBool(raw['skip'])) {
    return null;
  }

  final double? x = _parseDouble(raw['x']);
  final double? y = _parseDouble(raw['y']);
  final double? w = _parseDouble(raw['w']);
  final double? h = _parseDouble(raw['h']);
  if (x == null || y == null || w == null || h == null) {
    return null;
  }
  if (w <= 0 || h <= 0) {
    return null;
  }

  final double rawLeft = x * imgW;
  final double rawTop = y * imgH;
  final double rawRight = (x + w) * imgW;
  final double rawBottom = (y + h) * imgH;
  if (!rawLeft.isFinite ||
      !rawTop.isFinite ||
      !rawRight.isFinite ||
      !rawBottom.isFinite) {
    return null;
  }

  if (rawRight <= 0 || rawBottom <= 0 || rawLeft >= imgW || rawTop >= imgH) {
    return null;
  }

  final double left = rawLeft.clamp(0.0, imgW);
  final double top = rawTop.clamp(0.0, imgH);
  final double right = rawRight.clamp(0.0, imgW);
  final double bottom = rawBottom.clamp(0.0, imgH);
  if (right - left < _minBoxDimension || bottom - top < _minBoxDimension) {
    return null;
  }

  final String? text = resolveAiOverlayText(
    raw,
    simplified: simplified,
    textConverter: textConverter,
  );
  if (text == null) {
    return null;
  }

  return _ParsedBox(
    rect: Rect.fromLTRB(left, top, right, bottom),
    vertical: _parseBool(raw['v']),
    text: text,
    color: _parseColor(raw['c']),
  );
}

double? _parseDouble(dynamic value) {
  double? parsed;
  if (value is num) {
    parsed = value.toDouble();
  } else if (value is String) {
    parsed = double.tryParse(value.trim());
  }
  if (parsed == null || !parsed.isFinite) {
    return null;
  }
  return parsed;
}

bool _parseBool(dynamic value) {
  if (value is bool) {
    return value;
  }
  if (value is num) {
    return value.isFinite && value != 0;
  }
  if (value is String) {
    final String lower = value.trim().toLowerCase();
    return lower == 'true' || lower == '1';
  }
  return false;
}

String? _parseText(dynamic value) {
  if (value is! String) {
    return null;
  }
  final String normalized = value.replaceAll('\r\n', '\n').replaceAll('\r', '\n').trim();
  if (normalized.isEmpty) {
    return null;
  }
  return normalized;
}

const Map<String, Color> _namedColors = <String, Color>{
  'black': Color(0xFF000000),
  'white': Color(0xFFFFFFFF),
  'red': Color(0xFFFF0000),
  'green': Color(0xFF008000),
  'blue': Color(0xFF0000FF),
  'yellow': Color(0xFFFFFF00),
  'cyan': Color(0xFF00FFFF),
  'magenta': Color(0xFFFF00FF),
  'gray': Color(0xFF808080),
  'grey': Color(0xFF808080),
  'orange': Color(0xFFFFA500),
  'purple': Color(0xFF800080),
  'pink': Color(0xFFFFC0CB),
  'brown': Color(0xFFA52A2A),
};

final RegExp _rgbRegex = RegExp(
  r'^rgba?\(\s*([0-9.]+)\s*,\s*([0-9.]+)\s*,\s*([0-9.]+)(?:\s*,\s*([0-9.]+))?\s*\)$',
  caseSensitive: false,
);

Color? _parseColor(dynamic value) {
  if (value == null) {
    return null;
  }
  if (value is int) {
    if (value < 0 || value > 0xFFFFFFFF) {
      return null;
    }
    if (value <= 0xFFFFFF) {
      return Color(0xFF000000 | value);
    }
    final int alpha = (value >> 24) & 0xFF;
    if (alpha == 0) {
      return null;
    }
    return Color(value);
  }
  if (value is List) {
    if (value.length != 3 && value.length != 4) {
      return null;
    }
    final double? r = _parseDouble(value[0]);
    final double? g = _parseDouble(value[1]);
    final double? b = _parseDouble(value[2]);
    if (r == null || g == null || b == null) {
      return null;
    }
    if (value.length == 4) {
      final double? a = _parseDouble(value[3]);
      if (a == null || a <= 0) {
        return null;
      }
    }
    return Color.fromARGB(
      255,
      r.round().clamp(0, 255),
      g.round().clamp(0, 255),
      b.round().clamp(0, 255),
    );
  }
  if (value is Map) {
    final double? r = _parseDouble(value['r']);
    final double? g = _parseDouble(value['g']);
    final double? b = _parseDouble(value['b']);
    if (r == null || g == null || b == null) {
      return null;
    }
    return Color.fromARGB(
      255,
      r.round().clamp(0, 255),
      g.round().clamp(0, 255),
      b.round().clamp(0, 255),
    );
  }
  if (value is! String) {
    return null;
  }

  final String s = value.trim();
  if (s.isEmpty) {
    return null;
  }

  final Color? named = _namedColors[s.toLowerCase()];
  if (named != null) {
    return named;
  }

  if (s.startsWith('#')) {
    final String hex = s.substring(1);
    if (hex.length == 3) {
      final int? r = int.tryParse('${hex[0]}${hex[0]}', radix: 16);
      final int? g = int.tryParse('${hex[1]}${hex[1]}', radix: 16);
      final int? b = int.tryParse('${hex[2]}${hex[2]}', radix: 16);
      if (r != null && g != null && b != null) {
        return Color.fromARGB(255, r, g, b);
      }
      return null;
    }
    if (hex.length == 4) {
      final int? r = int.tryParse('${hex[0]}${hex[0]}', radix: 16);
      final int? g = int.tryParse('${hex[1]}${hex[1]}', radix: 16);
      final int? b = int.tryParse('${hex[2]}${hex[2]}', radix: 16);
      final int? a = int.tryParse('${hex[3]}${hex[3]}', radix: 16);
      if (r != null && g != null && b != null && a != null && a > 0) {
        return Color.fromARGB(255, r, g, b);
      }
      return null;
    }
    if (hex.length == 6) {
      final int? rgb = int.tryParse(hex, radix: 16);
      if (rgb != null) {
        return Color(0xFF000000 | rgb);
      }
      return null;
    }
    if (hex.length == 8) {
      final int? parsed = int.tryParse(hex, radix: 16);
      if (parsed == null) {
        return null;
      }
      final int lastByte = parsed & 0xFF;
      final int firstByte = (parsed >> 24) & 0xFF;
      if (lastByte == 0 && firstByte == 0xFF) {
        // Likely 0xAARRGGBB written with a '#' prefix (e.g. #FF000000).
        return Color(parsed);
      }
      if (lastByte == 0) {
        return null;
      }
      // Standard CSS #RRGGBBAA.
      final int r = (parsed >> 24) & 0xFF;
      final int g = (parsed >> 16) & 0xFF;
      final int b = (parsed >> 8) & 0xFF;
      return Color.fromARGB(255, r, g, b);
    }
    return null;
  }

  if (s.startsWith('0x') || s.startsWith('0X')) {
    final String hex = s.substring(2);
    if (hex.length == 6 || hex.length == 8) {
      final int? parsed = int.tryParse(hex, radix: 16);
      if (parsed != null) {
        return _parseColor(parsed);
      }
    }
    return null;
  }

  final RegExpMatch? match = _rgbRegex.firstMatch(s);
  if (match != null) {
    final double? r = double.tryParse(match.group(1)!);
    final double? g = double.tryParse(match.group(2)!);
    final double? b = double.tryParse(match.group(3)!);
    final String? aStr = match.group(4);
    if (r == null || g == null || b == null) {
      return null;
    }
    if (aStr != null) {
      final double? a = double.tryParse(aStr);
      if (a == null || a <= 0) {
        return null;
      }
    }
    return Color.fromARGB(
      255,
      r.round().clamp(0, 255),
      g.round().clamp(0, 255),
      b.round().clamp(0, 255),
    );
  }

  return null;
}

Color _sampleBackgroundColor(
  ByteData? rgbaBytes,
  int imgW,
  int imgH,
  Rect boxRect,
) {
  if (rgbaBytes == null || rgbaBytes.lengthInBytes < imgW * imgH * 4) {
    return const Color(0xFFFFFFFF);
  }

  final int left = boxRect.left.floor().clamp(0, imgW - 1);
  final int top = boxRect.top.floor().clamp(0, imgH - 1);
  final int right = (boxRect.right.ceil() - 1).clamp(0, imgW - 1);
  final int bottom = (boxRect.bottom.ceil() - 1).clamp(0, imgH - 1);

  final int outerLeft = (left - 2).clamp(0, imgW - 1);
  final int outerRight = (right + 2).clamp(0, imgW - 1);
  final int outerTop = (top - 2).clamp(0, imgH - 1);
  final int outerBottom = (bottom + 2).clamp(0, imgH - 1);

  final List<int> rs = <int>[];
  final List<int> gs = <int>[];
  final List<int> bs = <int>[];

  void samplePoint(int x, int y) {
    final int offset = (y * imgW + x) * 4;
    final int a = rgbaBytes.getUint8(offset + 3);
    if (a < 128) {
      return;
    }
    rs.add(rgbaBytes.getUint8(offset));
    gs.add(rgbaBytes.getUint8(offset + 1));
    bs.add(rgbaBytes.getUint8(offset + 2));
  }

  const int steps = 12;
  for (int i = 0; i < steps; i++) {
    final double t = i / (steps - 1);
    final int sx = (outerLeft + (outerRight - outerLeft) * t).round().clamp(0, imgW - 1);
    final int sy = (outerTop + (outerBottom - outerTop) * t).round().clamp(0, imgH - 1);
    samplePoint(sx, outerTop);
    samplePoint(sx, outerBottom);
    samplePoint(outerLeft, sy);
    samplePoint(outerRight, sy);
  }

  if (rs.isEmpty) {
    return const Color(0xFFFFFFFF);
  }

  rs.sort();
  gs.sort();
  bs.sort();

  return Color.fromARGB(
    255,
    _medianInt(rs),
    _medianInt(gs),
    _medianInt(bs),
  );
}

int _medianInt(List<int> sorted) {
  final int mid = sorted.length ~/ 2;
  if (sorted.length.isOdd) {
    return sorted[mid];
  }
  return ((sorted[mid - 1] + sorted[mid]) / 2.0).round();
}

double _contrastRatio(Color a, Color b) {
  final double l1 = a.computeLuminance();
  final double l2 = b.computeLuminance();
  final double lighter = math.max(l1, l2);
  final double darker = math.min(l1, l2);
  return (lighter + 0.05) / (darker + 0.05);
}

Color _resolveTextColor(Color bgColor, Color? preferredColor) {
  const Color black = Color(0xFF000000);
  const Color white = Color(0xFFFFFFFF);
  final Color highContrast =
      _contrastRatio(black, bgColor) >= _contrastRatio(white, bgColor) ? black : white;

  if (preferredColor == null) {
    return highContrast;
  }

  final Color opaque = preferredColor.withAlpha(0xFF);
  if (_contrastRatio(opaque, bgColor) >= _minContrastRatio) {
    return opaque;
  }

  return _adjustColorForContrast(opaque, bgColor, highContrast);
}

Color _adjustColorForContrast(Color base, Color bgColor, Color fallback) {
  final HSLColor hsl = HSLColor.fromColor(base);
  if (hsl.saturation < 0.25) {
    return fallback;
  }

  final bool darken = fallback == const Color(0xFF000000);
  final Color extreme = hsl.withLightness(darken ? 0.0 : 1.0).toColor();
  if (_contrastRatio(extreme, bgColor) < _minContrastRatio) {
    return fallback;
  }

  double lo = darken ? 0.0 : hsl.lightness;
  double hi = darken ? hsl.lightness : 1.0;
  Color best = extreme;

  for (int i = 0; i < 12; i++) {
    final double mid = (lo + hi) / 2.0;
    final Color candidate = hsl.withLightness(mid).toColor();
    if (_contrastRatio(candidate, bgColor) >= _minContrastRatio) {
      best = candidate;
      if (darken) {
        lo = mid;
      } else {
        hi = mid;
      }
    } else {
      if (darken) {
        hi = mid;
      } else {
        lo = mid;
      }
    }
  }
  return best;
}

void _drawBox(
  Canvas canvas,
  _ParsedBox box,
  Color bgColor,
  Color textColor,
  double imgW,
  double imgH,
  double effectiveScale,
) {
  final Rect rect = box.rect;
  canvas.save();
  try {
    canvas.clipRect(rect);

    // Cover original text completely within the box.
    final Paint bgPaint = Paint()
      ..color = bgColor
      ..style = PaintingStyle.fill;
    canvas.drawRect(rect, bgPaint);

    double padX = (rect.width * 0.04).clamp(1.0, 8.0);
    double padY = (rect.height * 0.04).clamp(1.0, 8.0);
    if (padX * 2 >= rect.width * 0.4) {
      padX = rect.width * 0.05;
    }
    if (padY * 2 >= rect.height * 0.4) {
      padY = rect.height * 0.05;
    }
    final double innerW = math.max(1.0, rect.width - padX * 2);
    final double innerH = math.max(1.0, rect.height - padY * 2);

    if (box.vertical) {
      _drawVerticalText(
        canvas,
        rect,
        padX,
        padY,
        innerW,
        innerH,
        box.text,
        textColor,
        imgW,
        imgH,
        effectiveScale,
      );
    } else {
      _drawHorizontalText(
        canvas,
        rect,
        padX,
        padY,
        innerW,
        innerH,
        box.text,
        textColor,
        imgW,
        imgH,
        effectiveScale,
      );
    }
  } finally {
    canvas.restore();
  }
}

void _drawHorizontalText(
  Canvas canvas,
  Rect boxRect,
  double padX,
  double padY,
  double innerW,
  double innerH,
  String text,
  Color textColor,
  double imgW,
  double imgH,
  double effectiveScale,
) {
  final double minFont = math.max(1.0, math.min(6.0, math.min(innerW, innerH) * 0.5));
  final double hardMax = math.max(minFont, math.min(innerW, innerH) * 0.92);
  final double naturalBaseCap = math.max(18.0, math.min(imgW, imgH) * 0.06);
  final double searchMax = math.min(
    hardMax,
    naturalBaseCap * math.max(1.0, effectiveScale),
  );

  final TextPainter painter = TextPainter(
    textAlign: TextAlign.center,
    textDirection: TextDirection.ltr,
  );
  try {
    bool fitsAt(double fontSize) {
      painter.text = TextSpan(
        text: text,
        style: TextStyle(
          color: textColor,
          fontSize: fontSize,
          height: _defaultHorizontalLineHeight,
          fontWeight: FontWeight.w500,
        ),
      );
      painter.layout(maxWidth: innerW);
      return painter.width <= innerW + 0.5 && painter.height <= innerH + 0.5;
    }

    final double fittedSize = _binarySearchFontSize(minFont, searchMax, fitsAt);
    final double finalFontSize = effectiveScale < 1.0
        ? math.max(minFont, fittedSize * effectiveScale)
        : fittedSize;

    painter.text = TextSpan(
      text: text,
      style: TextStyle(
        color: textColor,
        fontSize: finalFontSize,
        height: _defaultHorizontalLineHeight,
        fontWeight: FontWeight.w500,
      ),
    );
    painter.layout(maxWidth: innerW);

    final double dx = painter.width <= boxRect.width
        ? boxRect.left + (boxRect.width - painter.width) / 2.0
        : boxRect.left + padX;
    final double dy = painter.height <= boxRect.height
        ? boxRect.top + (boxRect.height - painter.height) / 2.0
        : boxRect.top + padY;

    painter.paint(canvas, Offset(dx, dy));
  } finally {
    painter.dispose();
  }
}

void _drawVerticalText(
  Canvas canvas,
  Rect boxRect,
  double padX,
  double padY,
  double innerW,
  double innerH,
  String text,
  Color textColor,
  double imgW,
  double imgH,
  double effectiveScale,
) {
  final double minFont = math.max(1.0, math.min(6.0, math.min(innerW, innerH) * 0.5));
  final double hardMax = math.max(minFont, math.min(innerW, innerH) * 0.92);
  final double naturalBaseCap = math.max(18.0, math.min(imgW, imgH) * 0.06);
  final double searchMax = math.min(
    hardMax,
    naturalBaseCap * math.max(1.0, effectiveScale),
  );

  final TextPainter painter = TextPainter(
    textAlign: TextAlign.center,
    textDirection: TextDirection.ltr,
  );
  try {
    final List<String> paragraphs = text.split('\n');

    bool fitsAt(double fontSize) {
      final _VerticalLayoutResult result = _layoutVertical(
        paragraphs,
        fontSize,
        innerW,
        innerH,
        textColor,
        painter,
      );
      return result.fits;
    }

    final double fittedSize = _binarySearchFontSize(minFont, searchMax, fitsAt);
    final double finalFontSize = effectiveScale < 1.0
        ? math.max(minFont, fittedSize * effectiveScale)
        : fittedSize;

    final _VerticalLayoutResult layout = _layoutVertical(
      paragraphs,
      finalFontSize,
      innerW,
      innerH,
      textColor,
      painter,
    );

    if (layout.columns.isEmpty) {
      return;
    }

    final TextStyle style = TextStyle(
      color: textColor,
      fontSize: finalFontSize,
      height: 1.0,
      fontWeight: FontWeight.w500,
    );
    final double charGap = finalFontSize * 0.04;
    final double colGap = finalFontSize * 0.16;

    final double blockRight = layout.totalWidth <= boxRect.width
        ? boxRect.left + (boxRect.width + layout.totalWidth) / 2.0
        : boxRect.right - padX;
    final double blockTop = layout.maxHeight <= boxRect.height
        ? boxRect.top + (boxRect.height - layout.maxHeight) / 2.0
        : boxRect.top + padY;

    double cursorRight = blockRight;
    for (final _VerticalColumn col in layout.columns) {
      final double colLeft = cursorRight - col.width;
      final double colCenterX = colLeft + col.width / 2.0;
      double cursorY = blockTop;

      for (final _VerticalGlyph glyph in col.glyphs) {
        if (glyph.char.trim().isNotEmpty) {
          painter.text = TextSpan(text: glyph.char, style: style);
          painter.layout();
          final double cellCenterY = cursorY + glyph.advanceY / 2.0;
          if (glyph.rotate90) {
            canvas.save();
            canvas.translate(colCenterX, cellCenterY);
            canvas.rotate(math.pi / 2.0);
            painter.paint(
              canvas,
              Offset(-painter.width / 2.0, -painter.height / 2.0),
            );
            canvas.restore();
          } else {
            painter.paint(
              canvas,
              Offset(
                colCenterX - painter.width / 2.0,
                cellCenterY - painter.height / 2.0,
              ),
            );
          }
        }
        cursorY += glyph.advanceY + charGap;
      }

      cursorRight = colLeft - colGap;
    }
  } finally {
    painter.dispose();
  }
}

double _binarySearchFontSize(
  double minFont,
  double maxFont,
  bool Function(double fontSize) fitsAt,
) {
  if (maxFont <= minFont) {
    return minFont;
  }
  if (fitsAt(maxFont)) {
    return maxFont;
  }
  double lo = minFont;
  double hi = maxFont;
  double best = minFont;
  for (int i = 0; i < 14; i++) {
    final double mid = (lo + hi) / 2.0;
    if (fitsAt(mid)) {
      best = mid;
      lo = mid;
    } else {
      hi = mid;
    }
    if (hi - lo < 0.25) {
      break;
    }
  }
  return best;
}

class _VerticalGlyph {
  final String char;
  final double width;
  final double advanceY;
  final bool rotate90;

  const _VerticalGlyph({
    required this.char,
    required this.width,
    required this.advanceY,
    required this.rotate90,
  });
}

class _VerticalColumn {
  final List<_VerticalGlyph> glyphs;
  final double width;
  final double height;

  const _VerticalColumn({
    required this.glyphs,
    required this.width,
    required this.height,
  });
}

class _VerticalLayoutResult {
  final List<_VerticalColumn> columns;
  final double totalWidth;
  final double maxHeight;
  final bool fits;

  const _VerticalLayoutResult({
    required this.columns,
    required this.totalWidth,
    required this.maxHeight,
    required this.fits,
  });
}

const Set<String> _verticalRotatedChars = <String>{
  '—',
  '–',
  '-',
  '−',
  '－',
  '~',
  '～',
  '〜',
  'ー',
  '…',
  '‥',
  '⋯',
  '（',
  '）',
  '(',
  ')',
  '[',
  ']',
  '{',
  '}',
  '【',
  '】',
  '「',
  '」',
  '『',
  '』',
  '《',
  '》',
  '〈',
  '〉',
  '〔',
  '〕',
  '［',
  '］',
  '｛',
  '｝',
  '=',
  '＝',
  ':',
  '：',
  ';',
  '；',
};

bool _shouldRotateVerticalChar(String ch) => _verticalRotatedChars.contains(ch);

_VerticalLayoutResult _layoutVertical(
  List<String> paragraphs,
  double fontSize,
  double maxWidth,
  double maxHeight,
  Color textColor,
  TextPainter painter,
) {
  final TextStyle style = TextStyle(
    color: textColor,
    fontSize: fontSize,
    height: 1.0,
    fontWeight: FontWeight.w500,
  );
  final double charGap = fontSize * 0.04;
  final double colGap = fontSize * 0.16;
  final Map<String, _VerticalGlyph> cache = <String, _VerticalGlyph>{};

  _VerticalGlyph measureGlyph(String ch) {
    final _VerticalGlyph? cached = cache[ch];
    if (cached != null) {
      return cached;
    }
    if (ch.trim().isEmpty) {
      final double spaceH = ch == '\u3000' ? fontSize * 0.85 : fontSize * 0.4;
      final _VerticalGlyph spacer = _VerticalGlyph(
        char: ch,
        width: fontSize * 0.5,
        advanceY: spaceH,
        rotate90: false,
      );
      cache[ch] = spacer;
      return spacer;
    }

    painter.text = TextSpan(text: ch, style: style);
    painter.layout();
    final bool rotate90 = _shouldRotateVerticalChar(ch);
    final double rawW = painter.width;
    final double rawH = painter.height;
    final double visW = rotate90 ? rawH : rawW;
    final double visH = rotate90 ? rawW : rawH;
    final _VerticalGlyph glyph = _VerticalGlyph(
      char: ch,
      width: visW > 0 ? visW : fontSize * 0.5,
      advanceY: visH > 0 ? visH : fontSize,
      rotate90: rotate90,
    );
    cache[ch] = glyph;
    return glyph;
  }

  final List<_VerticalColumn> columns = <_VerticalColumn>[];
  for (int pIdx = 0; pIdx < paragraphs.length; pIdx++) {
    final String paragraph = paragraphs[pIdx];
    if (paragraph.trim().isEmpty) {
      if (columns.isNotEmpty && pIdx < paragraphs.length - 1) {
        columns.add(
          _VerticalColumn(
            glyphs: const <_VerticalGlyph>[],
            width: fontSize * 0.5,
            height: 0.0,
          ),
        );
      }
      continue;
    }

    List<_VerticalGlyph> currentGlyphs = <_VerticalGlyph>[];
    double colHeight = 0.0;
    double colWidth = fontSize;

    for (final String ch in paragraph.characters) {
      if (currentGlyphs.isEmpty && ch.trim().isEmpty) {
        continue;
      }
      final _VerticalGlyph glyph = measureGlyph(ch);
      double nextHeight =
          currentGlyphs.isEmpty ? glyph.advanceY : colHeight + charGap + glyph.advanceY;

      if (currentGlyphs.isNotEmpty && nextHeight > maxHeight + 0.5) {
        columns.add(
          _VerticalColumn(
            glyphs: currentGlyphs,
            width: colWidth,
            height: colHeight,
          ),
        );
        currentGlyphs = <_VerticalGlyph>[];
        colHeight = 0.0;
        colWidth = fontSize;
        if (ch.trim().isEmpty) {
          continue;
        }
        nextHeight = glyph.advanceY;
      }

      currentGlyphs.add(glyph);
      colHeight = nextHeight;
      if (glyph.width > colWidth) {
        colWidth = glyph.width;
      }
    }

    if (currentGlyphs.isNotEmpty) {
      columns.add(
        _VerticalColumn(
          glyphs: currentGlyphs,
          width: colWidth,
          height: colHeight,
        ),
      );
    }
  }

  double totalWidth = 0.0;
  double maxColHeight = 0.0;
  for (int i = 0; i < columns.length; i++) {
    totalWidth += columns[i].width;
    if (i > 0) {
      totalWidth += colGap;
    }
    if (columns[i].height > maxColHeight) {
      maxColHeight = columns[i].height;
    }
  }

  final bool fits = totalWidth <= maxWidth + 0.5 && maxColHeight <= maxHeight + 0.5;
  return _VerticalLayoutResult(
    columns: columns,
    totalWidth: totalWidth,
    maxHeight: maxColHeight,
    fits: fits,
  );
}
