import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import '../../configs/content_convert.dart' show CcBuilder, ccConvert;

const Key comicDetailOverviewMetadataKey = Key(
  'COMIC_DETAIL_OVERVIEW_METADATA',
);
const Key comicDetailOverviewCategoryRowKey = Key(
  'COMIC_DETAIL_OVERVIEW_CATEGORY_ROW',
);
const Key comicDetailOverviewChapterRowKey = Key(
  'COMIC_DETAIL_OVERVIEW_CHAPTER_ROW',
);
const Key comicDetailOverviewFavoriteRowKey = Key(
  'COMIC_DETAIL_OVERVIEW_FAVORITE_ROW',
);
const Key comicDetailOverviewJmIdChipKey = Key(
  'COMIC_DETAIL_OVERVIEW_JM_ID_CHIP',
);

const double _defaultCoverAspectRatio = 4.0 / 3.0;
const double _minCoverAspectRatio = 1.12;
const double _maxCoverAspectRatio = 1.60;
const double _minTitleFontSize = 15.0;
const double _titleLineHeightFactor = 1.35;

/// Moderate responsive cover width shared by loading and loaded detail headers.
///
/// Uses 41% of [Size.shortestSide] (within 39–44% on 320–430dp Android screens)
/// and caps large displays at 220dp so metadata beside the cover and the first
/// 3-column preview row below stay readable without crowding.
double detailCoverWidth(Size size) {
  final shortest = size.shortestSide;
  if (!shortest.isFinite || shortest <= 0) {
    return 0;
  }
  return math.min(shortest * 0.41, 220.0);
}

final RegExp _whitespacePattern = RegExp(r'\s+');
final RegExp _categoryPrefixPattern = RegExp(
  r'^(?:分類|分类|類別|类别|類型|类型)(?:\s*[：:]\s*|\s+)',
);
final RegExp _chapterPrefixPattern = RegExp(
  r'^(?:章節數|章节数|章節|章节|章數|章数|話數|话数|集數|集数)(?:\s*[：:]\s*|\s+(?=\d))',
);
final RegExp _favoritePrefixPattern = RegExp(
  r'^(?:收藏人數|收藏人数|收藏次數|收藏次数|收藏數|收藏数|收藏量|收藏)(?:\s*[：:]\s*|\s+(?=\d))',
);
// A labeled action or login prompt is not a favorite count.
final RegExp _favoriteCountPattern = RegExp(
  r'^\d+(?:[,，]\d{3})*(?:\.\d+)?\s*(?:[万萬亿億kK]\s*)?(?:人|次)?$',
);
final RegExp _pageCountPrefixPattern = RegExp(
  r'^(?:頁數|页数)(?:\s*[：:]\s*|\s+(?=\d))',
);
final RegExp _bareFavoriteActionPattern = RegExp(
  r'^(?:我的)?(?:加入|取消|移除|前往|管理)?收藏(?:夾|夹|中|管理)?$',
);
final RegExp _keyValuePattern = RegExp(
  r'^([^：:\d/\s][^：:/]{0,5})\s*[：:]\s*(?!//)(.*)$',
);

const Map<String, String> _dedupCharMap = <String, String>{
  '／': '/',
  '：': ':',
  '＆': '&',
  '（': '(',
  '）': ')',
  '誌': '志',
  '漢': '汉',
  '單': '单',
  '雜': '杂',
  '畫': '画',
  '圖': '图',
  '寫': '写',
  '韓': '韩',
  '語': '语',
  '話': '话',
  '頁': '页',
  '數': '数',
  '節': '节',
  '類': '类',
  '別': '别',
  '體': '体',
  '時': '时',
  '間': '间',
  '狀': '状',
  '態': '态',
  '連': '连',
  '載': '载',
  '長': '长',
  '標': '标',
  '籤': '签',
  '編': '编',
  '號': '号',
  '資': '资',
  '訊': '讯',
  '點': '点',
  '擊': '击',
};

class _OverviewMetaItem {
  const _OverviewMetaItem({this.label, required this.value, this.rowKey});

  final String? label;
  final String value;
  final Key? rowKey;
}

String _normalizeSpace(String raw) =>
    raw.replaceAll(_whitespacePattern, ' ').trim();

String _stripPrefixLoop(String input, RegExp pattern) {
  var current = input;
  for (var i = 0; i < 4; i++) {
    final match = pattern.firstMatch(current);
    if (match == null) break;
    current = current.substring(match.end).trim();
  }
  return current;
}

String _dedupToken(String raw) {
  final buffer = StringBuffer();
  for (final rune in raw.trim().toLowerCase().runes) {
    final ch = String.fromCharCode(rune);
    if (_whitespacePattern.hasMatch(ch)) continue;
    buffer.write(_dedupCharMap[ch] ?? ch);
  }
  return buffer.toString();
}

List<_OverviewMetaItem> _resolveMetadataItems(
  List<String> labels,
  int chapterCount,
) {
  String? category;
  String? chapter;
  String? favorite;
  var hasPageCount = false;

  final pendingExtras = <({String? label, String value})>[];

  for (final raw in labels) {
    final cleaned = _normalizeSpace(raw);
    if (cleaned.isEmpty || _bareFavoriteActionPattern.hasMatch(cleaned)) {
      continue;
    }

    if (_categoryPrefixPattern.hasMatch(cleaned)) {
      final value = _stripPrefixLoop(cleaned, _categoryPrefixPattern);
      if (value.isNotEmpty && category == null) {
        category = value;
      }
      continue;
    }

    if (_chapterPrefixPattern.hasMatch(cleaned)) {
      final value = _stripPrefixLoop(cleaned, _chapterPrefixPattern);
      if (value.isNotEmpty && chapter == null) {
        chapter = value;
      }
      continue;
    }

    if (_favoritePrefixPattern.hasMatch(cleaned)) {
      final value = _stripPrefixLoop(cleaned, _favoritePrefixPattern);
      if (_favoriteCountPattern.hasMatch(value) && favorite == null) {
        favorite = value;
      }
      continue;
    }

    if (_pageCountPrefixPattern.hasMatch(cleaned)) {
      final value = _stripPrefixLoop(cleaned, _pageCountPrefixPattern);
      if (value.isNotEmpty && !hasPageCount) {
        hasPageCount = true;
        pendingExtras.add((label: '页数', value: value));
      }
      continue;
    }

    final kv = _keyValuePattern.firstMatch(cleaned);
    if (kv != null) {
      final key = _normalizeSpace(kv.group(1)!);
      final value = _normalizeSpace(kv.group(2)!);
      if (key.isNotEmpty && value.isNotEmpty) {
        pendingExtras.add((label: key, value: value));
      }
      continue;
    }

    pendingExtras.add((label: null, value: cleaned));
  }

  if (chapter == null && chapterCount > 0) {
    chapter = '$chapterCount 话';
  }

  final items = <_OverviewMetaItem>[
    if (category != null)
      _OverviewMetaItem(
        label: '分类',
        value: category,
        rowKey: comicDetailOverviewCategoryRowKey,
      ),
    if (chapter != null)
      _OverviewMetaItem(
        label: '章节',
        value: chapter,
        rowKey: comicDetailOverviewChapterRowKey,
      ),
    if (favorite != null)
      _OverviewMetaItem(
        label: '收藏',
        value: favorite,
        rowKey: comicDetailOverviewFavoriteRowKey,
      ),
  ];

  final seenSlotValues = <String>{
    if (category != null) _dedupToken(category),
    if (chapter != null) _dedupToken(chapter),
    if (favorite != null) _dedupToken(favorite),
  };
  for (final extra in pendingExtras) {
    if (extra.label != null) {
      seenSlotValues.add(_dedupToken(extra.value));
    }
  }

  final seenKeyedExtras = <String>{};
  final seenStandaloneExtras = <String>{};
  for (final extra in pendingExtras) {
    final valueToken = _dedupToken(extra.value);
    if (valueToken.isEmpty) continue;
    final label = extra.label;
    if (label != null) {
      final pairToken = '${_dedupToken(label)}=$valueToken';
      if (seenKeyedExtras.add(pairToken)) {
        items.add(_OverviewMetaItem(label: label, value: extra.value));
      }
    } else {
      if (!seenSlotValues.contains(valueToken) &&
          seenStandaloneExtras.add(valueToken)) {
        items.add(_OverviewMetaItem(value: extra.value));
      }
    }
  }

  return items;
}

/// Places detail title, grouped metadata, and uploader beside an adaptive
/// bottom-aligned cover when both fit, stacking cleanly under extreme
/// accessibility text scales.
final RegExp _jmNumericIdPattern = RegExp(r'^[1-9]\d{0,9}$');

class ComicDetailOverview extends StatelessWidget {
  const ComicDetailOverview({
    super.key,
    required this.coverWidth,
    required this.cover,
    required this.title,
    this.uploader,
    this.labels = const <String>[],
    this.chapterCount = 0,
    this.jmId,
    this.onCopyJmId,
    this.reserveJmIdSlot = false,
  });

  final double coverWidth;
  final Widget cover;
  final Widget title;
  final Widget? uploader;
  final List<String> labels;
  final int chapterCount;
  final String? jmId;
  final VoidCallback? onCopyJmId;
  final bool reserveJmIdSlot;

  String? get _normalizedJmId {
    final trimmed = jmId?.trim();
    if (trimmed == null || !_jmNumericIdPattern.hasMatch(trimmed)) {
      return null;
    }
    return trimmed;
  }

  Future<void> _defaultCopyJmId(BuildContext context, String id) async {
    final text = 'JM$id';
    var copied = false;
    try {
      await Clipboard.setData(ClipboardData(text: text));
      copied = true;
    } on PlatformException {
      // The clipboard was unavailable.
    } on MissingPluginException {
      // This platform does not support the clipboard.
    }
    if (!context.mounted || ModalRoute.of(context)?.isCurrent == false) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 2),
        content: Text(copied ? '已复制 $text' : '无法复制 JM 号'),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scaler = MediaQuery.textScalerOf(context);
    final textDirection = Directionality.of(context);
    final items = _resolveMetadataItems(labels, chapterCount);
    final validJmId = _normalizedJmId;
    final showJmIdStrip =
        validJmId != null || (reserveJmIdSlot && jmId == null);
    final minTitleLineHeight =
        scaler.scale(_minTitleFontSize) * _titleLineHeightFactor;
    return LayoutBuilder(
      builder: (context, constraints) {
        const gap = 12.0;
        final maxWidth = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : coverWidth;
        final inset = math.min(
          16.0,
          math.max(0.0, (maxWidth - coverWidth) / 2),
        );
        final innerWidth = math.max(0.0, maxWidth - 2 * inset);
        final effectiveCoverWidth = math.max(
          0.0,
          math.min(coverWidth, innerWidth),
        );
        final sideWidth = innerWidth - effectiveCoverWidth - gap;
        final minimumMetadataWidth = math.max(
          108.0,
          math.max(scaler.scale(18) * 5, scaler.scale(12) * 5 + 38),
        );
        final uploader = this.uploader;
        final Widget? metadataWidget = items.isNotEmpty
            ? _OverviewMetadataGroup(
                items: items,
                availableWidth:
                    effectiveCoverWidth > 0 && sideWidth >= minimumMetadataWidth
                    ? sideWidth
                    : innerWidth,
              )
            : null;
        final header = _OverviewHeaderLayout(
          coverWidth: effectiveCoverWidth,
          gap: gap,
          minimumMetadataWidth: minimumMetadataWidth,
          minTitleLineHeight: minTitleLineHeight,
          textDirection: textDirection,
          children: [
            _OverviewSlotWidget(slot: _OverviewSlot.cover, child: cover),
            _OverviewSlotWidget(slot: _OverviewSlot.title, child: title),
            if (metadataWidget != null)
              _OverviewSlotWidget(
                slot: _OverviewSlot.metadata,
                child: metadataWidget,
              ),
            if (uploader != null)
              _OverviewSlotWidget(
                slot: _OverviewSlot.uploader,
                child: uploader,
              ),
          ],
        );
        final Widget content;
        if (showJmIdStrip) {
          content = Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              header,
              ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 180),
                    switchInCurve: Curves.easeOut,
                    switchOutCurve: Curves.easeIn,
                    layoutBuilder: (currentChild, previousChildren) => Stack(
                      alignment: AlignmentDirectional.centerStart,
                      children: <Widget>[...previousChildren, ?currentChild],
                    ),
                    child: validJmId != null
                        ? _JmIdCopyChip(
                            key: ValueKey<String>('jm-chip-$validJmId'),
                            jmId: validJmId,
                            onCopy:
                                onCopyJmId ??
                                () => _defaultCopyJmId(context, validJmId),
                          )
                        : const SizedBox(
                            key: ValueKey<String>('jm-chip-placeholder'),
                            height: 48,
                          ),
                  ),
                ),
              ),
            ],
          );
        } else {
          content = header;
        }
        return Padding(
          padding: EdgeInsets.fromLTRB(inset, 16, inset, 0),
          child: content,
        );
      },
    );
  }
}

class _JmIdCopyChip extends StatelessWidget {
  const _JmIdCopyChip({super.key, required this.jmId, required this.onCopy});

  final String jmId;
  final VoidCallback onCopy;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final onSurface = theme.colorScheme.onSurface;
    final fillColor = onSurface.withValues(alpha: isDark ? 0.08 : 0.05);
    final borderColor = onSurface.withValues(alpha: isDark ? 0.16 : 0.12);
    final textColor = onSurface.withValues(alpha: isDark ? 0.86 : 0.80);
    final label = 'JM$jmId';
    return Semantics(
      button: true,
      label: '复制 $label',
      onTap: onCopy,
      onLongPress: onCopy,
      child: Tooltip(
        message: '复制 JM 号',
        child: Material(
          key: comicDetailOverviewJmIdChipKey,
          type: MaterialType.transparency,
          child: InkWell(
            onTap: onCopy,
            onLongPress: onCopy,
            borderRadius: BorderRadius.circular(18),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
              child: Center(
                widthFactor: 1.0,
                heightFactor: 1.0,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: fillColor,
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(color: borderColor),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 5,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Flexible(
                          child: Text(
                            label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              height: 1.25,
                              fontWeight: FontWeight.w500,
                              color: textColor,
                            ),
                          ),
                        ),
                        const SizedBox(width: 4),
                        Icon(Icons.copy_rounded, size: 14, color: textColor),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _OverviewMetadataGroup extends StatelessWidget {
  const _OverviewMetadataGroup({
    required this.items,
    required this.availableWidth,
  });

  final List<_OverviewMetaItem> items;
  final double availableWidth;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final onSurface = theme.colorScheme.onSurface;
    final labelColor = onSurface.withValues(alpha: isDark ? 0.68 : 0.64);
    final valueColor = onSurface.withValues(alpha: isDark ? 0.92 : 0.90);
    final fillColor = onSurface.withValues(alpha: isDark ? 0.06 : 0.04);
    final borderColor = onSurface.withValues(alpha: isDark ? 0.12 : 0.08);
    final scaler = MediaQuery.textScalerOf(context);
    final innerWidth = math.max(0.0, availableWidth - 20);

    final keyStyle = TextStyle(
      fontSize: 12,
      height: 1.3,
      fontWeight: FontWeight.w400,
      color: labelColor,
    );
    final valueStyle = TextStyle(
      fontSize: 12,
      height: 1.3,
      fontWeight: FontWeight.w500,
      color: valueColor,
    );

    return CcBuilder(
      (_) => DecoratedBox(
        key: comicDetailOverviewMetadataKey,
        decoration: BoxDecoration(
          color: fillColor,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: borderColor),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < items.length; i++) ...[
                if (i > 0) const SizedBox(height: 3),
                _buildRow(
                  items[i],
                  scaler: scaler,
                  innerWidth: innerWidth,
                  keyStyle: keyStyle,
                  valueStyle: valueStyle,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildRow(
    _OverviewMetaItem item, {
    required TextScaler scaler,
    required double innerWidth,
    required TextStyle keyStyle,
    required TextStyle valueStyle,
  }) {
    final rawKey = item.label;
    final valueText = ccConvert(item.value);
    if (rawKey == null) {
      return MergeSemantics(
        key: item.rowKey,
        child: Text(valueText, style: valueStyle, softWrap: true),
      );
    }
    final keyText = ccConvert(rawKey);
    final keyCharCount = math.max(2, keyText.length);
    final stackThisRow = scaler.scale(12) * keyCharCount + 52 > innerWidth;
    if (stackThisRow) {
      return MergeSemantics(
        key: item.rowKey,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(keyText, style: keyStyle, softWrap: true),
            Text(valueText, style: valueStyle, softWrap: true),
          ],
        ),
      );
    }
    return MergeSemantics(
      key: item.rowKey,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(keyText, style: keyStyle),
          const SizedBox(width: 8),
          Expanded(child: Text(valueText, style: valueStyle, softWrap: true)),
        ],
      ),
    );
  }
}

enum _OverviewSlot { cover, title, metadata, uploader }

class _OverviewParentData extends ContainerBoxParentData<RenderBox> {
  _OverviewSlot? slot;
}

class _OverviewSlotWidget extends ParentDataWidget<_OverviewParentData> {
  const _OverviewSlotWidget({required this.slot, required super.child});

  final _OverviewSlot slot;

  @override
  void applyParentData(RenderObject renderObject) {
    final parentData = renderObject.parentData! as _OverviewParentData;
    if (parentData.slot != slot) {
      parentData.slot = slot;
      final targetParent = renderObject.parent;
      if (targetParent is RenderObject) {
        targetParent.markNeedsLayout();
      }
    }
  }

  @override
  Type get debugTypicalAncestorWidgetClass => _OverviewHeaderLayout;
}

class _OverviewHeaderLayout extends MultiChildRenderObjectWidget {
  const _OverviewHeaderLayout({
    required this.coverWidth,
    required this.gap,
    required this.minimumMetadataWidth,
    required this.minTitleLineHeight,
    required this.textDirection,
    required super.children,
  });

  final double coverWidth;
  final double gap;
  final double minimumMetadataWidth;
  final double minTitleLineHeight;
  final TextDirection textDirection;

  @override
  _RenderOverviewHeader createRenderObject(BuildContext context) {
    return _RenderOverviewHeader(
      coverWidth: coverWidth,
      gap: gap,
      minimumMetadataWidth: minimumMetadataWidth,
      minTitleLineHeight: minTitleLineHeight,
      textDirection: textDirection,
    );
  }

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderOverviewHeader renderObject,
  ) {
    renderObject
      ..coverWidth = coverWidth
      ..gap = gap
      ..minimumMetadataWidth = minimumMetadataWidth
      ..minTitleLineHeight = minTitleLineHeight
      ..textDirection = textDirection;
  }
}

class _RenderOverviewHeader extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _OverviewParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _OverviewParentData> {
  _RenderOverviewHeader({
    required double coverWidth,
    required double gap,
    required double minimumMetadataWidth,
    required double minTitleLineHeight,
    required TextDirection textDirection,
  }) : _coverWidth = coverWidth,
       _gap = gap,
       _minimumMetadataWidth = minimumMetadataWidth,
       _minTitleLineHeight = minTitleLineHeight,
       _textDirection = textDirection;

  double _coverWidth;
  set coverWidth(double value) {
    if (_coverWidth == value) return;
    _coverWidth = value;
    markNeedsLayout();
  }

  double _gap;
  set gap(double value) {
    if (_gap == value) return;
    _gap = value;
    markNeedsLayout();
  }

  double _minimumMetadataWidth;
  set minimumMetadataWidth(double value) {
    if (_minimumMetadataWidth == value) return;
    _minimumMetadataWidth = value;
    markNeedsLayout();
  }

  double _minTitleLineHeight;
  set minTitleLineHeight(double value) {
    if (_minTitleLineHeight == value) return;
    _minTitleLineHeight = value;
    markNeedsLayout();
  }

  TextDirection _textDirection;
  set textDirection(TextDirection value) {
    if (_textDirection == value) return;
    _textDirection = value;
    markNeedsLayout();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _OverviewParentData) {
      child.parentData = _OverviewParentData();
    }
  }

  static void _setOffset(RenderBox child, Offset offset) {
    (child.parentData! as _OverviewParentData).offset = offset;
  }

  @override
  void performLayout() {
    RenderBox? coverBox;
    RenderBox? titleBox;
    RenderBox? metadataBox;
    RenderBox? uploaderBox;

    RenderBox? child = firstChild;
    while (child != null) {
      final parentData = child.parentData! as _OverviewParentData;
      switch (parentData.slot) {
        case _OverviewSlot.cover:
          coverBox = child;
        case _OverviewSlot.title:
          titleBox = child;
        case _OverviewSlot.metadata:
          metadataBox = child;
        case _OverviewSlot.uploader:
          uploaderBox = child;
        case null:
          break;
      }
      child = parentData.nextSibling;
    }

    if (coverBox == null || titleBox == null) {
      size = constraints.smallest;
      return;
    }

    final double innerWidth = constraints.maxWidth.isFinite
        ? math.max(0.0, constraints.maxWidth)
        : _coverWidth;
    final double effectiveCoverWidth = math.max(
      0.0,
      math.min(_coverWidth, innerWidth),
    );
    final double defaultCoverHeight =
        effectiveCoverWidth * _defaultCoverAspectRatio;
    final double minCoverHeight = effectiveCoverWidth * _minCoverAspectRatio;
    final double maxCoverHeight = effectiveCoverWidth * _maxCoverAspectRatio;
    final double sideWidth = innerWidth - effectiveCoverWidth - _gap;
    final bool isRtl = _textDirection == TextDirection.rtl;

    final bool hasMetadata = metadataBox != null;
    final bool hasUploader = uploaderBox != null;
    final bool hasFooter = hasMetadata || hasUploader;
    const double titleToMetadataGap = 8.0;
    const double titleToUploaderGap = 6.0;
    const double metadataToUploaderGap = 6.0;
    final double titleToFooterGap = hasMetadata
        ? titleToMetadataGap
        : (hasUploader ? titleToUploaderGap : 0.0);
    final double footerInnerGap = (hasMetadata && hasUploader)
        ? metadataToUploaderGap
        : 0.0;

    bool useSideBySide =
        effectiveCoverWidth > 0 && sideWidth >= _minimumMetadataWidth;

    double metadataHeight = 0.0;
    double uploaderHeight = 0.0;
    double footerHeight = 0.0;

    if (useSideBySide) {
      if (metadataBox != null) {
        metadataBox.layout(
          BoxConstraints.tightFor(width: sideWidth),
          parentUsesSize: true,
        );
        metadataHeight = metadataBox.size.height;
      }
      if (uploaderBox != null) {
        uploaderBox.layout(
          BoxConstraints(minWidth: 0.0, maxWidth: sideWidth),
          parentUsesSize: true,
        );
        uploaderHeight = uploaderBox.size.height;
      }
      if (hasFooter) {
        footerHeight =
            titleToFooterGap + metadataHeight + footerInnerGap + uploaderHeight;
      }
      final double maxBudgetAtMaxCover = maxCoverHeight - footerHeight;
      final double minRequiredTitleHeight = _minTitleLineHeight * 1.5;
      if (hasFooter && maxBudgetAtMaxCover < minRequiredTitleHeight) {
        useSideBySide = false;
      }
    }

    if (useSideBySide) {
      final double maxBudgetAtMaxCover = math.max(
        0.0,
        maxCoverHeight - footerHeight,
      );
      final double titleBudget;
      if (!hasFooter) {
        titleBudget = defaultCoverHeight;
      } else {
        final double preferredBudget = defaultCoverHeight - footerHeight;
        final double minReadableTitleHeight = _minTitleLineHeight * 2.1;
        titleBudget = math.min(
          maxBudgetAtMaxCover,
          math.max(preferredBudget, minReadableTitleHeight),
        );
      }

      titleBox.layout(
        BoxConstraints(
          minWidth: sideWidth,
          maxWidth: sideWidth,
          minHeight: 0.0,
          maxHeight: math.max(0.0, titleBudget),
        ),
        parentUsesSize: true,
      );

      final double rowHeight;
      if (!hasFooter) {
        rowHeight = math
            .max(defaultCoverHeight, titleBox.size.height)
            .clamp(minCoverHeight, maxCoverHeight);
      } else {
        rowHeight = (titleBox.size.height + footerHeight).clamp(
          minCoverHeight,
          maxCoverHeight,
        );
      }

      coverBox.layout(
        BoxConstraints.tightFor(width: effectiveCoverWidth, height: rowHeight),
        parentUsesSize: true,
      );

      final double coverX = isRtl ? innerWidth - effectiveCoverWidth : 0.0;
      final double rightX = isRtl ? 0.0 : effectiveCoverWidth + _gap;
      _setOffset(coverBox, Offset(coverX, 0.0));
      _setOffset(titleBox, Offset(rightX, 0.0));

      if (hasFooter) {
        final double minFooterTop = titleBox.size.height + titleToFooterGap;
        double cursorBottom = rowHeight;
        if (uploaderBox != null) {
          final double uploaderY = math.max(
            minFooterTop,
            cursorBottom - uploaderHeight,
          );
          final double uploaderX = isRtl
              ? rightX + sideWidth - uploaderBox.size.width
              : rightX;
          _setOffset(uploaderBox, Offset(uploaderX, uploaderY));
          cursorBottom = uploaderY - footerInnerGap;
        }
        if (metadataBox != null) {
          final double metadataY = math.max(
            minFooterTop,
            cursorBottom - metadataHeight,
          );
          _setOffset(metadataBox, Offset(rightX, metadataY));
        }
      }

      size = constraints.constrain(Size(innerWidth, rowHeight));
      return;
    }

    // Stacked vertical layout for narrow widths or extreme accessibility scale.
    coverBox.layout(
      BoxConstraints.tightFor(
        width: effectiveCoverWidth,
        height: defaultCoverHeight,
      ),
      parentUsesSize: true,
    );
    titleBox.layout(
      BoxConstraints(
        minWidth: innerWidth,
        maxWidth: innerWidth,
        minHeight: 0.0,
        maxHeight: double.infinity,
      ),
      parentUsesSize: true,
    );
    if (metadataBox != null) {
      metadataBox.layout(
        BoxConstraints.tightFor(width: innerWidth),
        parentUsesSize: true,
      );
    }
    if (uploaderBox != null) {
      uploaderBox.layout(
        BoxConstraints(minWidth: 0.0, maxWidth: innerWidth),
        parentUsesSize: true,
      );
    }

    final double coverX = isRtl ? innerWidth - effectiveCoverWidth : 0.0;
    _setOffset(coverBox, Offset(coverX, 0.0));
    double y = coverBox.size.height + _gap;
    _setOffset(titleBox, Offset(0.0, y));
    y += titleBox.size.height;
    if (metadataBox != null) {
      y += titleToMetadataGap;
      _setOffset(metadataBox, Offset(0.0, y));
      y += metadataBox.size.height;
    }
    if (uploaderBox != null) {
      y += hasMetadata ? metadataToUploaderGap : titleToUploaderGap;
      final double uploaderX = isRtl
          ? innerWidth - uploaderBox.size.width
          : 0.0;
      _setOffset(uploaderBox, Offset(uploaderX, y));
      y += uploaderBox.size.height;
    }

    size = constraints.constrain(Size(innerWidth, y));
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    return defaultHitTestChildren(result, position: position);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    defaultPaint(context, offset);
  }
}
