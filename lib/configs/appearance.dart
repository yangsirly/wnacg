import 'package:flutter/material.dart';

import '../basic/methods.dart';

const String _simpleKey = 'appearance.simple_mode';
const String _reduceKey = 'appearance.reduce_animations';
const String _accentKey = 'appearance.accent_color';
const String _pureBlackKey = 'appearance.pure_black_dark_mode';

/// Visual preferences use the existing key/value settings store. They never
/// change the selected theme preset, account state, or the storage schema.
class AppAppearanceTheme extends ThemeExtension<AppAppearanceTheme> {
  final bool simpleMode;
  final bool reduceAnimations;
  final Color? accentColor;
  final bool pureBlackDarkMode;

  const AppAppearanceTheme({
    this.simpleMode = false,
    this.reduceAnimations = false,
    this.accentColor,
    this.pureBlackDarkMode = false,
  });

  @override
  AppAppearanceTheme copyWith({
    bool? simpleMode,
    bool? reduceAnimations,
    Color? accentColor,
    bool? pureBlackDarkMode,
  }) => AppAppearanceTheme(
    simpleMode: simpleMode ?? this.simpleMode,
    reduceAnimations: reduceAnimations ?? this.reduceAnimations,
    accentColor: accentColor ?? this.accentColor,
    pureBlackDarkMode: pureBlackDarkMode ?? this.pureBlackDarkMode,
  );

  @override
  AppAppearanceTheme lerp(AppAppearanceTheme? other, double t) {
    // Preferences are discrete: never delay applying reduce-motion until after
    // the theme animation or temporarily inject a translucent custom color.
    return other ?? this;
  }

  @override
  bool operator ==(Object other) =>
      other is AppAppearanceTheme &&
      other.simpleMode == simpleMode &&
      other.reduceAnimations == reduceAnimations &&
      other.accentColor == accentColor &&
      other.pureBlackDarkMode == pureBlackDarkMode;

  @override
  int get hashCode =>
      Object.hash(simpleMode, reduceAnimations, accentColor, pureBlackDarkMode);
}

AppAppearanceTheme _appearance = const AppAppearanceTheme();
AppAppearanceTheme get appearance => _appearance;

Color? _decodeAccent(String value) {
  final hex = value.trim().replaceFirst('#', '');
  if (hex.length != 6) return null;
  final rgb = int.tryParse(hex, radix: 16);
  return rgb == null || rgb < 0 ? null : Color(0xFF000000 | rgb);
}

String accentHex(Color color) =>
    '#${(color.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}';

Future<void> loadAppearance() async {
  final values = await Future.wait([
    methods.loadProperty(k: _simpleKey),
    methods.loadProperty(k: _reduceKey),
    methods.loadProperty(k: _accentKey),
    methods.loadProperty(k: _pureBlackKey),
  ]);
  _appearance = AppAppearanceTheme(
    simpleMode: values[0] == 'true',
    reduceAnimations: values[1] == 'true',
    accentColor: _decodeAccent(values[2]),
    pureBlackDarkMode: values[3] == 'true',
  );
}

Future<void> saveSimpleMode(bool value) async {
  await methods.saveProperty(k: _simpleKey, v: value.toString());
  _appearance = _appearance.copyWith(simpleMode: value);
}

Future<void> saveReduceAnimations(bool value) async {
  await methods.saveProperty(k: _reduceKey, v: value.toString());
  _appearance = _appearance.copyWith(reduceAnimations: value);
}

Future<void> savePureBlackDarkMode(bool value) async {
  await methods.saveProperty(k: _pureBlackKey, v: value.toString());
  _appearance = _appearance.copyWith(pureBlackDarkMode: value);
}

Future<void> saveAccentColor(Color? color) async {
  final opaque = color?.withAlpha(0xFF);
  await methods.saveProperty(
    k: _accentKey,
    v: opaque == null ? '' : accentHex(opaque),
  );
  _appearance = AppAppearanceTheme(
    simpleMode: _appearance.simpleMode,
    reduceAnimations: _appearance.reduceAnimations,
    accentColor: opaque,
    pureBlackDarkMode: _appearance.pureBlackDarkMode,
  );
}
