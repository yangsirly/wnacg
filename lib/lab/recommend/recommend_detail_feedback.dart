import 'dart:async';

import 'package:flutter/material.dart';

import 'recommend_controller.dart';
import 'recommend_models.dart';
import 'tag_engine.dart';

const Key comicInfoRecommendLikeKey = Key('COMIC_INFO_RECOMMEND_LIKE');
const Key comicInfoRecommendDislikeKey = Key('COMIC_INFO_RECOMMEND_DISLIKE');
const Key comicInfoRecommendStyleKey = Key('COMIC_INFO_RECOMMEND_STYLE');
const Key comicInfoRecommendOptInKey = Key('COMIC_INFO_RECOMMEND_OPT_IN');
const Key comicInfoRecommendOptInConfirmKey = Key(
  'COMIC_INFO_RECOMMEND_OPT_IN_CONFIRM',
);

/// Compact opt-in feedback buttons for [ComicInfoScreen].
///
/// Renders nothing when the reading preference experiment is disabled (default)
/// or when [comicId] is invalid. Untagged works still render the work-level
/// dislike control so users can hide unwanted untagged comics across feeds.
/// Only checks the experiment's own KV key (`lab_tag_recommend_v1`) and never
/// reads history, downloads, or shelf markers.
class RecommendDetailFeedbackButtons extends StatefulWidget {
  final int comicId;
  final List<String> tags;
  final TagRecommendController? controller;

  const RecommendDetailFeedbackButtons({
    super.key,
    required this.comicId,
    required this.tags,
    this.controller,
  });

  @override
  State<RecommendDetailFeedbackButtons> createState() =>
      _RecommendDetailFeedbackButtonsState();
}

class _RecommendDetailFeedbackButtonsState
    extends State<RecommendDetailFeedbackButtons> {
  late TagRecommendController _controller;
  bool _enabling = false;

  @override
  void initState() {
    super.initState();
    _controller = widget.controller ?? labTagRecommendController;
    _controller.addListener(_onChanged);
    unawaited(_controller.ensureOptInLoaded());
  }

  @override
  void didUpdateWidget(covariant RecommendDetailFeedbackButtons oldWidget) {
    super.didUpdateWidget(oldWidget);
    final next = widget.controller ?? labTagRecommendController;
    if (!identical(next, _controller)) {
      _controller.removeListener(_onChanged);
      _controller = next;
      _controller.addListener(_onChanged);
      unawaited(_controller.ensureOptInLoaded());
    }
  }

  @override
  void dispose() {
    _controller.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  Future<void> _promptAndEnable() async {
    if (_enabling || !mounted) {
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) {
        return AlertDialog(
          title: const Text('开启本地阅读偏好？'),
          content: const Text(
            '阅读偏好仅在本地计算与保存，不会上传任何数据，也不读取未授权记录，可随时在设置中关闭或清空。开启后即可在详情页标记喜欢/不喜欢。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('暂不'),
            ),
            FilledButton(
              key: comicInfoRecommendOptInConfirmKey,
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('开启'),
            ),
          ],
        );
      },
    );
    if (confirmed != true || !mounted) {
      return;
    }
    setState(() {
      _enabling = true;
    });
    try {
      await _controller.setEnabled(true);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.maybeOf(
          context,
        )?.showSnackBar(SnackBar(content: Text('开启阅读偏好失败：$error')));
      }
    } finally {
      if (mounted) {
        setState(() {
          _enabling = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.comicId <= 0) {
      return const SizedBox.shrink();
    }
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    if (!_controller.isEnabled) {
      return TextButton.icon(
        key: comicInfoRecommendOptInKey,
        style: TextButton.styleFrom(
          visualDensity: VisualDensity.compact,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          minimumSize: const Size(0, 34),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          foregroundColor: colorScheme.primary,
          side: BorderSide(color: colorScheme.primary.withValues(alpha: 0.45)),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
          ),
          textStyle: theme.textTheme.bodySmall?.copyWith(
            fontSize: 13,
            fontWeight: FontWeight.w500,
          ),
        ),
        onPressed: _enabling ? null : () => unawaited(_promptAndEnable()),
        icon: _enabling
            ? const SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : const Icon(Icons.auto_awesome_outlined, size: 15),
        label: Text(_enabling ? '正在开启…' : '开启阅读偏好反馈'),
      );
    }
    final normalizedTags = normalizeRecommendTagList(widget.tags);
    final hasTags = normalizedTags.isNotEmpty;

    final activeVote = _controller.activeVoteFor(widget.comicId);
    final liked = activeVote == TagFeedbackVote.like;
    final disliked = activeVote == TagFeedbackVote.dislike;
    final switchingStyle = _controller.isSwitchingStyle;
    final activeStyleName = _controller.activeStyleName;

    ButtonStyle buildStyle({required bool active, required bool isDislike}) {
      final accent = isDislike ? colorScheme.error : colorScheme.primary;
      return TextButton.styleFrom(
        visualDensity: VisualDensity.compact,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        minimumSize: const Size(0, 34),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        foregroundColor: active
            ? accent
            : colorScheme.onSurface.withValues(alpha: 0.85),
        backgroundColor: active
            ? accent.withValues(alpha: isDark ? 0.18 : 0.10)
            : Colors.transparent,
        side: BorderSide(
          color: active
              ? accent.withValues(alpha: 0.55)
              : colorScheme.onSurface.withValues(alpha: isDark ? 0.18 : 0.14),
        ),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        textStyle: theme.textTheme.bodySmall?.copyWith(
          fontSize: 13,
          fontWeight: active ? FontWeight.w600 : FontWeight.w500,
        ),
      );
    }

    return Wrap(
      spacing: 6,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Semantics(
          label: '当前偏好风格：$activeStyleName',
          excludeSemantics: true,
          child: Container(
            key: comicInfoRecommendStyleKey,
            constraints: const BoxConstraints(maxWidth: 148),
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
            decoration: BoxDecoration(
              color: colorScheme.onSurface.withValues(alpha: 0.07),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.tune, size: 12, color: colorScheme.onSurfaceVariant),
                const SizedBox(width: 3),
                Flexible(
                  child: Text(
                    activeStyleName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        if (hasTags)
          TextButton.icon(
            key: comicInfoRecommendLikeKey,
            style: buildStyle(active: liked, isDislike: false),
            onPressed: switchingStyle
                ? null
                : () {
                    unawaited(
                      toggleRecommendFeedbackWithUndo(
                        context,
                        workId: widget.comicId,
                        targetVote: TagFeedbackVote.like,
                        tags: normalizedTags,
                        controller: _controller,
                      ),
                    );
                  },
            icon: Icon(
              liked ? Icons.thumb_up_alt : Icons.thumb_up_alt_outlined,
              size: 15,
            ),
            label: Text(liked ? '已喜欢' : '喜欢'),
          ),
        TextButton.icon(
          key: comicInfoRecommendDislikeKey,
          style: buildStyle(active: disliked, isDislike: true),
          onPressed: switchingStyle
              ? null
              : () {
                  unawaited(
                    toggleRecommendFeedbackWithUndo(
                      context,
                      workId: widget.comicId,
                      targetVote: TagFeedbackVote.dislike,
                      tags: normalizedTags,
                      controller: _controller,
                    ),
                  );
                },
          icon: Icon(
            disliked ? Icons.thumb_down_alt : Icons.thumb_down_alt_outlined,
            size: 15,
          ),
          label: Text(disliked ? '已不喜欢' : '不喜欢'),
        ),
      ],
    );
  }
}
