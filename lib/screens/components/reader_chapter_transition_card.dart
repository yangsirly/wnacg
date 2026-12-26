import 'package:flutter/material.dart';

import '../../configs/content_convert.dart';
import '../../configs/reader_background.dart';
import 'reader_press_zoom.dart';

/// Shared inline chapter transition card rendered across paged gallery,
/// two-page gallery, and WebToon reader modes.
///
/// Adapts surface, border, and typography tokens to [ReaderCanvasPalette],
/// excludes itself from press-and-hold 2x zoom via [ReaderPressZoomExclude],
/// and absorbs taps on interactive controls so they never toggle the reader
/// toolbar.
class ReaderChapterTransitionCard extends StatelessWidget {
  final String currentChapterTitle;
  final String? nextChapterTitle;
  final bool hasNextChapter;
  final bool nextChapterDownloaded;
  final VoidCallback? onNextChapter;
  final VoidCallback? onFinishReading;
  final VoidCallback? onReturn;
  final String? continueHint;
  final ReaderPressZoomController? pressZoomController;
  final bool fullViewport;

  const ReaderChapterTransitionCard({
    super.key,
    required this.currentChapterTitle,
    this.nextChapterTitle,
    required this.hasNextChapter,
    this.nextChapterDownloaded = false,
    this.onNextChapter,
    this.onFinishReading,
    this.onReturn,
    this.continueHint,
    this.pressZoomController,
    this.fullViewport = false,
  });

  @override
  Widget build(BuildContext context) {
    final palette =
        ReaderCanvasScope.maybeOf(context) ??
        ReaderCanvasPalette.fromBackground(
          Theme.of(context).scaffoldBackgroundColor,
        );
    final isLight = palette.isLight;
    final primaryBg = isLight ? palette.foreground : Colors.white;
    final primaryFg = isLight ? Colors.white : Colors.black;
    final badgeBg = isLight ? const Color(0xFFD1FAE5) : const Color(0xFF1F4E3D);
    final badgeFg = isLight ? const Color(0xFF065F46) : const Color(0xFFA7F3D0);

    final card = ReaderPressZoomExclude(
      controller: pressZoomController,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {},
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: Material(
            key: const ValueKey<String>('reader_chapter_transition_card'),
            color: palette.surface,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(18),
              side: BorderSide(color: palette.border),
            ),
            clipBehavior: Clip.antiAlias,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    '已读完',
                    style: TextStyle(
                      color: palette.mutedForeground,
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  const SizedBox(height: 6),
                  CcText(
                    currentChapterTitle,
                    key: const ValueKey<String>(
                      'reader_transition_finished_title',
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: palette.foreground,
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      height: 1.3,
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    child: Divider(height: 1, color: palette.border),
                  ),
                  if (hasNextChapter) ...[
                    Row(
                      children: [
                        Text(
                          '下一章',
                          style: TextStyle(
                            color: palette.mutedForeground,
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        if (nextChapterDownloaded) ...[
                          const SizedBox(width: 8),
                          Container(
                            key: const ValueKey<String>(
                              'reader_transition_downloaded_badge',
                            ),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: badgeBg,
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              '已下载',
                              style: TextStyle(
                                color: badgeFg,
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 6),
                    CcText(
                      (nextChapterTitle ?? '').trim().isEmpty
                          ? '下一章'
                          : nextChapterTitle!.trim(),
                      key: const ValueKey<String>(
                        'reader_transition_next_title',
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: palette.foreground,
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        height: 1.3,
                      ),
                    ),
                    const SizedBox(height: 18),
                    SizedBox(
                      height: 44,
                      child: ElevatedButton(
                        key: const ValueKey<String>(
                          'reader_transition_next_button',
                        ),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: primaryBg,
                          foregroundColor: primaryFg,
                          elevation: 0,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        onPressed: onNextChapter,
                        child: const Text(
                          '阅读下一章',
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                    if (onReturn != null) ...[
                      const SizedBox(height: 6),
                      SizedBox(
                        height: 40,
                        child: TextButton(
                          key: const ValueKey<String>(
                            'reader_transition_return_button',
                          ),
                          style: TextButton.styleFrom(
                            foregroundColor: palette.mutedForeground,
                          ),
                          onPressed: onReturn,
                          child: const Text('返回'),
                        ),
                      ),
                    ],
                  ] else ...[
                    Text(
                      '已是最后一章',
                      key: const ValueKey<String>(
                        'reader_transition_last_chapter_notice',
                      ),
                      style: TextStyle(
                        color: palette.mutedForeground,
                        fontSize: 14,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 16),
                    SizedBox(
                      height: 44,
                      child: ElevatedButton(
                        key: const ValueKey<String>(
                          'reader_transition_finish_button',
                        ),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: primaryBg,
                          foregroundColor: primaryFg,
                          elevation: 0,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        onPressed: onFinishReading,
                        child: const Text(
                          '结束阅读',
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                    if (onReturn != null) ...[
                      const SizedBox(height: 8),
                      SizedBox(
                        height: 42,
                        child: OutlinedButton(
                          key: const ValueKey<String>(
                            'reader_transition_return_button',
                          ),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: palette.foreground,
                            side: BorderSide(color: palette.border),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                          onPressed: onReturn,
                          child: const Text('返回'),
                        ),
                      ),
                    ],
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );

    final content = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        card,
        if (hasNextChapter &&
            continueHint != null &&
            continueHint!.trim().isNotEmpty) ...[
          const SizedBox(height: 14),
          Text(
            continueHint!,
            key: const ValueKey<String>('reader_transition_continue_hint'),
            textAlign: TextAlign.center,
            style: TextStyle(color: palette.mutedForeground, fontSize: 12),
          ),
        ],
      ],
    );

    if (!fullViewport) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 28),
        child: Center(child: content),
      );
    }

    return Container(
      key: const ValueKey<String>('reader_chapter_transition_page'),
      color: palette.background,
      alignment: Alignment.center,
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
      child: SingleChildScrollView(child: Center(child: content)),
    );
  }
}

/// Compact previous-chapter transition header placed above page 0 in WebToon
/// mode when a previous chapter is available.
class ReaderPreviousChapterHeader extends StatelessWidget {
  final String? previousChapterTitle;
  final VoidCallback onPreviousChapter;
  final ReaderPressZoomController? pressZoomController;

  const ReaderPreviousChapterHeader({
    super.key,
    this.previousChapterTitle,
    required this.onPreviousChapter,
    this.pressZoomController,
  });

  @override
  Widget build(BuildContext context) {
    final palette =
        ReaderCanvasScope.maybeOf(context) ??
        ReaderCanvasPalette.fromBackground(
          Theme.of(context).scaffoldBackgroundColor,
        );
    final title = (previousChapterTitle ?? '').trim().isEmpty
        ? '上一章'
        : previousChapterTitle!.trim();

    return ReaderPressZoomExclude(
      controller: pressZoomController,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {},
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Material(
                color: palette.surface,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                  side: BorderSide(color: palette.border),
                ),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  key: const ValueKey<String>('reader_webtoon_prev_ep_header'),
                  onTap: onPreviousChapter,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 12,
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.skip_previous_outlined,
                          color: palette.foreground,
                          size: 20,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '上一章',
                                style: TextStyle(
                                  color: palette.mutedForeground,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                              const SizedBox(height: 2),
                              CcText(
                                title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: palette.foreground,
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        Icon(
                          Icons.chevron_right,
                          color: palette.mutedForeground,
                          size: 18,
                        ),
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
