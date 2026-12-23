import 'package:flutter/material.dart';

import '../basic/commons.dart';
import '../basic/methods.dart';

const readerBackgroundProperty = 'readerBackgroundColor';

enum ReaderBackgroundColor { black, gray, white, automatic }

const Color readerBackgroundGrayColor = Color(0xFF202125);

/// Persistent reader canvas background preference. Defaults to black to
/// preserve pre-existing behavior.
final ValueNotifier<ReaderBackgroundColor> readerBackgroundNotifier =
    ValueNotifier<ReaderBackgroundColor>(ReaderBackgroundColor.black);

ReaderBackgroundColor get currentReaderBackground =>
    readerBackgroundNotifier.value;

String readerBackgroundName(ReaderBackgroundColor mode) {
  switch (mode) {
    case ReaderBackgroundColor.black:
      return '纯黑';
    case ReaderBackgroundColor.gray:
      return '灰色';
    case ReaderBackgroundColor.white:
      return '纯白';
    case ReaderBackgroundColor.automatic:
      return '跟随主题';
  }
}

Color resolveReaderBackgroundColor(
  BuildContext context, [
  ReaderBackgroundColor? mode,
]) {
  switch (mode ?? readerBackgroundNotifier.value) {
    case ReaderBackgroundColor.black:
      return Colors.black;
    case ReaderBackgroundColor.gray:
      return readerBackgroundGrayColor;
    case ReaderBackgroundColor.white:
      return Colors.white;
    case ReaderBackgroundColor.automatic:
      return Theme.of(context).scaffoldBackgroundColor;
  }
}

/// Adaptive contrast tokens derived from the resolved reader canvas background.
@immutable
class ReaderCanvasPalette {
  final Color background;
  final Brightness brightness;
  final Color foreground;
  final Color mutedForeground;
  final Color surface;
  final Color border;
  final Color placeholderForeground;
  final Color placeholderSurface;

  const ReaderCanvasPalette({
    required this.background,
    required this.brightness,
    required this.foreground,
    required this.mutedForeground,
    required this.surface,
    required this.border,
    required this.placeholderForeground,
    required this.placeholderSurface,
  });

  factory ReaderCanvasPalette.fromBackground(Color background) {
    final brightness = ThemeData.estimateBrightnessForColor(background);
    if (brightness == Brightness.light) {
      return ReaderCanvasPalette(
        background: background,
        brightness: Brightness.light,
        foreground: const Color(0xFF1F2329),
        mutedForeground: const Color(0xFF4B5563),
        surface: const Color(0xFFF2F4F7),
        border: const Color(0xFFD0D5DD),
        placeholderForeground: const Color(0xFF4B5563),
        placeholderSurface: const Color(0x14000000),
      );
    }
    return ReaderCanvasPalette(
      background: background,
      brightness: Brightness.dark,
      foreground: Colors.white,
      mutedForeground: Colors.white70,
      surface: const Color(0xFF26272B),
      border: const Color(0x33FFFFFF),
      placeholderForeground: const Color(0xFF9E9E9E),
      placeholderSurface: const Color(0x18FFFFFF),
    );
  }

  bool get isLight => brightness == Brightness.light;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ReaderCanvasPalette &&
          background == other.background &&
          brightness == other.brightness &&
          foreground == other.foreground &&
          mutedForeground == other.mutedForeground &&
          surface == other.surface &&
          border == other.border &&
          placeholderForeground == other.placeholderForeground &&
          placeholderSurface == other.placeholderSurface;

  @override
  int get hashCode => Object.hash(
    background,
    brightness,
    foreground,
    mutedForeground,
    surface,
    border,
    placeholderForeground,
    placeholderSurface,
  );
}

/// Provides [ReaderCanvasPalette] to the comic reader subtree so controls and
/// placeholders adapt cleanly to light and dark reader canvases.
class ReaderCanvasScope extends InheritedWidget {
  final ReaderCanvasPalette palette;

  const ReaderCanvasScope({
    super.key,
    required this.palette,
    required super.child,
  });

  static ReaderCanvasPalette? maybeOf(BuildContext context) {
    return context
        .dependOnInheritedWidgetOfExactType<ReaderCanvasScope>()
        ?.palette;
  }

  @override
  bool updateShouldNotify(ReaderCanvasScope oldWidget) {
    return palette != oldWidget.palette;
  }
}

ReaderBackgroundColor _readerBackgroundFromString(String raw) {
  for (final value in ReaderBackgroundColor.values) {
    if (value.name == raw || value.toString() == raw) {
      return value;
    }
  }
  return ReaderBackgroundColor.black;
}

Future<void> initReaderBackground() async {
  final raw = await methods.loadProperty(k: readerBackgroundProperty);
  if (raw.isEmpty) {
    readerBackgroundNotifier.value = ReaderBackgroundColor.black;
  } else {
    readerBackgroundNotifier.value = _readerBackgroundFromString(raw);
  }
}

Future<void> setReaderBackground(ReaderBackgroundColor value) async {
  readerBackgroundNotifier.value = value;
  await methods.saveProperty(k: readerBackgroundProperty, v: value.name);
}

Future<void> chooseReaderBackground(BuildContext context) async {
  final Map<String, ReaderBackgroundColor> map = {};
  for (final element in ReaderBackgroundColor.values) {
    map[readerBackgroundName(element)] = element;
  }
  final selected = await chooseMapDialog<ReaderBackgroundColor>(
    context,
    values: map,
    title: '请选择阅读背景颜色',
  );
  if (selected != null) {
    await setReaderBackground(selected);
  }
}

Widget readerBackgroundSetting() {
  return ValueListenableBuilder<ReaderBackgroundColor>(
    valueListenable: readerBackgroundNotifier,
    builder:
        (BuildContext context, ReaderBackgroundColor value, Widget? child) {
          return ListTile(
            key: const ValueKey<String>('settings_reader_background'),
            title: const Text('阅读背景颜色'),
            subtitle: Text(readerBackgroundName(value)),
            onTap: () async {
              await chooseReaderBackground(context);
            },
          );
        },
  );
}
