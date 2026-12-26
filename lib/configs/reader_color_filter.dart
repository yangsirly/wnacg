import 'package:flutter/material.dart';

import '../basic/methods.dart';
import 'reader_dim_overlay.dart';

const readerCustomBrightnessEnabledProperty = 'readerCustomBrightnessEnabled';
const readerCustomBrightnessProperty = 'readerCustomBrightness';
const readerFilterGrayscaleProperty = 'readerFilterGrayscale';
const readerFilterInvertProperty = 'readerFilterInvert';
const readerFilterWarmProperty = 'readerFilterWarm';
const readerFilterWarmStrengthProperty = 'readerFilterWarmStrength';

const double readerCustomBrightnessMin = 0.01;
const double readerCustomBrightnessMax = 1.0;
const double readerCustomBrightnessDefault = 0.50;

const double readerFilterWarmMinStrength = 0.0;
const double readerFilterWarmMaxStrength = 1.0;
const double readerFilterWarmDefaultStrength = 0.35;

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

final Listenable readerBrightnessListenable = Listenable.merge(<Listenable>[
  readerCustomBrightnessEnabledNotifier,
  readerCustomBrightnessNotifier,
]);

final Listenable readerColorFilterListenable = Listenable.merge(<Listenable>[
  readerFilterGrayscaleNotifier,
  readerFilterInvertNotifier,
  readerFilterWarmNotifier,
  readerFilterWarmStrengthNotifier,
]);

String? _persistedBrightness;
String? _persistedWarmStrength;

bool get readerCustomBrightnessEnabled =>
    readerCustomBrightnessEnabledNotifier.value;
double get readerCustomBrightness => readerCustomBrightnessNotifier.value;
bool get readerFilterGrayscale => readerFilterGrayscaleNotifier.value;
bool get readerFilterInvert => readerFilterInvertNotifier.value;
bool get readerFilterWarm => readerFilterWarmNotifier.value;
double get readerFilterWarmStrength => readerFilterWarmStrengthNotifier.value;

bool get hasActiveReaderColorFilter =>
    readerFilterGrayscaleNotifier.value ||
    readerFilterInvertNotifier.value ||
    (readerFilterWarmNotifier.value &&
        readerFilterWarmStrengthNotifier.value > 0);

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

Future<void> resetReaderColorFilters() async {
  readerFilterGrayscaleNotifier.value = false;
  readerFilterInvertNotifier.value = false;
  readerFilterWarmNotifier.value = false;
  await methods.saveProperty(k: readerFilterGrayscaleProperty, v: 'false');
  await methods.saveProperty(k: readerFilterInvertProperty, v: 'false');
  await methods.saveProperty(k: readerFilterWarmProperty, v: 'false');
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
