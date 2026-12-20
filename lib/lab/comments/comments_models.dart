/// Models and error types for read-only official comic comments in wnacg Lab.
library;

/// Comment sort order supported by `/comment-index-aid-<ID>.html` and
/// `/?ctl=comment&act=frag`.
enum CommentSort {
  hot('hot', '热门'),
  newest('new', '最新');

  final String queryValue;
  final String label;

  const CommentSort(this.queryValue, this.label);

  static CommentSort? tryParse(String? raw) {
    final normalized = raw?.trim().toLowerCase();
    if (normalized == 'hot') {
      return CommentSort.hot;
    }
    if (normalized == 'new') {
      return CommentSort.newest;
    }
    return null;
  }
}

/// Categorized failure reasons for loading or parsing comic comments.
enum CommentErrorKind {
  invalidRequest,
  network,
  timeout,
  challenge,
  permissionRestricted,
  notFound,
  parseError,
}

/// Structured exception for comment loading/parsing errors with concise
/// Chinese messages suitable for direct UI display.
class CommentLoadException implements Exception {
  final CommentErrorKind kind;
  final String message;
  final int? statusCode;

  const CommentLoadException(
    this.kind,
    this.message, {
    this.statusCode,
  });

  bool get isChallenge => kind == CommentErrorKind.challenge;
  bool get isPermissionRestricted =>
      kind == CommentErrorKind.permissionRestricted;
  bool get isRetryable =>
      kind != CommentErrorKind.invalidRequest &&
      kind != CommentErrorKind.notFound;

  @override
  String toString() => statusCode == null
      ? 'CommentLoadException($kind): $message'
      : 'CommentLoadException($kind, HTTP $statusCode): $message';
}

/// Single nested reply under a top-level comment (`.plReplies` -> `.plRe`).
class ComicCommentReply {
  final String id;
  final String author;
  final String? replyTo;
  final String timeText;
  final String content;

  const ComicCommentReply({
    required this.id,
    required this.author,
    this.replyTo,
    required this.timeText,
    required this.content,
  });

  /// Stable key used for deduplication across `.plReHot`/`.plReFull`.
  String get dedupKey {
    if (id.isNotEmpty) {
      return 'id:$id';
    }
    return 'fallback:$author|$replyTo|$timeText|$content';
  }
}

/// Single top-level comic comment (`.plItem`).
class ComicCommentItem {
  final String id;
  final String author;
  final String timeText;
  final String content;
  final List<ComicCommentReply> replies;
  final bool isFolded;
  final String? foldReason;

  const ComicCommentItem({
    required this.id,
    required this.author,
    required this.timeText,
    required this.content,
    this.replies = const <ComicCommentReply>[],
    this.isFolded = false,
    this.foldReason,
  });

  /// Stable key used for cross-page and intra-page deduplication.
  String get dedupKey {
    if (id.isNotEmpty) {
      return 'id:$id';
    }
    return 'fallback:$author|$timeText|$content';
  }
}

/// One parsed page of comic comments.
class ComicCommentsPage {
  final List<ComicCommentItem> items;
  final int page;
  final CommentSort sort;
  final int? totalCount;
  final bool hasMore;
  final List<CommentSort> availableSorts;

  const ComicCommentsPage({
    required this.items,
    required this.page,
    required this.sort,
    this.totalCount,
    required this.hasMore,
    this.availableSorts = const <CommentSort>[
      CommentSort.hot,
      CommentSort.newest,
    ],
  });
}
