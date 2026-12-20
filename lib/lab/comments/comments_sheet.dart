import 'package:flutter/material.dart';
import 'package:wnacg/configs/content_convert.dart';

import 'comments_models.dart';
import 'comments_service.dart';
import 'official_comment_screen.dart';

const Key comicCommentsSheetKey = Key('LAB_COMIC_COMMENTS_SHEET');
const Key comicCommentsListKey = Key('LAB_COMIC_COMMENTS_LIST');
const Key comicCommentsRetryButtonKey = Key('LAB_COMIC_COMMENTS_RETRY');
const Key comicCommentsLoadMoreButtonKey = Key('LAB_COMIC_COMMENTS_LOAD_MORE');
const Key comicCommentsCloseButtonKey = Key('LAB_COMIC_COMMENTS_CLOSE');
const Key comicCommentsOfficialEntryKey = Key('LAB_COMIC_COMMENTS_OFFICIAL_ENTRY');
const Key comicCommentsRefreshButtonKey = Key('LAB_COMIC_COMMENTS_REFRESH');

const int _defaultVisibleRepliesCount = 2;

/// Handler that explicitly opens the site's own trusted comment page in-app.
typedef OfficialCommentsOpener = Future<void> Function(
  BuildContext context,
  int comicId,
);

/// Opens the native read-only official comic comments modal sheet.
///
/// Requests are only issued after the sheet opens, and all loaded comments are
/// discarded immediately when the sheet closes (no disk or memory retention).
/// Set [showOfficialCommentEntry] to false to hide the explicit entry that
/// opens the site's own comment page for posting or replying.
Future<void> showComicComments(
  BuildContext context,
  int comicId, {
  bool showOfficialCommentEntry = true,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    builder: (sheetContext) => ComicCommentsSheet(
      comicId: comicId,
      showOfficialCommentEntry: showOfficialCommentEntry,
    ),
  );
}

/// Native read-only comic comments sheet.
///
/// Renders sanitized plain text only (no ads, scripts, images, avatars, or
/// clickable external links) and keeps hot/latest browsing lightweight. When
/// [showOfficialCommentEntry] is true, an explicit compact entry opens the
/// site's own trusted comment page in-app, where posting and replies are
/// available after login; no WebView is created until that entry is tapped.
class ComicCommentsSheet extends StatefulWidget {
  final int comicId;
  final bool showOfficialCommentEntry;
  final ComicCommentsPageFetcher? _fetcherForTest;
  final OfficialCommentsOpener? _openOfficialForTest;

  const ComicCommentsSheet({
    super.key,
    required this.comicId,
    this.showOfficialCommentEntry = true,
    @visibleForTesting ComicCommentsPageFetcher? fetcherForTest,
    @visibleForTesting OfficialCommentsOpener? openOfficialForTest,
  })  : _fetcherForTest = fetcherForTest,
        _openOfficialForTest = openOfficialForTest;

  @override
  State<ComicCommentsSheet> createState() => _ComicCommentsSheetState();
}

class _ComicCommentsSheetState extends State<ComicCommentsSheet> {
  final ScrollController _scrollController = ScrollController();
  final List<ComicCommentItem> _items = <ComicCommentItem>[];
  final Set<String> _seenDedupKeys = <String>{};
  final Set<String> _expandedReplyParentKeys = <String>{};
  final Set<String> _revealedFoldedKeys = <String>{};

  CommentSort _sort = CommentSort.hot;
  List<CommentSort> _availableSorts = const <CommentSort>[
    CommentSort.hot,
    CommentSort.newest,
  ];
  int? _totalCount;
  int _loadedPage = 0;
  bool _hasMore = false;

  bool _loadingInitial = false;
  bool _loadingMore = false;
  CommentLoadException? _initialError;
  CommentLoadException? _loadMoreError;

  /// Monotonic token used to discard late responses after sort switch, retry,
  /// or sheet disposal.
  int _requestSeq = 0;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_handleScroll);
    // Lazy fetch: triggered strictly after opening the sheet.
    _loadInitial();
  }

  @override
  void dispose() {
    // Discard all comment data on close without leaving any retained copy.
    _requestSeq++;
    _scrollController.removeListener(_handleScroll);
    _scrollController.dispose();
    _items.clear();
    _seenDedupKeys.clear();
    _expandedReplyParentKeys.clear();
    _revealedFoldedKeys.clear();
    _totalCount = null;
    _initialError = null;
    _loadMoreError = null;
    super.dispose();
  }

  Future<ComicCommentsPage> _fetchPage({
    required int page,
    required CommentSort sort,
  }) {
    final override = widget._fetcherForTest;
    if (override != null) {
      return override(comicId: widget.comicId, page: page, sort: sort);
    }
    return fetchComicCommentsPage(
      comicId: widget.comicId,
      page: page,
      sort: sort,
    );
  }

  void _handleScroll() {
    if (_loadingInitial ||
        _loadingMore ||
        !_hasMore ||
        _loadMoreError != null) {
      return;
    }
    if (!_scrollController.hasClients) {
      return;
    }
    final position = _scrollController.position;
    if (position.maxScrollExtent <= 0) {
      return;
    }
    if (position.pixels >= position.maxScrollExtent - 160) {
      _loadMore();
    }
  }

  Future<void> _loadInitial({CommentSort? sort}) async {
    final targetSort = sort ?? _sort;
    final seq = ++_requestSeq;

    setState(() {
      _sort = targetSort;
      _loadingInitial = true;
      _loadingMore = false;
      _initialError = null;
      _loadMoreError = null;
      _loadedPage = 0;
      _hasMore = false;
      _items.clear();
      _seenDedupKeys.clear();
      _expandedReplyParentKeys.clear();
      _revealedFoldedKeys.clear();
    });

    try {
      final result = await _fetchPage(page: 1, sort: targetSort);
      if (!mounted || seq != _requestSeq) {
        return;
      }

      final deduped = <ComicCommentItem>[];
      final seen = <String>{};
      for (final item in result.items) {
        if (seen.add(item.dedupKey)) {
          deduped.add(item);
        }
      }

      setState(() {
        _loadingInitial = false;
        _loadedPage = 1;
        _items
          ..clear()
          ..addAll(deduped);
        _seenDedupKeys
          ..clear()
          ..addAll(seen);
        if (result.totalCount != null) {
          _totalCount = result.totalCount;
        }
        if (result.availableSorts.isNotEmpty) {
          _availableSorts = result.availableSorts;
        }
        _hasMore = result.hasMore && deduped.isNotEmpty;
      });
    } on CommentLoadException catch (error) {
      if (!mounted || seq != _requestSeq) {
        return;
      }
      setState(() {
        _loadingInitial = false;
        _initialError = error;
      });
    } catch (_) {
      if (!mounted || seq != _requestSeq) {
        return;
      }
      setState(() {
        _loadingInitial = false;
        _initialError = const CommentLoadException(
          CommentErrorKind.network,
          '加载评论失败，请稍后重试',
        );
      });
    }
  }

  Future<void> _loadMore() async {
    if (_loadingInitial || _loadingMore || !_hasMore) {
      return;
    }
    final nextPage = _loadedPage + 1;
    final seq = _requestSeq;

    setState(() {
      _loadingMore = true;
      _loadMoreError = null;
    });

    try {
      final result = await _fetchPage(page: nextPage, sort: _sort);
      if (!mounted || seq != _requestSeq) {
        return;
      }

      var addedCount = 0;
      for (final item in result.items) {
        if (_seenDedupKeys.add(item.dedupKey)) {
          _items.add(item);
          addedCount++;
        }
      }

      setState(() {
        _loadingMore = false;
        _loadedPage = nextPage;
        _hasMore = result.hasMore && addedCount > 0;
      });
    } on CommentLoadException catch (error) {
      if (!mounted || seq != _requestSeq) {
        return;
      }
      setState(() {
        _loadingMore = false;
        _loadMoreError = error;
      });
    } catch (_) {
      if (!mounted || seq != _requestSeq) {
        return;
      }
      setState(() {
        _loadingMore = false;
        _loadMoreError = const CommentLoadException(
          CommentErrorKind.network,
          '加载更多评论失败，请重试',
        );
      });
    }
  }

  void _selectSort(CommentSort nextSort) {
    if (_sort == nextSort && !_loadingInitial) {
      return;
    }
    _loadInitial(sort: nextSort);
  }

  Future<void> _openOfficial(int comicId) async {
    final opener = widget._openOfficialForTest ?? openOfficialComments;
    try {
      await opener(context, comicId);
      // The official interaction happens outside this read-only native list.
      // Refresh only after the user returns; never poll or claim a write worked.
      if (mounted) await _loadInitial();
    } catch (_) {
      if (!mounted) {
        return;
      }
      final messenger = ScaffoldMessenger.maybeOf(context);
      messenger?.showSnackBar(
        const SnackBar(content: Text('无法打开官网评论页，请稍后重试')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final sheetHeight = MediaQuery.sizeOf(context).height * 0.8;

    return SizedBox(
      key: comicCommentsSheetKey,
      height: sheetHeight.clamp(280.0, 760.0),
      child: Material(
        color: colorScheme.surface,
        surfaceTintColor: Colors.transparent,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
        ),
        clipBehavior: Clip.antiAlias,
        child: SafeArea(
          top: false,
          child: Column(
            children: [
              _buildHandle(colorScheme),
              _buildHeader(theme, colorScheme),
              Divider(height: 1, color: theme.dividerColor),
              Expanded(child: _buildBody(theme, colorScheme)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHandle(ColorScheme colorScheme) {
    return Padding(
      padding: const EdgeInsets.only(top: 10, bottom: 4),
      child: Container(
        width: 36,
        height: 4,
        decoration: BoxDecoration(
          color: colorScheme.onSurface.withValues(alpha: 0.22),
          borderRadius: BorderRadius.circular(2),
        ),
      ),
    );
  }

  Widget _buildHeader(ThemeData theme, ColorScheme colorScheme) {
    final muted = colorScheme.onSurface.withValues(alpha: 0.68);
    final countSuffix = _totalCount != null ? ' ($_totalCount)' : '';
    final showSortControls =
        _availableSorts.length > 1 && _initialError == null;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 8, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      '评论$countSuffix',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: colorScheme.onSurface.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        '只读',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: muted,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                key: comicCommentsRefreshButtonKey,
                tooltip: '刷新评论',
                visualDensity: VisualDensity.compact,
                constraints: const BoxConstraints(minWidth: 40, minHeight: 40),
                padding: const EdgeInsets.all(6),
                onPressed: _loadingInitial ? null : () => _loadInitial(),
                icon: const Icon(Icons.refresh, size: 20),
              ),
              IconButton(
                key: comicCommentsCloseButtonKey,
                tooltip: '关闭评论',
                visualDensity: VisualDensity.compact,
                constraints: const BoxConstraints(minWidth: 40, minHeight: 40),
                padding: const EdgeInsets.all(6),
                onPressed: () => Navigator.of(context).maybePop(),
                icon: const Icon(Icons.close, size: 20),
              ),
            ],
          ),
          if (widget.showOfficialCommentEntry) ...[
            const SizedBox(height: 2),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Semantics(
                  button: true,
                  label: '去官网互动，登录后发表评论或回复',
                  child: Tooltip(
                    message: '前往官网评论区发表或回复（需登录）',
                    child: TextButton.icon(
                      key: comicCommentsOfficialEntryKey,
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                        minimumSize: const Size(0, 36),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      onPressed: () => _openOfficial(widget.comicId),
                      icon: const Icon(Icons.open_in_new, size: 16),
                      label: const Text('发表 / 回复'),
                    ),
                  ),
                ),
                Text(
                  '需前往官网并登录',
                  style: theme.textTheme.bodySmall?.copyWith(color: muted),
                ),
              ],
            ),
          ],
          if (showSortControls) ...[
            const SizedBox(height: 4),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                for (final option in _availableSorts)
                  ChoiceChip(
                    key: Key('LAB_COMIC_COMMENTS_SORT_${option.queryValue}'),
                    label: Text(option.label),
                    selected: _sort == option,
                    visualDensity: VisualDensity.compact,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    onSelected: (_) => _selectSort(option),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildBody(ThemeData theme, ColorScheme colorScheme) {
    if (_loadingInitial) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: 24,
                height: 24,
                child: CircularProgressIndicator(strokeWidth: 2.4),
              ),
              SizedBox(height: 12),
              Text('正在加载评论…'),
            ],
          ),
        ),
      );
    }

    if (_initialError != null) {
      return _buildErrorState(theme, colorScheme, _initialError!);
    }

    if (_items.isEmpty) {
      return _buildEmptyState(theme, colorScheme);
    }

    return ListView.separated(
      key: comicCommentsListKey,
      controller: _scrollController,
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
      itemCount: _items.length + 1,
      separatorBuilder: (_, index) {
        if (index >= _items.length - 1) {
          return const SizedBox(height: 12);
        }
        return Divider(
          height: 20,
          color: theme.dividerColor.withValues(alpha: 0.6),
        );
      },
      itemBuilder: (context, index) {
        if (index == _items.length) {
          return _buildFooter(theme, colorScheme);
        }
        return _buildCommentItem(theme, colorScheme, _items[index]);
      },
    );
  }

  Widget _buildErrorState(
    ThemeData theme,
    ColorScheme colorScheme,
    CommentLoadException error,
  ) {
    final IconData icon;
    final String title;
    switch (error.kind) {
      case CommentErrorKind.challenge:
        icon = Icons.verified_user_outlined;
        title = '需要验证或暂时受限';
        break;
      case CommentErrorKind.permissionRestricted:
        icon = Icons.lock_outline;
        title = '评论区访问受限';
        break;
      case CommentErrorKind.notFound:
        icon = Icons.chat_bubble_outline;
        title = '未找到评论区';
        break;
      case CommentErrorKind.parseError:
        icon = Icons.warning_amber_rounded;
        title = '评论解析失败';
        break;
      case CommentErrorKind.timeout:
      case CommentErrorKind.network:
      case CommentErrorKind.invalidRequest:
        icon = Icons.cloud_off_outlined;
        title = '评论加载失败';
        break;
    }

    final muted = colorScheme.onSurface.withValues(alpha: 0.72);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 36, color: muted),
            const SizedBox(height: 10),
            Text(
              title,
              textAlign: TextAlign.center,
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              error.message,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(color: muted),
            ),
            if (error.isRetryable) ...[
              const SizedBox(height: 14),
              FilledButton.tonalIcon(
                key: comicCommentsRetryButtonKey,
                onPressed: () => _loadInitial(),
                icon: const Icon(Icons.refresh, size: 18),
                label: const Text('重试'),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildEmptyState(ThemeData theme, ColorScheme colorScheme) {
    final muted = colorScheme.onSurface.withValues(alpha: 0.7);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.mode_comment_outlined, size: 34, color: muted),
            const SizedBox(height: 10),
            Text(
              '暂无评论',
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              '官网当前暂无可展示的公开评论',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(color: muted),
            ),
            const SizedBox(height: 14),
            OutlinedButton.icon(
              key: comicCommentsRetryButtonKey,
              onPressed: () => _loadInitial(),
              icon: const Icon(Icons.refresh, size: 18),
              label: const Text('刷新'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCommentItem(
    ThemeData theme,
    ColorScheme colorScheme,
    ComicCommentItem item,
  ) {
    final muted = colorScheme.onSurface.withValues(alpha: 0.64);
    final isRevealed = _revealedFoldedKeys.contains(item.dedupKey);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 2,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            CcText(
              item.author,
              style: theme.textTheme.labelLarge?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            if (item.timeText.isNotEmpty)
              CcText(
                item.timeText,
                style: theme.textTheme.bodySmall?.copyWith(color: muted),
              ),
          ],
        ),
        const SizedBox(height: 6),
        if (item.isFolded && !isRevealed)
          _buildFoldedNotice(theme, colorScheme, item)
        else if (item.content.isNotEmpty)
          CcText(
            item.content,
            style: theme.textTheme.bodyMedium?.copyWith(height: 1.45),
          ),
        if (item.replies.isNotEmpty) ...[
          const SizedBox(height: 8),
          _buildRepliesSection(theme, colorScheme, item),
        ],
      ],
    );
  }

  Widget _buildFoldedNotice(
    ThemeData theme,
    ColorScheme colorScheme,
    ComicCommentItem item,
  ) {
    final muted = colorScheme.onSurface.withValues(alpha: 0.72);
    final reason = item.foldReason ?? '该评论已被折叠';
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: colorScheme.onSurface.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Wrap(
        spacing: 8,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          CcText(
            reason,
            style: theme.textTheme.bodySmall?.copyWith(color: muted),
          ),
          if (item.content.isNotEmpty)
            TextButton(
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              onPressed: () {
                setState(() {
                  _revealedFoldedKeys.add(item.dedupKey);
                });
              },
              child: const Text('展开内容'),
            ),
        ],
      ),
    );
  }

  Widget _buildRepliesSection(
    ThemeData theme,
    ColorScheme colorScheme,
    ComicCommentItem parent,
  ) {
    final totalReplies = parent.replies.length;
    final isExpanded = _expandedReplyParentKeys.contains(parent.dedupKey);
    final visibleReplies = isExpanded || totalReplies <= _defaultVisibleRepliesCount
        ? parent.replies
        : parent.replies.take(_defaultVisibleRepliesCount).toList();
    final hiddenCount = totalReplies - visibleReplies.length;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
      decoration: BoxDecoration(
        color: colorScheme.onSurface.withValues(alpha: 0.04),
        borderRadius: BorderRadius.circular(8),
        border: Border(
          left: BorderSide(
            color: colorScheme.primary.withValues(alpha: 0.45),
            width: 2.5,
          ),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var i = 0; i < visibleReplies.length; i++) ...[
            if (i > 0) const SizedBox(height: 8),
            _buildReplyRow(theme, colorScheme, visibleReplies[i]),
          ],
          if (totalReplies > _defaultVisibleRepliesCount) ...[
            const SizedBox(height: 6),
            TextButton(
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              onPressed: () {
                setState(() {
                  if (isExpanded) {
                    _expandedReplyParentKeys.remove(parent.dedupKey);
                  } else {
                    _expandedReplyParentKeys.add(parent.dedupKey);
                  }
                });
              },
              child: Text(
                isExpanded
                    ? '收起回复'
                    : '展开其余 $hiddenCount 条回复（共 $totalReplies 条）',
                style: theme.textTheme.labelMedium?.copyWith(
                  color: colorScheme.primary,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildReplyRow(
    ThemeData theme,
    ColorScheme colorScheme,
    ComicCommentReply reply,
  ) {
    final muted = colorScheme.onSurface.withValues(alpha: 0.64);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 6,
          runSpacing: 2,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            CcText(
              reply.author,
              style: theme.textTheme.labelMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            if (reply.replyTo != null && reply.replyTo!.isNotEmpty)
              CcText(
                reply.replyTo!,
                style: theme.textTheme.bodySmall?.copyWith(color: muted),
              ),
            if (reply.timeText.isNotEmpty)
              CcText(
                reply.timeText,
                style: theme.textTheme.bodySmall?.copyWith(color: muted),
              ),
          ],
        ),
        if (reply.content.isNotEmpty) ...[
          const SizedBox(height: 3),
          CcText(
            reply.content,
            style: theme.textTheme.bodySmall?.copyWith(
              color: colorScheme.onSurface.withValues(alpha: 0.9),
              height: 1.4,
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildFooter(ThemeData theme, ColorScheme colorScheme) {
    final muted = colorScheme.onSurface.withValues(alpha: 0.64);
    if (_loadingMore) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 12),
        child: Center(
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              SizedBox(width: 8),
              Text('正在加载更多…'),
            ],
          ),
        ),
      );
    }

    if (_loadMoreError != null) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Column(
          children: [
            Text(
              _loadMoreError!.message,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(color: muted),
            ),
            const SizedBox(height: 6),
            TextButton.icon(
              key: comicCommentsLoadMoreButtonKey,
              onPressed: _loadMore,
              icon: const Icon(Icons.refresh, size: 16),
              label: const Text('重试加载更多'),
            ),
          ],
        ),
      );
    }

    if (_hasMore) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Center(
          child: TextButton(
            key: comicCommentsLoadMoreButtonKey,
            onPressed: _loadMore,
            child: const Text('加载更多评论'),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Center(
        child: Text(
          '已显示全部评论（第 $_loadedPage 页）',
          style: theme.textTheme.bodySmall?.copyWith(color: muted),
        ),
      ),
    );
  }
}
