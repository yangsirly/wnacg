import 'package:flutter/material.dart';

import '../basic/methods.dart';
import 'reader_dim_overlay.dart';

const readerCustomBrightnessEnabledProperty = 'readerCustomBrightnessEnabled';
const readerCustomBrightnessProperty = 'readerCustomBrightness';
const readerFilterGrayscaleProperty = 'readerFilterGrayscale';
const readerFilterInvertProperty = 'readerFilterInvert';
const readerFilterWarmProperty = 'readerFilterWarm';
const readerFilterWarmStrengthProperty = 'readerFilterWarmStrength';
const readerFilterCustomEnabledProperty = 'readerFilterCustomEnabled';
const readerFilterCustomRedProperty = 'readerFilterCustomRed';
const readerFilterCustomGreenProperty = 'readerFilterCustomGreen';
const readerFilterCustomBlueProperty = 'readerFilterCustomBlue';
const readerFilterCustomAlphaProperty = 'readerFilterCustomAlpha';
const readerFilterCustomBlendModeProperty = 'readerFilterCustomBlendMode';

const double readerCustomBrightnessMin = 0.01;
const double readerCustomBrightnessMax = 1.0;
const double readerCustomBrightnessDefault = 0.50;

const double readerFilterWarmMinStrength = 0.0;
const double readerFilterWarmMaxStrength = 1.0;
const double readerFilterWarmDefaultStrength = 0.35;

const int readerFilterCustomChannelMin = 0;
const int readerFilterCustomChannelMax = 255;
const int readerFilterCustomRedDefault = 255;
const int readerFilterCustomGreenDefault = 210;
const int readerFilterCustomBlueDefault = 150;
const int readerFilterCustomAlphaDefault = 64;

enum ReaderCustomColorBlendMode {
  srcOver(BlendMode.srcOver, '默认'),
  multiply(BlendMode.multiply, '正片叠底'),
  screen(BlendMode.screen, '滤色'),
  overlay(BlendMode.overlay, '叠加'),
  colorDodge(BlendMode.colorDodge, '颜色减淡'),
  colorBurn(BlendMode.colorBurn, '颜色加深');

  final BlendMode blendMode;
  final String label;

  const ReaderCustomColorBlendMode(this.blendMode, this.label);
}

const ReaderCustomColorBlendMode readerFilterCustomBlendModeDefault =
    ReaderCustomColorBlendMode.srcOver;

ReaderCustomColorBlendMode parseReaderCustomColorBlendMode(String? raw) {
  final normalized = raw?.trim();
  if (normalized == null || normalized.isEmpty) {
    return readerFilterCustomBlendModeDefault;
  }
  for (final mode in ReaderCustomColorBlendMode.values) {
    if (mode.name == normalized) {
      return mode;
    }
  }
  return readerFilterCustomBlendModeDefault;
}

final ValueNotifier<bool> readerCustomBrightnessEnabledNotifier =
    ValueNotifier<bool>(false);
final ValueNotifier<double> readerCustomBrightnessNotifier =
    ValueNotifier<double>(readerCustomBrightnessDefault);
final ValueNotifier<bool> readerFilterGrayscaleNotifier = ValueNotifier<bool>(
  false,
);
final ValueNotifier<bool> readerFilterInvertNotifier = ValueNotifier<bool>(
  false,
);
final ValueNotifier<bool> readerFilterWarmNotifier = ValueNotifier<bool>(false);
final ValueNotifier<double> readerFilterWarmStrengthNotifier =
    ValueNotifier<double>(readerFilterWarmDefaultStrength);
final ValueNotifier<bool> readerFilterCustomEnabledNotifier =
    ValueNotifier<bool>(false);
final ValueNotifier<int> readerFilterCustomRedNotifier = ValueNotifier<int>(
  readerFilterCustomRedDefault,
);
final ValueNotifier<int> readerFilterCustomGreenNotifier = ValueNotifier<int>(
  readerFilterCustomGreenDefault,
);
final ValueNotifier<int> readerFilterCustomBlueNotifier = ValueNotifier<int>(
  readerFilterCustomBlueDefault,
);
final ValueNotifier<int> readerFilterCustomAlphaNotifier = ValueNotifier<int>(
  readerFilterCustomAlphaDefault,
);
final ValueNotifier<ReaderCustomColorBlendMode>
readerFilterCustomBlendModeNotifier = ValueNotifier<ReaderCustomColorBlendMode>(
  readerFilterCustomBlendModeDefault,
);

final Listenable readerBrightnessListenable = Listenable.merge(<Listenable>[
  readerCustomBrightnessEnabledNotifier,
  readerCustomBrightnessNotifier,
]);

final Listenable readerColorFilterListenable = Listenable.merge(<Listenable>[
  readerFilterGrayscaleNotifier,
  readerFilterInvertNotifier,
  readerFilterWarmNotifier,
  readerFilterWarmStrengthNotifier,
  readerFilterCustomEnabledNotifier,
  readerFilterCustomRedNotifier,
  readerFilterCustomGreenNotifier,
  readerFilterCustomBlueNotifier,
  readerFilterCustomAlphaNotifier,
  readerFilterCustomBlendModeNotifier,
]);

String? _persistedBrightness;
String? _persistedWarmStrength;
String? _persistedCustomRed;
String? _persistedCustomGreen;
String? _persistedCustomBlue;
String? _persistedCustomAlpha;

bool get readerCustomBrightnessEnabled =>
    readerCustomBrightnessEnabledNotifier.value;
double get readerCustomBrightness => readerCustomBrightnessNotifier.value;
bool get readerFilterGrayscale => readerFilterGrayscaleNotifier.value;
bool get readerFilterInvert => readerFilterInvertNotifier.value;
bool get readerFilterWarm => readerFilterWarmNotifier.value;
double get readerFilterWarmStrength => readerFilterWarmStrengthNotifier.value;
bool get readerFilterCustomEnabled => readerFilterCustomEnabledNotifier.value;
int get readerFilterCustomRed => readerFilterCustomRedNotifier.value;
int get readerFilterCustomGreen => readerFilterCustomGreenNotifier.value;
int get readerFilterCustomBlue => readerFilterCustomBlueNotifier.value;
int get readerFilterCustomAlpha => readerFilterCustomAlphaNotifier.value;
ReaderCustomColorBlendMode get readerFilterCustomBlendMode =>
    readerFilterCustomBlendModeNotifier.value;

bool get hasActiveReaderColorFilter =>
    readerFilterGrayscaleNotifier.value ||
    readerFilterInvertNotifier.value ||
    (readerFilterWarmNotifier.value &&
        readerFilterWarmStrengthNotifier.value > 0) ||
    (readerFilterCustomEnabledNotifier.value &&
        readerFilterCustomAlphaNotifier.value > 0);

double _clampBrightness(double value) {
  if (value.isNaN || value.isInfinite) {
    return readerCustomBrightnessDefault;
  }
  return value
      .clamp(readerCustomBrightnessMin, readerCustomBrightnessMax)
      .toDouble();
}

String _serializeBrightness(double value) =>
    _clampBrightness(value).toStringAsFixed(2);

double _clampWarmStrength(double value) {
  if (value.isNaN || value.isInfinite) {
    return readerFilterWarmDefaultStrength;
  }
  return value
      .clamp(readerFilterWarmMinStrength, readerFilterWarmMaxStrength)
      .toDouble();
}

String _serializeWarmStrength(double value) =>
    _clampWarmStrength(value).toStringAsFixed(2);

int _clampCustomChannel(int value) => value
    .clamp(readerFilterCustomChannelMin, readerFilterCustomChannelMax)
    .toInt();

int _parseCustomChannel(String raw, int fallback) {
  final parsed = int.tryParse(raw.trim());
  if (parsed == null) {
    return fallback;
  }
  return _clampCustomChannel(parsed);
}

Future<void> initReaderColorFilter() async {
  final brightnessEnabledRaw = await methods.loadProperty(
    k: readerCustomBrightnessEnabledProperty,
  );
  final brightnessRaw = await methods.loadProperty(
    k: readerCustomBrightnessProperty,
  );
  final grayscaleRaw = await methods.loadProperty(
    k: readerFilterGrayscaleProperty,
  );
  final invertRaw = await methods.loadProperty(k: readerFilterInvertProperty);
  final warmRaw = await methods.loadProperty(k: readerFilterWarmProperty);
  final warmStrengthRaw = await methods.loadProperty(
    k: readerFilterWarmStrengthProperty,
  );
  final customEnabledRaw = await methods.loadProperty(
    k: readerFilterCustomEnabledProperty,
  );
  final customRedRaw = await methods.loadProperty(
    k: readerFilterCustomRedProperty,
  );
  final customGreenRaw = await methods.loadProperty(
    k: readerFilterCustomGreenProperty,
  );
  final customBlueRaw = await methods.loadProperty(
    k: readerFilterCustomBlueProperty,
  );
  final customAlphaRaw = await methods.loadProperty(
    k: readerFilterCustomAlphaProperty,
  );
  final customBlendModeRaw = await methods.loadProperty(
    k: readerFilterCustomBlendModeProperty,
  );
  final legacyDimWarmRaw = await methods.loadProperty(
    k: readerDimOverlayWarmProperty,
  );

  readerCustomBrightnessEnabledNotifier.value = brightnessEnabledRaw == 'true';
  final parsedBrightness = double.tryParse(brightnessRaw);
  final clampedBrightness = parsedBrightness == null
      ? readerCustomBrightnessDefault
      : _clampBrightness(parsedBrightness);
  readerCustomBrightnessNotifier.value = clampedBrightness;
  _persistedBrightness = _serializeBrightness(clampedBrightness);

  readerFilterGrayscaleNotifier.value = grayscaleRaw == 'true';
  readerFilterInvertNotifier.value = invertRaw == 'true';
  readerFilterWarmNotifier.value = warmRaw == 'true';

  final parsedWarmStrength = double.tryParse(warmStrengthRaw);
  final clampedWarmStrength = parsedWarmStrength == null
      ? readerFilterWarmDefaultStrength
      : _clampWarmStrength(parsedWarmStrength);
  readerFilterWarmStrengthNotifier.value = clampedWarmStrength;
  _persistedWarmStrength = _serializeWarmStrength(clampedWarmStrength);

  readerFilterCustomEnabledNotifier.value = customEnabledRaw == 'true';
  final clampedCustomRed = _parseCustomChannel(
    customRedRaw,
    readerFilterCustomRedDefault,
  );
  final clampedCustomGreen = _parseCustomChannel(
    customGreenRaw,
    readerFilterCustomGreenDefault,
  );
  final clampedCustomBlue = _parseCustomChannel(
    customBlueRaw,
    readerFilterCustomBlueDefault,
  );
  final clampedCustomAlpha = _parseCustomChannel(
    customAlphaRaw,
    readerFilterCustomAlphaDefault,
  );
  readerFilterCustomRedNotifier.value = clampedCustomRed;
  readerFilterCustomGreenNotifier.value = clampedCustomGreen;
  readerFilterCustomBlueNotifier.value = clampedCustomBlue;
  readerFilterCustomAlphaNotifier.value = clampedCustomAlpha;
  _persistedCustomRed = '$clampedCustomRed';
  _persistedCustomGreen = '$clampedCustomGreen';
  _persistedCustomBlue = '$clampedCustomBlue';
  _persistedCustomAlpha = '$clampedCustomAlpha';
  readerFilterCustomBlendModeNotifier.value = parseReaderCustomColorBlendMode(
    customBlendModeRaw,
  );

  if (legacyDimWarmRaw == 'true') {
    if (!readerFilterWarmNotifier.value) {
      readerFilterWarmNotifier.value = true;
      await methods.saveProperty(k: readerFilterWarmProperty, v: 'true');
      if (parsedWarmStrength == null) {
        final serializedDefault = _serializeWarmStrength(
          readerFilterWarmDefaultStrength,
        );
        readerFilterWarmStrengthNotifier.value =
            readerFilterWarmDefaultStrength;
        _persistedWarmStrength = serializedDefault;
        await methods.saveProperty(
          k: readerFilterWarmStrengthProperty,
          v: serializedDefault,
        );
      }
    }
    await setReaderDimOverlayWarm(false);
  }
}

Future<void> setReaderCustomBrightnessEnabled(bool value) async {
  readerCustomBrightnessEnabledNotifier.value = value;
  await methods.saveProperty(
    k: readerCustomBrightnessEnabledProperty,
    v: value ? 'true' : 'false',
  );
}

void previewReaderCustomBrightness(double value) {
  final clamped = _clampBrightness(value);
  if ((readerCustomBrightnessNotifier.value - clamped).abs() < 1e-6) {
    return;
  }
  readerCustomBrightnessNotifier.value = clamped;
}

Future<void> commitReaderCustomBrightness([double? value]) async {
  if (value != null) {
    previewReaderCustomBrightness(value);
  }
  final serialized = _serializeBrightness(readerCustomBrightnessNotifier.value);
  if (_persistedBrightness == serialized) {
    return;
  }
  _persistedBrightness = serialized;
  try {
    await methods.saveProperty(
      k: readerCustomBrightnessProperty,
      v: serialized,
    );
  } catch (_) {
    if (_persistedBrightness == serialized) {
      _persistedBrightness = null;
    }
    rethrow;
  }
}

Future<void> setReaderFilterGrayscale(bool value) async {
  readerFilterGrayscaleNotifier.value = value;
  await methods.saveProperty(
    k: readerFilterGrayscaleProperty,
    v: value ? 'true' : 'false',
  );
}

Future<void> setReaderFilterInvert(bool value) async {
  readerFilterInvertNotifier.value = value;
  await methods.saveProperty(
    k: readerFilterInvertProperty,
    v: value ? 'true' : 'false',
  );
}

Future<void> setReaderFilterWarm(bool value) async {
  readerFilterWarmNotifier.value = value;
  await methods.saveProperty(
    k: readerFilterWarmProperty,
    v: value ? 'true' : 'false',
  );
}

void previewReaderFilterWarmStrength(double value) {
  final clamped = _clampWarmStrength(value);
  if ((readerFilterWarmStrengthNotifier.value - clamped).abs() < 1e-6) {
    return;
  }
  readerFilterWarmStrengthNotifier.value = clamped;
}

Future<void> commitReaderFilterWarmStrength([double? value]) async {
  if (value != null) {
    previewReaderFilterWarmStrength(value);
  }
  final serialized = _serializeWarmStrength(
    readerFilterWarmStrengthNotifier.value,
  );
  if (_persistedWarmStrength == serialized) {
    return;
  }
  _persistedWarmStrength = serialized;
  try {
    await methods.saveProperty(
      k: readerFilterWarmStrengthProperty,
      v: serialized,
    );
  } catch (_) {
    if (_persistedWarmStrength == serialized) {
      _persistedWarmStrength = null;
    }
    rethrow;
  }
}

Future<void> setReaderFilterCustomEnabled(bool value) async {
  readerFilterCustomEnabledNotifier.value = value;
  await methods.saveProperty(
    k: readerFilterCustomEnabledProperty,
    v: value ? 'true' : 'false',
  );
}

void previewReaderFilterCustomRgba({int? r, int? g, int? b, int? a}) {
  if (r != null) {
    final clamped = _clampCustomChannel(r);
    if (readerFilterCustomRedNotifier.value != clamped) {
      readerFilterCustomRedNotifier.value = clamped;
    }
  }
  if (g != null) {
    final clamped = _clampCustomChannel(g);
    if (readerFilterCustomGreenNotifier.value != clamped) {
      readerFilterCustomGreenNotifier.value = clamped;
    }
  }
  if (b != null) {
    final clamped = _clampCustomChannel(b);
    if (readerFilterCustomBlueNotifier.value != clamped) {
      readerFilterCustomBlueNotifier.value = clamped;
    }
  }
  if (a != null) {
    final clamped = _clampCustomChannel(a);
    if (readerFilterCustomAlphaNotifier.value != clamped) {
      readerFilterCustomAlphaNotifier.value = clamped;
    }
  }
}

Future<void> commitReaderFilterCustomRgba({
  int? r,
  int? g,
  int? b,
  int? a,
}) async {
  if (r != null || g != null || b != null || a != null) {
    previewReaderFilterCustomRgba(r: r, g: g, b: b, a: a);
  }
  final nextR = '${readerFilterCustomRedNotifier.value}';
  final nextG = '${readerFilterCustomGreenNotifier.value}';
  final nextB = '${readerFilterCustomBlueNotifier.value}';
  final nextA = '${readerFilterCustomAlphaNotifier.value}';

  if (_persistedCustomRed != nextR) {
    _persistedCustomRed = nextR;
    try {
      await methods.saveProperty(k: readerFilterCustomRedProperty, v: nextR);
    } catch (_) {
      if (_persistedCustomRed == nextR) _persistedCustomRed = null;
      rethrow;
    }
  }
  if (_persistedCustomGreen != nextG) {
    _persistedCustomGreen = nextG;
    try {
      await methods.saveProperty(k: readerFilterCustomGreenProperty, v: nextG);
    } catch (_) {
      if (_persistedCustomGreen == nextG) _persistedCustomGreen = null;
      rethrow;
    }
  }
  if (_persistedCustomBlue != nextB) {
    _persistedCustomBlue = nextB;
    try {
      await methods.saveProperty(k: readerFilterCustomBlueProperty, v: nextB);
    } catch (_) {
      if (_persistedCustomBlue == nextB) _persistedCustomBlue = null;
      rethrow;
    }
  }
  if (_persistedCustomAlpha != nextA) {
    _persistedCustomAlpha = nextA;
    try {
      await methods.saveProperty(k: readerFilterCustomAlphaProperty, v: nextA);
    } catch (_) {
      if (_persistedCustomAlpha == nextA) _persistedCustomAlpha = null;
      rethrow;
    }
  }
}

Future<void> setReaderFilterCustomBlendMode(
  ReaderCustomColorBlendMode mode,
) async {
  readerFilterCustomBlendModeNotifier.value = mode;
  await methods.saveProperty(
    k: readerFilterCustomBlendModeProperty,
    v: mode.name,
  );
}

Future<void> resetReaderFilterCustomRgba() async {
  previewReaderFilterCustomRgba(
    r: readerFilterCustomRedDefault,
    g: readerFilterCustomGreenDefault,
    b: readerFilterCustomBlueDefault,
    a: readerFilterCustomAlphaDefault,
  );
  await commitReaderFilterCustomRgba();
  await setReaderFilterCustomBlendMode(readerFilterCustomBlendModeDefault);
}

Future<void> resetReaderColorFilters() async {
  readerFilterGrayscaleNotifier.value = false;
  readerFilterInvertNotifier.value = false;
  readerFilterWarmNotifier.value = false;
  readerFilterCustomEnabledNotifier.value = false;
  await methods.saveProperty(k: readerFilterGrayscaleProperty, v: 'false');
  await methods.saveProperty(k: readerFilterInvertProperty, v: 'false');
  await methods.saveProperty(k: readerFilterWarmProperty, v: 'false');
  await methods.saveProperty(k: readerFilterCustomEnabledProperty, v: 'false');
}

const List<double> _identityColorMatrix = <double>[
  1,
  0,
  0,
  0,
  0,
  0,
  1,
  0,
  0,
  0,
  0,
  0,
  1,
  0,
  0,
  0,
  0,
  0,
  1,
  0,
];

/// Rec. 709 luminance grayscale 4x5 color matrix.
const List<double> _grayscaleColorMatrix = <double>[
  0.2126,
  0.7152,
  0.0722,
  0,
  0,
  0.2126,
  0.7152,
  0.0722,
  0,
  0,
  0.2126,
  0.7152,
  0.0722,
  0,
  0,
  0,
  0,
  0,
  1,
  0,
];

/// RGB color inversion 4x5 color matrix.
const List<double> _invertColorMatrix = <double>[
  -1,
  0,
  0,
  0,
  255,
  0,
  -1,
  0,
  0,
  255,
  0,
  0,
  -1,
  0,
  255,
  0,
  0,
  0,
  1,
  0,
];

List<double> _warmColorMatrix(double strength) {
  final s = _clampWarmStrength(strength);
  final gScale = 1.0 - 0.14 * s;
  final bScale = 1.0 - 0.34 * s;
  return <double>[
    1.0,
    0,
    0,
    0,
    0,
    0,
    gScale,
    0,
    0,
    0,
    0,
    0,
    bScale,
    0,
    0,
    0,
    0,
    0,
    1,
    0,
  ];
}

/// Composes two 4x5 affine color matrices (`outer * inner`).
List<double> _multiplyColorMatrices(List<double> outer, List<double> inner) {
  final out = List<double>.filled(20, 0.0);
  for (var row = 0; row < 4; row++) {
    final r = row * 5;
    for (var col = 0; col < 4; col++) {
      out[r + col] =
          outer[r + 0] * inner[0 + col] +
          outer[r + 1] * inner[5 + col] +
          outer[r + 2] * inner[10 + col] +
          outer[r + 3] * inner[15 + col];
    }
    out[r + 4] =
        outer[r + 0] * inner[4] +
        outer[r + 1] * inner[9] +
        outer[r + 2] * inner[14] +
        outer[r + 3] * inner[19] +
        outer[r + 4];
  }
  return out;
}

/// Builds a single composed 4x5 color matrix for the active page-only filters,
/// or returns `null` when all filters are disabled.
List<double>? buildReaderPageColorMatrix({
  bool? grayscale,
  bool? invert,
  bool? warm,
  double? warmStrength,
}) {
  final useGrayscale = grayscale ?? readerFilterGrayscaleNotifier.value;
  final useInvert = invert ?? readerFilterInvertNotifier.value;
  final effectiveWarmStrength = _clampWarmStrength(
    warmStrength ?? readerFilterWarmStrengthNotifier.value,
  );
  final useWarm =
      (warm ?? readerFilterWarmNotifier.value) && effectiveWarmStrength > 0;
  if (!useGrayscale && !useInvert && !useWarm) {
    return null;
  }
  var matrix = List<double>.of(_identityColorMatrix);
  if (useGrayscale) {
    matrix = _multiplyColorMatrices(_grayscaleColorMatrix, matrix);
  }
  if (useInvert) {
    matrix = _multiplyColorMatrices(_invertColorMatrix, matrix);
  }
  if (useWarm) {
    matrix = _multiplyColorMatrices(
      _warmColorMatrix(effectiveWarmStrength),
      matrix,
    );
  }
  return matrix;
}

/// Returns a single-pass [ColorFilter.matrix] for decoded comic pages, or
/// `null` when all filters are off so no `ColorFiltered` layer is inserted.
ColorFilter? resolveReaderPageColorFilter({
  bool? grayscale,
  bool? invert,
  bool? warm,
  double? warmStrength,
}) {
  final matrix = buildReaderPageColorMatrix(
    grayscale: grayscale,
    invert: invert,
    warm: warm,
    warmStrength: warmStrength,
  );
  if (matrix == null) {
    return null;
  }
  return ColorFilter.matrix(matrix);
}

/// Returns a [ColorFilter.mode] for the custom RGBA page filter when enabled
/// with `alpha > 0`, or `null` otherwise so no extra save layer is inserted.
ColorFilter? resolveReaderPageCustomColorFilter({
  bool? enabled,
  int? r,
  int? g,
  int? b,
  int? a,
  ReaderCustomColorBlendMode? blendMode,
}) {
  final isEnabled = enabled ?? readerFilterCustomEnabledNotifier.value;
  final effectiveAlpha = _clampCustomChannel(
    a ?? readerFilterCustomAlphaNotifier.value,
  );
  if (!isEnabled || effectiveAlpha <= 0) {
    return null;
  }
  final effectiveRed = _clampCustomChannel(
    r ?? readerFilterCustomRedNotifier.value,
  );
  final effectiveGreen = _clampCustomChannel(
    g ?? readerFilterCustomGreenNotifier.value,
  );
  final effectiveBlue = _clampCustomChannel(
    b ?? readerFilterCustomBlueNotifier.value,
  );
  final effectiveBlendMode =
      blendMode ?? readerFilterCustomBlendModeNotifier.value;
  return ColorFilter.mode(
    Color.fromARGB(effectiveAlpha, effectiveRed, effectiveGreen, effectiveBlue),
    effectiveBlendMode.blendMode,
  );
}

/// Builds a 20-element 4x5 affine color matrix for the custom RGBA filter when
/// enabled with `alpha > 0` and [blendMode] is affine (`srcOver`, `multiply`,
/// or `screen`), assuming opaque comic pages (`alpha = 1`) and preserving
/// source alpha (`[0, 0, 0, 1, 0]`).
///
/// Returns `null` when custom filtering is inactive or when [blendMode] is
/// non-affine (`overlay`, `colorDodge`, `colorBurn`).
List<double>? buildReaderPageCustomColorMatrix({
  bool? enabled,
  int? r,
  int? g,
  int? b,
  int? a,
  ReaderCustomColorBlendMode? blendMode,
}) {
  final isEnabled = enabled ?? readerFilterCustomEnabledNotifier.value;
  final effectiveAlpha = _clampCustomChannel(
    a ?? readerFilterCustomAlphaNotifier.value,
  );
  if (!isEnabled || effectiveAlpha <= 0) {
    return null;
  }
  final effectiveRed = _clampCustomChannel(
    r ?? readerFilterCustomRedNotifier.value,
  );
  final effectiveGreen = _clampCustomChannel(
    g ?? readerFilterCustomGreenNotifier.value,
  );
  final effectiveBlue = _clampCustomChannel(
    b ?? readerFilterCustomBlueNotifier.value,
  );
  final effectiveBlendMode =
      blendMode ?? readerFilterCustomBlendModeNotifier.value;

  final alpha = effectiveAlpha / 255.0;
  final double sr;
  final double sg;
  final double sb;
  final double tr;
  final double tg;
  final double tb;

  switch (effectiveBlendMode) {
    case ReaderCustomColorBlendMode.srcOver:
      sr = 1.0 - alpha;
      sg = 1.0 - alpha;
      sb = 1.0 - alpha;
      tr = alpha * effectiveRed;
      tg = alpha * effectiveGreen;
      tb = alpha * effectiveBlue;
    case ReaderCustomColorBlendMode.multiply:
      sr = 1.0 - alpha + alpha * (effectiveRed / 255.0);
      sg = 1.0 - alpha + alpha * (effectiveGreen / 255.0);
      sb = 1.0 - alpha + alpha * (effectiveBlue / 255.0);
      tr = 0.0;
      tg = 0.0;
      tb = 0.0;
    case ReaderCustomColorBlendMode.screen:
      sr = 1.0 - alpha * (effectiveRed / 255.0);
      sg = 1.0 - alpha * (effectiveGreen / 255.0);
      sb = 1.0 - alpha * (effectiveBlue / 255.0);
      tr = alpha * effectiveRed;
      tg = alpha * effectiveGreen;
      tb = alpha * effectiveBlue;
    case ReaderCustomColorBlendMode.overlay:
    case ReaderCustomColorBlendMode.colorDodge:
    case ReaderCustomColorBlendMode.colorBurn:
      return null;
  }

  return <double>[
    sr,
    0,
    0,
    0,
    tr,
    0,
    sg,
    0,
    0,
    tg,
    0,
    0,
    sb,
    0,
    tb,
    0,
    0,
    0,
    1,
    0,
  ];
}

/// Resolves the minimal ordered list of [ColorFilter] passes (inner-to-outer)
/// for decoded comic pages.
///
/// Composes preset filters (`grayscale`, `invert`, `warm`) with affine custom
/// RGBA blend modes (`srcOver`, `multiply`, `screen`) into a single 4x5
/// [ColorFilter.matrix] pass, falling back to two filters only when both a
/// preset filter and a non-affine custom mode (`overlay`, `colorDodge`,
/// `colorBurn`) are active.
List<ColorFilter> resolveReaderPageColorFilters({
  bool? grayscale,
  bool? invert,
  bool? warm,
  double? warmStrength,
  bool? customEnabled,
  int? r,
  int? g,
  int? b,
  int? a,
  ReaderCustomColorBlendMode? blendMode,
}) {
  final presetMatrix = buildReaderPageColorMatrix(
    grayscale: grayscale,
    invert: invert,
    warm: warm,
    warmStrength: warmStrength,
  );
  final customMatrix = buildReaderPageCustomColorMatrix(
    enabled: customEnabled,
    r: r,
    g: g,
    b: b,
    a: a,
    blendMode: blendMode,
  );
  if (customMatrix != null) {
    final composed = presetMatrix == null
        ? customMatrix
        : _multiplyColorMatrices(customMatrix, presetMatrix);
    return <ColorFilter>[ColorFilter.matrix(composed)];
  }
  final customFilter = resolveReaderPageCustomColorFilter(
    enabled: customEnabled,
    r: r,
    g: g,
    b: b,
    a: a,
    blendMode: blendMode,
  );
  if (presetMatrix == null && customFilter == null) {
    return const <ColorFilter>[];
  }
  return <ColorFilter>[
    if (presetMatrix != null) ColorFilter.matrix(presetMatrix),
    ?customFilter,
  ];
}
