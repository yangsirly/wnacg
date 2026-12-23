import 'package:flutter/material.dart';

import '../basic/methods.dart';

const readerDimOverlayEnabledProperty = 'readerDimOverlayEnabled';
const readerDimOverlayOpacityProperty = 'readerDimOverlayOpacity';
const readerDimOverlayWarmProperty = 'readerDimOverlayWarm';

const double readerDimOverlayMinOpacity = 0.0;
const double readerDimOverlayMaxOpacity = 0.75;
const double readerDimOverlayDefaultOpacity = 0.30;

/// Warm dark-amber base color that dims bright comic pages while reducing glare.
const Color readerDimOverlayWarmColor = Color(0xFF4A2800);

final ValueNotifier<bool> readerDimOverlayEnabledNotifier = ValueNotifier<bool>(
  false,
);
final ValueNotifier<double> readerDimOverlayOpacityNotifier =
    ValueNotifier<double>(readerDimOverlayDefaultOpacity);
final ValueNotifier<bool> readerDimOverlayWarmNotifier = ValueNotifier<bool>(
  false,
);

/// Combined listenable for widgets that render the dim overlay.
final Listenable readerDimOverlayListenable = Listenable.merge(<Listenable>[
  readerDimOverlayEnabledNotifier,
  readerDimOverlayOpacityNotifier,
  readerDimOverlayWarmNotifier,
]);

String? _persistedDimOpacity;

bool get readerDimOverlayEnabled => readerDimOverlayEnabledNotifier.value;
double get readerDimOverlayOpacity => readerDimOverlayOpacityNotifier.value;
bool get readerDimOverlayWarm => readerDimOverlayWarmNotifier.value;

double _clampOpacity(double value) {
  if (value.isNaN || value.isInfinite) {
    return readerDimOverlayDefaultOpacity;
  }
  return value
      .clamp(readerDimOverlayMinOpacity, readerDimOverlayMaxOpacity)
      .toDouble();
}

String _serializeOpacity(double value) =>
    _clampOpacity(value).toStringAsFixed(2);

Future<void> initReaderDimOverlay() async {
  final enabledRaw = await methods.loadProperty(
    k: readerDimOverlayEnabledProperty,
  );
  final opacityRaw = await methods.loadProperty(
    k: readerDimOverlayOpacityProperty,
  );
  final warmRaw = await methods.loadProperty(k: readerDimOverlayWarmProperty);
  readerDimOverlayEnabledNotifier.value = enabledRaw == 'true';
  final parsedOpacity = double.tryParse(opacityRaw);
  final clamped = parsedOpacity == null
      ? readerDimOverlayDefaultOpacity
      : _clampOpacity(parsedOpacity);
  readerDimOverlayOpacityNotifier.value = clamped;
  _persistedDimOpacity = _serializeOpacity(clamped);
  readerDimOverlayWarmNotifier.value = warmRaw == 'true';
}

Future<void> setReaderDimOverlayEnabled(bool value) async {
  readerDimOverlayEnabledNotifier.value = value;
  await methods.saveProperty(
    k: readerDimOverlayEnabledProperty,
    v: value ? 'true' : 'false',
  );
}

void previewReaderDimOverlayOpacity(double value) {
  final clamped = _clampOpacity(value);
  if ((readerDimOverlayOpacityNotifier.value - clamped).abs() < 1e-6) {
    return;
  }
  readerDimOverlayOpacityNotifier.value = clamped;
}

Future<void> commitReaderDimOverlayOpacity([double? value]) async {
  if (value != null) {
    previewReaderDimOverlayOpacity(value);
  }
  final serialized = _serializeOpacity(readerDimOverlayOpacityNotifier.value);
  if (_persistedDimOpacity == serialized) {
    return;
  }
  _persistedDimOpacity = serialized;
  try {
    await methods.saveProperty(
      k: readerDimOverlayOpacityProperty,
      v: serialized,
    );
  } catch (_) {
    if (_persistedDimOpacity == serialized) {
      _persistedDimOpacity = null;
    }
    rethrow;
  }
}

Future<void> setReaderDimOverlayWarm(bool value) async {
  readerDimOverlayWarmNotifier.value = value;
  await methods.saveProperty(
    k: readerDimOverlayWarmProperty,
    v: value ? 'true' : 'false',
  );
}

/// Returns the active overlay color, or `null` when dimming is disabled or zero.
Color? resolveReaderDimOverlayColor() {
  if (!readerDimOverlayEnabledNotifier.value) {
    return null;
  }
  final opacity = _clampOpacity(readerDimOverlayOpacityNotifier.value);
  if (opacity <= 0) {
    return null;
  }
  final base = readerDimOverlayWarmNotifier.value
      ? readerDimOverlayWarmColor
      : Colors.black;
  return base.withValues(alpha: opacity);
}
