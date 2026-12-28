import 'package:flutter/material.dart';

import '../basic/methods.dart';
import 'reader_direction.dart';

enum ReaderType {
  webtoon,
  gallery,
  webToonFreeZoom,
  twoPageGallery,
  autoTwoPageGallery,
}

/// Resolves [configuredType] to a concrete viewer mode for [viewportSize].
/// When [ReaderType.autoTwoPageGallery] is selected, wide viewports
/// (`width > height`) activate two-page spreads and portrait/square viewports
/// activate single-page gallery mode.
ReaderType resolveConcreteReaderType(
  ReaderType configuredType,
  Size viewportSize,
) {
  if (configuredType != ReaderType.autoTwoPageGallery) {
    return configuredType;
  }
  return viewportSize.width > viewportSize.height
      ? ReaderType.twoPageGallery
      : ReaderType.gallery;
}

const legacyReaderTypePropertyName = "readerType";

String readerTypePropertyKey(ReaderDirection direction) {
  return "readerType.${direction.name}";
}

ReaderType defaultReaderTypeForDirection(ReaderDirection direction) {
  switch (direction) {
    case ReaderDirection.topToBottom:
      return ReaderType.webtoon;
    case ReaderDirection.leftToRight:
    case ReaderDirection.rightToLeft:
      return ReaderType.gallery;
  }
}

final Map<ReaderDirection, ReaderType> _readerTypesByDirection = {};
final ValueNotifier<int> readerTypeVersionNotifier = ValueNotifier<int>(0);

ReaderType? tryParseReaderType(String valueForm) {
  for (var value in ReaderType.values) {
    if (value.toString() == valueForm) {
      return value;
    }
  }
  return null;
}

Future<void> initReaderType() async {
  final loaded = <ReaderDirection, ReaderType>{};
  for (final direction in ReaderDirection.values) {
    final raw = await methods.loadProperty(k: readerTypePropertyKey(direction));
    final parsed = tryParseReaderType(raw);
    if (parsed != null) {
      loaded[direction] = parsed;
    }
  }

  final legacyRaw = await methods.loadProperty(k: legacyReaderTypePropertyName);
  final legacyType = tryParseReaderType(legacyRaw);
  if (legacyType != null) {
    if (loaded.isEmpty) {
      final legacyDirection = await loadStoredReaderDirection();
      loaded[legacyDirection] = legacyType;
      await methods.saveProperty(
        k: readerTypePropertyKey(legacyDirection),
        v: "$legacyType",
      );
    }
    await methods.saveProperty(k: legacyReaderTypePropertyName, v: "");
  }

  _readerTypesByDirection
    ..clear()
    ..addAll(loaded);
  readerTypeVersionNotifier.value++;
}

ReaderType readerTypeForDirection(ReaderDirection direction) {
  return _readerTypesByDirection[direction] ??
      defaultReaderTypeForDirection(direction);
}

bool hasExplicitReaderTypeForDirection(ReaderDirection direction) {
  return _readerTypesByDirection.containsKey(direction);
}

ReaderType get currentReaderType =>
    readerTypeForDirection(currentReaderDirection);

Future<void> setReaderTypeForDirection(
  ReaderDirection direction,
  ReaderType type,
) async {
  await methods.saveProperty(k: readerTypePropertyKey(direction), v: "$type");
  _readerTypesByDirection[direction] = type;
  readerTypeVersionNotifier.value++;
}

Future<void> setReaderType(ReaderType type) async {
  await setReaderTypeForDirection(currentReaderDirection, type);
}

String readerTypeName(ReaderType type, BuildContext context) {
  switch (type) {
    case ReaderType.webtoon:
      return "连续滚动";
    case ReaderType.gallery:
      return "逐页翻页";
    case ReaderType.webToonFreeZoom:
      return "连续滚动（自由缩放）";
    case ReaderType.twoPageGallery:
      return "双页翻页";
    case ReaderType.autoTwoPageGallery:
      return "宽屏自动双页";
  }
}

String readerTypeDescription(ReaderType type, BuildContext context) {
  switch (type) {
    case ReaderType.webtoon:
      return "连续滚动，无页间隙";
    case ReaderType.gallery:
      return "相册逐页翻页，允许黑边";
    case ReaderType.webToonFreeZoom:
      return "连续滚动，支持自由缩放";
    case ReaderType.twoPageGallery:
      return "双页逐页翻页";
    case ReaderType.autoTwoPageGallery:
      return "横屏或展开宽屏时自动双页，竖屏时自动单页";
  }
}

Future<ReaderType?> pickReaderType(
  BuildContext context, {
  ReaderDirection? direction,
}) {
  final resolvedDirection = direction ?? currentReaderDirection;
  return showDialog<ReaderType>(
    context: context,
    builder: (BuildContext dialogContext) {
      final subtitleStyle = Theme.of(
        dialogContext,
      ).textTheme.bodySmall?.copyWith(color: Theme.of(dialogContext).hintColor);
      return SimpleDialog(
        title: Text(
          "请选择阅读模式（${readerDirectionName(resolvedDirection, dialogContext)}）",
        ),
        children: ReaderType.values
            .map(
              (element) => SimpleDialogOption(
                onPressed: () {
                  Navigator.of(dialogContext).pop(element);
                },
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(readerTypeName(element, dialogContext)),
                    const SizedBox(height: 2),
                    Text(
                      readerTypeDescription(element, dialogContext),
                      style: subtitleStyle,
                    ),
                  ],
                ),
              ),
            )
            .toList(),
      );
    },
  );
}

Future<void> chooseReaderType(BuildContext context) async {
  final direction = currentReaderDirection;
  final newReaderType = await pickReaderType(context, direction: direction);
  if (newReaderType != null) {
    await setReaderTypeForDirection(direction, newReaderType);
  }
}

const Key settingsReaderTypeKey = ValueKey<String>('settings_reader_type');

Widget readerTypeSetting() {
  return ValueListenableBuilder<ReaderDirection>(
    valueListenable: readerDirectionNotifier,
    builder: (BuildContext context, ReaderDirection direction, Widget? _) {
      return ValueListenableBuilder<int>(
        valueListenable: readerTypeVersionNotifier,
        builder: (BuildContext context, int _, Widget? _) {
          final type = readerTypeForDirection(direction);
          return ListTile(
            key: settingsReaderTypeKey,
            title: const Text('阅读模式'),
            subtitle: Text(readerTypeName(type, context)),
            onTap: () => chooseReaderType(context),
          );
        },
      );
    },
  );
}
