import 'package:flutter/material.dart';

import '../basic/methods.dart';
import 'enum_config_helper.dart';
import 'reader_direction.dart';

const _readerZoomMinPropertyName = "readerZoomMinScale";
const _readerZoomMaxPropertyName = "readerZoomMaxScale";
const _readerZoomDoubleTapPropertyName = "readerZoomDoubleTapScale";
const readerScaleTypePropertyName = "readerScaleType";
const readerZoomStartPropertyName = "readerZoomStart";
const readerNavigatePanPropertyName = "readerNavigatePan";
const readerLandscapeZoomPropertyName = "readerLandscapeZoom";

enum ReaderScaleType {
  fitScreen,
  fitWidth,
  fitHeight,
  smartFit,
  originalSize,
  stretch,
}

enum ReaderZoomStart { automatic, left, right, center }

late double _readerZoomMinScale;
late double _readerZoomMaxScale;
late double _readerZoomDoubleTapScale;

final ValueNotifier<ReaderScaleType> readerScaleTypeNotifier =
    ValueNotifier<ReaderScaleType>(ReaderScaleType.fitScreen);
final ValueNotifier<ReaderZoomStart> readerZoomStartNotifier =
    ValueNotifier<ReaderZoomStart>(ReaderZoomStart.automatic);
final ValueNotifier<bool> readerNavigatePanNotifier = ValueNotifier<bool>(true);
final ValueNotifier<bool> readerLandscapeZoomNotifier = ValueNotifier<bool>(
  true,
);

double get readerZoomMinScale => _readerZoomMinScale;
double get readerZoomMaxScale => _readerZoomMaxScale;
double get readerZoomDoubleTapScale => _readerZoomDoubleTapScale;
ReaderScaleType get currentReaderScaleType => readerScaleTypeNotifier.value;
ReaderZoomStart get currentReaderZoomStart => readerZoomStartNotifier.value;
bool get currentReaderNavigatePan => readerNavigatePanNotifier.value;
bool get currentReaderLandscapeZoom => readerLandscapeZoomNotifier.value;

String readerScaleTypeName(ReaderScaleType type) {
  switch (type) {
    case ReaderScaleType.fitScreen:
      return '适应屏幕';
    case ReaderScaleType.fitWidth:
      return '适应宽度';
    case ReaderScaleType.fitHeight:
      return '适应高度';
    case ReaderScaleType.smartFit:
      return '智能适应';
    case ReaderScaleType.originalSize:
      return '原始尺寸';
    case ReaderScaleType.stretch:
      return '拉伸填充';
  }
}

/// Returns whether [type] uses [ReaderZoomStart] for initial pan alignment.
/// `fitScreen` uses zoom start only when [landscapeZoom] is enabled for wide
/// spreads; `stretch` always fills the viewport and ignores zoom start.
bool readerScaleTypeUsesZoomStart(
  ReaderScaleType type, {
  bool landscapeZoom = false,
}) {
  switch (type) {
    case ReaderScaleType.fitScreen:
      return landscapeZoom;
    case ReaderScaleType.stretch:
      return false;
    case ReaderScaleType.fitWidth:
    case ReaderScaleType.fitHeight:
    case ReaderScaleType.smartFit:
    case ReaderScaleType.originalSize:
      return true;
  }
}

String readerZoomStartInactiveReason(ReaderScaleType type) {
  return '当前缩放方式（${readerScaleTypeName(type)}）会完整显示整页，无需设置起始位置';
}

String readerZoomStartName(ReaderZoomStart start) {
  switch (start) {
    case ReaderZoomStart.automatic:
      return '自动';
    case ReaderZoomStart.left:
      return '左侧';
    case ReaderZoomStart.right:
      return '右侧';
    case ReaderZoomStart.center:
      return '居中';
  }
}

/// Resolves [ReaderZoomStart.automatic] using [direction]:
/// `rightToLeft` -> [ReaderZoomStart.right],
/// `leftToRight` -> [ReaderZoomStart.left],
/// `topToBottom` -> [ReaderZoomStart.center].
ReaderZoomStart resolveEffectiveZoomStart(
  ReaderZoomStart zoomStart,
  ReaderDirection direction,
) {
  if (zoomStart != ReaderZoomStart.automatic) {
    return zoomStart;
  }
  switch (direction) {
    case ReaderDirection.rightToLeft:
      return ReaderZoomStart.right;
    case ReaderDirection.leftToRight:
      return ReaderZoomStart.left;
    case ReaderDirection.topToBottom:
      return ReaderZoomStart.center;
  }
}

Future<void> initReaderZoomScale() async {
  _readerZoomMinScale =
      double.tryParse(
        await methods.loadProperty(k: _readerZoomMinPropertyName),
      ) ??
      1.0;
  _readerZoomMaxScale =
      double.tryParse(
        await methods.loadProperty(k: _readerZoomMaxPropertyName),
      ) ??
      2.0;
  _readerZoomDoubleTapScale =
      double.tryParse(
        await methods.loadProperty(k: _readerZoomDoubleTapPropertyName),
      ) ??
      2.0;
  readerScaleTypeNotifier.value = parseEnumValue(
    await methods.loadProperty(k: readerScaleTypePropertyName),
    ReaderScaleType.values,
    ReaderScaleType.fitScreen,
  );
  readerZoomStartNotifier.value = parseEnumValue(
    await methods.loadProperty(k: readerZoomStartPropertyName),
    ReaderZoomStart.values,
    ReaderZoomStart.automatic,
  );
  final rawNavigatePan = await methods.loadProperty(
    k: readerNavigatePanPropertyName,
  );
  readerNavigatePanNotifier.value = rawNavigatePan != 'false';
  final rawLandscapeZoom = await methods.loadProperty(
    k: readerLandscapeZoomPropertyName,
  );
  readerLandscapeZoomNotifier.value = rawLandscapeZoom != 'false';
}

Future<void> setReaderZoomMinScale(double value) async {
  _readerZoomMinScale = value;
  await methods.saveProperty(
    k: _readerZoomMinPropertyName,
    v: value.toStringAsFixed(1),
  );
}

Future<void> setReaderZoomMaxScale(double value) async {
  _readerZoomMaxScale = value;
  await methods.saveProperty(
    k: _readerZoomMaxPropertyName,
    v: value.toStringAsFixed(1),
  );
}

Future<void> setReaderZoomDoubleTapScale(double value) async {
  _readerZoomDoubleTapScale = value;
  await methods.saveProperty(
    k: _readerZoomDoubleTapPropertyName,
    v: value.toStringAsFixed(1),
  );
}

Future<void> setReaderScaleType(ReaderScaleType type) async {
  readerScaleTypeNotifier.value = type;
  await methods.saveProperty(k: readerScaleTypePropertyName, v: '$type');
}

Future<void> setReaderZoomStart(ReaderZoomStart start) async {
  readerZoomStartNotifier.value = start;
  await methods.saveProperty(k: readerZoomStartPropertyName, v: '$start');
}

Future<void> setReaderNavigatePan(bool value) async {
  readerNavigatePanNotifier.value = value;
  await methods.saveProperty(k: readerNavigatePanPropertyName, v: '$value');
}

Future<void> setReaderLandscapeZoom(bool value) async {
  readerLandscapeZoomNotifier.value = value;
  await methods.saveProperty(k: readerLandscapeZoomPropertyName, v: '$value');
}

Future<void> chooseReaderScaleType(BuildContext context) async {
  await chooseAndSaveEnumConfig<ReaderScaleType>(
    context,
    title: '选择翻页缩放方式',
    propertyKey: readerScaleTypePropertyName,
    values: ReaderScaleType.values,
    labelBuilder: readerScaleTypeName,
    currentValue: currentReaderScaleType,
    onSelected: (target) => readerScaleTypeNotifier.value = target,
  );
}

Future<void> chooseReaderZoomStart(BuildContext context) async {
  await chooseAndSaveEnumConfig<ReaderZoomStart>(
    context,
    title: '选择缩放起始位置',
    propertyKey: readerZoomStartPropertyName,
    values: ReaderZoomStart.values,
    labelBuilder: readerZoomStartName,
    currentValue: currentReaderZoomStart,
    onSelected: (target) => readerZoomStartNotifier.value = target,
  );
}

Widget readerScaleTypeSetting() {
  return ValueListenableBuilder<ReaderScaleType>(
    valueListenable: readerScaleTypeNotifier,
    builder: (BuildContext context, ReaderScaleType scaleType, Widget? _) {
      return ListTile(
        title: const Text('翻页缩放方式'),
        subtitle: Text(readerScaleTypeName(scaleType)),
        onTap: () => chooseReaderScaleType(context),
      );
    },
  );
}

Widget readerZoomStartSetting() {
  return AnimatedBuilder(
    animation: Listenable.merge(<Listenable>[
      readerScaleTypeNotifier,
      readerZoomStartNotifier,
      readerLandscapeZoomNotifier,
    ]),
    builder: (BuildContext context, Widget? _) {
      final scaleType = readerScaleTypeNotifier.value;
      final zoomStart = readerZoomStartNotifier.value;
      final enabled = readerScaleTypeUsesZoomStart(
        scaleType,
        landscapeZoom: readerLandscapeZoomNotifier.value,
      );
      return ListTile(
        key: const ValueKey<String>('settings_reader_zoom_start'),
        enabled: enabled,
        title: const Text('缩放起始位置'),
        subtitle: enabled
            ? Text(readerZoomStartName(zoomStart))
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(readerZoomStartName(zoomStart)),
                  Text(readerZoomStartInactiveReason(scaleType)),
                ],
              ),
        onTap: enabled ? () => chooseReaderZoomStart(context) : null,
      );
    },
  );
}

Widget readerLandscapeZoomSetting() {
  return ValueListenableBuilder<bool>(
    valueListenable: readerLandscapeZoomNotifier,
    builder: (BuildContext context, bool landscapeZoom, Widget? _) {
      return SwitchListTile.adaptive(
        key: const ValueKey<String>('settings_reader_landscape_zoom'),
        title: const Text('宽图自动缩放'),
        subtitle: const Text('在适应屏幕模式下，自动将宽图放大至视口高度并按缩放起始位置对齐'),
        value: landscapeZoom,
        onChanged: (value) async {
          await setReaderLandscapeZoom(value);
        },
      );
    },
  );
}

Widget readerNavigatePanSetting() {
  return ValueListenableBuilder<bool>(
    valueListenable: readerNavigatePanNotifier,
    builder: (BuildContext context, bool navigatePan, Widget? _) {
      return SwitchListTile.adaptive(
        key: const ValueKey<String>('settings_reader_navigate_pan'),
        title: const Text('缩放时先平移再翻页'),
        subtitle: const Text('点击翻页区域或按音量键时，先平移浏览当前缩放页面，到达边缘后再翻页'),
        value: navigatePan,
        onChanged: (value) async {
          await setReaderNavigatePan(value);
        },
      );
    },
  );
}

void resetReaderScaleConfigForTest() {
  readerScaleTypeNotifier.value = ReaderScaleType.fitScreen;
  readerZoomStartNotifier.value = ReaderZoomStart.automatic;
  readerNavigatePanNotifier.value = true;
  readerLandscapeZoomNotifier.value = true;
}
